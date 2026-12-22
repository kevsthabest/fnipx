; ===========================================================================
; FNIPXD.COM — Direct-to-Packet-Driver (INT 60h) IPX-over-UDP/213 TSR
;
; Standalone DOS gaming IPX provider speaking DOSBox IPXNET (UDP/213)
; directly over a Crynwyr Packet Driver (INT 60h, e.g. ATHPKT) with NO
; FNSTACK, NO INT 1Ch timer hook, NO UMB trampoline, and NO STI under IF=0.
;
; Usage:
;   FNIPXD <my_ip> <server_ip> [server_port] [local_port]
;   FNIPXD                  (when resident: prints live diagnostic counters)
;
; Build:
;   nasm -f bin -o FNIPXD.COM src/fnipxd.asm
;   nasm -DVGA_TELEMETRY -f bin -o FNIPXDT.COM src/fnipxd.asm
; ===========================================================================

        bits 16
        org 100h

        jmp install

; ---------------------------------------------------------------------------
; Constants
; ---------------------------------------------------------------------------
PKT_INT         equ 60h
ETH_HDR_LEN     equ 14
IP_HDR_LEN      equ 20
UDP_HDR_LEN     equ 8
PKT_HDR_LEN     equ ETH_HDR_LEN + IP_HDR_LEN + UDP_HDR_LEN  ; 42 bytes
MAX_FRAME       equ 1514
RX_SLOTS        equ 8           ; power of two (mask = 7)
RX_MASK         equ RX_SLOTS - 1

IPX_HDR_LEN     equ 30
IPX_MAX_PACKET  equ 1424
MAX_SOCKETS     equ 16
MAX_LISTEN      equ 16
MAX_AES         equ 16

DEFAULT_SRV_PORT equ 213
DEFAULT_LOC_PORT equ 8025

ATH_JLM_ID      equ 0FD0Ah
ATH_VERB_POLL   equ 0030h
ATH_POLL_MAGIC  equ 575Ah

; ECB layout
ECB_LINK        equ 0
ECB_ESR         equ 4
ECB_INUSE       equ 8
ECB_COMPLETION  equ 9
ECB_SOCKET      equ 10
ECB_IMMED       equ 28
ECB_FRAG_COUNT  equ 34
ECB_FRAGS       equ 36

; IPX header layout (big-endian)
HDR_CHECKSUM    equ 0
HDR_LENGTH      equ 2
HDR_TRANSPORT   equ 4
HDR_TYPE        equ 5
HDR_DEST_NET    equ 6
HDR_DEST_NODE   equ 10
HDR_DEST_SOCKET equ 16
HDR_SRC_NET     equ 18
HDR_SRC_NODE    equ 22
HDR_SRC_SOCKET  equ 28

; Optional Mode 13h corner-pixel telemetry (zero cost when disabled)
%macro VGA_MARK 2
%ifdef VGA_TELEMETRY
        push es
        push ax
        mov ax, 0A000h
        mov es, ax
        mov byte [es:%1], %2
        pop ax
        pop es
%endif
%endmacro

%macro INC32 1
        add word [%1], 1
        adc word [%1+2], 0
%endmacro

; ---------------------------------------------------------------------------
; Resident state
; ---------------------------------------------------------------------------
magic_sig       dw 03258h       ; 'X2' signature (32-bit counter layout)

my_ip           db 0, 0, 0, 0
server_ip       db 0, 0, 0, 0
server_port     dw DEFAULT_SRV_PORT
local_port      dw DEFAULT_LOC_PORT
my_mac          times 6 db 0
peer_mac        times 6 db 0
peer_mac_valid  db 0
arp_tick        dw 0
ip_id           dw 1

pkt_handle_arp  dw 0FFFFh
pkt_handle_ip   dw 0FFFFh
ath_entry       dd 0            ; FAR16 V86 entry for ATH5K FD0Ah JLM
ath_poll_ok     db 0            ; 1 if ATH5K verb 0x30 verified at load

; IPX identity learned from DOSBox IPXNET registration ACK
local_net       db 0, 0, 0, 0
local_node      db 0, 0, 0, 0, 0, 0
registered      db 0

; Hooked vectors
old_int2f       dd 0
old_int20       dd 0
old_int21       dd 0
psp_ptr         dd 0            ; DOS SDA current PSP pointer

