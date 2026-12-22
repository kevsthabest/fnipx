; FNIPX — IPX-over-UDP gaming shim (PLAN Step 2, first build)
;
; A resident IPX provider for DOS games (INT 7Ah ECB API, SPEC section 3)
; that tunnels IPX frames to a DOSBox IPXNET server as a client, using
; FNSTACK for all UDP work (SPEC section 2: FNIPX owns no IP code).
; The wire framing implemented here is SPEC Appendix A, verified against
; the DOSBox source in Step 1 — read that appendix before touching the
; packet code, because several behaviours below are deliberately odd
; (network number 0, source fields overwritten at send time, socket 2
; reserved) and each one is DOSBox compatibility, not a bug.
;
; FNSTACK access follows the API contract in FNSTACK draft PR #1
; (docs/api-contract.md): INT 2Fh AH=D7h, consumer 1, one UDP socket
; with a deferred callback. The callback discipline in that contract —
; at most one nonblocking receive, bounded work, no other stack calls —
; shapes the receive path: anything that needs a send (the ping reply)
; is queued and flushed from foreground context instead.
;
; Known first-build limits, recorded in Handoff.md: no SPX
; (SPEC section 5), and the send path's
; staging buffers are not reentrant — an ESR that itself calls IPX
; send would clobber a packet in flight, so ESRs here follow the
; common game
; pattern of flag-setting only.
;
; Build: nasm -f bin -o FNIPX.COM src/fnipx.asm   (see build.py)

        bits 16
        org 100h

; ---------------------------------------------------------------------------
; Constants
; ---------------------------------------------------------------------------

FN_AH           equ 0D7h        ; FNSTACK multiplex AH
FN_QUERY_AX     equ 0D700h      ; query is function AL=00h; the resident
                                ; answers with the signature AX=D7FFh,
                                ; BX='NF', CX='TS', DX=0100h. (The
                                ; contract note's "AX=D7FFh" describes
                                ; that returned signature, not the
                                ; request — verified against FNSTACK's
                                ; entry.S and its own _start probe in
                                ; the 2026-12-16 guest run.)
FN_REGISTER     equ 02h
FN_UNREGISTER   equ 03h
FN_UDP_OPEN     equ 10h
FN_UDP_CLOSE    equ 11h
FN_UDP_SEND     equ 12h
FN_UDP_RECV     equ 13h
FN_ERR_WOULDBLOCK equ 0FF06h
FN_ERR_TIMEOUT  equ 0FF07h

IPX_MAX_PACKET  equ 1424        ; Appendix A.1 (IPXBUFFERSIZE)
MAX_SOCKETS     equ 16
MAX_LISTEN      equ 16
MAX_AES         equ 16

DEFAULT_SERVER_PORT equ 213     ; Appendix A.1
DEFAULT_LOCAL_PORT  equ 8025    ; 8024 is reserved in the FNSTACK contract

; ECB field offsets (the layout games build; descriptors follow at 36)
ECB_ESR         equ 4
ECB_INUSE       equ 8
ECB_COMPLETION  equ 9
ECB_SOCKET      equ 10          ; stored big-endian, as games store it
ECB_IMMED       equ 28          ; 6-byte immediate address
ECB_FRAGCOUNT   equ 34
ECB_FRAGS       equ 36          ; each descriptor: offset, segment, size
FRAG_PTR        equ 0
FRAG_SIZE       equ 4

; IPX header field offsets (Appendix A.2)
HDR_CHECKSUM    equ 0
HDR_LENGTH      equ 2
HDR_DEST_NET    equ 6
HDR_DEST_NODE   equ 10
HDR_DEST_SOCKET equ 16
HDR_SRC_NET     equ 18
HDR_SRC_NODE    equ 22
HDR_SRC_SOCKET  equ 28
HDR_SIZE        equ 30

; FNSTACK request block offsets (contract: packed 24-byte block at DS:SI)
RQ_SIZE         equ 0
RQ_TIMEOUT      equ 2
RQ_LOCALPORT    equ 4
RQ_PEERPORT     equ 6
RQ_PEERIP       equ 8
RQ_DATAPTR      equ 12
RQ_CAPACITY     equ 16
RQ_ACTUAL       equ 18
RQ_CALLBACK     equ 20

; ---------------------------------------------------------------------------
; Resident data
; ---------------------------------------------------------------------------

start:
        jmp install             ; transient installer is at the end

; --- FNSTACK state ---
fn_token        dw 0            ; consumer token from registration
udp_handle      dw 0            ; the one UDP socket FNIPX owns
server_ip       db 0,0,0,0      ; IPXNET server, network-order octets
server_port     dw DEFAULT_SERVER_PORT
local_port      dw DEFAULT_LOCAL_PORT

; --- Assigned IPX address (Appendix A.3: adopted from the ack) ---
local_net       db 0,0,0,0      ; the ack's dest network: 0 in practice
local_node      db 0,0,0,0,0,0  ; PackedIP of our endpoint, server-observed
registered      db 0            ; set once the ack has been adopted

; --- Open IPX sockets: canonical (host-order) socket numbers ---
socket_table    times MAX_SOCKETS dw 0

