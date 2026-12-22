; PICCHK.COM - read the slave PIC mask (port 0A1h) and report IRQ 11.
;
; Why this exists: ATH5K.JLM hooks IRQ 11 only through the JemmEx VMM
; chain; it installs no real-mode IVT 73h handler. If a DPMI host lets
; an IRQ 11 reflect to the BIOS IVT 73h stub, that stub masks IRQ 11
; (port A1h bit 3) and ATH5K silently falls back to its 18.2 Hz timer
; polling - a soak run in that state proves nothing about the IRQ path.
; This tool makes the mask state visible so a verdict can be trusted.
;
; Prints one line:  PIC A1=XX IRQ11=UNMASKED   (bit 3 clear)
;                   PIC A1=XX IRQ11=MASKED     (bit 3 set)
; Exit code (ERRORLEVEL): 0 = unmasked, 1 = masked.
; A pure port read: changes nothing, safe to run any number of times.

        org     100h

start:
        in      al, 0A1h
        mov     bl, al                  ; keep the mask byte
        mov     dx, msg_prefix
        mov     ah, 09h
        int     21h
        mov     al, bl
        shr     al, 4
        call    hex_digit
        mov     al, bl
        call    hex_digit               ; low nibble (masked inside)
        test    bl, 08h
        jnz     .masked
        mov     dx, msg_clear
        mov     ah, 09h
        int     21h
        mov     al, 0
        jmp     .exit
.masked:
        mov     dx, msg_set
        mov     ah, 09h
        int     21h
        mov     al, 1
.exit:
        mov     ah, 4Ch
        int     21h

hex_digit:
        and     al, 0Fh
        cmp     al, 9
        jbe     .num
        add     al, 'A' - 10
        jmp     .out
.num:
        add     al, '0'
.out:
        mov     dl, al
        mov     ah, 02h
        int     21h
        ret

msg_prefix: db  'PIC A1=$'
msg_clear:  db  ' IRQ11=UNMASKED', 13, 10, '$'
msg_set:    db  ' IRQ11=MASKED', 13, 10, '$'
