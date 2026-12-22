; FNTEST — guest-side IPX probe for the FNIPX guest run.
;
; Exercises FNIPX the way a game would, through the IPX far entry
; handed out by INT 2Fh AX=7A00h, called with PLAIN far calls (no
; PUSHF) — the real entry-point contract, the one IPXSETUP uses.
; (FNTEST once PUSHF'd before its calls, matching a wrong FNIPX
; assumption instead of the real convention; the pair of them
; agreed with each other and both disagreed with actual games,
; which is how the IPXSETUP hang shipped. 2026-12-16.)
; Prints one result line per stage so the guest console log is
; the evidence:
;
;   FNTEST ADDR OK     address adopted, network 0, node nonzero
;   FNTEST BCAST OK    received the host peer's discovery broadcast
;   FNTEST REPLY OK    unicast reply to the peer completed
;   FNTEST UNICAST OK  received the peer's unicast follow-up
;   FNTEST PASS        all stages (anything else prints FNTEST FAIL)
;
; The host peer (guest/host_peer.py) plays the other game: it
; registers with the IPXNET core, broadcasts "FNIPX?" until FNTEST
; answers "FNIPX!", then sends a unicast "DONE" to FNTEST's node.
;
; Build: nasm -f bin -o FNTEST.COM guest/FNTEST.ASM

        bits 16
        org 100h

ECB_ESR         equ 4
ECB_INUSE       equ 8
ECB_COMPLETION  equ 9
ECB_SOCKET      equ 10
ECB_IMMED       equ 28
ECB_FRAGCOUNT   equ 34
ECB_FRAGS       equ 36

start:
        ; --- IPX presence via INT 2Fh AX=7A00h ---
        mov ax, 7A00h
        int 2Fh
        cmp al, 0FFh
        jne fail_absent
        mov [ipx_entry], di
        mov [ipx_entry+2], es

        ; --- Function 9: get internetwork address ---
        mov bx, 9
        mov si, addr_buf
        push cs
        pop es
        call far [ipx_entry]
        cmp word [addr_buf], 0          ; network must be 0 (A.3)
        jne fail_addr
        cmp word [addr_buf+2], 0
        jne fail_addr
        cmp word [addr_buf+4], 0        ; node must be nonzero
        jne .addr_ok
        cmp word [addr_buf+6], 0
        jne .addr_ok
        cmp word [addr_buf+8], 0
        je fail_addr
.addr_ok:
        mov dx, msg_addr_ok
        call print

        ; --- Function 0: open the DOOM socket 0x869B ---
        mov bx, 0
        mov al, 0                       ; short-lived longevity
        mov dx, 9B86h                   ; 0x869B in high-low order
        call far [ipx_entry]
        cmp al, 0
        jne fail_open

        ; --- Post a listen ECB and wait for the discovery ---
        call post_listen
        mov cx, 273                     ; ~15 s of BIOS ticks
        call wait_ecb
        jc fail_bcast_timeout
        cmp byte [rx_buf+30], 'F'       ; payload "FNIPX?"
        jne fail_bcast_payload
        cmp byte [rx_buf+35], '?'
        jne fail_bcast_payload
        mov dx, msg_bcast_ok
        call print
        ; The peer's node is in the ECB immediate address now.
        mov si, ecb + ECB_IMMED
        mov di, peer_node
        mov cx, 3
        rep movsw

        ; --- Reply unicast "FNIPX!" to the peer ---
        call build_reply
        mov bx, 3                       ; send packet
        mov si, ecb2
        push cs
        pop es
        call far [ipx_entry]
        cmp byte [ecb2 + ECB_COMPLETION], 0
        jne fail_reply
        mov dx, msg_reply_ok
        call print

        ; --- Wait for the peer's unicast "DONE" ---
        call post_listen
        mov cx, 273
        call wait_ecb
        jc fail_unicast_timeout
        cmp byte [rx_buf+30], 'D'
        jne fail_unicast_payload
        mov dx, msg_unicast_ok
        call print

        mov dx, msg_pass
        call print
        mov ax, 4C00h
        int 21h

; post_listen: (re)build the receive ECB and post it (function 4).
post_listen:
        push cs
        pop es
        mov di, ecb
        mov cx, (36+6)/2
        xor ax, ax
        rep stosw
        mov word [ecb + ECB_SOCKET], 9B86h  ; stored big-endian
        mov word [ecb + ECB_FRAGCOUNT], 1
        mov word [ecb + ECB_FRAGS], rx_buf
        mov word [ecb + ECB_FRAGS + 2], cs
        mov word [ecb + ECB_FRAGS + 4], 600
        mov bx, 4
        mov si, ecb
        call far [ipx_entry]
        ret