; NetISR pump wrapper state (patches IPXSETUP's vector in 60h..66h at EXEC)
netisr_orig     dd 0
np2_snapshot    times 7 dd 0
np2_hooked      db 0
np2_vector      db 0

; Diagnostic counters (readable by re-running FNIPXD with no args)
stat_rx_pkts    dd 0
stat_tx_pkts    dd 0
stat_rx_drops   dd 0
stat_tx_retries dd 0
stat_tx_fails   dd 0
stat_arp_rx     dd 0
stat_netisr     dd 0

; Socket, Listen, and AES tables
socket_table    times MAX_SOCKETS dw 0
socket_owner    times MAX_SOCKETS dw 0
listen_table    times MAX_LISTEN*4 dw 0     ; off, seg, sock_be, owner_psp
listen_count    dw 0
aes_table       times MAX_AES*3 dw 0        ; off, seg, due_tick
aes_owner       times MAX_AES dw 0
aes_count       dw 0

; Pending ping reply (flushed from foreground)
ping_pending    db 0
ping_target     times 6 db 0

; Dispatch / delivery scratch
dispatch_bp     dw 0
busy_flag       db 0
work_ecb_seg    dw 0
work_ecb_off    dw 0
work_len        dw 0
deliv_ecb_seg   dw 0
deliv_ecb_off   dw 0
deliv_pkt       dw 0
deliv_len       dw 0
deliv_src_off   dw 0

; Packet driver IRQ upcall state (8-slot ring)
irq_saved_ss    dw 0
irq_saved_sp    dw 0
rx_head         dw 0            ; 0..7
rx_tail         dw 0            ; 0..7
rx_reserved     dw 0            ; nonzero while AX=0..AX=1 in flight
rx_sizes        times RX_SLOTS dw 0

; ---------------------------------------------------------------------------
; Packet driver receiver upcall (INT 60h) — CLI, 512 B private IRQ stack,
; zero-copy directly into rx_ring[rx_tail].
; ---------------------------------------------------------------------------
pkt_receiver:
        pushf
        cli
        mov [cs:irq_saved_ss], ss
        mov [cs:irq_saved_sp], sp
        push cs
        pop ss
        mov sp, irq_stack_top
        pusha
        push ds
        push es
        push cs
        pop ds
        VGA_MARK 6, 10
        test ax, ax
        jnz .complete
        ; AX == 0: request buffer of CX bytes
        cmp word [rx_reserved], 0
        jne .refuse
        cmp cx, ETH_HDR_LEN
        jb .refuse
        cmp cx, MAX_FRAME
        ja .refuse
        mov bx, [rx_tail]
        shl bx, 1
        cmp word [rx_sizes+bx], 0
        jne .drop_full
        mov [rx_reserved], cx
        ; Compute slot offset = rx_ring + rx_tail * MAX_FRAME
        mov ax, [rx_tail]
        mov dx, MAX_FRAME
        mul dx
        add ax, rx_ring
        ; Return ES:DI = CS:slot (patch saved ES and DI on irq_stack)
        ; Stack from SP: [ES][DS][DI][SI][BP][SP][BX][DX][CX][AX]
        mov bp, sp
        mov [bp+0], cs            ; saved ES
        mov [bp+4], ax            ; saved DI
        jmp .done
.drop_full:
        INC32 stat_rx_drops
.refuse:
        mov bp, sp
        mov word [bp+0], 0        ; ES = 0
        mov word [bp+4], 0        ; DI = 0
        jmp .done
.complete:
        cmp ax, 1
        jne .done
        cmp cx, [rx_reserved]
        jne .abort_res
        test cx, cx
        jz .abort_res
        mov bx, [rx_tail]
        shl bx, 1
        mov [rx_sizes+bx], cx
        mov ax, [rx_tail]
        inc ax
        and ax, RX_MASK
        mov [rx_tail], ax
.abort_res:
        mov word [rx_reserved], 0
.done:
        VGA_MARK 6, 0
        pop es
        pop ds
        popa
        mov ss, [cs:irq_saved_ss]
        mov sp, [cs:irq_saved_sp]
        popf
        retf

; ---------------------------------------------------------------------------
; IPX entry points: INT 7Ah (IRET) and INT 2Fh AX=7A00h far entry (RETF)
; ---------------------------------------------------------------------------
%macro IPX_FRAME 0
        push ax
        push bx
        push cx
        push dx
        push si
        push di
        push bp
        push ds
        push es
        push cs
        pop ds
        call ipx_dispatch
        pop es
        pop ds
        pop bp
        pop di
        pop si
        pop dx
        pop cx
        pop bx
        pop ax
%endmacro

int7a_handler:
        IPX_FRAME
        iret

ipx_entry_far:
        IPX_FRAME
        retf

; ---------------------------------------------------------------------------
; ipx_dispatch: DS = CS. Never executes STI (preserves caller IF).
; Stack frame from BP: [bp+4]=ES, [6]=DS, [8]=BP, [10]=DI, [12]=SI,
;                      [14]=DX, [16]=CX, [18]=BX, [20]=AX
; ---------------------------------------------------------------------------
ipx_dispatch:
        push bp
        mov bp, sp
        push word [dispatch_bp]
        pushf
        cld
        VGA_MARK 2, 14
        mov [dispatch_bp], bp

        ; Drain RX ring + pending ping + AES timers (bounded, IF-preserving)
        cmp byte [busy_flag], 0
        jne .skip_service
        call service_rx_poll
        call service_ping
        call service_aes
.skip_service:
        mov bx, [bp+18]           ; caller BX = function
        mov ax, [bp+20]           ; caller AX
        mov cx, [bp+16]           ; caller CX
        mov dx, [bp+14]           ; caller DX
        mov si, [bp+12]           ; caller SI
        mov es, [bp+4]            ; caller ES

        cmp bx, 0
        je .fn_open
        cmp bx, 1
        je .fn_close
        cmp bx, 2
        je .fn_target
        cmp bx, 3
        je .fn_send
        cmp bx, 4
        je .fn_listen
        cmp bx, 5
        je .fn_aes
        cmp bx, 6
        je .fn_cancel
        cmp bx, 7
        je .fn_aes
        cmp bx, 8
        je .fn_marker
        cmp bx, 9
        je .fn_addr
        cmp bx, 0Ah
        je .fn_relinquish
        cmp bx, 0Bh
        je .fn_noop
        cmp bx, 0Dh
        je .fn_zero_cx
        cmp bx, 10h
        je .fn_spx_check
        cmp bx, 1Ah
        je .fn_zero_cx
        mov al, 0FFh
        call ret_set_al
        jmp .exit

.fn_open:       call do_open_socket
                jmp .exit
.fn_close:      call do_close_socket
                jmp .exit
.fn_target:     call do_get_local_target
                jmp .exit
.fn_send:       call do_send_packet
                jmp .exit
.fn_listen:     call do_listen
                jmp .exit
.fn_aes:        call do_schedule_aes
                jmp .exit
.fn_cancel:     call do_cancel_event
                jmp .exit
.fn_marker:     call read_bios_tick
                call ret_set_ax
                jmp .exit
.fn_addr:       call do_get_address
                jmp .exit
.fn_relinquish: ; drain_rx already ran at dispatch entry
                jmp .exit
.fn_spx_check:  xor al, al
                call ret_set_al
                jmp .exit
.fn_zero_cx:    xor ax, ax
                call ret_set_cx
.fn_noop:
.exit:
        VGA_MARK 2, 0
        popf
        pop word [dispatch_bp]
        pop bp
        ret

ret_set_ax:
        push bp
        mov bp, [dispatch_bp]
        mov [ss:bp+20], ax
        pop bp
        ret
ret_set_al:
        push bp
        mov bp, [dispatch_bp]
        mov [ss:bp+20], al
        pop bp
        ret
ret_set_cx:
        push bp
        mov bp, [dispatch_bp]
        mov [ss:bp+16], ax
        pop bp
        ret
ret_set_dx:
        push bp
        mov bp, [dispatch_bp]
        mov [ss:bp+14], ax
        pop bp
        ret

; ---------------------------------------------------------------------------
; IPX Functions
; ---------------------------------------------------------------------------
do_open_socket:
        mov ax, dx
        xchg ah, al
        cmp ax, 0
        jne .fixed
        mov ax, 4002h
.dyn:
        call socket_in_use
        jnc .alloc
        inc ax
        cmp ax, 7FFFh
        jbe .dyn
        jmp .full
.fixed:
        cmp ax, 2                 ; socket 2 reserved for IPXNET reg/ping
        je .already
        call socket_in_use
        jc .already
.alloc:
        mov cx, MAX_SOCKETS
        xor bx, bx
.find_free:
        cmp word [socket_table+bx], 0
        je .store
        add bx, 2
        loop .find_free
        jmp .full
.store:
        mov [socket_table+bx], ax
        push ax
        call current_psp
        mov [socket_owner+bx], ax
        pop ax
        xchg ah, al
        call ret_set_dx
        xor al, al
        call ret_set_al
        ret
.already:
        mov al, 0FFh
        call ret_set_al
        ret
.full:
        mov al, 0FEh
        call ret_set_al
        ret

socket_in_use:
        push bx
        push cx
        mov cx, MAX_SOCKETS
        xor bx, bx
.s:
        cmp [socket_table+bx], ax
        je .yes
        add bx, 2
        loop .s
        clc
        jmp .out
.yes:
        stc
.out:
        pop cx
        pop bx
        ret

do_close_socket:
        mov ax, dx
        xchg ah, al
        mov cx, MAX_SOCKETS
        xor bx, bx
.scan:
        cmp [socket_table+bx], ax
        je .found
        add bx, 2
        loop .scan
        ret
.found:
        mov word [socket_table+bx], 0
        mov word [socket_owner+bx], 0
        ; Cancel any listening ECBs on this socket (big-endian in DX)
        xor bx, bx
.cancel_loop:
        cmp bx, [listen_count]
        jae .done
        mov di, bx
        shl di, 1
        shl di, 1
        shl di, 1
        cmp [listen_table+di+4], dx
        jne .next
        push es
        push si
        mov si, [listen_table+di]
        mov es, [listen_table+di+2]
        mov byte [es:si+ECB_COMPLETION], 0FCh
        mov byte [es:si+ECB_INUSE], 0
        pop si
        pop es
        call remove_listen_entry
        jmp .cancel_loop
.next:
        inc bx
        jmp .cancel_loop
.done:
        ret

do_get_local_target:
        ; ES:SI -> 12-byte target address, ES:DI -> 6-byte immediate out
        push si
        push di
        mov bp, [dispatch_bp]
        mov di, [ss:bp+10]        ; caller DI
        add si, 4                 ; node bytes
        mov cx, 6
.cp:
        mov al, [es:si]
        mov [es:di], al
        inc si
        inc di
        loop .cp
        pop di
        pop si
        xor al, al
        call ret_set_al
        mov ax, 1
        call ret_set_cx
        ret

do_get_address:
        ; ES:SI -> 10-byte buffer (4-byte net + 6-byte node)
        push si
        push di
        mov di, si
        mov si, local_net
        mov cx, 5
        rep movsw
        pop di
        pop si
        ret

do_listen:
        mov ax, [es:si+ECB_SOCKET]
        xchg ah, al
        call socket_in_use
        jnc .not_open
        mov byte [es:si+ECB_INUSE], 0FEh
        mov ax, [listen_count]
        cmp ax, MAX_LISTEN
        jae .full
        mov bx, ax
        shl bx, 1
        shl bx, 1
        shl bx, 1
        mov [listen_table+bx], si
        mov [listen_table+bx+2], es
        mov ax, [es:si+ECB_SOCKET]
        mov [listen_table+bx+4], ax
        call current_psp
        mov [listen_table+bx+6], ax
        inc word [listen_count]
        xor al, al
        call ret_set_al
        ret
.not_open:
        mov byte [es:si+ECB_COMPLETION], 0FFh
        mov byte [es:si+ECB_INUSE], 0
        mov al, 0FFh
        call ret_set_al
        ret
.full:
        mov byte [es:si+ECB_COMPLETION], 0FEh
        mov byte [es:si+ECB_INUSE], 0
        mov al, 0FEh
        call ret_set_al
        ret

do_schedule_aes:
        mov ax, [aes_count]
        cmp ax, MAX_AES
        jae .full
        mov byte [es:si+ECB_INUSE], 0FDh
        mov bx, ax
        shl bx, 1
        add bx, ax                ; bx = ax * 3
        shl bx, 1                 ; bx = ax * 6
        mov [aes_table+bx], si
        mov [aes_table+bx+2], es
        call read_bios_tick
        mov bp, [dispatch_bp]
        add ax, [ss:bp+20]        ; + caller AX delay ticks
        mov [aes_table+bx+4], ax
        call current_psp
        mov bx, [aes_count]
        shl bx, 1
        mov [aes_owner+bx], ax
        inc word [aes_count]
        xor al, al
        call ret_set_al
        ret
.full:
        mov byte [es:si+ECB_COMPLETION], 0FEh
        mov byte [es:si+ECB_INUSE], 0
        mov al, 0FEh
        call ret_set_al
        ret

do_cancel_event:
        ; Search listen_table first
        xor bx, bx
.lscan:
        cmp bx, [listen_count]
        jae .ascan_init
        mov di, bx
        shl di, 1
        shl di, 1
        shl di, 1
        cmp [listen_table+di], si
        jne .lnext
        mov ax, es
        cmp [listen_table+di+2], ax
        jne .lnext
        call remove_listen_entry
        mov byte [es:si+ECB_COMPLETION], 0FCh
        mov byte [es:si+ECB_INUSE], 0
        xor al, al
        call ret_set_al
        ret
.lnext:
        inc bx
        jmp .lscan
.ascan_init:
        xor bx, bx
.ascan:
        cmp bx, [aes_count]
        jae .not_found
        mov ax, bx
        mov di, bx
        shl di, 1
        add di, ax
        shl di, 1                 ; di = bx * 6
        cmp [aes_table+di], si
        jne .anext
        mov ax, es
        cmp [aes_table+di+2], ax
        jne .anext
        call remove_aes_entry
        mov byte [es:si+ECB_COMPLETION], 0FCh
        mov byte [es:si+ECB_INUSE], 0
        xor al, al
        call ret_set_al
        ret
.anext:
        inc bx
        jmp .ascan
.not_found:
        mov al, 0FFh
        call ret_set_al
        ret

; ---------------------------------------------------------------------------
; Function 3: SendPacket. ES:SI -> ECB.
; Best-effort AL=0 on transient send failure (IPXSETUP treats AL!=0 as fatal).
; ---------------------------------------------------------------------------
do_send_packet:
        mov [work_ecb_off], si
        mov [work_ecb_seg], es
        mov byte [es:si+ECB_INUSE], 0FFh
        call gather_fragments     ; returns BX = length, CF=1 if invalid
        jc .bad_len
        mov [work_len], bx

        ; Patch IPX header length, transport, and source address
        mov ax, bx
        xchg ah, al
        mov [tx_ipx+HDR_LENGTH], ax
        mov byte [tx_ipx+HDR_TRANSPORT], 0
        mov word [tx_ipx+HDR_CHECKSUM], 0FFFFh
        mov ax, [local_net]
        mov [tx_ipx+HDR_SRC_NET], ax
        mov ax, [local_net+2]
        mov [tx_ipx+HDR_SRC_NET+2], ax
        mov ax, [local_node]
        mov [tx_ipx+HDR_SRC_NODE], ax
        mov ax, [local_node+2]
        mov [tx_ipx+HDR_SRC_NODE+2], ax
        mov ax, [local_node+4]
        mov [tx_ipx+HDR_SRC_NODE+4], ax
        mov es, [work_ecb_seg]
        mov si, [work_ecb_off]
        mov ax, [es:si+ECB_SOCKET]
        mov [tx_ipx+HDR_SRC_SOCKET], ax

        ; Loopback check: dest node == local_node (all 6 bytes)
        mov ax, [tx_ipx+HDR_DEST_NODE]
        cmp ax, [local_node]
        jne .check_bcast
        mov ax, [tx_ipx+HDR_DEST_NODE+2]
        cmp ax, [local_node+2]
        jne .check_bcast
        mov ax, [tx_ipx+HDR_DEST_NODE+4]
        cmp ax, [local_node+4]
        jne .check_bcast
        ; Local loopback delivery only
        mov si, tx_ipx
        mov bx, [work_len]
        call deliver_ipx_packet
        xor al, al
        jmp .complete_send

.check_bcast:
        ; Broadcast per SPEC A.4: HDR_DEST_NODE host bytes (first 4 bytes) == FFFFFFFFh
        cmp word [tx_ipx+HDR_DEST_NODE], 0FFFFh
        jne .wire_send
        cmp word [tx_ipx+HDR_DEST_NODE+2], 0FFFFh
        jne .wire_send
        ; Self-deliver broadcast locally AND transmit to server
        mov si, tx_ipx
        mov bx, [work_len]
        call deliver_ipx_packet

.wire_send:
        mov bx, [work_len]
        call send_udp_tx          ; AX = 0 on success, else error
        test ax, ax
        jz .send_ok
        INC32 stat_tx_fails
        mov al, 0FFh              ; ECB completion records error
        jmp .complete_send
.send_ok:
        xor al, al
.complete_send:
        mov es, [work_ecb_seg]
        mov si, [work_ecb_off]
        mov [es:si+ECB_COMPLETION], al
        mov byte [es:si+ECB_INUSE], 0
        mov al, 0FFh
        call call_esr
        xor al, al                ; AL=0 best-effort for IPXSETUP/DOOM
        call ret_set_al
        ret
.bad_len:
        mov es, [work_ecb_seg]
        mov si, [work_ecb_off]
        mov byte [es:si+ECB_COMPLETION], 0FFh
        mov byte [es:si+ECB_INUSE], 0
        xor al, al
        call ret_set_al
        ret

; gather_fragments: ES:SI -> ECB; copies into tx_ipx, returns BX = total len, CF=1 if <30 or >1424.
gather_fragments:
        push cx
        push dx
        push si
        push di
        push bp
        mov cx, [es:si+ECB_FRAG_COUNT]
        test cx, cx
        jz .bad
        add si, ECB_FRAGS
        xor bp, bp                ; running total
        mov di, tx_ipx
.frag:
        mov dx, [es:si+4]         ; fragment size
        mov ax, bp
        add ax, dx
        jc .bad                   ; 16-bit overflow guard
        cmp ax, IPX_MAX_PACKET
        ja .bad
        push cx
        push si
        push ds
        push es
        mov cx, dx
        lds si, [es:si]           ; DS:SI = fragment buffer
        push cs
        pop es                    ; ES:DI = tx_ipx + bp
        rep movsb
        pop es
        pop ds
        pop si
        pop cx
        mov bp, ax
        add si, 6
        loop .frag
        cmp bp, IPX_HDR_LEN
        jb .bad
        mov bx, bp
        clc
        jmp .out
.bad:
        stc
.out:
        pop bp
        pop di
        pop si
        pop dx
        pop cx
        ret

; ath_demand_poll: if ATH5K verb 0x30 is available and idle, pull pending RX
; frames from the Wi-Fi hardware ring into rx_ring via pkt_receiver.
; Preserves all registers and caller FLAGS (including IF=0 under DPMI).
ath_demand_poll:
        cmp byte [ath_poll_ok], 0
        je .ret
        cmp byte [busy_flag], 0
        jne .ret
        cmp word [rx_reserved], 0
        jne .ret
        inc byte [busy_flag]
        pushf
        pusha
        push ds
        push es
        mov ax, ATH_VERB_POLL
        xor bx, bx
        call far [ath_entry]
        pop es
        pop ds
        popa
        dec byte [busy_flag]
        popf
.ret:
        ret

; service_rx_poll: drain any already-queued rx_ring frames first (avoiding
; false ring drops), then demand-poll ATH5K and drain any newly pulled frames.
service_rx_poll:
        push bx
        mov bx, [rx_head]
        shl bx, 1
        cmp word [rx_sizes+bx], 0
        pop bx
        je .poll
        call drain_rx
.poll:
        call ath_demand_poll
        call drain_rx
        ret

; ---------------------------------------------------------------------------
; RX ring drain & Ethernet/ARP/IPv4/UDP parser
; Drains up to RX_SLOTS (8) queued frames per call. Never STIs.
; ---------------------------------------------------------------------------
drain_rx:
        push ax
        push bx
        push cx
        push dx
        push si
        push di
        push es
        inc byte [busy_flag]
        mov cx, RX_SLOTS
.loop:
        push cx
        mov bx, [rx_head]
        shl bx, 1
        mov ax, [rx_sizes+bx]
        test ax, ax
        jz .empty
        ; Compute slot pointer = rx_ring + rx_head * MAX_FRAME
        push ax                   ; save frame length
        mov ax, [rx_head]
        mov dx, MAX_FRAME
        mul dx
        add ax, rx_ring
        mov si, ax                ; DS:SI -> raw Ethernet frame
        pop bx                    ; BX = frame length
        call process_eth_frame
        ; Retire slot under CLI (preserves caller IF via pushf/popf)
        pushf
        cli
        mov di, [rx_head]
        shl di, 1
        mov word [rx_sizes+di], 0
        mov ax, [rx_head]
        inc ax
        and ax, RX_MASK
        mov [rx_head], ax
        popf
        pop cx
        loop .loop
        jmp .done
.empty:
        pop cx
.done:
        dec byte [busy_flag]
        pop es
        pop di
        pop si
        pop dx
        pop cx
        pop bx
        pop ax
        ret

; process_eth_frame: DS:SI -> Ethernet frame, BX = length
process_eth_frame:
        cmp bx, 42
        jb .ignore
        mov ax, [si+12]           ; EtherType (big-endian)
        cmp ax, 0608h             ; ARP (0x0806)
        je .arp
        cmp ax, 0008h             ; IPv4 (0x0800)
        je .ipv4
.ignore:
        ret

.arp:
        ; Check HTYPE=1, PTYPE=0x0800, HLEN=6, PLEN=4
        cmp word [si+14], 0100h
        jne .ignore
        cmp word [si+16], 0008h
        jne .ignore
        cmp word [si+18], 0406h
        jne .ignore
        ; Target IP must be my_ip (offset 38..41)
        mov ax, [si+38]
        cmp ax, [my_ip]
        jne .ignore
        mov ax, [si+40]
        cmp ax, [my_ip+2]
        jne .ignore
        INC32 stat_arp_rx
        mov ax, [si+20]           ; opcode
        cmp ax, 0100h             ; ARP Request (1)
        je .arp_req
        cmp ax, 0200h             ; ARP Reply (2)
        je .arp_rep
        ret
.arp_rep:
        ; Must be from server_ip (offset 28..31)
        mov ax, [si+28]
        cmp ax, [server_ip]
        jne .ignore
        mov ax, [si+30]
        cmp ax, [server_ip+2]
        jne .ignore
        ; Copy sender MAC (offset 22..27) to peer_mac
        mov ax, [si+22]
        mov [peer_mac], ax
        mov ax, [si+24]
        mov [peer_mac+2], ax
        mov ax, [si+26]
        mov [peer_mac+4], ax
        mov byte [peer_mac_valid], 1
        call read_bios_tick
        mov [arp_tick], ax
        ret
.arp_req:
        ; Build 60-byte ARP reply in arp_buf and transmit
        push es
        push cs
        pop es
        mov di, arp_buf
        mov cx, 30
        xor ax, ax
        rep stosw
        ; Dest MAC = requester's sender MAC (si+22..27)
        mov ax, [si+22]
        mov [arp_buf+0], ax
        mov [arp_buf+32], ax
        mov ax, [si+24]
        mov [arp_buf+2], ax
        mov [arp_buf+34], ax
        mov ax, [si+26]
        mov [arp_buf+4], ax
        mov [arp_buf+36], ax
        ; Src MAC = my_mac
        mov ax, [my_mac]
        mov [arp_buf+6], ax
        mov [arp_buf+22], ax
        mov ax, [my_mac+2]
        mov [arp_buf+8], ax
        mov [arp_buf+24], ax
        mov ax, [my_mac+4]
        mov [arp_buf+10], ax
        mov [arp_buf+26], ax
        ; EtherType + ARP reply header
        mov word [arp_buf+12], 0608h
        mov word [arp_buf+14], 0100h
        mov word [arp_buf+16], 0008h
        mov word [arp_buf+18], 0406h
        mov word [arp_buf+20], 0200h
        ; Sender IP = my_ip, Target IP = requester IP (si+28..31)
        mov ax, [my_ip]
        mov [arp_buf+28], ax
        mov ax, [my_ip+2]
        mov [arp_buf+30], ax
        mov ax, [si+28]
        mov [arp_buf+38], ax
        mov ax, [si+30]
        mov [arp_buf+40], ax
        pop es
        mov si, arp_buf
        mov cx, 60
        call pkt_send_raw
        ret

.ipv4:
        ; Version=4, IHL>=5, protocol=17 (UDP)
        mov al, [si+14]
        mov ah, al
        and ah, 0F0h
        cmp ah, 40h
        jne .ignore
        and al, 0Fh
        cmp al, 5
        jb .ignore
        cmp byte [si+23], 17      ; UDP
        jne .ignore
        ; Source IP == server_ip, Dest IP == my_ip
        mov ax, [si+26]
        cmp ax, [server_ip]
        jne .ignore
        mov ax, [si+28]
        cmp ax, [server_ip+2]
        jne .ignore
        mov ax, [si+30]
        cmp ax, [my_ip]
        jne .ignore
        mov ax, [si+32]
        cmp ax, [my_ip+2]
        jne .ignore
        ; Compute UDP header offset = 14 + IHL*4 (reload IHL from [si+14])
        mov al, [si+14]
        and ax, 000Fh
        shl ax, 1
        shl ax, 1
        add ax, 14
        mov dx, ax
        add dx, 8
        cmp dx, bx
        ja .ignore
        mov di, si
        add di, ax                ; DI -> UDP header
        ; Check src port == server_port and dst port == local_port (big-endian)
        mov ax, [di+0]
        xchg ah, al
        cmp ax, [server_port]
        jne .ignore
        mov ax, [di+2]
        xchg ah, al
        cmp ax, [local_port]
        jne .ignore
        ; UDP payload length
        mov ax, [di+4]
        xchg ah, al
        cmp ax, 8
        jb .ignore
        sub ax, 8
        cmp ax, IPX_MAX_PACKET
        ja .ignore
        mov dx, di
        sub dx, si
        add dx, 8
        add dx, ax
        cmp dx, bx
        ja .ignore
        ; Validated peer UDP traffic refreshes ARP freshness timestamp
        push ax
        call read_bios_tick
        mov [arp_tick], ax
        pop ax
        INC32 stat_rx_pkts
        ; Deliver IPX payload directly from rx_ring slot (DI+8, len AX)
        mov si, di
        add si, 8
        mov bx, ax
        call deliver_ipx_packet
        ret

; ---------------------------------------------------------------------------
; deliver_ipx_packet: DS:SI -> IPX packet, BX = length
; ---------------------------------------------------------------------------
deliver_ipx_packet:
        cmp bx, IPX_HDR_LEN
        jb .drop
        cmp byte [registered], 0
        jne .not_ack
        ; Registration ACK: dest socket == 2 (0x0200 BE), len >= 30
        cmp word [si+HDR_DEST_SOCKET], 0200h
        jne .drop
        mov ax, [si+HDR_DEST_NET]
        mov [local_net], ax
        mov ax, [si+HDR_DEST_NET+2]
        mov [local_net+2], ax
        mov ax, [si+HDR_DEST_NODE]
        mov [local_node], ax
        mov ax, [si+HDR_DEST_NODE+2]
        mov [local_node+2], ax
        mov ax, [si+HDR_DEST_NODE+4]
        mov [local_node+4], ax
        mov byte [registered], 1
        ret
.not_ack:
        ; IPXNET PING: dest socket 2, dest node all FFh
        cmp word [si+HDR_DEST_SOCKET], 0200h
        jne .data
        cmp word [si+HDR_DEST_NODE], 0FFFFh
        jne .data
        cmp word [si+HDR_DEST_NODE+2], 0FFFFh
        jne .data
        cmp word [si+HDR_DEST_NODE+4], 0FFFFh
        jne .data
        mov ax, [si+HDR_SRC_NODE]
        mov [ping_target], ax
        mov ax, [si+HDR_SRC_NODE+2]
        mov [ping_target+2], ax
        mov ax, [si+HDR_SRC_NODE+4]
        mov [ping_target+4], ax
        mov byte [ping_pending], 1
        ret
.data:
        ; Save packet pointer and length before scanning listen_table
        mov [deliv_pkt], si
        mov [deliv_len], bx
        mov dx, [si+HDR_DEST_SOCKET]
        xor bx, bx
.find_ecb:
        cmp bx, [listen_count]
        jae .drop
        mov di, bx
        shl di, 1
        shl di, 1
        shl di, 1
        cmp [listen_table+di+4], dx
        je .matched
        inc bx
        jmp .find_ecb
.matched:
        mov ax, [listen_table+di]
        mov [deliv_ecb_off], ax
        mov ax, [listen_table+di+2]
        mov [deliv_ecb_seg], ax
        call remove_listen_entry

        ; Populate ECB_IMMED with source node (6 bytes)
        mov es, [deliv_ecb_seg]
        mov di, [deliv_ecb_off]
        mov si, [deliv_pkt]
        mov ax, [si+HDR_SRC_NODE]
        mov [es:di+ECB_IMMED], ax
        mov ax, [si+HDR_SRC_NODE+2]
        mov [es:di+ECB_IMMED+2], ax
        mov ax, [si+HDR_SRC_NODE+4]
        mov [es:di+ECB_IMMED+4], ax

        ; Scatter-copy [deliv_len] bytes from [deliv_pkt] into ECB fragments
        mov word [deliv_src_off], 0
        mov cx, [es:di+ECB_FRAG_COUNT]
        test cx, cx
        jz .done_copy
        add di, ECB_FRAGS
.frag_loop:
        mov ax, [deliv_len]
        sub ax, [deliv_src_off]
        jz .done_copy
        mov dx, [es:di+4]         ; fragment capacity
        cmp ax, dx
        jbe .use_rem
        mov ax, dx
.use_rem:
        push cx
        push di
        push es
        mov cx, ax
        mov si, [deliv_pkt]
        add si, [deliv_src_off]
        les di, [es:di]           ; ES:DI = fragment dest
        rep movsb
        add [deliv_src_off], ax
        pop es
        pop di
        pop cx
        add di, 6
        loop .frag_loop
.done_copy:
        mov es, [deliv_ecb_seg]
        mov si, [deliv_ecb_off]
        mov byte [es:si+ECB_COMPLETION], 0
        mov byte [es:si+ECB_INUSE], 0
        mov al, 0FFh
        call call_esr
.drop:
        ret

; ---------------------------------------------------------------------------
; Table helpers, ESR invoker, Ping/AES servicing, BIOS tick & PSP helpers
; ---------------------------------------------------------------------------
; remove_listen_entry: BX = index (0..listen_count-1)
remove_listen_entry:
        push ax
        push cx
        push si
        push di
        push es
        dec word [listen_count]
        mov cx, [listen_count]
        sub cx, bx
        jbe .done
        shl cx, 1
        shl cx, 1                 ; 4 words per entry
        mov di, bx
        shl di, 1
        shl di, 1
        shl di, 1
        add di, listen_table
        mov si, di
        add si, 8
        push cs
        pop es
        rep movsw
.done:
        pop es
        pop di
        pop si
        pop cx
        pop ax
        ret

; remove_aes_entry: BX = index (0..aes_count-1)
remove_aes_entry:
        push ax
        push cx
        push si
        push di
        push es
        dec word [aes_count]
        mov cx, [aes_count]
        sub cx, bx
        jbe .done
        push cx
        mov ax, bx
        mov di, bx
        shl di, 1
        add di, ax
        shl di, 1                 ; di = bx * 6
        add di, aes_table
        mov si, di
        add si, 6
        mov ax, cx
        shl cx, 1
        add cx, ax                ; cx = entries * 3 words
        push cs
        pop es
        rep movsw
        pop cx
        mov di, bx
        shl di, 1
        add di, aes_owner
        mov si, di
        add si, 2
        rep movsw
.done:
        pop es
        pop di
        pop si
        pop cx
        pop ax
        ret

; call_esr: ES:SI -> ECB, AL = ESR caller flag (FFh=IPX, 00h=AES)
call_esr:
        cmp word [es:si+ECB_ESR], 0
        jne .invoke
        cmp word [es:si+ECB_ESR+2], 0
        je .none
.invoke:
        pusha
        push ds
        push es
        pushf
        cli
        call far [es:si+ECB_ESR]
        popf
        pop es
        pop ds
        popa
.none:
        ret

service_ping:
        cmp byte [ping_pending], 0
        je .none
        mov byte [ping_pending], 0
        mov word [tx_ipx+HDR_CHECKSUM], 0FFFFh
        mov word [tx_ipx+HDR_LENGTH], 1E00h   ; 30 BE
        mov byte [tx_ipx+HDR_TRANSPORT], 0
        mov byte [tx_ipx+HDR_TYPE], 0
        mov ax, [local_net]
        mov [tx_ipx+HDR_DEST_NET], ax
        mov [tx_ipx+HDR_SRC_NET], ax
        mov ax, [local_net+2]
        mov [tx_ipx+HDR_DEST_NET+2], ax
        mov [tx_ipx+HDR_SRC_NET+2], ax
        mov ax, [ping_target]
        mov [tx_ipx+HDR_DEST_NODE], ax
        mov ax, [ping_target+2]
        mov [tx_ipx+HDR_DEST_NODE+2], ax
        mov ax, [ping_target+4]
        mov [tx_ipx+HDR_DEST_NODE+4], ax
        mov word [tx_ipx+HDR_DEST_SOCKET], 0200h
        mov ax, [local_node]
        mov [tx_ipx+HDR_SRC_NODE], ax
        mov ax, [local_node+2]
        mov [tx_ipx+HDR_SRC_NODE+2], ax
        mov ax, [local_node+4]
        mov [tx_ipx+HDR_SRC_NODE+4], ax
        mov word [tx_ipx+HDR_SRC_SOCKET], 0200h
        mov bx, IPX_HDR_LEN
        call send_udp_tx
.none:
        ret

service_aes:
        cmp word [aes_count], 0
        je .done
        push ax
        push bx
        push dx
        push si
        push di
        push es
        call read_bios_tick       ; AX = current tick
        xor bx, bx
.loop:
        cmp bx, [aes_count]
        jae .out
        mov dx, bx
        mov di, bx
        shl di, 1
        add di, dx
        shl di, 1                 ; di = bx * 6
        mov dx, ax
        sub dx, [aes_table+di+4]  ; signed wrap-safe diff
        test dx, 8000h
        jnz .next
        mov si, [aes_table+di]
        mov es, [aes_table+di+2]
        call remove_aes_entry
        mov byte [es:si+ECB_COMPLETION], 0
        mov byte [es:si+ECB_INUSE], 0
        push ax
        xor al, al
        call call_esr
        pop ax
        jmp .loop
.next:
        inc bx
        jmp .loop
.out:
        pop es
        pop di
        pop si
        pop dx
        pop bx
        pop ax
.done:
        ret

read_bios_tick:
        push es
        mov ax, 0040h
        mov es, ax
        mov ax, [es:006Ch]
        pop es
        ret

current_psp:
        push es
        push di
        les di, [psp_ptr]
        mov ax, [es:di]
        pop di
        pop es
        ret

; ---------------------------------------------------------------------------
; Ethernet / IPv4 / UDP TX and ARP Request
; ---------------------------------------------------------------------------
; send_udp_tx: IPX payload already at tx_ipx (tx_frame+42), BX = payload len.
; Returns AX = 0 on success, 1 on failure.
send_udp_tx:
        push bx
        push cx
        push dx
        push si
        push di
        cmp byte [peer_mac_valid], 0
        jne .have_mac
        mov ax, 1
        jmp .out
.have_mac:
        ; Periodic background ARP refresh if > 60s (1092 ticks) since last peer traffic
        call read_bios_tick
        mov dx, ax
        sub dx, [arp_tick]
        cmp dx, 1092
        jb .build_frame
        mov [arp_tick], ax
        call send_arp_request
.build_frame:
        ; Ethernet header (14 bytes)
        mov ax, [peer_mac]
        mov [tx_frame+0], ax
        mov ax, [peer_mac+2]
        mov [tx_frame+2], ax
        mov ax, [peer_mac+4]
        mov [tx_frame+4], ax
        mov ax, [my_mac]
        mov [tx_frame+6], ax
        mov ax, [my_mac+2]
        mov [tx_frame+8], ax
        mov ax, [my_mac+4]
        mov [tx_frame+10], ax
        mov word [tx_frame+12], 0008h     ; IPv4

        ; IPv4 header (20 bytes at tx_frame+14)
        mov word [tx_frame+14], 0045h     ; ver=4, IHL=5, DSCP=0
        mov ax, bx
        add ax, IP_HDR_LEN + UDP_HDR_LEN
        xchg ah, al
        mov [tx_frame+16], ax             ; total length
        mov ax, [ip_id]
        inc word [ip_id]
        xchg ah, al
        mov [tx_frame+18], ax             ; identification
        mov word [tx_frame+20], 0000h     ; flags / frag offset
        mov word [tx_frame+22], 1140h     ; TTL=64, proto=17 (UDP)
        mov word [tx_frame+24], 0000h     ; checksum placeholder
        mov ax, [my_ip]
        mov [tx_frame+26], ax
        mov ax, [my_ip+2]
        mov [tx_frame+28], ax
        mov ax, [server_ip]
        mov [tx_frame+30], ax
        mov ax, [server_ip+2]
        mov [tx_frame+32], ax

        ; Compute 16-bit one's-complement IPv4 header checksum
        mov si, tx_frame + 14
        mov cx, 10
        xor dx, dx
.cksum:
        lodsw
        add dx, ax
        adc dx, 0
        loop .cksum
        not dx
        mov [tx_frame+24], dx

        ; UDP header (8 bytes at tx_frame+34)
        mov ax, [local_port]
        xchg ah, al
        mov [tx_frame+34], ax
        mov ax, [server_port]
        xchg ah, al
        mov [tx_frame+36], ax
        mov ax, bx
        add ax, UDP_HDR_LEN
        xchg ah, al
        mov [tx_frame+38], ax
        mov word [tx_frame+40], 0000h     ; UDP checksum = 0 (allowed in IPv4)

        ; Frame length = 42 + BX, zero-padded to >= 60 bytes
        mov cx, bx
        add cx, PKT_HDR_LEN
        cmp cx, 60
        jae .tx_now
        push es
        push cs
        pop es
        mov di, tx_frame
        add di, cx
        mov ax, 60
        sub ax, cx
        mov cx, ax
        xor al, al
        rep stosb
        pop es
        mov cx, 60
.tx_now:
        mov si, tx_frame
        call pkt_send_raw
        test ax, ax
        jnz .out
        INC32 stat_tx_pkts
.out:
        pop di
        pop si
        pop dx
        pop cx
        pop bx
        ret

; send_arp_request: broadcast ARP who-has server_ip in arp_buf (60 bytes)
send_arp_request:
        push ax
        push cx
        push si
        push di
        push es
        push cs
        pop es
        mov di, arp_buf
        mov cx, 30
        xor ax, ax
        rep stosw
        mov word [arp_buf+0], 0FFFFh
        mov word [arp_buf+2], 0FFFFh
        mov word [arp_buf+4], 0FFFFh
        mov ax, [my_mac]
        mov [arp_buf+6], ax
        mov [arp_buf+22], ax
        mov ax, [my_mac+2]
        mov [arp_buf+8], ax
        mov [arp_buf+24], ax
        mov ax, [my_mac+4]
        mov [arp_buf+10], ax
        mov [arp_buf+26], ax
        mov word [arp_buf+12], 0608h
        mov word [arp_buf+14], 0100h
        mov word [arp_buf+16], 0008h
        mov word [arp_buf+18], 0406h
        mov word [arp_buf+20], 0100h      ; ARP Request (1)
        mov ax, [my_ip]
        mov [arp_buf+28], ax
        mov ax, [my_ip+2]
        mov [arp_buf+30], ax
        mov ax, [server_ip]
        mov [arp_buf+38], ax
        mov ax, [server_ip+2]
        mov [arp_buf+40], ax
        mov si, arp_buf
        mov cx, 60
        call pkt_send_raw
        pop es
        pop di
        pop si
        pop cx
        pop ax
        ret

; pkt_send_raw: DS:SI -> frame, CX = len. Retries CANT_SEND (DH=12) up to 3x.
; Never executes STI. Returns AX = 0 ok, 1 fail.
pkt_send_raw:
        push bx
        push dx
        VGA_MARK 4, 12
        mov bx, 4                 ; 1 initial + 3 retries
.try:
        push cx
        push si
        mov ah, 04h
        int PKT_INT
        pop si
        pop cx
        jnc .ok
        cmp dh, 12                ; CANT_SEND (TX ring momentarily full)
        jne .fail
        dec bx
        jz .fail
        INC32 stat_tx_retries
        jmp .try
.ok:
        xor ax, ax
        jmp .done
.fail:
        mov ax, 1
.done:
        VGA_MARK 4, 0
        pop dx
        pop bx
        ret

; ---------------------------------------------------------------------------
; Process-exit cleanup & DOS/NetISR interrupt hooks
; ---------------------------------------------------------------------------
forget_process:
        push ax
        push bx
        push cx
        push dx
        push si
        push di
        push ds
        push es
        push cs
        pop ds
        call current_psp
        mov dx, ax                ; DX = exiting PSP

        ; Close sockets owned by DX
        mov cx, MAX_SOCKETS
        xor bx, bx
.s_loop:
        cmp [socket_owner+bx], dx
        jne .s_next
        mov word [socket_table+bx], 0
        mov word [socket_owner+bx], 0
.s_next:
        add bx, 2
        loop .s_loop

        ; Cancel listening ECBs owned by DX
        xor bx, bx
.l_loop:
        cmp bx, [listen_count]
        jae .a_init
        mov di, bx
        shl di, 1
        shl di, 1
        shl di, 1
        cmp [listen_table+di+6], dx
        jne .l_next
        mov si, [listen_table+di]
        mov es, [listen_table+di+2]
        mov byte [es:si+ECB_COMPLETION], 0FCh
        mov byte [es:si+ECB_INUSE], 0
        call remove_listen_entry
        jmp .l_loop
.l_next:
        inc bx
        jmp .l_loop

.a_init:
        xor bx, bx
.a_loop:
        cmp bx, [aes_count]
        jae .done
        mov di, bx
        shl di, 1
        cmp [aes_owner+di], dx
        jne .a_next
        mov ax, bx
        mov di, bx
        shl di, 1
        add di, ax
        shl di, 1                 ; di = bx * 6
        mov si, [aes_table+di]
        mov es, [aes_table+di+2]
        mov byte [es:si+ECB_COMPLETION], 0FCh
        mov byte [es:si+ECB_INUSE], 0
        call remove_aes_entry
        jmp .a_loop
.a_next:
        inc bx
        jmp .a_loop
.done:
        pop es
        pop ds
        pop di
        pop si
        pop dx
        pop cx
        pop bx
        pop ax
        ret

int2f_handler:
        cmp ax, 7A00h
        je .ipx_detect
        jmp far [cs:old_int2f]
.ipx_detect:
        mov al, 0FFh
        push cs
        pop es
        mov di, ipx_entry_far
        iret

int20_handler:
        pushf
        call forget_process
        popf
        jmp far [cs:old_int20]

int21_handler:
        cmp ah, 4Ch
        je .exit_proc
        cmp ah, 00h
        je .exit_proc
        cmp ah, 25h
        je .setvec
        cmp ah, 4Bh
        je .exec
        jmp far [cs:old_int21]
.exit_proc:
        pushf
        call forget_process
        popf
        jmp far [cs:old_int21]

.setvec:
        cmp al, 60h
        jb .chain21
        cmp al, 66h
        ja .chain21
        cmp byte [cs:np2_hooked], 0
        jne .chain21
        push ds
        push cs
        pop ds
        mov [netisr_orig], dx
        pop word [netisr_orig+2]
        mov [np2_vector], al
        mov byte [np2_hooked], 1
        push cs
        pop ds
        mov dx, netisr_wrapper
        jmp far [cs:old_int21]

.exec:
        push ax
        push bx
        push cx
        push si
        push di
        push ds
        push es
        push cs
        pop ds
        xor ax, ax
        mov es, ax
        ; If previously hooked, verify IVT[np2_vector] still points to us;
        ; if IPXSETUP restored it on a prior run's exit, allow re-hooking.
        cmp byte [np2_hooked], 0
        je .scan_ivt
        mov bl, [np2_vector]
        xor bh, bh
        shl bx, 1
        shl bx, 1
        cmp word [es:bx], netisr_wrapper
        jne .reset_hook
        mov ax, cs
        cmp word [es:bx+2], ax
        je .exec_done
.reset_hook:
        mov byte [np2_hooked], 0
.scan_ivt:
        mov cx, 7
        mov si, np2_snapshot
        mov bx, 60h * 4
        mov al, 60h
.diff:
        mov di, [es:bx]
        cmp di, [si]
        jne .found_vec
        mov di, [es:bx+2]
        cmp di, [si+2]
        jne .found_vec
        add si, 4
        add bx, 4
        inc al
        loop .diff
        jmp .exec_done
.found_vec:
        pushf
        cli
        mov di, [es:bx]
        mov [netisr_orig], di
        mov di, [es:bx+2]
        mov [netisr_orig+2], di
        mov word [es:bx], netisr_wrapper
        mov [es:bx+2], cs
        mov [np2_vector], al
        mov byte [np2_hooked], 1
        popf
.exec_done:
        pop es
        pop ds
        pop di
        pop si
        pop cx
        pop bx
        pop ax
.chain21:
        jmp far [cs:old_int21]

; NetISR wrapper: preserves caller FLAGS (including IF=0 under DPMI!),
; drains up to RX_SLOTS frames + pending ping + AES timers, then chains
; to IPXSETUP's original NetISR.
netisr_wrapper:
        pushf
        pusha
        push ds
        push es
        push cs
        pop ds
        VGA_MARK 0, 15
        INC32 stat_netisr
        cmp byte [busy_flag], 0
        jne .skip
        ; Throttle Ring-0 ATH5K demand-poll to 1 in 64 NetISR entries
        ; (~880 Hz at DOOM's ~56 kHz NetISR spin rate); always drain rx_ring.
        test byte [stat_netisr], 63
        jnz .drain_only
        call service_rx_poll
        jmp .after_rx
.drain_only:
        call drain_rx
.after_rx:
        call service_ping
        call service_aes
.skip:
        VGA_MARK 0, 0
        pop es
        pop ds
        popa
        popf
        jmp far [cs:netisr_orig]

; ---------------------------------------------------------------------------
; Resident buffers (placed before resident_end so install can use them safely
; before TSR exit and nothing overlaps transient install code).
; ---------------------------------------------------------------------------
        align 2
arp_buf         times 60 db 0
tx_frame        times PKT_HDR_LEN + IPX_MAX_PACKET db 0
tx_ipx          equ tx_frame + PKT_HDR_LEN

        align 2
irq_stack       times 512 db 0
irq_stack_top:

        align 2
rx_ring         times RX_SLOTS * MAX_FRAME db 0

resident_end:

; ===========================================================================
; Transient installer (discarded on TSR exit)
; ===========================================================================
install:
        cld
        ; Skip leading spaces in PSP command line (80h=len, 81h..=args)
        mov cl, [80h]
        xor ch, ch
        mov si, 81h
        mov di, si
        add di, cx
        mov byte [di], 0
        call skip_spaces
        cmp byte [si], 0
        jne .has_args

        ; No arguments: check if FNIPXD is already resident and report counters
        mov ax, 7A00h
        int 2Fh
        cmp al, 0FFh
        jne .print_usage
        cmp word [es:magic_sig], 03258h
        jne .print_usage
        call print_resident_status
        mov ax, 4C00h
        int 21h

.print_usage:
        mov dx, msg_usage
        call print_str
        mov ax, 4C01h
        int 21h

.has_args:
        ; Refuse double-load if IPX is already installed
        push si
        mov ax, 7A00h
        int 2Fh
        pop si
        cmp al, 0FFh
        jne .parse_args
        mov dx, msg_already
        call print_str
        mov ax, 4C01h
        int 21h

.parse_args:
        ; 1. <my_ip>
        mov di, my_ip
        call parse_ipv4
        jc .bad_args
        ; 2. <server_ip>
        call skip_spaces
        mov di, server_ip
        call parse_ipv4
        jc .bad_args
        ; 3. optional [server_port]
        call skip_spaces
        cmp byte [si], 0
        je .args_ok
        call parse_u16
        jc .bad_args
        mov [server_port], ax
        ; 4. optional [local_port]
        call skip_spaces
        cmp byte [si], 0
        je .args_ok
        call parse_u16
        jc .bad_args
        mov [local_port], ax
        jmp .args_ok
.bad_args:
        mov dx, msg_usage
        call print_str
        mov ax, 4C01h
        int 21h

.args_ok:
        ; Verify Packet Driver signature "PKT DRVR" at INT 60h vector + 3
        xor ax, ax
        mov es, ax
        mov bx, [es:PKT_INT*4]
        mov ax, [es:PKT_INT*4+2]
        test ax, ax
        jnz .check_sig
        test bx, bx
        jz .no_pktdrv
.check_sig:
        mov es, ax
        mov di, bx
        add di, 3
        mov si, sig_pkt_drvr
        mov cx, 8
        repe cmpsb
        jne .no_pktdrv

        ; Get our MAC address (AX=0600h, ES:DI=my_mac, CX=6)
        push cs
        pop es
        mov di, my_mac
        mov cx, 6
        mov ax, 0600h
        int PKT_INT
        jc .no_pktdrv

        ; Register ARP handle (EtherType 0806h)
        mov ax, 0201h             ; access_type: class 1 (Ethernet)
        mov bx, 0FFFFh            ; any type
        mov dl, 0                 ; number 0
        mov si, etype_arp
        mov cx, 2
        push cs
        pop es
        mov di, pkt_receiver
        int PKT_INT
        jc .err_access
        mov [pkt_handle_arp], ax

        ; Register IPv4 handle (EtherType 0800h)
        mov ax, 0201h
        mov bx, 0FFFFh
        mov dl, 0
        mov si, etype_ipv4
        mov cx, 2
        push cs
        pop es
        mov di, pkt_receiver
        int PKT_INT
        jc .err_access
        mov [pkt_handle_ip], ax

        ; Probe optional ATH5K.JLM (FD0Ah) demand-poll verb 0x30
        xor ax, ax
        mov es, ax
        xor di, di
        mov ax, 1684h
        mov bx, ATH_JLM_ID
        int 2Fh
        mov ax, es
        or ax, di
        jz .no_ath_poll
        mov [ath_entry], di
        mov [ath_entry+2], es
        push ds
        push es
        mov ax, ATH_VERB_POLL
        xor bx, bx
        call far [ath_entry]
        pop es
        pop ds
        jc .no_ath_poll
        cmp bx, ATH_POLL_MAGIC
        jne .no_ath_poll
        test ax, ax
        jnz .no_ath_poll
        mov byte [ath_poll_ok], 1
.no_ath_poll:

        ; Step 1: ARP-resolve server_ip (up to 4 attempts x ~18 ticks)
        mov cx, 4
.arp_try:
        push cx
        call send_arp_request
        call read_bios_tick
        mov bx, ax                ; start tick
.arp_wait:
        call service_rx_poll
        cmp byte [peer_mac_valid], 1
        je .arp_ok
        call read_bios_tick
        sub ax, bx
        cmp ax, 18
        jb .arp_wait
        pop cx
        loop .arp_try
        mov dx, msg_arp_fail
        jmp .fail_release

.arp_ok:
        pop cx
        ; Step 2: Send 30-byte DOSBox IPXNET registration packet (up to 4 attempts x ~23 ticks)
        mov cx, 4
.reg_try:
        push cx
        mov word [tx_ipx+HDR_CHECKSUM], 0FFFFh
        mov word [tx_ipx+HDR_LENGTH], 1E00h
        mov byte [tx_ipx+HDR_TRANSPORT], 0
        mov byte [tx_ipx+HDR_TYPE], 0
        xor ax, ax
        mov [tx_ipx+HDR_DEST_NET], ax
        mov [tx_ipx+HDR_DEST_NET+2], ax
        mov [tx_ipx+HDR_DEST_NODE], ax
        mov [tx_ipx+HDR_DEST_NODE+2], ax
        mov [tx_ipx+HDR_DEST_NODE+4], ax
        mov word [tx_ipx+HDR_DEST_SOCKET], 0200h
        mov [tx_ipx+HDR_SRC_NET], ax
        mov [tx_ipx+HDR_SRC_NET+2], ax
        mov [tx_ipx+HDR_SRC_NODE], ax
        mov [tx_ipx+HDR_SRC_NODE+2], ax
        mov [tx_ipx+HDR_SRC_NODE+4], ax
        mov word [tx_ipx+HDR_SRC_SOCKET], 0200h

        mov bx, IPX_HDR_LEN
        call send_udp_tx
        test ax, ax
        jnz .reg_tx_fail

        ; Wait up to 23 BIOS ticks (~1.26 s per attempt) for registration ACK
        call read_bios_tick
        mov bx, ax
.reg_wait:
        call service_rx_poll
        cmp byte [registered], 1
        je .reg_ok_pop
        call read_bios_tick
        sub ax, bx
        cmp ax, 23
        jb .reg_wait
        pop cx
        loop .reg_try
        jmp .reg_fail
.reg_tx_fail:
        pop cx
.reg_fail:
        mov dx, msg_reg_fail
        jmp .fail_release
.reg_ok_pop:
        pop cx

.reg_ok:
        ; Snapshot IVT[60h..66h] before hooking so NP2 can detect IPXSETUP's vector
        xor ax, ax
        mov es, ax
        mov di, np2_snapshot
        mov si, 60h * 4
        mov cx, 14                ; 7 vectors x 2 words
.snap:
        mov ax, [es:si]
        mov [di], ax
        add si, 2
        add di, 2
        loop .snap

        ; Locate DOS SDA current PSP pointer (INT 21h AX=5D06h -> DS:SI, PSP at +10h)
        push ds
        mov ax, 5D06h
        int 21h
        mov ax, ds
        pop ds
        add si, 10h
        mov [psp_ptr], si
        mov [psp_ptr+2], ax

        ; Save & hook INT 2Fh, INT 7Ah, INT 20h, INT 21h
        mov ax, 352Fh
        int 21h
        mov [old_int2f], bx
        mov [old_int2f+2], es
        mov ax, 252Fh
        mov dx, int2f_handler
        int 21h

        mov ax, 257Ah
        mov dx, int7a_handler
        int 21h

        mov ax, 3520h
        int 21h
        mov [old_int20], bx
        mov [old_int20+2], es
        mov ax, 2520h
        mov dx, int20_handler
        int 21h

        mov ax, 3521h
        int 21h
        mov [old_int21], bx
        mov [old_int21+2], es
        mov ax, 2521h
        mov dx, int21_handler
        int 21h

        ; Free environment block (PSP[2Ch]) to save conventional RAM
        mov es, [2Ch]
        mov ax, es
        test ax, ax
        jz .no_env
        mov ah, 49h
        int 21h
.no_env:
        mov dx, msg_loaded
        call print_str

        ; Stay resident: paragraphs = (resident_end + 15) >> 4
        mov dx, resident_end + 15
        shr dx, 1
        shr dx, 1
        shr dx, 1
        shr dx, 1
        mov ax, 3100h
        int 21h

.no_pktdrv:
        mov dx, msg_no_pktdrv
        call print_str
        mov ax, 4C01h
        int 21h

.err_access:
        mov dx, msg_access_fail
.fail_release:
        push dx
        mov bx, [pkt_handle_ip]
        cmp bx, 0FFFFh
        je .rel_arp
        mov ah, 03h
        int PKT_INT
.rel_arp:
        mov bx, [pkt_handle_arp]
        cmp bx, 0FFFFh
        je .rel_done
        mov ah, 03h
        int PKT_INT
.rel_done:
        pop dx
        call print_str
        mov ax, 4C01h
        int 21h

; ---------------------------------------------------------------------------
; Transient parsing & printing helpers
; ---------------------------------------------------------------------------
skip_spaces:
        mov al, [si]
        cmp al, ' '
        je .sp
        cmp al, 9
        je .sp
        ret
.sp:
        inc si
        jmp skip_spaces

parse_u16:
        xor bx, bx
        xor cx, cx
.dig:
        mov al, [si]
        cmp al, '0'
        jb .end
        cmp al, '9'
        ja .end
        sub al, '0'
        xor ah, ah
        push ax
        mov ax, bx
        mov dx, 10
        mul dx
        test dx, dx
        jnz .ovf
        pop dx
        add ax, dx
        jc .err
        mov bx, ax
        inc si
        inc cx
        jmp .dig
.ovf:
        pop ax
.err:
        stc
        ret
.end:
        test cx, cx
        jz .err
        mov ax, bx
        clc
        ret

parse_ipv4:
        mov cx, 4
.oct:
        push cx
        call parse_u16
        pop cx
        jc .bad
        cmp ax, 255
        ja .bad
        mov [di], al
        inc di
        cmp cx, 1
        je .done
        cmp byte [si], '.'
        jne .bad
        inc si
        loop .oct
.done:
        clc
        ret
.bad:
        stc
        ret

print_str:
        mov ah, 09h
        int 21h
        ret

; print_u32: prints unsigned 32-bit value in DX:AX (high:low) in decimal
print_u32:
        push ax
        push bx
        push cx
        push dx
        push si
        xor cx, cx
        mov bx, 10
.div:
        push ax                   ; save low word
        mov ax, dx                ; divide high word by 10
        xor dx, dx
        div bx                    ; AX = q_hi, DX = rem1
        mov si, ax                ; SI = q_hi
        pop ax                    ; DX:AX = rem1:old_lo
        div bx                    ; AX = q_lo, DX = digit
        push dx
        inc cx
        mov dx, si                ; DX:AX = q_hi:q_lo
        mov si, ax
        or si, dx
        jnz .div
.out:
        pop dx
        add dl, '0'
        mov ah, 02h
        int 21h
        loop .out
        pop si
        pop dx
        pop cx
        pop bx
        pop ax
        ret

print_resident_status:
        ; ES = resident FNIPXD segment
        mov dx, msg_stat_hdr
        call print_str
        mov ax, [es:stat_rx_pkts]
        mov dx, [es:stat_rx_pkts+2]
        call print_u32
        mov dx, msg_stat_tx
        call print_str
        mov ax, [es:stat_tx_pkts]
        mov dx, [es:stat_tx_pkts+2]
        call print_u32
        mov dx, msg_stat_drop
        call print_str
        mov ax, [es:stat_rx_drops]
        mov dx, [es:stat_rx_drops+2]
        call print_u32
        mov dx, msg_stat_retry
        call print_str
        mov ax, [es:stat_tx_retries]
        mov dx, [es:stat_tx_retries+2]
        call print_u32
        mov dx, msg_stat_fail
        call print_str
        mov ax, [es:stat_tx_fails]
        mov dx, [es:stat_tx_fails+2]
        call print_u32
        mov dx, msg_stat_nisr
        call print_str
        mov ax, [es:stat_netisr]
        mov dx, [es:stat_netisr+2]
        call print_u32
        mov dx, msg_crlf
        call print_str
        ret

sig_pkt_drvr    db 'PKT DRVR'
etype_arp       db 08h, 06h
etype_ipv4      db 08h, 00h

msg_usage       db 'Usage: FNIPXD <my_ip> <server_ip> [srv_port] [loc_port]', 13, 10, '$'
msg_already     db 'FNIPXD: IPX already installed.', 13, 10, '$'
msg_no_pktdrv   db 'FNIPXD: No packet driver at INT 60h.', 13, 10, '$'
msg_access_fail db 'FNIPXD: Packet driver access_type failed.', 13, 10, '$'
msg_arp_fail    db 'FNIPXD: ARP timeout resolving server IP.', 13, 10, '$'
msg_reg_fail    db 'FNIPXD: IPXNET registration timeout.', 13, 10, '$'
msg_loaded      db 'FNIPXD: Direct IPX-over-UDP/213 TSR loaded.', 13, 10, '$'
msg_stat_hdr    db 'FNIPXD resident: rx=$'
msg_stat_tx     db ' tx=$'
msg_stat_drop   db ' rx_drops=$'
msg_stat_retry  db ' tx_retries=$'
msg_stat_fail   db ' tx_fails=$'
msg_stat_nisr   db ' netisr=$'
msg_crlf        db 13, 10, '$'
