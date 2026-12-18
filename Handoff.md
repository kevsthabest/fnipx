# FNIPX — Handoff

Coordination file for everyone working on this project. Claim a step here
before starting it; leave the result here when you stop.

## Current state (2026-12-16)

- Spec locked: FNIPX v0.1 (SPEC.md). Packaging ruled: separate TSR, own
  repo. Acceptance titles ruled: DOOM + Transport Tycoon Deluxe.
- Shim implementation (PLAN Step 2) **unblocked and claimed
  2026-12-16** (Decision: build against the FNSTACK API contract as-is,
  in draft PR #1 of `kevsthabest/fnstack`, `docs/api-contract.md` on
  `agent/codex/phase0`). The contract could still shift before that PR
  merges; FNIPX codes to the draft knowingly. Three silences in the
  contract are carried as Step 2 risks, not blockers: local-port rule
  (the "port 8024 is reserved" line vs. FNIPX choosing its own stable
  port), how the fixed FNSTACK peer is configured to be the IPXNET
  server, and the prototype's two-entry UDP receive FIFO under burst
  traffic.
- **PLAN Step 1 (DOSBox interop audit) — source half DONE 2026-12-16,
  live half pending.** Verified framing is written into SPEC.md as
  Appendix A. Sources read firsthand: DOSBox Staging git
  `59ea9c99286a5e1d54d5a22ab456defba34ed2e0`, `src/hardware/network/`
  (`ipx.h`, `ipx.cpp`, `ipxserver.h`, `ipxserver.cpp`, `net_defs.h`).
  Headline findings:
  - Encapsulation is the raw IPX packet alone in a UDP datagram — no
    tunnel header; the server relays verbatim, routing only on the
    PackedIP (client IPv4 + UDP port, network order) packed into the
    6-byte node fields of the 30-byte big-endian IPX header.
  - Registration = one header-only packet, dest socket 2 + dest node
    host 0 (the server's only two tests; socket 2 is thereby reserved).
    The ack assigns network **0** and node = the client's UDP endpoint
    **as observed by the server** — so FNIPX needs a stable FNSTACK UDP
    source port per session (input to the FNSTACK contract).
  - Broadcast = dest node host `0xFFFFFFFF`, relayed to all registered
    clients except the header-source PackedIP; source fields must be
    overwritten with the assigned address at send time, as DOSBox does.
  - Server table is 16 slots (server host self-connects, leaving 15),
    with **no deregistration, no timeout, and a duplicate-slot hazard on
    re-registration** — FNIPX registers exactly once per session.
  - DOSBox-variant note: the audit target is the vanilla / DOSBox
    Staging UDP lineage. That is the wire FNIPX builds against.
- Sibling repos: `kevsthabest/fnstack`, `kevsthabest/fndrive`.

## Step 2 first build (2026-12-16)

- `src/fnipx.asm` (NASM, single file) → `FNIPX.COM`: **5,317 bytes,
  SHA-256 `965d2653bb666cfa9bcd559ff2f4f9bc8f38afe006432f44ecdb01f6ff4e158d`**
  (current build; the guest-run section below records what changed
  since the first build and why);
  resident portion **4,896 bytes** (306 paragraphs, measured at the
  installer's INT 21h AH=31h call in the test harness).
- Implemented: INT 7Ah functions 0–5, 8, 9, 0Ah, 0Bh, 0Dh, 10h (SPX
  check: not installed), 1Ah, reached via INT 7Ah and via the
  INT 2Fh AX=7A00h far entry; FNSTACK consumer registration + one UDP
  socket with the contract's deferred callback (one nonblocking
  receive, ECB completion + ESR in the callback, nothing else);
  IPXNET registration at load (exactly once; failure exits without
  going resident); send path with source overwrite, loopback and
  broadcast self-delivery; ping interception with the reply deferred
  to the next foreground IPX call, because the callback may not send.
- Tests: `tests/test_fnipx.py`, Unicorn harness with a mock FNSTACK
  playing the IPXNET server — **7 passed**: install + registration
  bytes (A.3), address adoption (network 0, node = observed endpoint),
  open-socket roundtrip/already-open, receive completing a listening
  ECB + ESR, send header patching, broadcast self-delivery, ping
  answered on the next foreground call.
- Not yet evidence: no run against the real FNSTACK.COM (guest or
  hardware), no live DOSBox peer (Step 1's A.8 checks), no game.
  First-build limits are listed in the source header: no AES, shared
  staging buffers are not reentrant against an ESR that itself sends.
- Contract re-checked 2026-12-16 against FNSTACK 0.3k head: no drift
  affecting the shim (same query/register/UDP/callback semantics;
  "local port 8024 is reserved" and the fixed-peer rule unchanged).
  FNSTACK's own guest run has since PASSED in the FNSTACK chat
  (0.3j), and 0.3k fixed the FreeCOM command-tail failure Luna found
  there — direct FNBENCH.COM invocation now works, which the FNIPX
  guest run relies on.
- Guest run prepared: `tools/ipxnet_server.py` (an Appendix A
  IPXNET core, pure `handle_datagram`, + UDP wrapper; 7 core tests
  pass — this sandbox blocks loopback UDP sends, so the wrapper is
  exercised by the guest run itself), `guest/FNTEST.ASM` →
  FNTEST.COM, `guest/host_peer.py` (frame-level ARP/UDP bridge +
  IPXNET core + host client playing the second game), `guest/run.sh`
  and `guest/README.md` (topology, inputs, pass criteria).

## Step 2 guest run — PASS (2026-12-16)

Run with the owner's typed go, in this chat. QEMU/FreeDOS guest
(FerricDOS boot image, Crynwr NE2000 at INT 60h), real FNSTACK
0.3k binary as FNBENCH.COM (SHA-256
`a4916b227bfad9dccee90a05c9ce6bd20277de5de9b9f0ec8e78c112c457611d`,
configured 192.0.2.2 / peer 192.0.2.1), FNIPX.COM 5,317 bytes
(SHA-256 `965d2653bb666cfa9bcd559ff2f4f9bc8f38afe006432f44ecdb01f6ff4e158d`),
FNTEST.COM 1,556 bytes (SHA-256
`fd35bda1c2c0ae9129adff30779ff773d2c2f26533595d70bf9c37ded32afb6a`).
Guest image as run: SHA-256
`8c17582ec274a0169d46634287619476ce4e249a3f3680253f061cd3efc98cb0`.
Full logs: `guest/evidence-2026-12-16/guest.log` and
`guest/evidence-2026-12-16/host_peer.log`.

- Guest: FNIPX registered with the server (address adopted through
  the real stack), then FNTEST — driving IPX only through the far
  entry, as a game does — printed ADDR OK, BCAST OK (host client's
  discovery broadcast received via FNSTACK callback), REPLY OK
  (unicast answer sent), UNICAST OK (host's DONE received), PASS.
- Host: guest registered in slot 1, discovery answered, DONE sent,
  HOSTPEER PASS. Broadcast and unicast relay both directions are
  now proven against the real FNSTACK; the peer was the Appendix A
  core, not DOSBox — the A.8 live checks remain owed.

Three findings from the run, each fixed and regression-tested:

1. **Contract query wording vs implementation.** The contract
   note's "Query: AX=D7FFh" describes the *returned signature*;
   FNSTACK's resident (entry.S, and its own _start probe) takes the
   query as AL=00h and returns AX=D7FFh, BX='NF', CX='TS',
   DX=0100h. FNIPX's probe now matches the implementation. Flagged
   here for the FNSTACK seat: the contract doc should say so.
2. **Foreground consumers must use timed receives to pump the
   stack.** FNIPX's installer first waited with nonblocking polls
   and starved: in the foreground DOS is never idle, so nothing
   services FNSTACK's receive ring into the consumer queue. A timed
   receive (timeout in ticks) makes FNSTACK's own wait loop service
   RX between attempts (its wait.S: "UDP waits also need ARP and
   queued RX progress"). The installer now waits on one 91-tick
   timed receive; callbacks still pass timeout 0, as required.
   Worth a line in the contract for other consumers.
3. **FNIPX far-entry frame bug (ours).** The far entry pushed
   flags before joining the common path, reversing the interrupt
   frame so the exit IRET landed in low memory; FNTEST's first
   far call died silently in the guest. The far entry now shares
   the interrupt entry exactly (callers PUSHF + CALL FAR, the
   documented IPX convention), FNTEST calls it that way, and
   `test_far_entry_call_like_a_game` covers the path the INT-only
   tests could not see. 15 tests green after the fixes.

## Do not redo / do not re-derive

- IPXNET is a client-server relay (DOSBox STARTSERVER, UDP 213) with a
  registration handshake — not raw LAN broadcast. Settled; do not re-open.
- FNIPX owns no IP code; all UDP goes through FNSTACK's upcall model.
- DOSBox source + a live instance are the normative reference for the wire
  format — verify, don't paraphrase.

## Claim log

| Date | Who | Step claimed | Branch | State |
|---|---|---|---|---|
| 2026-12-16 | FNIPX seat | PLAN Step 1 — DOSBox interop audit (source verification; live-instance check pending) | agent/fnipx/step1-interop-audit | in progress — source audit done (SPEC Appendix A); A.8 live checks 1, 3, 4 PASSED/CONFIRMED 2026-12-16 against DOSBox 0.74 (below); check 2 rides with Step 3 |

## A.8 live checks against a real DOSBox peer (2026-12-16)

Peer: DOSBox 0.74 (the eXoDOS build) on the host PC — a server
instance running `IPXNET STARTSERVER 213` and a client instance
connected to it, both with `ipx=true`. The Python relay is stopped;
DOSBox owns UDP 213.

- **Check 1 — registration: PASSED.** FNIPX (fixed build,
  `85d954b6…`) registered from the DynaBook (Option 6, FNSTACK
  resident, `fnipx.com 192.168.2.148`). The server's `IPXNET STATUS`
  (photo from the owner) reads: Server ACTIVE; Client CONNECTED
  (server at 127.0.0.1 port 213); active connections
  `127.0.0.1 from port 55675`, `127.0.0.1 from port 55676`
  (the server's self-connection and the client instance), and
  `192.168.2.60 from port 8025` — the DynaBook, tracked by its
  observed endpoint exactly as A.3/A.4 describe. This STATUS
  listing is also check 4's "before" evidence: the DynaBook holds
  exactly one connection entry.
- **Check 4 — re-registration: CONFIRMED (the hazard is real).**
  After a DynaBook reboot and a fresh `fnipx.com 192.168.2.148`
  from the same endpoint, the server's `IPXNET STATUS` listed
  `192.168.2.60 from port 8025` **twice** (photo from the owner):
  the live server allocated a second slot rather than matching the
  existing one, and the stale slot persists until the server stops
  (A.5, now live-confirmed in SPEC). FNIPX's register-exactly-once
  rule is load-bearing; repeated installs against one long-lived
  server consume its 16 slots permanently.
- **Check 3 — ping: open, with the run condition identified.** The
  ping visible in the same photo (from the server window) shows a
  reply from 127.0.0.1 only. FNIPX sends its ping reply from
  foreground IPX dispatch (the reply is queued by the receive
  callback; `service_ping` runs on the next dispatch), so a
  DynaBook idling at a bare DOS prompt does not answer until a
  program makes IPX calls. Fair run: FNTEST on the DynaBook (its
  wait loop calls IPX relinquish every pass, which services the
  reply), then `IPXNET PING` from either DOSBox window.
- **Check 3 — ping: PASSED.** With FNTEST running on the DynaBook
  (staged via AGENTD for this run; its relinquish loop pumps
  FNIPX's foreground dispatch), `IPXNET PING` from the DOSBox
  server window was answered by the DynaBook (photo from the
  owner): `Response from 192.168.2.60, port 8025 time=27ms` and a
  second at `time=81ms`, alongside the local 127.0.0.1 response.
  The double response corroborates check 4: the server holds two
  registrations for the endpoint, so the broadcast ping is
  delivered twice and FNIPX answers each copy.
- Remaining: check 2 (broadcast discovery between two DOSBox
  clients, FNIPX observing) rides with the Step 3 DOOM session,
  whose IPXSETUP game search is the real broadcast traffic on
  socket 0x869B.
| 2026-12-16 | FNIPX seat | PLAN Step 2 — shim implementation against the FNSTACK API contract (draft PR #1, as-is) | agent/fnipx/step2-shim | in progress — first build + emulator tests done; guest run against the real FNSTACK PASSED 2026-12-16 (below); Step 1 live checks (A.8, real DOSBox peer) still owed |
| 2026-12-16 | FNIPX seat | Hardware findings fix — Finding 1 (install-failure cleanup leak) + Finding 2 (registration wait budget on the real link), patch authored by Neon, reviewed and verified by this seat | agent/fnipx/hw-findings-fix | built + emulator-verified (below); hardware retest PASSED 2026-12-16 (below) |
| 2026-12-16 | FNIPX seat | PLAN Step 3 — first light: two-player DOOM, DynaBook + DOSBox client on the live STARTSERVER | agent/fnipx/hw-findings-fix | in progress — prep done (below); first run hung in IPXSETUP, root cause found (below) |
| 2026-12-16 | FNIPX seat | IPXSETUP hang fix — split the far-call entry (RETF) from the INT 7Ah entry (IRET); FNTEST and harness to the real plain-call convention | agent/fnipx/ipxsetup-frame-fix | built + emulator-verified (below); hardware retest owed |

## IPXSETUP hang fix (2026-12-16)

- The two entries now share the register-frame body through a
  macro and differ only in the exit: `int7a_handler` ends in
  IRET, `ipx_entry_far` in RETF. All dispatch frame offsets are
  unchanged (the body is byte-for-byte the old common path).
- `do_listen` returns AL=0 on success and AL=FEh when the table
  is full, instead of leaving the caller's AL standing.
- FNTEST calls the far entry plainly now (the five PUSHFs are
  gone; FNTEST.COM shrank by exactly those 5 bytes), and the
  harness has `test_far_entry_plain_call_like_ipxsetup`: it
  fetches the entry via INT 2Fh, replays IPXSETUP's init
  (OpenSocket, GetLocalAddress, Listen) as plain far calls, and
  asserts SP and FLAGS integrity across each return. It fails
  against the pre-fix binary at the SP assertion and passes now.
- Builds: FNIPX.COM 5,545 bytes, SHA-256
  `eab3ba6cb40e5ff759da904fb2e71be822b82d6244786eb87eefc305bcc2723c`;
  FNTEST.COM 1,551 bytes, SHA-256
  `a65e8457f9e8702c5dc478006be7542258a3a3ca029d627af9b86d688a36e839`.
  Full suite 19 green. Hardware retest (IPXSETUP on the DynaBook
  reaching its node search and finding the DOSBox player) is the
  proof still owed — emulator green is a smoke result for a bug
  that only real consumers triggered.
- Staged 2026-12-16 (owner's go): both binaries PUT to
  `C:\FNTEST` via AGENTD and hash-verified on the DynaBook —
  FNIPX.COM `eab3ba6c…`, FNTEST.COM `a65e8457…`. These overwrite
  the hw-findings-fix FNIPX.COM and the PUSHF-era FNTEST.COM.
- **Hardware retest 2026-12-16 ~21:21: the hang is dead.**
  IPXSETUP passed the vector line and reached LookForNodes —
  "DOOM Network Play / Looking for 2 players... / Searching..."
  on the DynaBook screen, Player 1 (itself) found. Player 2 was
  not found, and IPXSETUP printed `SendPacket: 0xa1` once. The
  0xa1 is a second AL-contract bug of the same family as the
  listen one: `do_send_packet` never wrote the saved frame's AL
  on any path, so a successful send returned IPXSETUP's own
  leftover AL (the ECB completed 0 — the send itself worked, and
  the printfs-and-continues search kept going). Fixed: AL is now
  0 on success, FEh/FDh on the failure paths, matching the ECB
  completion codes. New harness regression
  (`test_send_returns_zero_al_like_ipxsetup_expects`) reproduces
  the 0xa1 return against the pre-fix binary. Also probed: a
  second IPXSETUP run in the same boot exited instantly — the
  socket lifecycle is NOT the cause (harness test: open, close,
  reopen all succeed), so that behaviour sits on IPXSETUP's side
  of the line; a full-screen photo after such an exit is the
  evidence that would name it. Rebuilt FNIPX.COM 5,553 bytes,
  SHA-256 `49600fb8f58ddc6ee56f456daa2238eee17e068c0cc1e36353e56d708278484c`,
  suite 21 green; staged to `C:\FNTEST` via AGENTD and
  hash-verified (MATCH) once AGENTD was back up.
  Still open: why Player 2 was not found — needs a run with both
  ends confirmed searching simultaneously before the receive
  path is indicted.

## Second lock — shared send/delivery state (2026-12-16)

Retest with both ends searching: IPXSETUP reached "Looking for
2 players" and hard-locked again, but Ctrl-Alt-Del still worked
— a spin with interrupts live, not the frame bug. Root cause,
isolated in the harness without any re-entrancy: **deliver_packet
and do_send_packet shared the work_ecb_*/work_len scratch.** A
broadcast send with a listener posted (DOOM's exact posture: 9
listeners + broadcast look packets) self-delivers through
deliver_packet, which overwrote the send's ECB pointer — so the
completion landed on the listen ECB and the send ECB's InUse
never cleared. IPXSETUP's SendPacket spins on that byte with no
keyboard check inside: the lock. The same clobber was available
to the FNSTACK callback landing mid-send. This also reframes
the 21:21 run: its "Searching..." was very likely this same
spin behind the painted dialog from the first broadcast send —
the SendPacket AL bug was real but the search was never healthy.
Fix: delivery has private scratch (deliv_ecb_*, deliv_pkt,
deliv_len, deliv_src_off); the send path's state is its own.
Regressions: test_broadcast_self_delivery now asserts the SEND
ECB completes too (it previously checked only the listener —
the seam the bug lived in), and a new interleave test stops a
send at the FNSTACK transmit call, delivers an inbound packet
through the callback, resumes, and requires both ECBs correct.
Both fail on the pre-fix binary (InUse stuck at FFh), pass now.
FNIPX.COM 5,559 bytes, SHA-256
`66d4f1aa0381dc595d42218ba3b322de457ebecb4ce5b83da6b69641d6ca0b04`;
suite 22 green. Staging waits on AGENTD (down during the test
boot).

## Pre-retest contract audit (2026-12-16, at the owner's request)

The whole DOS-facing surface was re-audited against the DOSBox
source (the SPEC §4 normative reference, dispatch + constants,
pinned 59ea9c9) before the next hardware run. Found and fixed:

- **Cancel was on the wrong function number.** DOSBox and the
  classic table put cancel at BX=0006; BX=0005/0007 are the AES
  schedule functions. FNIPX cancelled on 5 and refused 6. DOOM
  uses neither, which is why it shipped; a title that cancels
  (TTDX may) would have hung. Cancel now lives on 6.
- **Listen on an unopened socket** was posted; DOSBox refuses
  it (AL=FFh, ECB completion FFh). Now refused the same way.
- **CX returns**: get local target now returns CX=1, packet
  size / max packet size return CX=0 (DOSBox values); all three
  once left the caller's CX standing.
- **Send failure AL** is FFh (DOSBox); the ECB completion keeps
  the specific FEh/FDh code.
- **Dynamic socket allocation** walks up from 4002h past in-use
  numbers (DOSBox); a second dynamic open once failed FFh.
- **Request-block race**: the FNSTACK callback could rebuild
  the shared request block under an in-flight foreground send.
  The callback now defers while a foreground call owns the
  block — and while socket/listen table mutations run, which
  delivery also scans. Deferred packets stay queued in FNSTACK
  and are picked up on its next service pass.

Six new tests, all failing on the pre-audit binary and passing
now; suite 28 green. FNIPX.COM 5,728 bytes, SHA-256
`30934175eddaaf5387f7bcf6343a07976628a53e86a06afa7ddcead65ba00dfa`.
Staged to the DynaBook at C:\FNTEST\FNIPX.COM via AGENTD the
same evening, hash-verified MATCH; ready for the joint-search
retest whenever the owner is.

**Amendment proposed (needs the owner's ruling): AES.**
Functions 5/7 (schedule IPX/special event) currently report
FFh. DOSBox implements them (ECB completes after AX BIOS ticks,
in-use FDh). No target title is proven to need AES yet — DOOM
does not call them. Proposal: leave unimplemented unless TTDX
or another title proves the need, mirroring SPEC §5's SPX
posture; if a title does, a small due-tick table serviced from
foreground dispatch is the shape.

**Amendment approved and implemented (2026-12-16, owner's
ruling in chat).** AES is in, in exactly the proposed shape:
functions 5/7 schedule into a 16-entry due-tick table, serviced
at every foreground dispatch (alongside the ping flush);
in-use FDh while pending, completion 0 + ESR on firing, and
function 6 cancels AES events as well as listeners, as DOSBox
does. Rescheduling the same ECB replaces its due tick. The
same session found one more bug of the audit family:
service_ping ran at dispatch entry without preserving SI, so
a send issued while a ping reply was queued gathered its
fragments from the FNSTACK request block instead of the game's
ECB — it now preserves every register, as a dispatch-entry
service must. Four new tests (AES fire/ESR, special-event +
cancel, reschedule, ping-clobber), all failing on the pre-AES
binary; suite 32 green. FNIPX.COM 6,129 bytes, SHA-256
`6b2044e5d5db1b2ce2ba36a918fce1ad8fd7922eaee5c0e10928d9a92bf3e31b`.
Note: the resident size grew (~0.5 KB of code + tables), so
the SPEC §6 combined S6CHECK /M reading (602 KiB) should be
refreshed with this build at the next hardware session.
Staged to C:\FNTEST\FNIPX.COM via AGENTD the same evening,
hash-verified MATCH.

Still unexplained: the 21:21 second-run instant exit to the
prompt (socket-reopen path verified clean in the harness). If
it recurs, a full-screen photo showing any line above the
prompt is the evidence that would name it.

## Step 3 first light — DOOM connected (2026-12-16 23:45)

DOOM launched and connected on both ends (DynaBook + DOSBox on
the PC) with the AES build — **Step 3's connection milestone is
met, and A.8 check 2 (broadcast discovery between the ends) is
closed by the same session**: IPXSETUP's node search reached
the other end through the relay and the game started. The
combined S6CHECK /M reading with the AES build is still
602 KiB (owner-measured after the session), so the §6 memory
evidence stands unchanged.

But it was, in the owner's words, holy-goodness laggy on BOTH
screens. DOOM is lockstep, so one slow side sets both screens'
frame rate; the slow side is the DynaBook's receive path.
FNSTACK's callback cadence is the ~18 Hz BIOS tick and the
stack's UDP queue is 2 deep, while DOOM eats 35 packets a
second — callback-only delivery quantizes arrivals to ~55 ms
steps and drops the overflow into DOOM's resend stalls. Raw
Wi-Fi latency is a contributor, not the main term.

Fix (same evening): foreground IPX calls now drain the queue
too (service_rx at dispatch entry, bounded at 4 packets per
call). DOOM polls constantly, so delivery tracks the game's
own call rate; the callback still covers call-free stretches.
The first cut of the drain carried its own bug — the loop
counter lived in CX, which udp_recv_rx loads with the FNSTACK
handle — caught by its own test before it reached hardware;
the counter now rides the stack. One new test (foreground
pumping, incl. the bound), failing on the AES build and
passing now; the two mid-send interleave tests were
re-sequenced so the peer packet arrives inside the transmit
window rather than being drained at the send call's entry.
Suite 33 green. FNIPX.COM 6,182 bytes, SHA-256
`ad3de804053ee0a65072ec1ea7b31818c45d61b2566cb1efef69f351eb828457`.

**Open: a fresh-boot freeze (2026-12-16 23:49).** From a fresh
boot on the AES build, the device froze and had to be
restarted. Where in the sequence it froze (FNIPX load,
IPXSETUP search, in-game) and whether Ctrl-Alt-Del answered
are not yet known — asked. Not enough to indict a component;
the same build connected and played an hour earlier.

The service_rx build above was staged to C:\FNTEST\FNIPX.COM
via AGENTD on 2026-12-16 23:55, hash-verified MATCH
(`ad3de804…`). The next session is the lag A/B: same DOOM
session shape as the 23:45 run, judged by feel on both
screens.

## Lag A/B result + a second freeze (2026-12-16 23:57)

The A/B ran: DOOM connected, played a few moments, FPS "a tad
better but still not great" — then froze again, and this time
**Ctrl-Alt-Del did not answer**; the device was restarted.
So the drain was one term of the lag, not the whole of it
(what remains is consistent with the link's measured 27–81 ms
round trips, which lockstep DOOM wears directly), and the
freeze is now twice-reproduced in connected play on two
different builds — a hard wedge with interrupts dead, not a
packet-logic stall (the 21:51 spin left CAD alive; this does
not).

One real FNIPX race was found and fixed offline the same
night: the busy flag dropped when the receive call returned,
but delivery still reads the packet out of the shared
rx_buffer — a timer callback landing in that window received
the next packet into the same buffer, so the foreground
delivery copied the wrong packet onward (and both contexts
raced the listen table). The flag is now a nesting count held
across receive + delivery by both the drain and the callback.
In the same pass, sends now fail fast when entered with
interrupts off (an ESR calling send): the timed ARP retry can
never make progress there — no tick advance, no ARP service —
so it makes one attempt instead of burning its whole budget
with interrupts dead. Two new tests, both canary-verified
failing on the A/B build; suite 35 green. FNIPX.COM 6,189
bytes, SHA-256
`fbce8f2629fa93093f241e7a76a26452191a00fc5effea558cb29a02ea659906`.
Staged to C:\FNTEST\FNIPX.COM via AGENTD the same night,
hash-verified MATCH.

The freeze itself is **not** indicted to FNIPX by this: the
race corrupts packets (stalls, desync), it does not wedge the
CPU with interrupts off. Remaining suspects for the hard
freeze are the interrupt-context layers FNIPX sits on —
FNSTACK's callback machinery under sustained game load, and
Option 6's audio ISR, which has frozen DOOM on this machine
before (the THROTTLE saga). Isolation proposal for the next
hardware session, one control run: the same DOOM session with
sound off (or a bench boot without the audio stack). If it
survives, the wedge is the audio interaction; if it still
freezes, attention moves to the FNSTACK callback path with
FNIPX as its first real consumer.

**Control run result (2026-12-17 00:05): froze again, with
sound turned off** — on the race-fix build (`fbce8f26…`). The
audio ISR is therefore largely cleared (caveat: "sound off"
was the game's setting; whether the resident audio stack was
loaded in that boot is unrecorded). The owner was playing
from the LAZYDOG (DOSBox) side when it froze; which end
actually wedged is unconfirmed — a DynaBook-side wedge and a
DOSBox-side stall present identically from the PC seat in
lockstep play. Next diagnostic step is an outside review:
the owner is handing the repos and this issue description to
Neon (2026-12-17).

## Outside audit — five interrupt-context fixes (2026-12-17)

Neon audited fnipx and fnstack line-by-line and returned a
patch; Luna re-verified every finding firsthand against the
source before the owner approved applying it. All five were
real:

1. **Send-path deliveries were unshielded** (the primary
   freeze suspect): do_send_packet's loopback and broadcast
   self-deliveries ran deliver_packet with the busy count at
   0 and interrupts on, so a timer callback could enter
   deliver_packet concurrently — shared delivery scratch and
   listen table, with a double removal able to underflow
   listen_count to 0xFFFF and send the next ESR call through
   garbage with interrupts off. Both calls now hold the count.
2. **The busy check-then-increment was not atomic** in
   service_rx or the callback (one-instruction preemption
   window at game call rates). Both now acquire under
   pushf/cli … popf.
3. **No CLD anywhere, and the callback did not preserve
   FLAGS** across its RETF (an FNSTACK contract term).
   Dispatch and the callback now pushf/cld … popf. (One
   correction to the audit's prose: call_esr already
   preserved flags around the ESR call itself; the exposure
   was at the dispatch/callback level, which is what the
   patch fixes.)
4. **IF=0 sends still passed RQ_TIMEOUT=18**, so FNSTACK's
   timed wait ran inside ESR context despite the iteration
   cap. Timeout is now 0 on that path and the DOS-idle call
   is skipped.
5. **Foreground services ran on every dispatch**, including
   ESR-reentrant (IF=0) and busy-held entries — the ping
   service could send on the shared request block mid-send,
   and AES could call ESRs recursively. All three services
   are now gated on IF=1 and count == 0.

The audit also cleared FNSTACK's own stack/busy machinery
(Neon's finding, recorded as such). Patch verified: applies
cleanly, Luna's rebuild is byte-identical to the audited
archive's binary, and the suite is 39 green (35 + 4 new
regression tests: DF=1 entry, callback FLAGS/DF, IF=0
timeout 0, busy held during broadcast self-delivery).
FNIPX.COM 6,252 bytes, SHA-256
`b00afddfeae1858138429482706a6b70501a314dbed0c6acd93922cec7213a92`.
Applied and pushed at the owner's go (2026-12-17 00:21) and
staged to C:\FNTEST\FNIPX.COM via AGENTD, hash-verified
MATCH. If a freeze still reproduces on this build, the
audit's proposed next isolation is to disable FNSTACK's
INT 1Ch hook temporarily and run on the foreground drain
alone.

**Fourth freeze — but the signature changed (2026-12-17
00:26).** On the audit-fix build the session froze again,
**but the music kept playing**. DOOM's music is sequenced
from the timer interrupt, so on whichever machine that music
was playing, the interrupt system and the music driver were
still running — this freeze is a *starvation stall* (the
game blocked in lockstep waiting for packets that stopped
arriving), not the interrupts-dead CPU wedge the audit fixes
targeted. Two readings, both live: the audit cured the wedge
and unmasked a second, independent stall bug; or some
earlier "CAD-dead" reports were this same stall seen from
the other seat. Unconfirmed: which machine's music it was,
and whether the DynaBook's own keyboard answered at all this
time — asked. Stall-class suspects, none yet evidenced: a
listen ECB lost without completion (DOOM's receive pool
drains to zero), a send ECB that never completes (the send
form of the 21:51 IPXSETUP lock), or a packet stranded where
neither the callback nor the drain will ever fetch it.

**The owner's answers (2026-12-17 00:28) sharpen it
further.** The music was the **DynaBook's**. On the DOSBox
side he could **exit the game normally** — that end was
alive, stalled in lockstep waiting for a peer that had
stopped answering. On the DynaBook: **blank screen,
Ctrl-Alt-Del dead, music still playing**. That combination
is the classic DOS signature of the *program* dying, not
the machine: DOOM's timer-driven music ISR keeps sequencing
the loaded song after the main program is gone (its vector
was never restored), DOOM's hooked keyboard ISR keeps
swallowing keys including CAD, and the display is left
blanked. Reframed: **DOOM itself dies on the DynaBook
minutes into netplay**, and the healthy peer stalls waiting
for it. Luna re-read the three FNIPX hot paths against this
(deliver_packet's fragment copy, do_listen, do_send_packet's
gather): the copy is clamped per-fragment and by packet
length, the gather refuses oversize packets — no overwrite
of game memory found there. The dimension the harness
structurally cannot model is that DOOM is a protected-mode
DOS4GW program: every FNIPX interaction on hardware is
reflected through the extender, including FNSTACK's timer
callback into FNIPX's delivery — the only FNIPX code that
runs in interrupt context.

Diagnostic built for exactly that split (2026-12-17):
**FNIPXNC.COM** — the same source assembled with
`-DDIAG_NOCB`, which opens the UDP socket with a zero
callback (the contract's synchronous mode), so packets move
only on foreground receives and the INT 1Ch delivery path is
never armed. 6,254 bytes, SHA-256
`078dd1a00b4273f013183d29ce6dfe2e216da093992f580eefa500f5ab4ad7fc`;
the default build is byte-unchanged (`b00afddf…`) and the
suite stays 39 green. FNIPXNC.COM is staged alongside the
normal build at C:\FNTEST\FNIPXNC.COM via AGENTD,
hash-verified MATCH; a session uses it by loading
`fnipxnc 192.168.2.148` instead of `fnipx …`. Reading the
run: netplay survives on
FNIPXNC → the wedge lives in the interrupt-context delivery
path; DOOM still dies → the callback path is exonerated and
the hunt moves to the foreground/extender seam or the
environment. A second queued control: single-player DOOM on
the same boot with FNSTACK+FNIPX resident but no session —
if that dies too, packet logic is exonerated wholesale.

## Outside diagnosis #2 (2026-12-17) — and a flaw in FNIPXNC

Neon's blind diagnosis (owner-commissioned; full text in the
FNIPX chat) names a primary root cause: **DOS/4GW real-mode
reflection / stack-nesting corruption**, triggered by
FNSTACK's INT 1Ch deferred service running poll + the
consumer callback with interrupts re-enabled, nested inside
DOS/4GW-reflected foreground IPX calls, until a multi-level
coincidence corrupts the extender's mode-switch stack and
DOOM's foreground thread dies (peer stalls; DMX's
protected-mode timer handler keeps the music playing;
DOOM's unchained keyboard hook keeps CAD dead regardless of
IF). Ranked alternatives: (1) foreground TX / ATHPKT +
540-tick ARP re-resolution under DOS/4GW, (2) real-mode
stack depth on the foreground path alone, (3) non-network
Option 6 instability. Luna verified the diagnosis's
code-level premises firsthand in the fnstack phase0 tree
(view-only) and in fnipx.asm:

- wait.S tick: chains immediately when `busy != 0` **or
  `callback == 0`** — with no callback registered, INT 1Ch
  never polls.
- entry.S `service:`/`switch:`: every private-service entry
  (tick F3, idle/wait pumps and direct calls F2) switches to
  FNSTACK's private stack and executes **STI** for the whole
  service — poll, notify, and the consumer's far callback
  all run with IF=1 inside the timer hook.
- udp.S dequeue (AL=13h): reads only the promoted queue; a
  timeout-0 receive **never polls**. entry.S transmit path
  carries the comment "A transmit call never retires an
  unrelated RX frame." Promotion (rx ring → queue) happens
  only inside poll, reached from the tick, from INT 28h
  idle, or from wait_check's would-block loop on timed calls.
- notify far-calls the consumer callback when the queue is
  non-empty; FNIPX's callback issues a nested INT 2Fh
  receive and runs deliver_packet from that context.

**Consequence — FNIPXNC as staged cannot sustain gameplay,
do not run it as a netplay test.** With callback == 0 the
tick never polls, FNIPX's resident receives are all
timeout-0 (which never poll), DOOM issues no DOS-idle calls
in play, and sends succeed first-try (no timed-wait pump) —
incoming packets would sit un-promoted in FNSTACK's receive
ring while the game starves. It would register and possibly
survive the node search (DOS-idle pumps), then stall in-game
for a boring reason that discriminates nothing. Neon's
diagnosis caught this before it cost a boot; the seat's
"synchronous mode" assumption was wrong about how FNSTACK
promotes received frames.

**Sharper plan (Neon's, endorsed by the seat):**
- **Test A-fixed**: the no-callback build PLUS a foreground
  INT 2Fh AX=D7F2h poll pump inside service_rx (after the
  busy count is acquired, so a notify-triggered callback in
  the normal build would still defer), before the timeout-0
  drain. D7F2 is FNSTACK's own private service entry — the
  same pump its wait/idle paths use; consumer use of it is
  a contract question for the FNSTACK seat if this shape
  ever ships, legitimate for a diagnostic. Survives 15+ min
  → the INT 1Ch deferred path is convicted and the TX
  alternative falsified; dies the same way → INT 1Ch and
  the callback are exonerated, foreground TX/ARP/stack
  alternatives promoted.
- **Test A2** (only if A-fixed survives): a RETF-only
  callback — splits FNSTACK's tick/switch/STI/poll from
  FNIPX's callback body.
- **Test C** (only if A-fixed dies): drop INT 28h from
  udp_send_tx in favour of the D7F2 pump.
- **Test B** (single-player control) stands as written,
  with the caveat that the armed INT 1Ch hook still polls
  18.2×/s in single-player, and a 10–15 min run is needed
  to outlast the netplay time-to-death.

Also corrected by the diagnosis, and the seat accepts both:
CAD-dead never implied IF=0 (DOOM's keyboard hook does not
chain, so CAD is dead in any DOOM wedge), and the music
proves the timer path alive, not merely "interrupts on".
Neon's fnstack line numbers drift ~180 lines from this
checkout; every substance claim checked matched.

**Test A-fixed built and staged (2026-12-17 01:32, owner's
go): FNIPXNP.COM** — the source assembled with
`-DDIAG_NOCB -DDIAG_PUMP`. The pump is one bare
`INT 2Fh AX=D7F2h` at the head of service_rx's drain, after
the busy count is acquired; the default build is
byte-unchanged (`b00afddf…`), FNIPXNC rebuilt byte-identical
(`078dd1a0…`), and the suite stays 39 green (the diagnostic
paths are assemble-time only and carry no harness coverage —
the shipped build remains the tested artifact). FNIPXNP.COM
6,259 bytes, SHA-256
`b0866471d536338f05d54f625693349b3d08f4dd2659deb6e672bccdd3e24023`,
staged at C:\FNTEST\FNIPXNP.COM via AGENTD, hash-verified
MATCH. A session uses it by loading
`fnipxnp 192.168.2.148` instead of `fnipx …`, same
IPXSETUP flow, and the run should be given **15+ minutes**
of netplay (past every previous time-to-death, covering
30+ ARP cycles). Readings: survives → the INT 1Ch deferred
path (tick/switch/STI/poll/notify/callback) is convicted
and the foreground-TX alternative is falsified; dies with
the same signature → that whole path is exonerated and the
foreground TX / ARP / INT 28h / stack-depth alternatives
take over (Tests C and B queue behind it).

## Freeze #5, with wire capture (2026-12-18, FNDRIVE Stage C)

Reproduced during the FNDRIVE seat's Stage C coexistence
run (owner at the machine; evidence relayed by that seat
and cross-checked against the owner's console reports in
its chat). Setup: fresh Option 6 boot; configured FNUBENCH
(timeout-audit FNSTACK b80dea3) + promoted FNDRIVE.COM
resident but **not** in the data path (DOOM ran from local
C:\GAMES\DOOM); timeout-audit FNIPX.COM `21641dd3` — the
**callback-armed** build, so this run does not bear on the
A-fixed hypothesis either way.

- **Registration control — PASSED, and a lesson.** The
  first registration attempt failed with "No registration
  reply"; the UDP-213 capture showed the single 30-byte
  registration packet arriving at LAZYDOG (00:56:25.615,
  192.168.2.60:8025 → 192.168.2.148:213) and DOSBox never
  replying at all — the Dec-16 IPXNET server instance was
  stale (both DOSBox processes later found exited). A fresh
  server (pid 54564) answered immediately and FNIPX
  registered. Single-shot registration cannot distinguish a
  dead server from a client defect: check the server before
  suspecting the client. Two registration failures must not
  be conflated: in this Stage C session the
  failed-then-passed attempt was the audit FNIPX.COM's.
  Separately, on 2026-12-17 the audit **FNIPXNP.COM**
  (`980ed61f` — this seat's A-fixed defines rebuilt with
  Codex's timeout/safety-audit changes, staged over this
  seat's `b0866471`, which survives on the machine as
  FNIPXNP.BAK) failed to register on hardware, cause
  unproven at the time. No capture exists of that attempt,
  but the Stage C capture shifts the standing explanation
  to the same stale server — same server, same single-shot
  registration, and the plain audit build registered the
  moment the server was fresh. Test A-fixed's netplay run
  is still owed, against a verified-live server, and any
  run must record which NP binary it used: the name on the
  machine currently holds the audit build, not this seat's.
- **Memory**: S6CHECK /M with FNUPPER + FNDRIVE + FNIPX
  resident: **596 KiB** conventional free.
- **The freeze**: DOOM connected, loaded, played briefly,
  froze. Pktmon capture on LAZYDOG (deduped): session
  traffic 01:02:24.124–01:04:47.567; the DynaBook's **last
  packet at 01:03:51.788** (~88 s into the session), then
  silence from the DynaBook while DOSBox kept sending
  54-byte packets until the capture stopped ~56 s later.
  Console: Esc on the laptop produced a **grid-pattern
  screen**, CAD dead; DOSBox stayed responsive (Esc exited
  cleanly). Same signature as run 5 (2026-12-17 00:26) —
  the DynaBook side dies first and stops transmitting
  entirely while the peer keeps sending, which fits the
  "DOOM's foreground thread died" reading over a
  receive-side stall. The grid-pattern response to Esc is
  a new detail, recorded verbatim; interpretation open.
  Capture file: `C:\Users\kevst\fndrive-hw\capture213.pcapng`
  on LAZYDOG (2,012,408 bytes, last written 01:04:49;
  verified present by this seat — the 01:02–01:04 session
  is its tail; an earlier segment holds the failed
  registration against the stale server).

## Test A-fixed attempt (2026-12-18 17:01) — starved at the handshake

Run by the owner under the FNDRIVE seat's setup, mirroring
freeze #5: fresh Option 6 boot, FNUBENCH (**window-fix**
FNSTACK build) + FNDRIVE resident, **audit FNIPXNP.COM
`980ed61f`**, DOOM from local C:\GAMES\DOOM, fresh DOSBox
server (pid 53648) + client, UDP-213 capture on LAZYDOG
(the capture file now holds this run whole,
17:01:14–17:03:39; 2,009,240 bytes, verified by this seat).

- **NP registered cleanly** against the fresh server — the
  second confirmation that the Dec-17 NP registration
  failure was the stale server. That question is closed.
- **The connect handshake then starved.** The DynaBook sat
  at "Listening for network start info", DOSBox at "Sending
  Network start info". Capture (deduped): the DynaBook sent
  19 packets total, last at 17:01:50.060; DOSBox retransmitted
  its 46-byte start-info packet 1,269 times (~57 ms apart)
  and received **zero replies over ~110 s**. Esc cancelled
  the DOSBox side cleanly; the DynaBook hung and needed a
  power cycle.
- **Reading (this seat, source-verified):** NP's machinery
  is not implicated — the audit build's dispatch and pump
  are structurally identical to this seat's (services at
  every dispatch entry, gated on IF=1 and busy==0; the
  D7F2 pump at the head of service_rx). But a no-callback
  build delivers **only** when the foreground enters IPX
  dispatch. Registration and IPXSETUP's node search both
  completed under NP (those waits do call IPX), and the
  stall sits exactly at DOOM's start-info wait — which,
  on this evidence, does not drive dispatch: over ~110 s
  of retransmissions it never once entered FNIPX, or its
  listen ECB would have completed and it would have
  replied. **The survival test therefore never reached
  the game; this result neither convicts nor clears the
  INT 1Ch hypothesis.** The FNDRIVE seat's framing agrees
  (pump not driven during the listening wait); its
  suggested remedy — pump from the receive-side entry
  points — only helps if the wait loop calls them, which
  this evidence says it effectively does not.
- **Discriminator that still works:** FNTEST under NP in
  the QEMU guest stage. FNTEST's waits are relinquish-
  driven (fn 0Ah every pass), so it separates the two
  remaining suspects: PASS → the pump+delivery path is
  sound and the starve is specific to DOOM's start-wait
  behaviour (a no-callback discriminator then cannot
  cross DOOM's start phase on foreground service alone —
  a design fact to solve, not a bug); FAIL → the pump
  path itself (D7F2 seam / window-fix stack build) is
  broken and the game is exonerated for this leg. Needs
  the owner's typed go for the guest stage.

## Outside diagnosis #3 (2026-12-18) — H-TX-ERROR, a new primary suspect

Neon's second audit (disassembly of IPXSETUP.EXE and
DOOM.EXE plus a re-read of fnipx/fnstack source; relayed
by the FNDRIVE seat, full text with the owner) corrects
the record above and names a new primary suspect.

**Correction, accepted:** "Listening for network start
info" is DOOM.EXE's `D_ArbitrateNetStart`, not IPXSETUP —
IPXSETUP's node search completed fine under NP (its last
broadcast is the DynaBook's final packet, 17:01:50.060).
As consoleplayer 1, DOOM's listener loop calls only
CMD_GET → NetISR → GetPacket(), which polls ECB in-use
flags in RAM and calls **zero** IPX entry points while
waiting. No pump placement on any IPX entry point can
unblock NP; the FNDRIVE seat's receive-side-pump
suggestion is withdrawn, and the FNTEST-in-guest probe
above is moot for this leg. (DOOM-side facts are Neon's
disassembly findings, attributed; everything on the
fnipx/fnstack side below was verified firsthand by this
seat in the current sources.)

**H-TX-ERROR — a failed send is fatal to DOOM.** Verified
links in the chain:
- `do_send_packet` returns **AL=FFh on ANY send failure**
  (`.finish_ecb` forces it; the ECB completion keeps the
  specific FEh/FDh). This was this seat's own contract-
  audit change mirroring DOSBox's AL behaviour.
- `udp_send_tx` retries **only** FF06h/FF07h. Any other
  FNSTACK error returns immediately — including a single
  FF0Ah.
- FNSTACK returns FF0Ah for a UDP transmit that hits
  ATHPKT CANT_SEND, with **no retry** (entry.S: the only
  CANT_SEND retry guards the fixed TCP ACK frame; a failed
  datagram transmit lands FF0Ah).
- With IF=0 on entry, `udp_send_tx` makes exactly **one**
  nonblocking attempt (timeout 0, no INT 28h) — so a send
  issued at an ARP-expiry moment fails on the spot.
  FNSTACK's ARP TTL is 540 ticks (~29.66 s, main.rs).
- Neon's DOOM-side half: DOOM's SendPacket treats any
  AL != 0 as fatal — `Error("SendPacket: 0x%x")` unhooks
  NetISR, closes the socket, and exit(1)s **from inside
  NetISR while protected-mode DOOM runs above it**, so no
  I_Shutdown* ever runs. That reproduces the freeze
  signature point for point: DMX music keeps playing
  (timer handler untouched), CAD dead (keyboard hook never
  restored), VGA stranded in Mode X (blank; grid pattern
  on Esc), instant TX silence, DOSBox peer healthy.
  Also flagged by Neon: DOOM never initializes
  dpmiregs.flags for its simulated real-mode calls and
  NetISR has no STI, so NetISR may run with IF=0 on every
  DOOM IPX call — which would also skip this seat's
  foreground services at the dispatch gate and make the
  IF=0 single-attempt path the *normal* send path in game.

**Timing corroboration (suggestive, not proof):** freeze
#5's DynaBook transmission span was ~87.7 s; 3 × 29.66 s
of ARP cycles is 88.98 s — the ARP clock starts when the
neighbour is learned, not at session start, so exact
alignment is not expected. The NP capture also shows a
3.107 s gap across the first ARP boundary.

**Capture correction:** the NP run's capture overwrote
the freeze #5 raw capture on LAZYDOG (same filename; the
FNDRIVE seat owns the mistake and has moved to
timestamped, MAC-filtered captures). Freeze #5's evidence
now stands on the recorded deduped analysis and
timestamps, not the raw file.

**Ranked proposals (Neon's; awaiting the owner's
commission):**
1. **FNIPXTX.COM** — the standard build (callback armed)
   with send-failure semantics changed: `do_send_packet`
   returns AL=0 on send failure (best-effort, Novell-style;
   the ECB completion keeps the real code), a bounded
   3–4× retry on FF0Ah inside `udp_send_tx`, and tx_fail
   counters. Survives 15–20 min → H-TX-ERROR convicted
   *and* fixed, INT 1Ch path cleared; same freeze →
   H-TX-ERROR falsified. Note: AL=0-on-failure diverges
   from DOSBox's audited behaviour by design — right for
   the diagnostic; if it convicts, the shipped semantics
   are the owner's call.
2B. Zero-rebuild probe: point the DOSBox client's connect
    at 192.168.2.148 so the DynaBook is consoleplayer 0
    and rerun the existing audit NP — discriminates the
    IF-on-NetISR-entry question.
2A. NP2: a no-callback build whose pump is driven by a
    NetISR stub via INT 21h AH=25h interception — the true
    no-callback discriminator, if still needed.
2C. FNSTACK seat: skip the STI in the INT 1Ch tick while
    a tick service is already running.

## Step 3 first run — IPXSETUP hang, root cause (2026-12-16)

First light attempt: DOSBox-side IPXSETUP reached "searching for
player 2"; the DynaBook side hung hard right after printing
"Communicating with interrupt vector 0x61" — no searching prompt,
keyboard dead, power-cycle recovery. A disassembly pass over
IPXSETUP.EXE itself (LZEXE-unpacked, instruction-level; full
report in the FNIPX seat's workspace notes) found the cause in
FNIPX, not in the game:

**FNIPX's far entry point exits with IRET, but real IPX consumers
call that entry with a plain FAR CALL.** IPXSETUP never issues
INT 7Ah and never PUSHFs: it takes the entry point from
INT 2Fh AX=7A00h and calls it as `mov bx,<fn>` + `call dword ptr`
(six call sites, all plain). FNIPX merged its far entry with the
INT 7Ah handler behind one IRET, on the assumption that far
callers build an interrupt frame with PUSHF + CALL FAR. On a plain
call, IRET pops one word too many — the caller's saved BP becomes
the FLAGS (a cleared IF is why the keyboard died) — and the
wrapper's own return unwinds onto the socket argument (0x9B86) as
a code address. The first call after the vector line is
OpenSocket, so the hang lands exactly there. DOSBox's IPX entry
returns with RETF, which is why the same binary works there.
FNTEST and the Unicorn harness both used the PUSHF frame FNIPX
was designed for, so neither could see it. Fix on
`agent/fnipx/ipxsetup-frame-fix`: separate entries sharing the
dispatch core — INT 7Ah keeps IRET, the far entry returns RETF —
plus `do_listen` now returns AL=0 on success (it left the caller's
AL standing; IPXSETUP only printfs it, but the contract is the
contract), FNTEST drops its PUSHFs, and the harness gains a
plain-call IPXSETUP-shaped regression test asserting SP and FLAGS
integrity across the call.

## Step 3 prep (2026-12-16)

The host PC had no DOOM extracted (eXoDOS carries only the
launcher stub), and netplay needs identical WADs — so the
DynaBook's own shareware build was pulled across via AGENTD GET
into the DOSBox client's mount folder
(`C:\Users\kevst\fnipx-dosbox\DOOM` on the host PC, seen as
`C:\DOOM` inside DOSBox). All five files verified by SHA-256
against the DynaBook originals in `C:\GAMES\DOOM`: DOOM.EXE
(709,905 B, `b8020523…`), DOOM1.WAD (4,196,020 B, `1d7d43be…`),
IPXSETUP.EXE (`1e5eeb2e…`), SETUP.EXE, DEFAULT.CFG. Both ends
therefore run the same build by construction. The game run itself:
fresh Option 6 boot (AGENTD stopped — it shares the packet
driver), `fnbench`, `fnipx.com 192.168.2.148`,
`cd \games\doom`, `ipxsetup -nodes 2`; in the DOSBox client
window, `cd doom`, `ipxsetup -nodes 2`. IPXSETUP's node search is
also A.8 check 2's broadcast traffic.

## Hardware findings fix (2026-12-16)

For the two findings the FNSTACK seat filed from the DynaBook
bench (recorded on `agent/fnstack/hardware-findings`):

- **Finding 1 — cleanup leak.** Every install exit after a
  successful FNSTACK registration now releases what it holds, in
  the only order the stack accepts: UDP close (AL=11h) first, then
  consumer unregister (AL=03h). Covered exits: UDP open failure,
  registration send failure (a new, distinct message — it used to
  fall through to the no-ack message), and the no-ack exit. The
  registration-failure exit is unchanged: nothing is held yet.
- **Finding 2 — wait budget.** The hypothesis the fix takes is the
  one the finding names: send/receive discipline against real ARP
  and Wi-Fi latency. FNSTACK's timed waits cap at 32,768 attempts
  and can return FF07h before a slow exchange completes, and the
  old send path used nonblocking calls with a fast INT 28h loop.
  `udp_send_tx` now uses ~1 s timed slices inside a ~3 s
  BIOS-tick-bounded outer loop, retrying on FF06h and FF07h; the
  ack wait keeps its ~5 s budget as an outer tick loop over ~1 s
  timed-receive slices instead of one call. Root cause on hardware
  is not proven by this — the retest is the proof, and it is owed.
- Verification (this seat, firsthand): the patch applies clean to
  `agent/fnipx/step2-shim`; the rebuilt FNIPX.COM (5,513 bytes,
  SHA-256 `85d954b6de3ad030bea7723e9db42c2d5909dfdda30f2345e84cbee9f99ad7f6`)
  is byte-identical to the binary shipped with the patch; the full
  suite is 19 green (4 new regression tests for the two findings);
  as a canary, all 4 new tests fail against the pre-patch binary.
- **Hardware retest PASSED (2026-12-16 evening).** The fixed binary
  was staged to `C:\FNTEST\FNIPX.COM` via AGENTD (remote SHA-256
  verified identical) and run on the DynaBook (Option 6, FNSTACK
  resident) against the Appendix A relay on the host PC. The
  console printed the registration success line, and the relay log
  independently shows `registered ('192.168.2.60', 8025) in slot 1`
  — the exchange that failed across three boots with the previous
  binary completed on the real Wi-Fi link. Finding 2 is closed by
  this run; Finding 1's cleanup is covered by the regression tests
  and code review (no failed-then-retried install occurred in this
  boot to exercise it on hardware).
- **Combined S6CHECK /M reading (same retest boot):** largest free
  block **602 KiB** with FNSTACK + FNIPX resident, against the
  611 KiB baseline and 588 KiB FNSTACK-only reading from the
  FNSTACK seat's measurement boot (its Handoff 0.3t). The combined
  stack leaves 602 KiB of conventional memory free — memory is not
  a constraint on the combined TSR set. (Per-stage deltas for the
  retest boot itself were not captured; the three numbers are the
  SPEC §6 memory evidence as recorded.)

## Open items

- DOSBox variant for the test peer: audit target was the vanilla /
  DOSBox Staging UDP lineage (SPEC Appendix A) — use Staging (or
  vanilla) for the LAZYDOG test peer so the live checks in Appendix A.8
  test the audited wire.
- Live-instance half of Step 1 (SPEC Appendix A.8, four checks) — owed
  when a DOSBox `IPXNET STARTSERVER` peer exists on LAZYDOG.
- FNSTACK input from this audit: FNIPX needs a **stable UDP source
  port** for a whole session (its server-observed endpoint *is* its IPX
  node address, SPEC Appendix A.3). The API contract note is now up
  (draft PR #1); it does not state the local-port rule explicitly —
  carried as a Step 2 risk above rather than re-asked, per the
  Decision to build against the contract as-is.