; wait_ecb: CX = tick budget. Polls the ECB in-use flag, calling
; IPX relinquish (function 0Ah) each pass — that call is also what
; lets FNIPX flush deferred work while a game waits. CF set on timeout.
wait_ecb:
        push ds
        xor ax, ax
        mov ds, ax
        mov dx, [046Ch]                 ; starting tick
        pop ds
.loop:
        cmp byte [ecb + ECB_INUSE], 0
        je .done
        push bx
        push cx
        push dx
        mov bx, 0Ah
        call far [ipx_entry]
        pop dx
        pop cx
        pop bx
        push ds
        xor ax, ax
        mov ds, ax
        mov ax, [046Ch]
        pop ds
        sub ax, dx
        cmp ax, cx
        jb .loop
        stc
        ret
.done:
        clc
        ret

; build_reply: fill tx_buf with a packet to the peer, set up ecb2.
build_reply:
        push cs
        pop es                          ; the stosw/movsw below use ES
        mov di, tx_buf
        mov cx, 30/2
        xor ax, ax
        rep stosw                       ; ES=CS from the caller path
        mov word [tx_buf + 2], 2400h    ; length 36, big-endian
        mov si, peer_node
        mov di, tx_buf + 10
        mov cx, 3
        rep movsw                       ; dest node = peer
        mov word [tx_buf + 16], 9B86h   ; dest socket, big-endian
        mov si, addr_buf + 4
        mov di, tx_buf + 22
        mov cx, 3
        rep movsw                       ; src node (FNIPX overwrites
        ; it anyway, but a well-formed ECB packet carries it)
        mov word [tx_buf + 28], 9B86h
        mov dword [tx_buf + 30], 'FNIP'
        mov word [tx_buf + 34], 'X!'    ; payload "FNIPX!" (6 bytes)
        mov di, ecb2
        mov cx, (36+6)/2
        xor ax, ax
        rep stosw
        mov word [ecb2 + ECB_SOCKET], 9B86h
        mov si, peer_node               ; immediate address = peer
        mov di, ecb2 + ECB_IMMED
        mov cx, 3
        rep movsw
        mov word [ecb2 + ECB_FRAGCOUNT], 1
        mov word [ecb2 + ECB_FRAGS], tx_buf
        mov word [ecb2 + ECB_FRAGS + 2], cs
        mov word [ecb2 + ECB_FRAGS + 4], 36
        ret

print:
        mov ah, 09h
        int 21h
        ret

fail_absent:
        mov dx, msg_fail_absent
        jmp fail
fail_addr:
        mov dx, msg_fail_addr
        jmp fail
fail_open:
        mov dx, msg_fail_open
        jmp fail
fail_bcast_timeout:
        mov dx, msg_fail_bcast_t
        jmp fail
fail_bcast_payload:
        mov dx, msg_fail_bcast_p
        jmp fail
fail_reply:
        mov dx, msg_fail_reply
        jmp fail
fail_unicast_timeout:
        mov dx, msg_fail_uni_t
        jmp fail
fail_unicast_payload:
        mov dx, msg_fail_uni_p
fail:
        call print
        mov dx, msg_fail
        call print
        mov ax, 4C01h
        int 21h

ipx_entry       dd 0
addr_buf        times 10 db 0
peer_node       times 6 db 0
ecb             times 42 db 0
ecb2            times 42 db 0
rx_buf          times 600 db 0
tx_buf          times 64 db 0

msg_addr_ok     db 'FNTEST ADDR OK', 13, 10, '$'
msg_bcast_ok    db 'FNTEST BCAST OK', 13, 10, '$'
msg_reply_ok    db 'FNTEST REPLY OK', 13, 10, '$'
msg_unicast_ok  db 'FNTEST UNICAST OK', 13, 10, '$'
msg_pass        db 'FNTEST PASS', 13, 10, '$'
msg_fail        db 'FNTEST FAIL', 13, 10, '$'
msg_fail_absent db 'FNTEST FAIL NO-IPX', 13, 10, '$'
msg_fail_addr   db 'FNTEST FAIL ADDR', 13, 10, '$'
msg_fail_open   db 'FNTEST FAIL OPEN', 13, 10, '$'
msg_fail_bcast_t db 'FNTEST FAIL BCAST-TIMEOUT', 13, 10, '$'
msg_fail_bcast_p db 'FNTEST FAIL BCAST-PAYLOAD', 13, 10, '$'
msg_fail_reply  db 'FNTEST FAIL REPLY', 13, 10, '$'
msg_fail_uni_t  db 'FNTEST FAIL UNICAST-TIMEOUT', 13, 10, '$'
msg_fail_uni_p  db 'FNTEST FAIL UNICAST-PAYLOAD', 13, 10, '$'
