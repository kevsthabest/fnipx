@ECHO OFF
REM BARE.BAT - bare-boot DOOM netplay soak setup (Lock #11 discriminator).
REM Run from boot menu option 2 (ATH5K bench). This batch CDs to
REM C:\BENCH1 itself. It loads ONLY the Wi-Fi floor - FRES, CARDBUS,
REM ATH5K - and brings the packet driver up: v3's proven floor.
REM v4 adds ONE resident under test: HDPMI32I.EXE -r (the exact
REM C:\VSBTEST v3.24 build Option 6 uses), loaded after the floor,
REM so DOOM's DOS/4GW runs under HDPMI32i instead of its VCPI host.
REM Nothing else is added: no VSBHDA, QPIEMU, ALIASET, NECXWR,
REM VBE, PMU, FNSTACK or AGENTD.
REM v4 also carries the slave-PIC instrument: PICCHK reads port
REM A1h bit 3 (the IRQ 11 mask) after HDPMI loads (read a) and
REM after DOOM exits (read b). If IRQ 11 gets masked, ATH5K falls
REM back to 18.2 Hz timer polling and a survived verdict is
REM hollow - both readings land in BARE.LOG and on screen.
REM Unlike v3, v4 launches DOOM itself (IPXSETUP from this batch)
REM so the post-exit read (b) cannot be forgotten.
REM No arguments. No authorization gates: running it is the order.
REM Bench law: on any STOP, preserve the screen, power off fully,
REM and cold boot before any retry. Never run twice in one boot.
CD \BENCH1
ECHO. >> C:\BENCH1\BARE.LOG
ECHO ===== BARE RUN ===== >> C:\BENCH1\BARE.LOG
ECHO Step 1: FD01CHK - Ferric core must be absent
FD01CHK >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO BADCHK
ECHO FD01CHK OK >> C:\BENCH1\BARE.LOG
ECHO Step 2: JLOAD FRES.JLM
JLOAD FRES.JLM >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO BADLOAD
ECHO Step 3: JLOAD CARDBUS.JLM
JLOAD CARDBUS.JLM >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO BADLOAD
ECHO Step 4: JLOAD ATH5K.JLM
JLOAD ATH5K.JLM >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO BADLOAD
ECHO All modules loaded >> C:\BENCH1\BARE.LOG
ECHO Step 5: ATHMEM - arena check must be 0
ATHMEM >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO BADMEM
ECHO ATHMEM OK >> C:\BENCH1\BARE.LOG
ECHO Step 6: CBSTART - bridge only
CBSTART >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO BADCB
ECHO CBSTART OK >> C:\BENCH1\BARE.LOG
ECHO Step 7: ATHPROBE - leaves the probe active for ATHCONN
ATHPROBE >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO BADPROBE
ECHO ATHPROBE OK >> C:\BENCH1\BARE.LOG
ECHO Step 8: ATHSTATE - expect probed, no link
ATHSTATE
ECHO Step 9: ATHCONN - interactive first connect (BENCH1 build has
ECHO no /F profile mode; that is the SAWIFI build - do not mix packages)
ECHO FILM THE SCREEN if you can. Watch the TOP-RIGHT corner: the
ECHO AT:A..AT:H checkpoints advance as the connect runs - note the
ECHO last letter you see. Four prompts follow; input does NOT echo:
ECHO   SSID, Channel 1-11, BSSID (12 hex digits), WPA2 passphrase
ATHCONN
IF ERRORLEVEL 1 GOTO CONNFAIL
ECHO ATHCONN OK >> C:\BENCH1\BARE.LOG
ECHO Step 10: ATHSTATE - expect connected
ATHSTATE >> C:\BENCH1\BARE.LOG
ECHO Step 11: ATHINIT - install the packet driver on the live link
ATHINIT >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO INITFAIL
ECHO ATHINIT OK >> C:\BENCH1\BARE.LOG
ECHO Step 12: ATHPKT - verify INT 60h ownership and address
ATHPKT >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO PKTFAIL
ECHO ATHPKT OK >> C:\BENCH1\BARE.LOG
ECHO Step 13: PWRCTL THROTTLE 0 - full speed for the game
C:\PMU\PWRCTL.COM THROTTLE 0
ECHO Step 14: HDPMI32I -r - the resident under test (VSBTEST v3.24)
ECHO Its banner must report HDPMI32 now resident.
C:\VSBTEST\HDPMI32I.EXE -r
ECHO HDPMI32I -r loaded >> C:\BENCH1\BARE.LOG
ECHO Step 15: PICCHK read (a) - IRQ11 mask AFTER HDPMI, before DOOM
ECHO PIC read (a) after HDPMI32I: >> C:\BENCH1\BARE.LOG
PICCHK
PICCHK >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO A1SETA
ECHO PIC read (a): IRQ11 UNMASKED >> C:\BENCH1\BARE.LOG
GOTO A1DONEA
:A1SETA
ECHO PIC read (a): IRQ11 MASKED before DOOM - a survives verdict would be hollow >> C:\BENCH1\BARE.LOG
ECHO WARNING: IRQ11 is already MASKED before DOOM. Note it in the report.
:A1DONEA
ECHO Step 16: FNIPXDT - telemetry IPX TSR, .202 to LAZYDOG .148
ECHO The next line must read: FNIPXD: Direct IPX-over-UDP/213 TSR loaded.
C:\ARM_B\FNIPXDT 192.168.2.202 192.168.2.148
ECHO ===== BARE SETUP DONE ===== >> C:\BENCH1\BARE.LOG
ECHO.
ECHO Floor up, HDPMI32I + FNIPXDT resident - nothing else loaded.
ECHO Step 17: DOOM - IPXSETUP launches the game from this batch, so
ECHO the post-exit PIC read (b) cannot be forgotten. Play 25-30 min.
ECHO If it locks, photograph the top-left corner BEFORE powering off.
CD \GAMES\DOOM
IPXSETUP -nodes 2
CD \BENCH1
ECHO ===== DOOM EXITED ===== >> C:\BENCH1\BARE.LOG
ECHO Step 18: PICCHK read (b) - IRQ11 mask AFTER DOOM exit
ECHO PIC read (b) after DOOM exit: >> C:\BENCH1\BARE.LOG
PICCHK
PICCHK >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO A1SETB
ECHO PIC read (b): IRQ11 UNMASKED >> C:\BENCH1\BARE.LOG
GOTO A1DONEB
:A1SETB
ECHO PIC read (b): IRQ11 MASKED - PM32 IRQ11 bypass proven >> C:\BENCH1\BARE.LOG
ECHO NOTE: IRQ11 ended MASKED - ATH5K was on timer polling. See run card.
:A1DONEB
ECHO Step 19: FNIPXDT counters
C:\ARM_B\FNIPXDT
C:\ARM_B\FNIPXDT >> C:\BENCH1\BARE.LOG
ECHO ===== BARE V4 RUN DONE ===== >> C:\BENCH1\BARE.LOG
ECHO.
ECHO Run over. Report: survival or lock time, BOTH PIC lines (BARE.LOG
ECHO or the screen), and the FNIPXDT counter line.
GOTO END
:BADCHK
ECHO STOPPED: Ferric core is resident - wrong boot profile. >> C:\BENCH1\BARE.LOG
ECHO STOPPED: Ferric core is resident - wrong boot profile. Power off fully.
GOTO END
:BADLOAD
ECHO STOPPED: a JLOAD failed - see BARE.LOG. >> C:\BENCH1\BARE.LOG
ECHO STOPPED: a JLOAD failed - see BARE.LOG. Power off fully.
GOTO END
:BADMEM
ECHO STOPPED: ATHMEM arena check nonzero. >> C:\BENCH1\BARE.LOG
ECHO STOPPED: ATHMEM arena check nonzero. Power off fully.
GOTO END
:BADCB
ECHO STOPPED: CBSTART failed. >> C:\BENCH1\BARE.LOG
ECHO STOPPED: CBSTART failed. Power off fully.
GOTO END
:BADPROBE
ECHO STOPPED: ATHPROBE failed. >> C:\BENCH1\BARE.LOG
ECHO STOPPED: ATHPROBE failed. Power off fully.
GOTO END
:CONNFAIL
ECHO ATHCONN FAILED - see its status line >> C:\BENCH1\BARE.LOG
ECHO ATHCONN FAILED. Do NOT retry in this boot.
ECHO Photograph the screen NOW, before powering off: the FULL
ECHO ATHCONN status line (status + stage + start-check or detail)
ECHO and the last AT: checkpoint letter in the top-right corner.
ECHO That line names the failing stage. Then power off fully.
GOTO END
:INITFAIL
ECHO ATHINIT FAILED >> C:\BENCH1\BARE.LOG
ECHO ATHINIT FAILED - see BARE.LOG. Power off fully.
GOTO END
:PKTFAIL
ECHO ATHPKT FAILED >> C:\BENCH1\BARE.LOG
ECHO ATHPKT FAILED - see BARE.LOG. Power off fully.
:END
