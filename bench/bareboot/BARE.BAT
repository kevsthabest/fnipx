@ECHO OFF
REM BARE.BAT - bare-boot DOOM netplay soak setup (Lock #11 discriminator).
REM Run from boot menu option 2 (ATH5K bench). This batch CDs to
REM C:\BENCH1 itself. It loads ONLY the Wi-Fi floor - FRES, CARDBUS,
REM ATH5K - brings the packet driver up, loads FNIPXDT, and STOPS.
REM It does not launch DOOM; that is a separate manual step.
REM No arguments. No authorization gates: running it is the order.
REM v3: the NONCE.BIN refresh step is REMOVED - this is PKT.BAT's
REM proven flow verbatim through ATHCONN. (A bad seed returns
REM status 1 in ATHCONN, never 7, so the seed was not attempt 2's
REM problem; the step is dropped to keep zero deviations.)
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
ECHO Step 14: FNIPXDT - telemetry IPX TSR, .202 to LAZYDOG .148
ECHO The next line must read: FNIPXD: Direct IPX-over-UDP/213 TSR loaded.
C:\ARM_B\FNIPXDT 192.168.2.202 192.168.2.148
ECHO ===== BARE SETUP DONE ===== >> C:\BENCH1\BARE.LOG
ECHO.
ECHO Link up, packet driver live, FNIPXDT resident - nothing else loaded.
ECHO Now run DOOM by hand:
ECHO   CD \GAMES\DOOM
ECHO   IPXSETUP -nodes 2
ECHO Play 25-30 minutes. If it locks, photograph the top-left corner
ECHO of the frozen screen BEFORE powering off.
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
