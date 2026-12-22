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
REM Validity rests on machine evidence: S6ALI.LOG's success
REM text incl. ALIKICK moved=1 (appended into BARE.LOG at
REM block end). DOOM runs its Option 6 sound config; whether
REM music/SFX were audible is corroboration, not the gate.
REM PICCHK reads stay: (a) after the FULL stack loads, before
REM DOOM; (b) after DOOM exits. CORRECTION (2026-12-21):
REM with VSBHDA resident, PICCHK runs in V86 and its A1 read
REM traps to VPIC_Read - it returns VSBHDA's VIRTUAL SHADOW
REM (vpic.Mask[1], snapshotted cold at 8Dh, never updated),
REM NOT the physical PIC (physically 85h/unmasked in every
REM audio run - MIDI playing proves live IRQ 11 service).
REM The reads are shadow-state evidence only; NO verdict
REM may rest on them as physical mask state. The v4 reads
REM (no VSBHDA resident) were physical and stand.
REM FNIPXDT's counters are 16-bit and
REM wrap at 65536 - read them modulo 65536 against the wire
REM (the v4 "tx defect" flag was a wrap misread; withdrawn).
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
REM v5.2 - the pairing fix WORKED (v5.1 run: S6ALI.LOG shows
REM the full success text, ALIKICK moved=1), but the batch
REM stopped inside step 17 AFTER the VSBHDA line, at one of
REM the Option 6 auxiliary gates (VSBHDA errorlevel / GREP
REM moved=1 / ALITRACE) - BARE.LOG cannot separate them,
REM which is the instrumentation gap this version closes.
REM ALILIVE's own GO.BAT (the launcher that qualified this
REM stack) contains NONE of those auxiliaries: no ALITRACE,
REM no GREP check, no S6CHECK /A, no /FLOAD gate. They are
REM Option 6 production-boot health checks, not load steps.
REM v5.2: load steps keep Option 6's hard gates, each named
REM via SET GATE and logged OK to BARE.LOG as it passes;
REM the three auxiliaries become logged advisories that
REM cannot stop the run; on any audio stop, AUDIOFAIL logs
REM the gate name + errorlevel and appends this run's
REM S6ALI.LOG into BARE.LOG before exiting. A successful
REM block end also appends S6ALI.LOG. The stale-log sweep
REM moved to block entry so an appended log is always this
REM run's own.
REM v5.4 - ORDER CHANGE ONLY vs v5.2/v5.1: the audio block
REM now loads BEFORE the Wi-Fi floor (PREPFRES, then audio,
REM then CARDBUS..ATHPKT), reproducing Option 6's global
REM load order for everything that remains. Reason: the
REM pre-route refusal is NONDETERMINISTIC across cold
REM boots (owner-confirmed: every restart is a full
REM shutdown; the warm-carryover suspect is withdrawn).
REM VSBHDA's pinned binary carries 18 named ALINATIVE
REM fail= stages (reserve, bind, route-recheck, idle,
REM baseline, reset, defaults, start, irq-delivery, ...);
REM neither refusal log contained ANY of them - both
REM refusals are the generic pre-route line, i.e. the
REM FIRST admission check: ALIASET's FD0D pre-route was
REM not there when VSBHDA asked. ALIASET's JLOAD gate
REM passing does not mean its registration took. Every
REM historical success of this stack (Option 6 daily,
REM every ALi kit) registers ALIASET on a quiet machine
REM with NO network stack resident; both bare attempts
REM with ATH5K live split 1 success / 1 refusal. The
REM remedy reproduces the quiet-machine arrangement.
REM BAREPM0.BAT still carries the v5.2 order; it only
REM runs behind a lock, when load order is settled.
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
ECHO Step 3: audio complex - enter C:\ALILIVE, stale-log sweep
CD \ALILIVE
IF EXIST S6ALI.LOG DEL S6ALI.LOG
SET GATE=PREFLIGHT
IF NOT EXIST ALIASET.JLM GOTO AUDIOFAIL
IF NOT EXIST C:\VSBTEST\HDPMI32I.EXE GOTO AUDIOFAIL
IF NOT EXIST VSBHDA.EXE GOTO AUDIOFAIL
IF NOT EXIST ALITRACE.COM GOTO AUDIOFAIL
IF NOT EXIST C:\SF2\SC55.SF2 GOTO AUDIOFAIL
ECHO gate PREFLIGHT OK >> C:\BENCH1\BARE.LOG
ECHO Step 4: JLOAD ALIASET.JLM, then QPIEMU.DLL (Option 6 order)
SET GATE=ALIASET
C:\JLOAD.EXE ALIASET.JLM
IF ERRORLEVEL 1 GOTO AUDIOFAIL
ECHO gate ALIASET OK >> C:\BENCH1\BARE.LOG
SET GATE=QPIEMU
C:\JLOAD.EXE QPIEMU.DLL
IF ERRORLEVEL 1 GOTO AUDIOFAIL
ECHO gate QPIEMU OK >> C:\BENCH1\BARE.LOG
ECHO Step 5: HDPMI32I -r (after QPIEMU, as in Option 6) + BLASTER
SET GATE=HDPMI
C:\VSBTEST\HDPMI32I.EXE -r
IF ERRORLEVEL 3 GOTO AUDIOFAIL
ECHO gate HDPMI OK >> C:\BENCH1\BARE.LOG
SET GATE=BLASTER
SET BLASTER=A220 I5 D1 H5 T6 P330
IF NOT "%BLASTER%"=="A220 I5 D1 H5 T6 P330" GOTO AUDIOFAIL
ECHO gate BLASTER OK >> C:\BENCH1\BARE.LOG
ECHO Step 6: VSBHDA native audio - Option 6 flags line, verbatim
ECHO Starting native audio. If it hangs, power off. See C:\ALILIVE\S6ALI.LOG
SET GATE=VSBHDA-MAIN
VSBHDA.EXE /FALITRACE /FALINATIVE /FALIMIDI /FALIVE /P330 /I5 /D1 /H5 /T6 /B2 /PS2048 /F48000 /OPL1 >S6ALI.LOG
IF ERRORLEVEL 1 GOTO AUDIOFAIL
ECHO gate VSBHDA-MAIN OK >> C:\BENCH1\BARE.LOG
SET GATE=VSBHDA-LOG
IF NOT EXIST S6ALI.LOG GOTO AUDIOFAIL
ECHO gate VSBHDA-LOG OK >> C:\BENCH1\BARE.LOG
TYPE S6ALI.LOG
C:\FREEDOS\BIN\GREP.EXE -F " moved=1 " S6ALI.LOG >NUL
IF ERRORLEVEL 1 GOTO MOVED1NO
ECHO advisory MOVED1: found >> C:\BENCH1\BARE.LOG
GOTO MOVED1DONE
:MOVED1NO
ECHO advisory MOVED1: NOT found >> C:\BENCH1\BARE.LOG
:MOVED1DONE
ALITRACE.COM
IF ERRORLEVEL 1 GOTO ALITRNO
ECHO advisory ALITRACE: OK >> C:\BENCH1\BARE.LOG
GOTO ALITRDONE
:ALITRNO
ECHO advisory ALITRACE: FAILED, continuing >> C:\BENCH1\BARE.LOG
:ALITRDONE
ECHO Audio complex loaded >> C:\BENCH1\BARE.LOG
ECHO Step 7: default bank SC55.SF2 + audio IRQ progress check
ECHO Loading default SoundFont bank SC55.SF2...
VSBHDA.EXE /FLOAD:C:\SF2\SC55.SF2
ECHO Default bank step done. If it failed, the built-in bank stays active.
C:\S6TOOLS\S6CHECK.COM /A
IF ERRORLEVEL 1 GOTO S6CHKNO
ECHO advisory S6CHECK-A: OK >> C:\BENCH1\BARE.LOG
GOTO S6CHKDONE
:S6CHKNO
ECHO advisory S6CHECK-A: FAILED, continuing >> C:\BENCH1\BARE.LOG
:S6CHKDONE
CD \BENCH1
ECHO ----- S6ALI.LOG (this run) ----- >> C:\BENCH1\BARE.LOG
TYPE C:\ALILIVE\S6ALI.LOG >> C:\BENCH1\BARE.LOG
ECHO Audio complex resident, back in BENCH1 >> C:\BENCH1\BARE.LOG
ECHO Step 8: JLOAD CARDBUS.JLM
JLOAD CARDBUS.JLM >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO BADLOAD
ECHO Step 9: JLOAD ATH5K.JLM
JLOAD ATH5K.JLM >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO BADLOAD
ECHO All modules loaded >> C:\BENCH1\BARE.LOG
ECHO Step 10: ATHMEM - arena check must be 0
ATHMEM >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO BADMEM
ECHO ATHMEM OK >> C:\BENCH1\BARE.LOG
ECHO Step 11: CBSTART - bridge only
CBSTART >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO BADCB
ECHO CBSTART OK >> C:\BENCH1\BARE.LOG
ECHO Step 12: ATHPROBE - leaves the probe active for ATHCONN
ATHPROBE >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO BADPROBE
ECHO ATHPROBE OK >> C:\BENCH1\BARE.LOG
ECHO Step 13: ATHSTATE - expect probed, no link
ATHSTATE
ECHO Step 14: ATHCONN - interactive first connect (BENCH1 build has
ECHO no /F profile mode; that is the SAWIFI build - do not mix packages)
ECHO FILM THE SCREEN if you can. Watch the TOP-RIGHT corner: the
ECHO AT:A..AT:H checkpoints advance as the connect runs - note the
ECHO last letter you see. Four prompts follow; input does NOT echo:
ECHO   SSID, Channel 1-11, BSSID (12 hex digits), WPA2 passphrase
ATHCONN
IF ERRORLEVEL 1 GOTO CONNFAIL
ECHO ATHCONN OK >> C:\BENCH1\BARE.LOG
ECHO Step 15: ATHSTATE - expect connected
ATHSTATE >> C:\BENCH1\BARE.LOG
ECHO Step 16: ATHINIT - install the packet driver on the live link
ATHINIT >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO INITFAIL
ECHO ATHINIT OK >> C:\BENCH1\BARE.LOG
ECHO Step 17: ATHPKT - verify INT 60h ownership and address
ATHPKT >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO PKTFAIL
ECHO ATHPKT OK >> C:\BENCH1\BARE.LOG
ECHO Step 18: PWRCTL THROTTLE 0 - full speed for the game
C:\PMU\PWRCTL.COM THROTTLE 0
ECHO Step 19: PICCHK read (a) - IRQ11 mask AFTER the full stack, before DOOM
ECHO PIC read (a) after full stack: >> C:\BENCH1\BARE.LOG
PICCHK
PICCHK >> C:\BENCH1\BARE.LOG
IF ERRORLEVEL 1 GOTO A1SETA
ECHO PIC read (a): shadow bit3 CLEAR before DOOM >> C:\BENCH1\BARE.LOG
GOTO A1DONEA
:A1SETA
ECHO PIC read (a): shadow bit3 SET before DOOM - VPIC shadow, NOT the physical PIC >> C:\BENCH1\BARE.LOG
ECHO NOTE: with VSBHDA resident the A1 read is its VPIC shadow
ECHO (cold snapshot 8Dh). It does not report the physical PIC.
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
ECHO PIC read (b): shadow bit3 CLEAR after DOOM >> C:\BENCH1\BARE.LOG
GOTO A1DONEB
:A1SETB
ECHO PIC read (b): shadow bit3 SET after DOOM - VPIC shadow, NOT the physical PIC >> C:\BENCH1\BARE.LOG
ECHO NOTE: IRQ11 ended MASKED. Photograph this screen; see run card.
:A1DONEB
ECHO Step 23: FNIPXDT counters
C:\ARM_B\FNIPXDT
C:\ARM_B\FNIPXDT >> C:\BENCH1\BARE.LOG
ECHO ===== BARE V5 RUN DONE ===== >> C:\BENCH1\BARE.LOG
ECHO.
ECHO Run over. Report: survival or lock time, BOTH PIC lines (BARE.LOG
ECHO or the screen), and the FNIPXDT counter line. Also report
ECHO whether DOOM's music/SFX were audible - corroboration only;
ECHO validity rests on S6ALI.LOG's moved=1 in BARE.LOG above.
GOTO END
:AUDIOFAIL
ECHO AUDIO GATE FAILED: %GATE% errorlevel=%ERRORLEVEL% >> C:\BENCH1\BARE.LOG
IF NOT EXIST C:\ALILIVE\S6ALI.LOG GOTO AFAILNOLOG
ECHO ----- S6ALI.LOG (this run) ----- >> C:\BENCH1\BARE.LOG
TYPE C:\ALILIVE\S6ALI.LOG >> C:\BENCH1\BARE.LOG
:AFAILNOLOG
ECHO STOPPED: audio gate %GATE% failed. BARE.LOG holds the gate name,
ECHO its errorlevel, and this run's S6ALI.LOG. Power off fully.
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
ECHO ATHCONN FAILED errorlevel=%ERRORLEVEL% - see its status line >> C:\BENCH1\BARE.LOG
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