; --- Listening ECBs posted by games. Each entry is 4 words: ECB
; offset, ECB segment, socket (big-endian as stored in the ECB, so it
; compares directly against a packet's dest socket), spare. ---
listen_table    times MAX_LISTEN*4 dw 0
listen_count    dw 0
; AES table: {ECB offset, ECB segment, due BIOS tick} per entry.
aes_table       times MAX_AES*3 dw 0
aes_count       dw 0

; --- Packet staging. Two full-size buffers are the resident cost of
; never copying through the game's fragments more than once per hop. ---
rx_buffer       times IPX_MAX_PACKET db 0
tx_buffer       times IPX_MAX_PACKET db 0

; --- Deferred ping reply (Appendix A.6). The FNSTACK callback may not
; send, so the reply target is stashed here and flushed on the next
; foreground IPX call — relinquish arrives constantly while games wait.
ping_pending    db 0
ping_target     db 0,0,0,0,0,0  ; PackedIP of the ping's sender

; --- Saved interrupt vectors ---
old_int2f       dd 0

; --- FNSTACK request block (one, reused; see the reentrancy note in
; the header: foreground calls and the deferred callback never overlap,
; because the callback only fires from FNSTACK service points). ---
request_block   times 24 db 0
; Nonzero while code owns state the other delivery context also
; touches: a FNSTACK call being built or in flight (the shared
; request block), a socket/listen table mutation, or a receive +
; delivery in progress (the shared rx_buffer). It is a nesting
; COUNT, not a flag: the receive helper raises it for its own
; call inside windows the drain and the callback already hold,
; and only the outermost release makes the state free again.
; Whichever context finds it nonzero defers. A deferred packet
; is not lost — it stays in FNSTACK's queue and the next
; service pass notifies again.
fnstack_busy    db 0

; Scratch for the ECB currently being sent / delivered.
work_ecb_seg    dw 0
work_ecb_off    dw 0
work_len        dw 0            ; packet length

; Delivery has its OWN scratch, never the send path's: delivery
; runs from the FNSTACK callback (which can land mid-send) and
; from inside the send path itself (broadcast self-delivery), and
; sharing the send ECB pointer once made a broadcast send
; complete the listen ECB instead of its own — the send ECB's
; InUse never cleared and the game spun on it forever with
; interrupts live (DynaBook lock, 2026-12-16).
deliv_ecb_seg   dw 0
deliv_ecb_off   dw 0
deliv_pkt       dw 0            ; packet pointer (our segment)
deliv_len       dw 0            ; packet length
deliv_src_off   dw 0            ; running source offset in fragment copies

; ---------------------------------------------------------------------------
; IPX entry points
;
; Games reach IPX two ways, and the two ways have different frame
; contracts — they are NOT interchangeable:
;
; - INT 7Ah: the CPU pushes FLAGS, CS, IP; the handler must exit
;   with IRET.
; - The far entry handed out by INT 2Fh AX=7A00h: consumers call
;   it with a plain FAR CALL (IP, CS only) and it must exit with
;   RETF. That is the documented IPX entry-point contract, and
;   IPXSETUP.EXE is the dissected proof: six plain call sites, no
;   PUSHF, no INT 7Ah anywhere in the binary.
;
; An earlier build merged both entries behind a single IRET on the
; assumption that far callers PUSHF first. On a plain call the
; IRET popped one word too many — the caller's saved BP became
; the FLAGS (a cleared IF is what killed the keyboard) — and the
; caller unravelled onto its own argument as a code address:
; IPXSETUP hung hard on the DynaBook, 2026-12-16. The two entries
; below share the register-frame body (handlers return register
; values by patching the saved frame through dispatch_bp, see
; ret_set_* below) and differ only in the exit instruction.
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
        pop ds                  ; DS = our segment while resident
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

; dispatch_bp points at ipx_dispatch's own frame, from which the
; caller's saved registers sit at fixed offsets: with BP set just
; after `push bp / mov bp, sp` in ipx_dispatch, [bp+4]=saved ES,
; +6 DS, +8 BP, +10 DI, +12 SI, +14 DX, +16 CX, +18 BX, +20 AX.
; Handlers use the saved BP value (kept in dispatch_bp) rather than
; their own stack frame, so nesting depth never changes the math.
; dispatch_bp is saved/restored around the dispatch so an ESR that
; re-enters IPX cannot corrupt an outer call's frame pointer.
dispatch_bp     dw 0

ipx_dispatch:
        push bp
        mov bp, sp
        push word [dispatch_bp]
        pushf                     ; preserve caller FLAGS (incl. DF/IF)
        cld                       ; all rep movs/stos below assume DF=0
        mov [dispatch_bp], bp
        ; Foreground service runs only when interrupts are enabled and
        ; no FNSTACK/delivery section is active — an ESR re-entering IPX
        ; runs with IF=0 and must never trigger sends or recursive AES.
        push ax
        pushf
        pop ax
        test ah, 2                ; IF set?
        pop ax
        jz .skip_fg_service
        cmp byte [fnstack_busy], 0
        jne .skip_fg_service
        call service_rx
        call service_ping
        call service_aes
.skip_fg_service:
        cmp bx, 0x0000
        je fn_open_socket
        cmp bx, 0x0001
        je fn_close_socket
        cmp bx, 0x0002
        je fn_get_local_target
        cmp bx, 0x0003
        je fn_send_packet
        cmp bx, 0x0004
        je fn_listen
        cmp bx, 0x0005
        je fn_schedule_aes
        cmp bx, 0x0006
        je fn_cancel
        cmp bx, 0x0007
        je fn_schedule_aes
        cmp bx, 0x0008
        je fn_interval_marker
        cmp bx, 0x0009
        je fn_get_address
        cmp bx, 0x000A
        je fn_relinquish
        cmp bx, 0x000B
        je fn_noop
        cmp bx, 0x000D
        je fn_get_packet_size
        cmp bx, 0x0010
        je fn_spx_check
        cmp bx, 0x001A
        je fn_get_max_packet_size
        mov al, 0FFh              ; unknown function: report in AL
        call ret_set_al
        jmp dispatch_out
fn_open_socket:
        call do_open_socket
        jmp dispatch_out
fn_close_socket:
        call do_close_socket
        jmp dispatch_out
fn_get_local_target:
        call do_get_local_target
        jmp dispatch_out
fn_send_packet:
        call do_send_packet
        jmp dispatch_out
fn_listen:
        call do_listen
        jmp dispatch_out
fn_cancel:
        call do_cancel
        jmp dispatch_out
fn_schedule_aes:
        call do_schedule_aes
        jmp dispatch_out
fn_interval_marker:
        push ds
        xor ax, ax
        mov ds, ax
        mov ax, [046Ch]           ; BIOS tick word, as DOSBox returns
        pop ds
        call ret_set_ax
        jmp dispatch_out
fn_get_address:
        call do_get_address
        jmp dispatch_out
fn_relinquish:
fn_noop:
        jmp dispatch_out
fn_get_packet_size:
        mov ax, 1024              ; DOSBox's answer to function 0Dh
        call ret_set_ax
        xor ax, ax                ; DOSBox also returns CX = 0
        call ret_set_cx
        jmp dispatch_out
fn_spx_check:
        xor al, al                ; SPEC section 5: no SPX in v1
        call ret_set_al
        jmp dispatch_out
fn_get_max_packet_size:
        mov ax, IPX_MAX_PACKET
        call ret_set_ax
        xor ax, ax                ; DOSBox also returns CX = 0
        call ret_set_cx
        jmp dispatch_out
dispatch_out:
        popf
        pop word [dispatch_bp]
        pop bp
        ret

; ret_set_ax / ret_set_al / ret_set_dx: write a return value into the
; caller's saved register frame. Value arrives in AX (or AL). The
; frame lives on the stack, so the write goes through SS explicitly —
; a plain [bx+..] would address DS (our data) and silently write into
; the TSR's own variables instead.
ret_set_ax:
        push bx
        mov bx, [dispatch_bp]
        mov [ss:bx+20], ax
        pop bx
        ret
ret_set_al:
        push bx
        mov bx, [dispatch_bp]
        mov [ss:bx+20], al
        pop bx
        ret
ret_set_dx:
        push bx
        mov bx, [dispatch_bp]
        mov [ss:bx+14], ax
        pop bx
        ret
ret_set_cx:
        push bx
        mov bx, [dispatch_bp]
        mov [ss:bx+16], ax
        pop bx
        ret

; ---------------------------------------------------------------------------
; Function 0: open socket. DX = socket in high-low order (games pass
; socket numbers byte-swapped, the convention DOSBox also implements);
; Socket ownership follows the opening PSP until close or termination.
; Returns AL=0 and the assigned number in DX (same order), FFh if the
; socket is already open, FEh if the table is full. DX=0 asks for a
; dynamic socket, assigned from 4002h up.
; ---------------------------------------------------------------------------
do_open_socket:
        inc byte [fnstack_busy]  ; table mutation: callback defers
        mov ax, dx
        xchg ah, al               ; canonical host order
        cmp ax, 0
        jne .fixed
        ; Dynamic: DOSBox starts at 4002h and walks up past numbers
        ; already in use — a second dynamic open must not fail
        ; just because 4002h is taken.
        mov ax, 4002h
.dyn:
        call socket_in_use
        jnc .have_number
        inc ax
        cmp ax, 8000h
        jb .dyn
        jmp .full
.fixed:
        cmp ax, 2
        je .already
        call socket_in_use
        jc .already
.have_number:
        mov cx, MAX_SOCKETS
        mov bx, socket_table
.scan:
        cmp word [bx], 0
        je .store
        add bx, 2
        loop .scan
        jmp .full
.store:
        mov [bx], ax
        push ax
        call current_psp
        mov [socket_owner-socket_table+bx], ax
        pop ax
        xchg ah, al               ; back to high-low order for DX
        call ret_set_dx
        xor al, al
        call ret_set_al
        dec byte [fnstack_busy]
        ret
.already:
        mov al, 0FFh
        call ret_set_al
        dec byte [fnstack_busy]
        ret
.full:
        mov al, 0FEh
        call ret_set_al
        dec byte [fnstack_busy]
        ret

; socket_in_use: AX = canonical socket number; CF set if it is in
; the socket table. Preserves AX, BX, CX.
socket_in_use:
        push bx
        push cx
        mov cx, MAX_SOCKETS
        mov bx, socket_table
.loop:
        cmp [bx], ax
        je .yes
        add bx, 2
        loop .loop
        clc
        pop cx
        pop bx
        ret
.yes:
        stc
        pop cx
        pop bx
        ret

; ---------------------------------------------------------------------------
; Function 1: close socket. DX = socket (high-low). Listening ECBs on
; the socket are completed as cancelled without an ESR call — the game
; is tearing the socket down, and DOSBox drops them the same way.
; ---------------------------------------------------------------------------
do_close_socket:
        inc byte [fnstack_busy]  ; table mutation: callback defers
        mov ax, dx
        xchg ah, al               ; canonical host order
        mov cx, MAX_SOCKETS
        mov bx, socket_table
.scan:
        cmp [bx], ax
        je .found
        add bx, 2
        loop .scan
        dec byte [fnstack_busy]
        ret
.found:
        mov word [bx], 0
        mov word [socket_owner-socket_table+bx], 0
        mov ax, dx                ; ECB form is the big-endian original
        call cancel_listeners_for_socket
        dec byte [fnstack_busy]
        ret

; cancel_listeners_for_socket: AX = socket in big-endian ECB form.
cancel_listeners_for_socket:
        push ax
        xor bx, bx                ; index
.loop:
        cmp bx, [listen_count]
        jae .done
        mov di, bx
        shl di, 1
        shl di, 1
        shl di, 1                 ; entries are 8 bytes
        pop ax
        push ax
        cmp [listen_table+di+4], ax
        jne .next
        push es
        push si
        mov si, [listen_table+di]
        mov es, [listen_table+di+2]
        mov byte [es:si+ECB_COMPLETION], 0FCh
        mov byte [es:si+ECB_INUSE], 0
        pop si
        pop es
        call remove_listen_entry  ; BX = index; table compacts, so
        jmp .loop                 ; recheck the same index
.next:
        inc bx
        jmp .loop
.done:
        pop ax
        ret

; remove_listen_entry: BX = index to remove; later entries shift down.
remove_listen_entry:
        push ax
        push bx
        push cx
        push si
        push di
        push es
        push cs
        pop es                    ; ES = ours for the move
        mov cx, [listen_count]
        sub cx, bx
        dec cx                    ; entries after BX
        cmp cx, 0
        jle .tail
        mov di, bx
        shl di, 1
        shl di, 1
        shl di, 1
        lea di, [listen_table+di]
        lea si, [di+8]
        shl cx, 1
        shl cx, 1                 ; 4 words per entry
        rep movsw
.tail:
        dec word [listen_count]
        pop es
        pop di
        pop si
        pop cx
        pop bx
        pop ax
        ret

; ---------------------------------------------------------------------------
; Function 2: get local target. ES:SI -> 10-byte target address,
; ES:DI -> 6-byte immediate address buffer. On a one-hop virtual
; network the immediate address is the target node itself — there is
; no bridge to resolve, because the IPXNET server is the relay
; (Appendix A.4).
; ---------------------------------------------------------------------------
do_get_local_target:
        push ds
        push es
        pop ds                    ; DS:SI = caller's target address
        add si, 4                 ; skip the network half
        mov cx, 3
        rep movsw                 ; ES:DI receives the node
        pop ds
        xor al, al
        call ret_set_al
        mov ax, 1                 ; DOSBox returns CX = 1 (the
        call ret_set_cx           ; expected transit time, one hop)
        ret

; ---------------------------------------------------------------------------
; Function 9: get internetwork address. ES:SI -> 10-byte buffer
; receiving our assigned network+node (Appendix A.3).
; ---------------------------------------------------------------------------
do_get_address:
        push si
        mov di, si
        mov si, local_net
        mov cx, 5                 ; 10 bytes as words; DS=ours, ES=game
        rep movsw
        pop si
        ret

; ---------------------------------------------------------------------------
; Function 4: listen for packet. ES:SI -> ECB. Recorded in the listen
; table; completion happens in deliver_packet.
; ---------------------------------------------------------------------------
do_listen:
        inc byte [fnstack_busy]  ; table mutation: callback defers
        ; DOSBox refuses a listen on a socket that is not open:
        ; the ECB completes with FFh (hardware error) and AL=FFh,
        ; and nothing is posted. Posting it anyway would let a
        ; game wait on a socket that can never be opened under it.
        mov ax, [es:si+ECB_SOCKET]
        xchg ah, al               ; canonical host order
        call socket_in_use
        jnc .not_open
        ; Mark the ECB in-use as listening, as DOSBox does — games
        ; poll this flag to learn when a packet has landed.
        mov byte [es:si+ECB_INUSE], 0FEh
        mov ax, [listen_count]
        cmp ax, MAX_LISTEN
        jae .full
        mov bx, ax
        shl bx, 1
        shl bx, 1
        shl bx, 1                 ; 8-byte entries
        mov [listen_table+bx], si
        mov [listen_table+bx+2], es
        mov ax, [es:si+ECB_SOCKET]
        mov [listen_table+bx+4], ax
        call current_psp
        mov [listen_table+bx+6], ax
        inc word [listen_count]
        ; AL is the return value: 0 on success. Leaving the
        ; caller's AL standing is a contract violation — consumers
        ; (IPXSETUP is one) printf any non-zero AL as an error.
        xor al, al
        call ret_set_al
        dec byte [fnstack_busy]
        ret
.not_open:
        mov byte [es:si+ECB_COMPLETION], 0FFh
        mov byte [es:si+ECB_INUSE], 0
        mov al, 0FFh
        call ret_set_al
        dec byte [fnstack_busy]
        ret
.full:
        mov byte [es:si+ECB_COMPLETION], 0FEh
        mov byte [es:si+ECB_INUSE], 0
        mov al, 0FEh
        call ret_set_al
        dec byte [fnstack_busy]
        ret

; ---------------------------------------------------------------------------
; Function 6: cancel event. (BX=0005h/0007h are the AES schedule
; functions in the real table — DOSBox's dispatch is the proof —
; and an earlier FNIPX build cancelled on 5, which would have
; destroyed a scheduled ECB and refused a real cancel.) ES:SI ->
; ECB. A posted listener is removed
; and completed as cancelled, without an ESR call (the IPX contract
; for cancel). AL=0 on success, FFh if the ECB was not pending.
; ---------------------------------------------------------------------------
do_cancel:
        inc byte [fnstack_busy]  ; table mutation: callback defers
        xor bx, bx
.scan:
        cmp bx, [listen_count]
        jae .try_aes
        mov di, bx
        shl di, 1
        shl di, 1
        shl di, 1
        cmp [listen_table+di], si
        jne .next
        mov ax, es
        cmp [listen_table+di+2], ax
        jne .next
        mov byte [es:si+ECB_COMPLETION], 0FCh
        mov byte [es:si+ECB_INUSE], 0
        call remove_listen_entry
        xor al, al
        call ret_set_al
        dec byte [fnstack_busy]
        ret
.next:
        inc bx
        jmp .scan
.try_aes:
        ; DOSBox cancels across both its listen and AES lists.
        xor bx, bx
.ascan:
        cmp bx, [aes_count]
        jae .notfound
        mov di, bx
        add di, di
        mov cx, di
        add di, di
        add di, cx                ; di = bx*6
        cmp [aes_table+di], si
        jne .anext
        mov ax, es
        cmp [aes_table+di+2], ax
        jne .anext
        mov byte [es:si+ECB_COMPLETION], 0FCh
        mov byte [es:si+ECB_INUSE], 0
        call remove_aes_entry
        xor al, al
        call ret_set_al
        dec byte [fnstack_busy]
        ret
.anext:
        inc bx
        jmp .ascan
.notfound:
        mov al, 0FFh
        call ret_set_al
        dec byte [fnstack_busy]
        ret

; ---------------------------------------------------------------------------
; Functions 5 and 7: schedule IPX event / schedule special event
; (AES). AX = delay in BIOS ticks; ES:SI -> ECB. The ECB sits
; in-use FDh (DOSBox's AES-count flag) until the delay elapses,
; then completes with 0 and its ESR runs, serviced from foreground
; dispatch — the same place ping replies are flushed, because the
; callback's contract forbids this class of work. Scheduling the
; same ECB again replaces its due tick. If the table is somehow
; full (16 concurrent events is far beyond period games), the ECB
; completes immediately rather than never.
; ---------------------------------------------------------------------------
do_schedule_aes:
        mov byte [es:si+ECB_INUSE], 0FDh
        push ax                   ; delay
        call read_bios_tick       ; AX = now
        pop bx
        add ax, bx                ; AX = due tick
        xor bx, bx
.scan:
        cmp bx, [aes_count]
        jae .append
        mov di, bx
        add di, di
        mov cx, di
        add di, di
        add di, cx                ; di = bx*6
        cmp [aes_table+di], si
        jne .next
        mov dx, es
        cmp [aes_table+di+2], dx
        je .store                 ; reschedule: replace the due tick
.next:
        inc bx
        jmp .scan
.append:
        cmp word [aes_count], MAX_AES
        jae .fire_now
        mov bx, [aes_count]
        mov di, bx
        add di, di
        mov cx, di
        add di, di
        add di, cx                ; di = bx*6
        inc word [aes_count]
.store:
        mov [aes_table+di], si
        mov [aes_table+di+2], es
        mov [aes_table+di+4], ax
        push bx
        shl bx, 1
        call current_psp
        mov [aes_owner+bx], ax
        pop bx
        ret
.fire_now:
        mov byte [es:si+ECB_COMPLETION], 0
        mov byte [es:si+ECB_INUSE], 0
        call call_esr
        ret

; service_rx: drain queued packets from FNSTACK and deliver
; them, bounded per call. The callback alone delivers at FNSTACK's
; ~18 Hz tick cadence, but a game eats packets at its own rate —
; DOOM wants 35 a second — and the stack's queue is only 2 deep,
; so callback-only delivery starved DOOM on hardware (connected,
; but crawling on both screens: lockstep makes the slow side the
; frame rate). Games poll IPX constantly, so draining here tracks
; the game's call rate; the callback still covers stretches where
; the game makes no calls. Preserves the caller's registers —
; it runs at dispatch entry, before the call itself.
service_rx:
        push ax
        push bx
        push cx
        push dx
        push si
        push di
        push es
        push ds
        pushf
        cli                       ; atomic check-and-acquire against INT 1Ch
        cmp byte [fnstack_busy], 0
        jne .busy_unlock
        inc byte [fnstack_busy]   ; hold the receive buffer for the
                                  ; whole drain, delivery included:
                                  ; the flag used to drop when the
                                  ; receive call returned, so a timer
                                  ; callback landing mid-delivery
                                  ; received the next packet into
                                  ; the same buffer and the delivery
                                  ; in progress copied out the wrong
                                  ; packet (found after DOOM froze
                                  ; in-game on hardware, 2026-12-16)
        popf
%ifdef DIAG_PUMP
        ; Diagnostic build only (FNIPXNP.COM, always paired with
        ; DIAG_NOCB): with no callback registered, FNSTACK's
        ; INT 1Ch tick never polls, and neither a timeout-0
        ; receive nor a transmit promotes received frames from
        ; the stack's rx ring into its queue — so in a game,
        ; which makes no DOS-idle calls, nothing would ever
        ; arrive. Pump the stack's private service entry
        ; (INT 2Fh AX=D7F2h, the same poll its own wait and
        ; idle paths use) once per drain, before reading the
        ; queue. The result is ignored: FF02h only means the
        ; stack is mid-service, and the drain below reads
        ; whatever is already queued. Whether a consumer may
        ; use this entry in a shipped build is a contract
        ; question for the FNSTACK seat; this is a diagnostic.
        mov ax, 0D7F2h
        int 2Fh
%endif
        mov cx, 4                 ; bounded work per call; the
                                  ; counter rides the stack because
                                  ; udp_recv_rx loads CX with the
                                  ; FNSTACK handle for its own call
.loop:
        push cx
        xor ax, ax                ; timeout 0 — never wait here
        call udp_recv_rx          ; BX = length on success
        pop cx
        cmp ax, 0
        jne .release              ; queue empty (or an error)
        push cx
        mov si, rx_buffer
        call deliver_packet
        pop cx
        dec cx
        jnz .loop
.release:
        dec byte [fnstack_busy]
        jmp .done
.busy_unlock:
        popf
.done:
        pop ds
        pop es
        pop di
        pop si
        pop dx
        pop cx
        pop bx
        pop ax
        ret

; service_aes: fire every AES event whose due tick has arrived.
; Runs at dispatch entry, so it preserves the caller's registers
; wholesale — the call being dispatched has not run yet.
service_aes:
        push ax
        push bx
        push cx
        push dx
        push si
        push di
        push es
.scan:
        xor bx, bx
.next_entry:
        cmp bx, [aes_count]
        jae .done
        mov di, bx
        add di, di
        mov cx, di
        add di, di
        add di, cx                ; di = bx*6
        call read_bios_tick       ; AX = now
        sub ax, [aes_table+di+4]  ; signed: negative until due;
        js .later                 ; the 16-bit wrap stays safe for
                                  ; delays under ~30 minutes
        mov si, [aes_table+di]
        mov es, [aes_table+di+2]
        call remove_aes_entry     ; BX = index; removed first, so
                                  ; the ESR may reschedule the ECB
        mov byte [es:si+ECB_COMPLETION], 0
        mov byte [es:si+ECB_INUSE], 0
        call call_esr
        jmp .scan                 ; table shifted; restart
.later:
        inc bx
        jmp .next_entry
.done:
        pop es
        pop di
        pop si
        pop dx
        pop cx
        pop bx
        pop ax
        ret

; remove_aes_entry: BX = index; later entries shift down.
; Clobbers AX, CX, DI (BX ends past the last entry).
remove_aes_entry:
.loop:
        mov ax, [aes_count]
        dec ax
        cmp bx, ax
        jae .done
        mov di, bx
        add di, di
        mov cx, di
        add di, di
        add di, cx                ; di = bx*6
        mov ax, [aes_table+di+6]
        mov [aes_table+di], ax
        mov ax, [aes_table+di+8]
        mov [aes_table+di+2], ax
        mov ax, [aes_table+di+10]
        mov [aes_table+di+4], ax
        mov di, bx
        shl di, 1
        mov ax, [aes_owner+di+2]
        mov [aes_owner+di], ax
        inc bx
        jmp .loop
.done:
        dec word [aes_count]
        ret

; ---------------------------------------------------------------------------
; Function 3: send packet. ES:SI -> ECB with fragment descriptors.
; The packet is gathered into tx_buffer, its source fields are
; overwritten with our assigned address (Appendix A.4: the relay's
; broadcast exclusion and unicast replies both key on the source
; PackedIP, so a game-supplied source cannot be trusted), and it goes
; to FNSTACK as one UDP datagram to the IPXNET server. Loopback and
; broadcast self-delivery mirror the DOSBox client (Appendix A.7): a
; broadcast also lands in our own listening ECBs; a packet addressed
; to ourselves never leaves the machine.
; ---------------------------------------------------------------------------
do_send_packet:
        mov [work_ecb_seg], es
        mov [work_ecb_off], si
        mov byte [es:si+ECB_INUSE], 0FFh  ; sending, as DOSBox marks it
        call gather_fragments     ; AX = total length, CF = too big
        jc .malformed
        cmp ax, HDR_SIZE
        jb .malformed
        cmp word [es:si+ECB_SOCKET], 0200h
        je .malformed
        mov bx, ax                ; BX = packet length
        mov [work_len], bx
        ; --- Patch the header (Appendices A.4/A.7) ---
        mov word [tx_buffer+HDR_CHECKSUM], 0FFFFh
        mov ax, bx
        xchg ah, al               ; length is big-endian on the wire
        mov [tx_buffer+HDR_LENGTH], ax
        mov ax, [local_net]
        mov [tx_buffer+HDR_SRC_NET], ax
        mov ax, [local_net+2]
        mov [tx_buffer+HDR_SRC_NET+2], ax
        mov ax, [local_node]
        mov [tx_buffer+HDR_SRC_NODE], ax
        mov ax, [local_node+2]
        mov [tx_buffer+HDR_SRC_NODE+2], ax
        mov ax, [local_node+4]
        mov [tx_buffer+HDR_SRC_NODE+4], ax
        mov es, [work_ecb_seg]
        mov si, [work_ecb_off]
        mov ax, [es:si+ECB_SOCKET]
        mov [tx_buffer+HDR_SRC_SOCKET], ax
        ; --- Loopback? dest network+node == ours ---
        mov ax, [local_net]
        cmp [tx_buffer+HDR_DEST_NET], ax
        jne .not_loopback
        mov ax, [local_net+2]
        cmp [tx_buffer+HDR_DEST_NET+2], ax
        jne .not_loopback
        mov ax, [local_node]
        cmp [tx_buffer+HDR_DEST_NODE], ax
        jne .not_loopback
        mov ax, [local_node+2]
        cmp [tx_buffer+HDR_DEST_NODE+2], ax
        jne .not_loopback
        mov ax, [local_node+4]
        cmp [tx_buffer+HDR_DEST_NODE+4], ax
        jne .not_loopback
        inc byte [fnstack_busy]   ; shield listen_table/deliv_* from INT 1Ch
        mov si, tx_buffer
        mov bx, [work_len]
        call deliver_packet       ; local delivery only (A.7)
        dec byte [fnstack_busy]
        jmp .complete
.not_loopback:
        mov bx, [work_len]
        call udp_send_tx          ; AX = FNSTACK status
        cmp ax, 0
        jne .send_failed
        ; Match the relay broadcast host, independent of next hop.
        mov di, tx_buffer+HDR_DEST_NODE
        mov cx, 4

.chk_bcast:
        cmp byte [di], 0FFh
        jne .complete
        inc di
        loop .chk_bcast
        inc byte [fnstack_busy]   ; shield listen_table/deliv_* from INT 1Ch
        mov si, tx_buffer
        mov bx, [work_len]
        call deliver_packet
        dec byte [fnstack_busy]
        jmp .complete
.send_failed:
        mov al, 0FEh              ; undeliverable
        jmp .finish_ecb
.malformed:
        mov al, 0FDh
.finish_ecb:
        ; AL holds the ECB completion code (FEh/FDh, DOSBox's
        ; values); the call itself returns FFh on any send
        ; failure, which is what DOSBox returns in AL.
        push ax
        mov al, 0FFh
        call ret_set_al
        pop ax
        mov es, [work_ecb_seg]
        mov si, [work_ecb_off]
        mov [es:si+ECB_COMPLETION], al
        mov byte [es:si+ECB_INUSE], 0
        call call_esr
        ret
.complete:
        ; AL returns 0 on success, as DOSBox returns — consumers
        ; (IPXSETUP is one) printf any non-zero AL as an error, so
        ; leaving the caller's AL standing prints phantom errors
        ; like "SendPacket: 0xa1" for a send that worked.
        xor al, al
        call ret_set_al
        mov es, [work_ecb_seg]
        mov si, [work_ecb_off]
        mov byte [es:si+ECB_COMPLETION], 0
        mov byte [es:si+ECB_INUSE], 0
        call call_esr
        ret

; gather_fragments: copies the send ECB's fragments into tx_buffer.
; Returns AX = total length, CF set if the total exceeds the tunnel
; maximum. DS is restored to our segment on return.
gather_fragments:
        mov di, tx_buffer
        xor bp, bp                ; running total
        ; Load SI while DS still addresses our variables — after the
        ; segment switch, [work_ecb_off] would read the game's memory
        ; at the same offset instead.
        mov si, [work_ecb_off]
        mov ds, [work_ecb_seg]
        mov cx, [si+ECB_FRAGCOUNT]
        lea bx, [si+ECB_FRAGS]
.frag:
        cmp cx, 0
        je .done
        push cx
        push bx
        ; Read this descriptor before DS changes.
        mov dx, [bx+FRAG_SIZE]
        mov ax, [bx+FRAG_PTR]
        mov bx, [bx+FRAG_PTR+2]   ; fragment segment
        add bp, dx
        jc .big
        cmp bp, IPX_MAX_PACKET
        ja .big
        push ds
        mov ds, bx
        mov si, ax
        mov cx, dx
        push es
        push cs
        pop es                    ; ES = ours (destination)
        rep movsb
        pop es
        pop ds
        pop bx
        pop cx
        add bx, 6
        dec cx
        jmp .frag
.big:
        pop bx
        pop cx
        push cs
        pop ds
        stc
        ret
.done:
        mov ax, bp
        push cs
        pop ds
        clc
        ret

; ---------------------------------------------------------------------------
; deliver_packet: SI -> packet in our segment, BX = length.
; Completes a listening ECB whose socket matches the packet's dest
; socket. Two packet classes never reach an ECB (Appendix A): a
; registration ack arriving before `registered` is set is adopted
; here (the FNSTACK callback can beat the installer's polling loop to
; the ack, and losing it would hang the install), and socket-2 ping
; broadcasts are intercepted and queued for a foreground reply.
; ---------------------------------------------------------------------------
deliver_packet:
        mov [deliv_pkt], si
        mov [deliv_len], bx
        ; --- Registration ack? ---
        cmp byte [registered], 0
        jne .not_ack
        cmp bx, HDR_SIZE
        jne .not_ack
        cmp word [si+HDR_DEST_SOCKET], 0200h  ; socket 2, big-endian
        jne .not_ack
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
        ; --- Ping? dest socket 2, dest node all FFh (A.6) ---
        cmp word [si+HDR_DEST_SOCKET], 0200h
        jne .not_ping
        cmp word [si+HDR_DEST_NODE], 0FFFFh
        jne .not_ping
        cmp word [si+HDR_DEST_NODE+2], 0FFFFh
        jne .not_ping
        cmp word [si+HDR_DEST_NODE+4], 0FFFFh
        jne .not_ping
        mov ax, [si+HDR_SRC_NODE]
        mov [ping_target], ax
        mov ax, [si+HDR_SRC_NODE+2]
        mov [ping_target+2], ax
        mov ax, [si+HDR_SRC_NODE+4]
        mov [ping_target+4], ax
        mov byte [ping_pending], 1
        ret
.not_ping:
        ; --- Find a listening ECB for the dest socket ---
        mov dx, [si+HDR_DEST_SOCKET]
        xor bx, bx
.scan:
        cmp bx, [listen_count]
        jae .dropped
        mov di, bx
        shl di, 1
        shl di, 1
        shl di, 1
        cmp [listen_table+di+4], dx
        je .found
        inc bx
        jmp .scan
.dropped:
        ret                       ; no listener: packet loss, as DOSBox
.found:
        mov ax, [listen_table+di]
        mov [deliv_ecb_off], ax
        mov ax, [listen_table+di+2]
        mov [deliv_ecb_seg], ax
        ; Remove the entry before completing the ECB, so a game that
        ; reposts it from its ESR sees a clean table.
        call remove_listen_entry  ; BX = index
        ; Immediate address = the packet's source node.
        mov es, [deliv_ecb_seg]
        mov di, [deliv_ecb_off]
        add di, ECB_IMMED
        mov si, [deliv_pkt]
        add si, HDR_SRC_NODE
        mov cx, 3
        rep movsw                 ; DS = ours, ES = game's segment
        ; Copy the packet across the ECB's fragments.
        mov word [deliv_src_off], 0
        mov es, [deliv_ecb_seg]
        mov si, [deliv_ecb_off]
        mov cx, [es:si+ECB_FRAGCOUNT]
        lea bx, [si+ECB_FRAGS]
.frag:
        cmp cx, 0
        je .copied
        push cx
        push bx
        mov dx, [deliv_len]
        sub dx, [deliv_src_off]
        cmp dx, 0
        je .frag_done             ; packet exhausted
        mov ax, [es:bx+FRAG_SIZE]
        cmp ax, dx
        jbe .fits
        mov ax, dx
.fits:                            ; AX = bytes to copy this fragment
        push ax
        mov di, [es:bx+FRAG_PTR]
        mov si, [deliv_pkt]
        add si, [deliv_src_off]
        add [deliv_src_off], ax
        mov cx, ax
        push ds
        push es
        mov es, [es:bx+FRAG_PTR+2]
        push cs
        pop ds                    ; DS = ours (packet source)
        rep movsb
        pop es
        pop ds
        pop ax
.frag_done:
        pop bx
        pop cx
        add bx, 6
        dec cx
        jmp .frag
.copied:
        mov es, [deliv_ecb_seg]
        mov si, [deliv_ecb_off]
        mov byte [es:si+ECB_COMPLETION], 0
        mov byte [es:si+ECB_INUSE], 0
        call call_esr
        ret

; call_esr: ES:SI -> completed ECB. Calls the game's ESR if one is
; registered, with ES:SI pointing at the ECB and interrupts off, the
; way a real IPX driver does. Preserves all registers.
call_esr:
        cmp word [es:si+ECB_ESR], 0
        jne .has_esr
        cmp word [es:si+ECB_ESR+2], 0
        je .none
.has_esr:
        push ax
        push bx
        push cx
        push dx
        push si
        push di
        push bp
        push ds
        push es
        pushf
        cli
        call far [es:si+ECB_ESR]
        popf
        pop es
        pop ds
        pop bp
        pop di
        pop si
        pop dx
        pop cx
        pop bx
        pop ax
.none:
        ret

; ---------------------------------------------------------------------------
; service_ping: send a queued ping reply (foreground only). The reply
; is a header-only packet to the ping's source PackedIP, from our
; assigned address, socket 2 at both ends (Appendix A.6). Socket
; numbers are stored big-endian: a little-endian word write of 0200h
; puts 00 02 on the wire, which is what the header needs.
; ---------------------------------------------------------------------------
service_ping:
        cmp byte [ping_pending], 0
        je .none
        cmp byte [registered], 0
        je .none
        mov byte [ping_pending], 0
        ; This runs at dispatch entry, before the caller's own
        ; function, so every register the caller brought is still
        ; a live input (ES:SI is the ECB, AX is the AES delay) —
        ; all of them are preserved, not just the ones used here.
        push ax
        push cx
        push si
        push bx
        push di
        push es
        push cs
        pop es
        mov di, tx_buffer
        mov cx, HDR_SIZE/2
        xor ax, ax
        rep stosw
        pop es
        mov word [tx_buffer+HDR_CHECKSUM], 0FFFFh
        mov word [tx_buffer+HDR_LENGTH], 1E00h  ; 30, big-endian
        mov ax, [ping_target]
        mov [tx_buffer+HDR_DEST_NODE], ax
        mov ax, [ping_target+2]
        mov [tx_buffer+HDR_DEST_NODE+2], ax
        mov ax, [ping_target+4]
        mov [tx_buffer+HDR_DEST_NODE+4], ax
        mov word [tx_buffer+HDR_DEST_SOCKET], 0200h
        mov ax, [local_net]
        mov [tx_buffer+HDR_SRC_NET], ax
        mov ax, [local_net+2]
        mov [tx_buffer+HDR_SRC_NET+2], ax
        mov ax, [local_node]
        mov [tx_buffer+HDR_SRC_NODE], ax
        mov ax, [local_node+2]
        mov [tx_buffer+HDR_SRC_NODE+2], ax
        mov ax, [local_node+4]
        mov [tx_buffer+HDR_SRC_NODE+4], ax
        mov word [tx_buffer+HDR_SRC_SOCKET], 0200h
        mov bx, HDR_SIZE
        call udp_send_tx
        pop di
        pop bx
        pop si
        pop cx
        pop ax
.none:
        ret

; ---------------------------------------------------------------------------
; FNSTACK UDP helpers. All use the shared 24-byte request block.
; ---------------------------------------------------------------------------

; udp_send_tx: send tx_buffer (BX = length) to the IPXNET server.
; Retries a bounded number of times on FF06h (ARP would-block),
; yielding through DOS idle between attempts, per the contract's
; retry note. Returns AX = 0 on success, else the FNSTACK error.
udp_send_tx:
        ; Use FNSTACK's timed foreground wait (RQ_TIMEOUT > 0) so wait.S
        ; pumps ARP and queued RX, wrapped in a BIOS-tick-bounded outer loop
        ; because wait.S's 32,768-attempt cap can return FF07h early on fast
        ; CPUs before a real Wi-Fi ARP exchange completes (Finding 2).
        inc byte [fnstack_busy]
        mov word [request_block+RQ_SIZE], 24
        mov ax, [local_port]
        mov [request_block+RQ_LOCALPORT], ax
        mov ax, [server_port]
        mov [request_block+RQ_PEERPORT], ax
        mov ax, [server_ip]
        mov [request_block+RQ_PEERIP], ax
        mov ax, [server_ip+2]
        mov [request_block+RQ_PEERIP+2], ax
        mov word [request_block+RQ_DATAPTR], tx_buffer
        mov word [request_block+RQ_DATAPTR+2], cs
        mov [request_block+RQ_CAPACITY], bx
        push dx
        push di
        call read_bios_tick       ; AX = start tick (0040:006C)
        mov dx, ax
        mov word [request_block+RQ_TIMEOUT], 18  ; ~1 s slice per FNSTACK wait
        mov di, 200               ; safety iteration cap if BIOS ticks stop
        pushf
        pop ax
        test ah, 2                ; IF: with interrupts off the tick
                                  ; cannot advance and FNSTACK wait.S
                                  ; would STI inside a CLI ESR — use
                                  ; timeout=0 and fail fast without INT 28h.
        jnz .retry
        mov word [request_block+RQ_TIMEOUT], 0
        mov di, 1
.retry:
        mov si, request_block
        mov bx, [fn_token]
        mov cx, [udp_handle]
        mov ax, (FN_AH << 8) | FN_UDP_SEND
        int 2Fh
        cmp ax, FN_ERR_WOULDBLOCK
        je .wait_more
        cmp ax, FN_ERR_TIMEOUT
        jne .done
.wait_more:
        cmp word [request_block+RQ_TIMEOUT], 0
        je .done                  ; IF=0 path: fail fast, never call INT 28h
        int 28h                   ; DOS idle: service ARP/RX if needed
        push ax
        call read_bios_tick
        sub ax, dx                ; elapsed ticks (unsigned wrap-safe)
        cmp ax, 54                ; ~3 s overall ARP + send budget
        pop ax
        jae .done
        dec di
        jnz .retry
.done:
        pop di
        pop dx
        dec byte [fnstack_busy]
        ret

; read_bios_tick: returns low 16 bits of BIOS tick counter (0040:006C) in AX.
read_bios_tick:
        push ds
        xor ax, ax
        mov ds, ax
        mov ax, [046Ch]
        pop ds
        ret

; udp_recv_rx: one nonblocking receive into rx_buffer.
; Returns AX = 0 and BX = length on success, else the FNSTACK error.
; udp_recv_rx: one receive into rx_buffer. AX on entry = timeout in
; BIOS ticks (0 = nonblocking). A timed foreground receive is how a
; consumer pumps FNSTACK: its wait loop services ARP and queued RX
; between attempts (FNSTACK's wait.S), while a nonblocking poll only
; drains what deferred service already queued. The callback path
; must pass 0 — callbacks may never wait.
udp_recv_rx:
        inc byte [fnstack_busy]
        mov word [request_block+RQ_SIZE], 24
        mov word [request_block+RQ_TIMEOUT], ax
        mov ax, [local_port]
        mov [request_block+RQ_LOCALPORT], ax
        mov word [request_block+RQ_DATAPTR], rx_buffer
        mov word [request_block+RQ_DATAPTR+2], cs
        mov word [request_block+RQ_CAPACITY], IPX_MAX_PACKET
        mov si, request_block
        mov bx, [fn_token]
        mov cx, [udp_handle]
        mov ax, (FN_AH << 8) | FN_UDP_RECV
        int 2Fh
        cmp ax, 0
        jne .err
        mov bx, [request_block+RQ_ACTUAL]
.err:
        dec byte [fnstack_busy]
        ret

; ---------------------------------------------------------------------------
; FNSTACK deferred callback. Entered by a far call on FNSTACK's stack
; with BX=token, CX=handle, DS=ES=SS=FNSTACK's segment (contract).
; Exactly one nonblocking receive is performed; the packet is
; dispatched to its ECB (bounded work, ESR included — that is the
; ECB/ESR contract the upcall model exists for), and anything needing
; a send stays queued for foreground service. Registers, segments and
; flags are restored before RETF.
; ---------------------------------------------------------------------------
fnstack_callback:
        pushf                     ; FNSTACK contract: preserve FLAGS across RETF
        cld                       ; ensure forward string ops in callback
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
        pop ds                    ; DS = ours for the receive + dispatch
        pushf
        cli                       ; atomic check-and-acquire against foreground
        cmp byte [fnstack_busy], 0
        jne .busy_out
        inc byte [fnstack_busy]   ; hold the buffer through the
                                  ; delivery too, so a foreground
                                  ; drain defers until we finish
                                  ; (the mirror of service_rx)
        popf
        xor ax, ax                ; timeout 0 — callbacks never wait
        call udp_recv_rx
        cmp ax, 0
        jne .release
        mov si, rx_buffer
        call deliver_packet       ; BX = length from udp_recv_rx
.release:
        dec byte [fnstack_busy]
        jmp .out
.busy_out:
        popf
.out:
        pop es
        pop ds
        pop bp
        pop di
        pop si
        pop dx
        pop cx
        pop bx
        pop ax
        popf
        retf

; ---------------------------------------------------------------------------
; INT 2Fh hook: answer the IPX presence probe (AX=7A00h -> AL=FFh,
; ES:DI = far entry) and chain everything else — including FNSTACK's
; own AH=D7h calls, which must reach the handler below us.
; ---------------------------------------------------------------------------
int2f_handler:
        cmp ax, 7A00h
        je .ipx_probe
        jmp far [cs:old_int2f]
.ipx_probe:
        mov al, 0FFh
        push cs
        pop es
        mov di, ipx_entry_far
        iret

old20 dd 0
old21 dd 0
psp_ptr dd 0
%ifdef DIAG_NP2
; --- NP2 NetISR pump stub state ---
; The game's NetISR vector is chosen by IPXSETUP at runtime
; (first free vector in 60h-66h) and installed WITHOUT any
; INT 21h AH=25h call — verified against the shipped
; IPXSETUP.EXE (hash in the Step 3 record), which contains
; no AH=25h encoding at all. So the stub cannot be planted
; by watching the install call. Instead the installer
; snapshots the seven candidate vectors, and the INT 21h
; hook below patches the vector at AH=4Bh (exec) time —
; after IPXSETUP has installed its handler, before DOOM's
; first NetISR call — by diffing the IVT against the
; snapshot. An AH=25h set in range is also wrapped, in
; case another loader installs the stub that way.
np2_magic       dw 0324Eh       ; 'N2' signature for the
                                ; installer's resident report
old21_np2       dd 0            ; next INT 21h handler (the
                                ; audit build's exit21)
netisr_orig     dd 0            ; the game's NetISR, chained
                                ; to after the pump
np2_snapshot    times 7 dd 0    ; IVT[60h..66h] at install
np2_hooked      db 0            ; vector patched flag
np2_vector      db 0            ; vector that was patched
np2_pump_count  dw 0            ; wrapper entries so far
%endif
socket_owner times MAX_SOCKETS dw 0
aes_owner times MAX_AES dw 0

        ; Read FreeDOS 2046's current PSP without calling DOS inside IPX.
current_psp:
        push es
        push di
        les di, [psp_ptr]
        mov ax, [es:di]
        pop di
        pop es
        ret

exit21:
        pushf
        cmp ah, 4Ch
        je .release
        or ah, ah
        jnz .chain
.release:
        call forget_process
.chain:
        popf
        jmp far [cs:old21]
exit20:
        pushf
        call forget_process
        popf
        jmp far [cs:old20]

%ifdef DIAG_NP2
; ---------------------------------------------------------------------------
; NP2 INT 21h hook: sits in front of the audit build's
; exit21 (which stays in the chain behind us and still sees
; every call) and watches for the two moments the NetISR
; vector can be captured. Everything else chains untouched.
; ---------------------------------------------------------------------------
int21_np2:
        cmp ah, 25h
        je .setvec
        cmp ah, 4Bh
        je .exec
        jmp far [cs:old21_np2]
.setvec:
        cmp al, 60h
        jb .chain
        cmp al, 66h
        ja .chain
        cmp byte [cs:np2_hooked], 0
        jne .chain
        ; Substitute our wrapper for the handler being set:
        ; record the caller's DS:DX, hand DOS our CS:DX.
        push ds
        push cs
        pop ds
        mov [netisr_orig], dx
        pop word [netisr_orig+2]
        mov [np2_vector], al
        mov byte [np2_hooked], 1
        mov dx, netisr_wrapper
        push cs
        pop ds
.chain:
        jmp far [cs:old21_np2]
.exec:
        cmp byte [cs:np2_hooked], 0
        jne .chain
        pushf
        pusha
        push ds
        push es
        push cs
        pop ds
        xor ax, ax
        mov es, ax                ; ES -> IVT
        mov cx, 7
        mov si, np2_snapshot
        mov di, 60h*4
.scan:
        mov ax, [es:di]
        cmp ax, [si]
        jne .differs
        mov ax, [es:di+2]
        cmp ax, [si+2]
        jne .differs
        add si, 4
        add di, 4
        loop .scan
        jmp .exec_done
.differs:
        ; A changed vector in range: the NetISR IPXSETUP
        ; just installed (a live segment is the proof this
        ; is a handler, not a cleared entry). Patch it.
        cmp word [es:di+2], 0
        je .next
        mov ax, [es:di]
        mov [netisr_orig], ax
        mov ax, [es:di+2]
        mov [netisr_orig+2], ax
        mov ax, di
        shr ax, 1
        shr ax, 1                 ; vector number = di/4
        mov [np2_vector], al
        cli
        mov word [es:di], netisr_wrapper
        mov word [es:di+2], cs
        sti
        mov byte [np2_hooked], 1
        jmp .exec_done
.next:
        add si, 4
        add di, 4
        loop .scan
.exec_done:
        pop es
        pop ds
        popa
        popf
        jmp far [cs:old21_np2]

; ---------------------------------------------------------------------------
; The pump stub itself. Entered exactly as the game's
; NetISR would be (software INT on the chosen vector, from
; DOOM's DPMI-reflected call): service the receive queue
; first, then run the game's handler as if nothing
; happened. Its GetPacket polls ECB flags — on the
; consoleplayer-1 path this entry is the only service
; those ECBs ever get, because that wait loop calls no
; IPX entry points at all.
; ---------------------------------------------------------------------------
netisr_wrapper:
        pusha
        push ds
        push es
        push cs
        pop ds
        inc word [np2_pump_count]
        call service_rx           ; DIAG_PUMP: D7F2 poll,
                                  ; then drain into ECBs
        pop es
        pop ds
        popa
        jmp far [cs:netisr_orig]
%endif

        ; Drop resident references only. Never touch a terminating game's buffers.
forget_process:
        cli
        cld
        pusha
        push ds
        push cs
        pop ds
        call current_psp
        mov dx, ax
        mov bx, MAX_SOCKETS*2
.sockets:
        sub bx, 2
        cmp [socket_owner+bx], dx
        jne .next
        mov word [socket_table+bx], 0
        mov word [socket_owner+bx], 0
.next:
        test bx, bx
        jnz .sockets
        mov bx, [listen_count]
.listeners:
        test bx, bx
        jz .events
        dec bx
        mov di, bx
        shl di, 3
        cmp [listen_table+di+6], dx
        jne .listeners
        call remove_listen_entry
        jmp .listeners
.events:
        mov bx, [aes_count]
.scan:
        test bx, bx
        jz .done
        dec bx
        mov di, bx
        shl di, 1
        cmp [aes_owner+di], dx
        jne .scan
        push bx
        call remove_aes_entry
        pop bx
        jmp .scan
.done:
        pop ds
        popa
        ret

resident_end:                     ; everything above stays resident

; ---------------------------------------------------------------------------
; Installer (transient). Parses the server address, registers with
; FNSTACK, performs the IPXNET registration handshake, hooks the
; interrupts and goes resident. Any failure prints a reason and exits
; without installing — a half-registered TSR would poison the server
; table (Appendix A.5: slots are never freed), so registration is the
; last irreversible step and happens exactly once.
;
; Usage: FNIPX <server-ipv4> [server-port] [local-port]
; ---------------------------------------------------------------------------

msg_no_fnstack  db 'FNIPX: FNSTACK is not loaded.', 13, 10, '$'
msg_usage       db 'Usage: FNIPX <server-ipv4> [server-port] [local-port]', 13, 10, '$'
msg_reg_fail    db 'FNIPX: FNSTACK consumer registration failed.', 13, 10, '$'
msg_open_fail   db 'FNIPX: FNSTACK UDP open failed.', 13, 10, '$'
msg_send_fail   db 'FNIPX: registration send failed (ARP/peer/link error).', 13, 10, '$'
msg_no_ack      db 'FNIPX: no registration reply from the IPXNET server.', 13, 10, '$'
msg_installed   db 'FNIPX: registered with the IPXNET server.', 13, 10, '$'
%ifdef DIAG_NP2
msg_np2_report  db 'FNIPXNP2: already resident. NetISR vector: $'
msg_np2_pumps   db '  pumps: $'
msg_np2_crlf    db 13, 10, '$'
msg_np2_none    db 'FNIPXNP2: already resident. NetISR was never wrapped.', 13, 10, '$'
np2_rpt_vec     dw 0
np2_rpt_cnt     dw 0
%endif

install:
%ifdef DIAG_NP2
        ; NP2 diagnostic only: if an NP2 build is already
        ; resident, this run is a report, not an install.
        ; Print which vector the stub landed on and how many
        ; times it pumped — the run's self-verification that
        ; the wrapper actually stood in the NetISR path. The
        ; 'N2' signature guards against reading some other
        ; build's image at these offsets.
        mov ax, 7A00h
        int 2Fh
        cmp al, 0FFh
        jne .np2_not_resident
        cmp word [es:np2_magic], 0324Eh
        jne .np2_not_resident
        cmp byte [es:np2_hooked], 0
        je .np2_report_none
        mov al, [es:np2_vector]
        xor ah, ah
        mov [np2_rpt_vec], ax
        mov ax, [es:np2_pump_count]
        mov [np2_rpt_cnt], ax
        mov dx, msg_np2_report
        mov ah, 09h
        int 21h
        mov ax, [np2_rpt_vec]
        call print_hex4
        mov dx, msg_np2_pumps
        mov ah, 09h
        int 21h
        mov ax, [np2_rpt_cnt]
        call print_dec
        mov dx, msg_np2_crlf
        mov ah, 09h
        int 21h
        jmp .np2_report_exit
.np2_report_none:
        mov dx, msg_np2_none
        mov ah, 09h
        int 21h
.np2_report_exit:
        mov ax, 4C00h
        int 21h
.np2_not_resident:
        ; Snapshot the NetISR candidate vectors before
        ; anything else runs: the exec-time IVT diff in
        ; int21_np2 is only meaningful against the state
        ; this install saw.
        push es
        push di
        push si
        push cx
        xor ax, ax
        mov es, ax
        mov di, 60h*4
        mov si, np2_snapshot
        mov cx, 14                ; 7 vectors x 2 words
.np2_snap:
        mov ax, [es:di]
        mov [si], ax
        add di, 2
        add si, 2
        loop .np2_snap
        pop cx
        pop si
        pop di
        pop es
%endif
        ; --- Parse the command tail: server IPv4, optional ports ---
        mov si, 81h
        call skip_spaces
        cmp al, 13
        je .usage
        call parse_ipv4           ; fills server_ip; CF on error
        jc .usage
        call skip_spaces
        cmp al, 13
        je .ports_done
        call parse_number         ; server port
        jc .usage
        test ax, ax
        jz .usage
        mov [server_port], ax
        call skip_spaces
        cmp al, 13
        je .ports_done
        call parse_number         ; local port
        jc .usage
        test ax, ax
        jz .usage
        mov [local_port], ax
        call skip_spaces
        cmp al, 13
        jne .usage
.ports_done:
        ; --- Probe FNSTACK presence: query (AL=00h), then verify
        ; the returned signature, exactly as FNSTACK's own _start
        ; presence check does. With no resident, DOS returns AL=00h
        ; and AX stays D700h, which fails the signature test. ---
        mov ax, FN_QUERY_AX
        int 2Fh
        cmp ax, 0D7FFh
        jne .no_fnstack
        cmp bx, 4E46h             ; 'NF'
        jne .no_fnstack
        cmp cx, 5453h             ; 'TS'
        jne .no_fnstack
        cmp dx, 0100h             ; version 1.0
        jne .no_fnstack
        ; --- Register as consumer 1 (FNIPX) ---
        push ds
        mov ax, 5D06h
        int 21h
        mov [cs:psp_ptr+2], ds
        pop ds
        jc .usage
        add si, 10h
        mov [psp_ptr], si
        mov ax, (FN_AH << 8) | FN_REGISTER
        mov cx, 1
        int 2Fh
        cmp ax, 0
        jne .reg_fail
        mov [fn_token], bx
        ; --- Open the UDP socket with our deferred callback ---
        mov word [request_block+RQ_SIZE], 24
        mov word [request_block+RQ_TIMEOUT], 0
        mov ax, [local_port]
        mov [request_block+RQ_LOCALPORT], ax
%ifdef DIAG_NOCB
        ; Diagnostic build (FNIPXNC.COM): no deferred callback —
        ; the contract's callback field 0 selects synchronous
        ; service, so packets move only when foreground code calls
        ; receive (the dispatch drain and the installer's poll).
        ; Built to isolate the freeze of 2026-12-16/17: if netplay
        ; survives with the INT 1Ch callback path never armed, the
        ; wedge lives in the interrupt-context delivery path (the
        ; only FNIPX code that runs inside FNSTACK's timer hook,
        ; reflected through the game's DOS extender); if it still
        ; dies, the callback path is exonerated. Never the default.
        mov word [request_block+RQ_CALLBACK], 0
        mov word [request_block+RQ_CALLBACK+2], 0
%else
        mov word [request_block+RQ_CALLBACK], fnstack_callback
        mov word [request_block+RQ_CALLBACK+2], cs
%endif
        mov si, request_block
        mov bx, [fn_token]
        mov ax, (FN_AH << 8) | FN_UDP_OPEN
        int 2Fh
        cmp ax, 0
        jne .open_fail
        mov [udp_handle], cx
        ; --- Send the registration packet (Appendix A.3) ---
        call build_registration
        mov bx, HDR_SIZE
        call udp_send_tx
        cmp ax, 0
        jne .send_fail
        ; --- Wait for the ack across ~5 s (91 BIOS ticks). Wrap FNSTACK's
        ; timed receive in an outer BIOS-tick loop because wait.S's 32,768-
        ; attempt limit can return FF07h early on fast CPUs (Finding 2). ---
        call read_bios_tick
        mov dx, ax                ; DX = start tick
        mov di, 200               ; fallback cap if BIOS ticks are frozen
.ack_wait_loop:
        cmp byte [registered], 1
        je .registered_ok
        push dx
        push di
        mov ax, 18                ; ~1 s slice per FNSTACK wait
        call udp_recv_rx
        pop di
        pop dx
        cmp ax, 0
        jne .ack_check_time
        mov si, rx_buffer
        push dx
        push di
        call deliver_packet       ; BX = length from udp_recv_rx
        pop di
        pop dx
        cmp byte [registered], 1
        je .registered_ok
.ack_check_time:
        int 28h
        call read_bios_tick
        sub ax, dx
        cmp ax, 91                ; ~5 s total budget
        jae .no_ack
        dec di
        jnz .ack_wait_loop
        jmp .no_ack
.registered_ok:
        ; --- Hook INT 7Ah and INT 2Fh ---
        mov ax, 3521h
        int 21h
        mov [old21], bx
        mov [old21+2], es
        mov dx, exit21
        mov ax, 2521h
        int 21h
%ifdef DIAG_NP2
        ; NP2 steps in front of exit21 (see int21_np2):
        ; exit21 remains the next handler in the chain and
        ; still sees every call.
        mov ax, 3521h
        int 21h
        mov [old21_np2], bx
        mov [old21_np2+2], es
        mov dx, int21_np2
        mov ax, 2521h
        int 21h
%endif
        mov ax, 3520h
        int 21h
        mov [old20], bx
        mov [old20+2], es
        mov dx, exit20
        mov ax, 2520h
        int 21h
        mov ax, 352Fh
        int 21h
        mov [old_int2f], bx
        mov [old_int2f+2], es
        push ds
        push cs
        pop ds
        mov dx, int2f_handler
        mov ax, 252Fh
        int 21h
        mov dx, int7a_handler
        mov ax, 257Ah
        int 21h
        pop ds
        mov dx, msg_installed
        mov ah, 09h
        int 21h
        ; --- Go resident. resident_end is PSP-relative (the .COM
        ; origin sits at offset 100h in the same segment), so the
        ; paragraph count is the label value rounded up. ---
        mov dx, resident_end
        add dx, 15
        shr dx, 1
        shr dx, 1
        shr dx, 1
        shr dx, 1
        mov ax, 3100h
        int 21h
.usage:
        mov dx, msg_usage
        jmp .print_exit
.no_fnstack:
        mov dx, msg_no_fnstack
        jmp .print_exit
.reg_fail:
        mov dx, msg_reg_fail
        jmp .print_exit
.open_fail:
        call .cleanup_fnstack
        mov dx, msg_open_fail
        jmp .print_exit
.send_fail:
        call .cleanup_fnstack
        mov dx, msg_send_fail
        jmp .print_exit
.no_ack:
        call .cleanup_fnstack
        mov dx, msg_no_ack
.print_exit:
        mov ah, 09h
        int 21h
        mov ax, 4C01h
        int 21h

; Release any FNSTACK resources acquired before an install failure so
; retries and FNSTACK /T are never blocked by leaked handles or dangling
; callbacks into freed memory (Finding 1).
.cleanup_fnstack:
        cmp word [udp_handle], 0
        je .skip_close
        mov bx, [fn_token]
        mov cx, [udp_handle]
        mov ax, (FN_AH << 8) | FN_UDP_CLOSE
        int 2Fh
        mov word [udp_handle], 0
.skip_close:
        cmp word [fn_token], 0
        je .skip_unreg
        mov bx, [fn_token]
        mov ax, (FN_AH << 8) | FN_UNREGISTER
        int 2Fh
        mov word [fn_token], 0
.skip_unreg:
        ret

; build_registration: writes the 30-byte registration header into
; tx_buffer (Appendix A.3: dest socket 2, dest node host 0, all else 0
; except checksum FFFFh and length 30). Socket numbers are stored
; big-endian, hence the 0200h word writes (00 02 on the wire).
build_registration:
        push es
        push cs
        pop es
        mov di, tx_buffer
        mov cx, HDR_SIZE/2
        xor ax, ax
        rep stosw
        pop es
        mov word [tx_buffer+HDR_CHECKSUM], 0FFFFh
        mov word [tx_buffer+HDR_LENGTH], 1E00h  ; 30, big-endian
        mov word [tx_buffer+HDR_DEST_SOCKET], 0200h
        mov word [tx_buffer+HDR_SRC_SOCKET], 0200h
        ret

%ifdef DIAG_NP2
; print_dec: print AX as unsigned decimal (NP2 report only).
print_dec:
        push bx
        push cx
        push dx
        mov bx, 10
        xor cx, cx
.div:
        xor dx, dx
        div bx
        push dx
        inc cx
        test ax, ax
        jnz .div
.out:
        pop dx
        add dl, '0'
        mov ah, 02h
        int 21h
        loop .out
        pop dx
        pop cx
        pop bx
        ret

; print_hex4: print AX as four hex digits (NP2 report only).
print_hex4:
        push bx
        push cx
        mov bx, ax
        mov cx, 4
.digit:
        rol bx, 4
        mov al, bl
        and al, 0Fh
        add al, '0'
        cmp al, '9'
        jbe .emit
        add al, 7
.emit:
        mov dl, al
        mov ah, 02h
        int 21h
        loop .digit
        pop cx
        pop bx
        ret
%endif

; skip_spaces: SI -> command tail; returns AL = current char.
skip_spaces:
        mov al, [si]
        cmp al, ' '
        jne .done
        inc si
        jmp skip_spaces
.done:
        ret

; parse_ipv4: parses a.b.c.d at SI into server_ip (network order).
; Advances SI past the address. CF set on malformed input.
parse_ipv4:
        mov di, server_ip
        mov cx, 4
.octet:
        call parse_number         ; AX = value, SI advanced
        jc .bad
        cmp ax, 255
        ja .bad
        mov [di], al
        inc di
        dec cx
        cmp cx, 0
        je .done
        cmp byte [si], '.'
        jne .bad
        inc si
        jmp .octet
.done:
        clc
        ret
.bad:
        stc
        ret

; parse_number: decimal number at SI -> AX. Stops at the first
; non-digit. CF set if there were no digits at all.
parse_number:
        xor ax, ax
        xor dx, dx                ; DX = "saw a digit" flag
.digit:
        mov bl, [si]
        cmp bl, '0'
        jb .done
        cmp bl, '9'
        ja .done
        mov dx, 1
        push dx
        mov dx, 10
        mul dx
        test dx, dx
        pop dx
        jnz .invalid
        xor bh, bh
        sub bl, '0'
        add ax, bx
        jc .invalid
        inc si
        jmp .digit
.done:
        cmp dx, 1
        je .ok
        .invalid:
        stc
        ret
.ok:
        clc
        ret
