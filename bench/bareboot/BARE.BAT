@ECHO OFF
REM BARE.BAT - bare-boot DOOM netplay soak setup (Lock #11 discriminator).
REM Run from boot menu option 2 (ATH5K bench). This batch CDs to
REM C:\BENCH1 itself. It loads ONLY the Wi-Fi floor - FRES, CARDBUS,
REM ATH5K - and brings the packet driver up: v3's proven floor.
REM v5 = v4 (bare floor + HDPMI32I) PLUS the Option 6 audio
REM complex: ALIASET.JLM, QPIEMU.DLL, VSBHDA.EXE and the SC55
REM bank, loaded as one block in Option 6's exact internal order
REM (ALIASET, QPIEMU, HDPMI32I -r, BLASTER, VSBHDA, ALITRACE,
REM /FLOAD bank, S6CHECK /A) with Option 6's own load gates.
REM NECXWR, VBE, PMU, FNSTACK and AGENTD remain absent.
REM HDPMI32i was genuinely cleared by v4 (PIC reads A1=85,
REM IRQ11 UNMASKED at both ends). This run splits the audio
REM complex from NECXWR.JLM, the last two suspects.
REM The test is valid only with the ALi DMA engine streaming:
REM DOOM runs with its Option 6 sound config - music and SFX ON.
REM PICCHK reads stay: (a) after the FULL stack loads, before
REM DOOM; (b) after DOOM exits. With VSBHDA holding the PM32
REM INT 73h hook, the A1 state after the run is first-class
REM evidence either way. FNIPXDT tx counter is indicative only
REM under HDPMI (v4 finding) - the wire is truth.
REM v5.1 - ONE change from v5: step 2 loads PREPFRES.JLM
REM (C:\NECX144, Option 6's FRES host) instead of BENCH1's
REM FRES.JLM. Diagnosis of v5's step-17 refusal ("ALINATIVE:
REM pre-routed ALi audio unavailable"): ALIASET's FD0D
REM pre-route registers against the FRES build it is paired
REM with - ALILIVE's own GO.BAT loads the FRES.JLM bundled
REM beside ALIASET (fdfab17b...), and every proven ALi kit
REM pins FRES+ALIASET as a pair. BENCH1's FRES (783ef9be...)
REM hosts the Wi-Fi floor but no audio run ever paired it
REM with ALIASET; the pre-route never registered. PREPFRES
REM is the one FRES host Option 6 proves against BOTH the
REM SAWIFI floor and ALIASET. Order is deliberately NOT
REM changed: if v5.1 refuses identically, order is convicted
REM and v5.2 moves the audio block ahead of the floor.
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
ECHO Step 2: JLOAD PREPFRES.JLM - the dual-qualified FRES host
ECHO (v5 used BENCH1's FRES.JLM; ALIASET's pre-route needs PREPFRES)
C:\JLOAD.EXE C:\NECX144\PREPFRES.JLM >> C:\BENCH1\BARE.LOG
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
ECHO Step 14: audio complex - enter C:\ALILIVE, Option 6 preflights
CD \ALILIVE
IF NOT EXIST ALIASET.JLM GOTO BADAUDIO
IF NOT EXIST C:\VSBTEST\HDPMI32I.EXE GOTO BADAUDIO
IF NOT EXIST VSBHDA.EXE GOTO BADAUDIO
IF NOT EXIST ALITRACE.COM GOTO BADAUDIO
IF NOT EXIST C:\SF2\SC55.SF2 GOTO BADAUDIO
ECHO Step 15: JLOAD ALIASET.JLM, then QPIEMU.DLL (Option 6 order)
C:\JLOAD.EXE ALIASET.JLM
IF ERRORLEVEL 1 GOTO BADAUDIO
C:\JLOAD.EXE QPIEMU.DLL
IF ERRORLEVEL 1 GOTO BADAUDIO
ECHO Step 16: HDPMI32I -r (after QPIEMU, as in Option 6) + BLASTER
C:\VSBTEST\HDPMI32I.EXE -r
IF ERRORLEVEL 3 GOTO BADAUDIO
SET BLASTER=A220 I5 D1 H5 T6 P330
IF NOT "%BLASTER%"=="A220 I5 D1 H5 T6 P330" GOTO BADAUDIO
ECHO Step 17: VSBHDA native audio - Option 6 flags line, verbatim
IF EXIST S6ALI.LOG DEL S6ALI.LOG
IF EXIST S6ALI.LOG GOTO BADAUDIO
ECHO Starting native audio. If it hangs, power off. See C:\ALILIVE\S6ALI.LOG
VSBHDA.EXE /FALITRACE /FALINATIVE /FALIMIDI /FALIVE /P330 /I5 /D1 /H5 /T6 /B2 /PS2048 /F48000 /OPL1 >S6ALI.LOG
IF ERRORLEVEL 1 GOTO BADAUDIO
IF NOT EXIST S6ALI.LOG GOTO BADAUDIO
TYPE S6ALI.LOG
C:\FREEDOS\BIN\GREP.EXE -F " moved=1 " S6ALI.LOG >NUL
IF ERRORLEVEL 1 GOTO BADAUDIO
ALITRACE.COM
IF ERRORLEVEL 1 GOTO BADAUDIO
ECHO Audio complex loaded >> C:\BENCH1\BARE.LOG
ECHO Step 18: default bank SC55.SF2 + audio IRQ progress check
ECHO Loading default SoundFont bank SC55.SF2...
VSBHDA.EXE /FLOAD:C:\SF2\SC55.SF2
ECHO Default bank step done. If it failed, the built-in bank stays active.
C:\S6TOOLS\S6CHECK.COM /A
IF ERRORLEVEL 1 GOTO BADAUDIO
CD \BENCH1
ECHO Audio complex resident, back in BENCH1 >> C:\BENCH1\BARE.LOG
ECHO Step 19: PICCHK read (a) - IRQ11 mask AFTER the full stack, before DOOM
ECHO PIC read (a) after full stack: >> C:\BENCH1\BARE.LOG
PICCHK
PICCHK >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO A1SETA
ECHO PIC read (a): IRQ11 UNMASKED >> C:\BENCH1\BARE.LOG
GOTO A1DONEA
:A1SETA
ECHO PIC read (a): IRQ11 MASKED before DOOM - a survives verdict would be hollow >> C:\BENCH1\BARE.LOG
ECHO WARNING: IRQ11 is already MASKED before DOOM. Note it in the report.
:A1DONEA
ECHO Step 20: FNIPXDT - telemetry IPX TSR, .202 to LAZYDOG .148
ECHO The next line must read: FNIPXD: Direct IPX-over-UDP/213 TSR loaded.
C:\ARM_B\FNIPXDT 192.168.2.202 192.168.2.148
ECHO ===== BARE SETUP DONE ===== >> C:\BENCH1\BARE.LOG
ECHO.
ECHO Full stack up: floor + audio complex + FNIPXDT resident.
ECHO Step 21: DOOM - IPXSETUP launches the game from this batch, so
ECHO the post-exit PIC read (b) cannot be forgotten. Play 25-30 min.
ECHO If it locks, photograph the top-left corner BEFORE powering off.
CD \GAMES\DOOM
IPXSETUP -nodes 2
CD \BENCH1
ECHO ===== DOOM EXITED ===== >> C:\BENCH1\BARE.LOG
ECHO Step 22: PICCHK read (b) - IRQ11 mask AFTER DOOM exit
ECHO PIC read (b) after DOOM exit: >> C:\BENCH1\BARE.LOG
PICCHK
PICCHK >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO A1SETB
ECHO PIC read (b): IRQ11 UNMASKED >> C:\BENCH1\BARE.LOG
GOTO A1DONEB
:A1SETB
ECHO PIC read (b): IRQ11 MASKED - mask state is first-class evidence >> C:\BENCH1\BARE.LOG
ECHO NOTE: IRQ11 ended MASKED. Photograph this screen; see run card.
:A1DONEB
ECHO Step 23: FNIPXDT counters
C:\ARM_B\FNIPXDT
C:\ARM_B\FNIPXDT >> C:\BENCH1\BARE.LOG
ECHO ===== BARE V5 RUN DONE ===== >> C:\BENCH1\BARE.LOG
ECHO.
ECHO Run over. Report: survival or lock time, BOTH PIC lines (BARE.LOG
ECHO or the screen), the FNIPXDT counter line, and whether DOOM's
ECHO music and SFX were audible (the test is void if they were not).
GOTO END
:BADAUDIO
ECHO STOPPED: the audio complex failed a load gate. >> C:\BENCH1\BARE.LOG
ECHO STOPPED: the audio complex failed a load gate - a load finding,
ECHO not a soak verdict. Preserve the screen, power off fully.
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
