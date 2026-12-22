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
| 2026-12-17 | Codex | timeout and safety audit | agent/codex/timeout-audit | released |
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
| 2026-12-17 | Luna (FNDRIVE seat) | Coordinated timeout-audit staging to DynaBook via AGENTD | agent/codex/timeout-audit | released |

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

## 2026-12-17 - Codex - timeout and safety audit (bench only)

Based on b2fe532, retaining the existing IPX entry fixes. Reject short
frames, fragment carry, reserved socket 2 and invalid port numbers.
Match broadcast by destination host. Rebuild both diagnostic images.
Track sockets, listening ECBs and scheduled events by current PSP
(FreeDOS SDA+10h). On INT 20h or INT 21h AH=00h/4Ch remove resident
references without touching game buffers. Other exits bypassing these
vectors remain unverified. Does not protect against machine resets.

NASM 2.16.03, python build.py and python -m pytest -p no:faulthandler tests
passed (47 tests). Three termination paths with a second PSP, invalid
ports and fragment checks covered. SDA and interrupt chaining are mocked.
Real kernel exit, registration, netplay and combined memory still need
qualification. No diagnostic variant cleared for deployment.

- FNIPX.COM 6617 B SHA256 21641dd3fc7e6f9145b066418ad23c0e6f6ca98f6cc89892baa361e217177a89
- FNIPXNC.COM 6619 B SHA256 6fc14e472ca3126166955040d1a8c961a6592100460b98e49e61093660633e7a
- FNIPXNP.COM 6624 B SHA256 980ed61ffa42acff0cc3687f082fee32450c4b7196bdd6655bc4293a657f39d1

## 2026-12-17 - Luna (FNDRIVE seat) - timeout-audit build staged for hardware qualification

At the owner's direction (FNDRIVE chat), the timeout-audit builds
of all three repos were staged to the DynaBook via AGENTD. Pins
verified firsthand: fnstack b80dea3, fndrive cf66782, fnipx
ce72868, all on agent/codex/timeout-audit.

Staged to C:\FNTEST, read back and hash-verified on the machine:
FNIPX.COM 6,617 B SHA256 21641dd3fc7e6f9145b066418ad23c0e6f6ca98f6cc89892baa361e217177a89;
FNIPXNC.COM 6,619 B SHA256 6fc14e472ca3126166955040d1a8c961a6592100460b98e49e61093660633e7a;
FNIPXNP.COM 6,624 B SHA256 980ed61ffa42acff0cc3687f082fee32450c4b7196bdd6655bc4293a657f39d1.
Previous builds preserved as FNIPX.BAK / FNIPXNC.BAK /
FNIPXNP.BAK in the same folder. On LAZYDOG, DOSBox IPXNET
STARTSERVER is running (UDP 213) and a Private/LocalSubnet
inbound allow rule "FNIPX DOSBox UDP 213" was added.

Staging only. Registration, combined-residency S6CHECK,
multiplayer and the exit/relaunch cleanup checks (Stage C) wait
for the owner's explicit go.

## Claim — FNIPXNP2 diagnostic (2026-12-18)

Seat: FNIPX (Luna). Branch: `agent/fnipx/np2-diagnostic`
(based on `agent/codex/timeout-audit`). Step: build
FNIPXNP2.COM per the owner's commission relayed by the
FNDRIVE seat (owner's words, 2026-12-18 18:50 AST:
"Commission both 2C and 2A (NP2)") — Neon's Proposal 2A:
the true no-callback discriminator. Callback disarmed
like NP, plus a NetISR pump stub: intercept INT 21h
AH=25h so that when DOOM installs its NetISR, NP2 wraps
it; the wrapper pumps service_rx (with the D7F2 poll)
and then chains to DOOM's handler, so the
consoleplayer-1 arbitration wait — which calls no IPX
entry points — still gets its ECBs serviced.

## FNIPXNP2 built (2026-12-18) — Proposal 2A ready to stage, with one correction

Built on `agent/fnipx/np2-diagnostic` from the timeout-audit
tip, NASM 2.16.03. The audit binaries rebuild
**byte-identical** from the modified source (FNIPX.COM
`21641dd3…`, FNIPXNC.COM `6fc14e47…`, FNIPXNP.COM
`980ed61f…`) — every NP2 change is inside
`%ifdef DIAG_NP2` plus byte-free build/test plumbing.

**FNIPXNP2.COM: 7,189 bytes, SHA-256
`2cc8f0f7edb405485ca6618be8579bf8a30ca1727be20ca41e70f6e5aa9d8f82`**
(defines: DIAG_NOCB + DIAG_PUMP + DIAG_NP2 — callback
disarmed, foreground pump armed, NetISR stub added.)

**Correction to the proposal as relayed:** the stub is
NOT planted by intercepting INT 21h AH=25h. This seat
checked the shipped IPXSETUP.EXE firsthand (18,051 bytes,
SHA-256 `1e5eeb2e…`, the exact binary both ends run): it
contains **no AH=25h encoding anywhere** — five INT 21h
sites total, all accounted for (exit, get-drive, etc.).
LaunchDOOM installs the NetISR without DOS's set-vector
call, so an AH=25h watch would never fire and NP2 would
have silently repeated NP's starve. The build instead
achieves the proposal's exact effect by a route that
does not depend on the install mechanism:

- The installer snapshots IVT[60h..66h] (the NetISR
  candidate range; the vector is chosen at runtime —
  0x61 in our boot, per the IPXSETUP diagnosis).
- An INT 21h hook steps in front of the audit build's
  exit21 (which stays in the chain and still sees every
  call) and, at **AH=4Bh (exec)** — after IPXSETUP has
  installed its handler, before DOOM's first NetISR
  call — diffs the range against the snapshot, records
  the changed vector's handler as the chain target, and
  patches the IVT entry to the wrapper. An AH=25h set in
  range is also wrapped by substitution, in case another
  loader installs that way.
- The wrapper (entered exactly as the NetISR would be):
  counts the entry, calls service_rx (D7F2 poll + drain
  into ECBs), restores everything, and jumps to the
  game's handler — whose GetPacket then finds its ECBs
  already completed. This is the service the
  consoleplayer-1 arbitration loop never gets from any
  IPX entry point, because it calls none.

Self-verification: re-running FNIPXNP2.COM at a prompt
after a session prints the wrapped vector and the pump
count from the resident copy (signature-guarded), or
reports that the NetISR was never wrapped.

Tests: suite **48/48** (the audit 47 plus a wrapper test:
a queued packet is delivered to the posted ECB by the
pump, the chained stub runs after it, the counter reads
1). Honest limit: the harness's interrupts are
software-mocked, so the INT 21h interception itself is
verified by inspection and by the resident counters on
hardware, not by the suite; the wrapper body is
harness-proven.

Predictions for the hardware run (FNDRIVE seat stages and
captures): NP2 connects and survives 15–20+ min → the
INT 1Ch callback path is convicted by elimination. NP2
hard-locks with the same signature → the callback is
cleared and the hunt moves below it (2C is being built
in parallel by the FNSTACK seat). If NP2 starves at
arbitration like NP did, check the report first — vector
"never wrapped" would mean the exec-time patch missed,
a build fact, not a verdict on the hypothesis.

## 2C run (2026-12-19 ~01:19) — falsified; NP2 is now the deciding test

Run by the owner under the FNDRIVE seat's setup: FNSTACK
2C build (INT 1Ch tick masked end-to-end) + FNIPXTX,
consoleplayer 1, bidirectional capture. Full record in
the fndrive Handoff.

- Played at ~5 FPS start to finish, reached E1M2, then
  **the same hard lock**. DOSBox sent 54.6 s into the
  final silence.
- The masked tick starved the stack itself: the DynaBook
  sent only **120 UDP packets all session (~3.5/s, with
  multi-second holes early)** against DOSBox's 1,404 —
  and against 1,082 DynaBook packets in the 0.4b run.
  FNSTACK's transmit supply rides the tick service the
  mask suppressed. ARP stayed clean throughout.
- **Verdict: 2C is falsified as the fix** — it wrecks TX
  supply and does not prevent the lock. As mechanism
  evidence it cuts against the tick-STI theory (the lock
  came with the tick masked), but the session's regime
  was too degraded to serve as a clean control for
  anything beyond the fix itself.
- **NP2 is now the deciding test, and it is clean**:
  FNIPXNP2.COM `2cc8f0f7…` is already staged in
  C:\FNTEST, hash-verified by the FNDRIVE seat. The run
  protocol restores the 0.4b FNUBENCH first (from its
  .BK backup), so NP2 varies only the callback against
  the healthy stack. The post-session readout (wrapped
  vector + pump count, by re-running FNIPXNP2 at the
  prompt) is on the run card — it decides whether a
  starve is a verdict or a missed patch.

## NP2 hardware run (2026-12-19 ~01:26-01:35) — the callback hypothesis is falsified

Run by the owner under the FNDRIVE seat's setup: 0.4b
FNUBENCH `81a2f816…` restored, FNIPXNP2.COM `2cc8f0f7…`,
consoleplayer 1, bidirectional capture
(`captures/filtered-012405.pcapng` + analysis with the
FNDRIVE seat). Full record in the fndrive Handoff.

- **The instrument worked.** NP2 connected as
  consoleplayer 1 — the seat NP starved in — so the
  exec-time NetISR patch fired and the pump ran through
  arbitration and play. The build did exactly what it
  was commissioned to do; its verdict is trustworthy.
- Play: ~18 FPS at best, decaying steadily (~10 s per
  360° early, ~12 s late), reached E1M2, **hard lock at
  ~9 minutes** — by far the longest survival of the
  programme. The readout was lost with the lock (it
  needs a clean exit); the owner's photo shows a
  coherent frozen E1M2 frame, HUD intact, no text-dump
  garbage — the machine stopped clean between frames.
- Wire: DB→LD 467 packets, LD→DB 795, late window
  ~17–22 pkt/s — **not TX-starved** (contrast 2C's
  120 packets at ~3.5/s). DynaBook transmissions end
  abruptly mid-flow; DOSBox sent 16.2 s into the
  silence. **ARP clean — fourth confirmation** the 0.4b
  fix holds.
- **Verdict, on the falsification branch written into
  the commission: the callback hypothesis is falsified.**
  The lock has now survived AL=0 send semantics, the
  ARP fix, the 2C tick mask, and no callback at all.
  What remains is the shared ground between every
  locking build: FNSTACK's core step()/ring/ATHPKT
  under sustained UDP load, **this seat's own foreground
  dispatch/ECB machinery** (common to the standard build
  and NP2 alike), and DOOM's DPMI/NetISR interaction
  with the resident drivers.
- One observation for the re-aim, recorded as an
  observation only: NP2 both removed the callback and
  produced the longest survival, with performance
  decaying progressively before the lock — the failure's
  timescale moved even though its nature did not.
- State: no new build requested. Re-aiming is the
  seats' + owner's next conversation.

## Claim — FNIPXD standalone gaming TSR (2026-12-19, FNDRIVE seat, owner's direct instruction)

Landing the owner-supplied bundle's redesigned gaming IPX TSR:
fnipxd/src/fnipxd.asm + fnipxd/tests/test_fnipxd.py on branch
agent/fnipx/fnipxd-direct. Direct-to-INT-60h (ATHPKT)
IPX-over-UDP/213, no FNSTACK, no INT 1Ch hook, no UMB
trampoline, zero STI under IF=0, 8-slot conventional-RAM RX
ring. Verify = NASM 2.16.03 rebuilds byte-identical to the
bundle binaries (FNIPXD.COM 8de7eecd..., FNIPXDT.COM
5c2b06fc...) + the bundled pytest suite.

Result (2026-12-19): bundled suite 9/9 passed. Rebuilds are
19,210 B, same as the bundle's, and differ from the bundle
binaries in exactly 13 bytes — every one an `xchg ah, al`
site (the source has exactly 13): NASM 2.16.03 encodes
86 C4, the bundle author's assembler emitted the equivalent
86 E0. Same instruction, same size; this branch carries the
repo toolchain's builds (FNIPXD.COM 464a431d...,
FNIPXDT.COM a6c28ab7...). PR against np2-diagnostic.

## Claim — np2-fixes (2026-12-19, FNDRIVE seat, owner's direct instruction)

Applying the owner-supplied bundle patch `fnipx-np2-fixes.patch`
(base 46c882e): pushf/popf around netisr_wrapper, and the
DIAG_PUMP D7F2 call moved inside service_rx's drain loop (up to
4 frames retired per NetISR entry instead of 1). Branch
agent/fnipx/np2-fixes; verify = rebuild byte-identical to the
bundle's FNIPXNP2.COM (sha256 288e387d...) + pytest.

Result (2026-12-19): patch applied clean; pytest 48/48 with
NASM 2.16.03 on PATH (the harness shells out to nasm for label
lookup — without it 8 tests fail spuriously, base included).
FNIPXNP2.COM rebuilt at 7,191 B. Hash note: the bundle's
prebuilt is 288e387d...; the repo toolchain's build is
1ae7c4a2... — the two differ in exactly 5 bytes, all
`xchg ah, al` sites (source lines 393/427/474/603/946):
NASM 2.16.03 encodes 86 C4, the bundle author's assembler
emitted the equivalent 86 E0. Same instruction, same size;
the base NP2 binary (2cc8f0f7...) reproduces byte-for-byte
under 2.16.03, so this branch carries the repo toolchain's
build. PR opened against agent/fnipx/np2-diagnostic.

## Arm A DOOM leg (2026-12-20 ~00:12) — hard lock #10; the foreground-STI hypothesis falls too

Run by the owner under the FNDRIVE seat's setup:
FNIPXNP2 (wifi-opt build — 8-frame drain + pushf/popf)
on the 0.4d FNSTACK (wifi-opt FNUBENCH `0910672c…`)
whose outer_sti boundary latch preserves the caller's
IF across foreground FNSTACK calls exactly as the D4
spec intended. Capture
`capture-20261220-001026.pcapng` on LAZYDOG; full
record in the fndrive Handoff.

- Control: the same stack had, minutes earlier, mapped
  a drive and completed hash-verified file legs
  (download ~79 KB/s, upload ~20 KB/s, zero errors) —
  the stack was healthy going in.
- **Hard lock #10, classic signature.** Sparse connect
  phase, then full-cadence flow (586 + 666 DynaBook
  packets per 30 s, ~21 pkt/s); transmissions stop
  mid-flow at **+78.8 s** with no wind-down (the last
  bucket is the fullest); DOSBox overran 18.7 s into
  the silence; max DynaBook inter-packet gap 3.19 s.
- **Verdict: the foreground-STI-inside-NetISR
  hypothesis is falsified in its disciplined form.**
  The latch preserves IF correctly — emulator IF
  regression red pre-fix, green post; hardware file
  legs clean — and the lock came anyway. The exclusion
  list is now five deep: FNIPX's fatal-error path
  (H-TX-ERROR), ARP starvation, the 2C tick mask, the
  callback (NP2), and foreground STI (0.4d).
- Observation, recorded as such: on the identical
  stack, sustained FNDRIVE file legs run clean while
  DOOM's small-packet UDP lockstep cadence through the
  IPX/NetISR path locks inside 80 s — the fatal pattern
  looks tied to the interaction shape, not raw load.
- Remaining shared layers, unchanged: FNSTACK core
  step()/ring/ATHPKT under sustained UDP load, this
  seat's foreground dispatch/ECB machinery, and DOOM's
  DPMI interaction with the other Option 6 residents
  (the audio stack has still never been cleanly
  excluded). Neon's D1 — clean-boot netplay with
  verified-clean residents — remains the biggest
  untested discriminator on the FNSTACK path. Arm B's
  FNIPXD remains the only gaming path that has never
  locked (clean-boot run; not yet 15–20 min qualified).
- State: no build requested. Re-aim is the owner's and
  this seat's next conversation.

## Arm B soak (2026-12-20 22:13-22:26) — hard lock #11: the freeze is NOT FNSTACK-specific

The owner's 20-minute FNIPXD qualification soak, run
under the FNDRIVE seat's setup: clean Option 6 boot,
FNIPXD (C:\ARM_B, bundle build) alone on ATHPKT — no
FNSTACK, no FNDRIVED that boot; local address .202;
fresh DOSBox peer, cycles 10000. Capture
`capture-20261220-221239.pcapng` (3.45 GB, full
session) on LAZYDOG; full record in the fndrive
Handoff.

- **Hard lock #11 at +747.5 s of wire time
  (12 min 27 s) — the first FNIPXD lock, and the
  20-minute qualification fails.** Wire: DB→LD
  24,552 packets, LD→DB 14,932. After the connect
  phase the flow held ~35 pkt/s for 23 straight 30 s
  buckets — the steadiest, fastest cadence of the
  whole programme, with **no decay** (contrast NP2's
  pump-starvation slide) — then the DynaBook stopped
  mid-flow at full rate and DOSBox overran 13.7 s
  into the silence. Max DynaBook inter-packet gap
  3.49 s. Counters unobtainable (power cycle).
- **Consequence: the freeze is not FNSTACK-specific.**
  FNIPXD shares no code above ATHPKT with FNSTACK —
  its own UDP, its own ring, no INT 1Ch, no INT 2Fh
  mux, no tick dependence — and it locked with the
  identical terminal signature. FNIPXD's "never
  locked" standing was a duration artifact of short
  runs. By the same logic this substantially clears
  this seat's FNIPX machinery as well: an independent
  implementation sharing nothing above the packet
  driver fails identically, so the FNIPX dispatch/ECB
  layer drops off the prime-suspect list it was
  honestly carried on.
- **The suspect set collapses to what both
  architectures share:** ATHPKT / the AR2413 card and
  its IRQ path; DOOM's DPMI + NetISR machinery
  itself; and the other Option 6 residents — the ALi
  audio stack above all, present in every locked
  session on both paths and never cleanly excluded.
- Sharpest discriminator now available: **FNIPXD in
  a bare boot** — ATHPKT + FNIPXD + DOOM only, no
  Option 6 resident set, no AGENTD profile.
- State: no build requested. Re-aim is the owner's
  and this seat's next conversation.

## Bare-boot soak specced (2026-12-20, owner's ruling via the FNDRIVE seat)

The Lock #11 discriminator is specced and the spec is
with the FNDRIVE seat (they stage via AGENTD and arm the
unfiltered 12 GB capture). Verified firsthand tonight:
live C:\CONFIG.SYS (1,515 B, `2a1a48d5…`) and
C:\AUTOEXEC.BAT (12,142 B, `b72f56aa…`, the ALILIVE
build) pulled via AGENTD; the JLOAD flow is C:\BENCH1's
own PKT.BAT; the telemetry legend is from
fnipxd/src/fnipxd.asm (agent/fnipx/fnipxd-direct).

- **No boot construction needed**: menu option 2
  (ATH5K bench) is already the bare boot — CONFIG.SYS
  block 2 is `DEVICE=JEMMEX.EXE NOEMS D=64`,
  DOS=HIGH,UMB, XMSCMD shell; AUTOEXEC :BENCH sets
  PATH=C:\;C:\BENCH1;C:\FREEDOS\BIN, CDs to BENCH1 and
  stops at the prompt. No FERRIC.JLM, no HDPMI32I, no
  VSBHDA/QPIEMU/ALIASET, no NECXWR/VBE/PMU, no AGENTD.
  No boot file is edited.
- Sequence (C:\BENCH1\BARE.BAT, 4,284 B CRLF,
  `10072601…`; no arguments, no OK-sentinel gates,
  ERRORLEVEL stops only): FD01CHK → JLOAD FRES.JLM →
  JLOAD CARDBUS.JLM → JLOAD ATH5K.JLM → ATHMEM →
  CBSTART → ATHPROBE → ATHSTATE → fresh NONCE.BIN via
  NONCEGEN (the one deviation from PKT.BAT, per Option
  6's seed law) → ATHCONN /F → ATHSTATE → ATHINIT →
  ATHPKT → C:\PMU\PWRCTL.COM THROTTLE 0 → FNIPXDT.
  DHCP is dropped: FNIPXDT is fully static.
- FNIPXDT: `C:\ARM_B\FNIPXDT 192.168.2.202
  192.168.2.148` (.202 kept: registered fine in the
  soak, census keyed to it, unclaimed in a bare boot;
  ports default 213/8025). Success line "FNIPXD:
  Direct IPX-over-UDP/213 TSR loaded." FNIPXDT.COM
  expected `a6c28ab7…` (19,330 B; repo copy verified).
  Staging owes: BARE.BAT, NONCEGEN.COM and WIFI.CFG
  copied into C:\BENCH1 (WIFI.CFG machine-side only).
- DOOM by hand: `CD \GAMES\DOOM`, `IPXSETUP -nodes 2`,
  25–30 min. Telemetry legend for the lock photo
  (Mode 13h top row, set on entry / cleared on exit):
  pixel 0 white (15) = NetISR-entry pump wrapper;
  pixel 2 yellow (14) = IPX far-entry dispatch;
  pixel 4 light red (12) = pkt_send_raw (INT 60h
  send); pixel 6 light green (10) = pkt_receiver
  upcall; all dark = wedged outside FNIPXDT.
- Decision tree: survives → Option 6's extra residents
  convicted, next split is bare + HDPMI32I -r alone;
  locks → residents cleared, cornered in ATH5K ↔
  JemmEx ↔ DOOM with the pixels localizing.

## Bare-boot attempt 1 (2026-12-20 ~22:55) — stopped at step 10; spec error, corrected

BARE.BAT v1 ran under the FNDRIVE seat's staging.
BARE.LOG (pulled via AGENTD, verbatim with that seat):
FD01CHK resident=0; FRES/CARDBUS/ATH5K all "loaded
successfully"; ATHMEM arena check=0; CBSTART status=0;
ATHPROBE status=0; the step-9 seed refresh passed;
**ATHCONN status=1** and the batch stopped per bench
law. The floor is healthy — everything up to the
connect step is proven in the bare boot.

- **status=1 is ATHCONN's invalid-command-line exit**
  (ferric-drivers athconn.asm: the .invalid path
  assigns status 1; table: 0 ok, 1 invalid, 3 alloc
  failure, 5 query/policy refusal, 6 DMA blocked,
  7 retained, 9 missing input). No connection was
  attempted: the log has no bssid/auth line.
- **Root cause is this seat's spec error.** BENCH1's
  ATHCONN.COM (`0b411acb…`) contains no WIFI.CFG code
  at all — strings-verified: no WIFI.CFG string, no
  profile error message, only the four interactive
  prompts. /F belongs to the newer SAWIFI ATHCONN
  build (`cf6e4d77…`, Option 6's). The spec paired
  BENCH1's client with SAWIFI's /F convention.
  Swapping the SAWIFI client in is NOT the fix — both
  packages forbid mixing clients across resident sets.
- **Fix: BARE.BAT v2** (4,461 B, CRLF, `fde0009b…`),
  sent to the FNDRIVE seat for re-staging. Only step
  10 changes: interactive `ATHCONN` with no arguments,
  exactly as BENCH1's PKT.BAT step 9 runs it (prompts:
  SSID, channel, BSSID 12 hex, passphrase — none
  echo). The BENCH1 WIFI.CFG copy is inert for this
  build. Everything else in v1 stands as run-proven
  through step 9.

## Bare-boot attempt 2 (2026-12-20 ~23:14) — ATHCONN status=7; retained explained, v3 sent

Attempt 2 (BARE.BAT v2, interactive step 10): floor
identical and clean through ATHPROBE, seed gate passed,
then **ATHCONN status=7** on screen; the owner stopped
per bench law. No capture (the run was unarmed on the
FNDRIVE side). Researched from ferric-drivers
athconn.asm + the BENCH1 package's binaries/logs:

- **"Retained" is the resident ATH5K.JLM holding the
  session/DMA arena after a failed connect transaction
  instead of releasing it** — deliberate (the card may
  still DMA into that arena). Local to the DynaBook;
  the AP holds nothing. Sanctioned clear is the cold
  boot, which the owner did — attempt 2's 7 is a FRESH
  retention minted by its own transaction (attempt 1
  never connected), so the power-off is not
  contradicted; it clears state, it cannot repair the
  failing stage. No release step is missing from the
  sequence: ATHDISC disconnects live sessions, ATHJOIN
  is the recovery package's rejoin-on-retained-lease
  tool, ATHNET a test client — none clears a retention.
- **The seed is exonerated**: in athconn.asm every seed
  failure (NONCE.BIN unopenable / not exactly 32 bytes)
  exits status 1 (.invalid), never 7. Attempt 2 read a
  valid seed and failed inside the transaction.
- Package split confirmed by hash: BENCH1 ATH5K.JLM
  `47c1ea79…` ≠ SAWIFI `ac1bab01…` (CARDBUS/FRES
  identical) — the intervening Option 6 success does
  not exercise this resident's connect path. BENCH1's
  own logs hold both ATHCONN OK runs and two FAILED
  runs — the mode is familiar in bench work.
- **Decisive missing datum: the stage suffix.** A
  status-7 line ends with stage=start-retained +
  start-check=NN, or stage=session-cleanup-retained +
  detail=…, or state-unavailable / scan stages /
  unknown (all strings verified present in BENCH1's
  binary). Only the number was relayed. BENCH1's
  CHK.BAT exists for this: the checkpoint resident
  paints AT:A..AT:H in the top-right corner as the
  connect advances.
- **BARE.BAT v3 sent** (4,752 B, CRLF, `db7da940…`):
  seed refresh removed (connect leg is now PKT.BAT
  verbatim — hygiene, not claimed as the fix), the
  ATHCONN step adopts CHK.BAT's film-the-screen /
  AT-checkpoint discipline, and CONNFAIL demands a
  photo of the full status line + last AT: letter
  before power-off.

## BARE.BAT v3 byte channel (2026-12-20 ~23:18)

The FNDRIVE seat's paste reconstruction of v3 came
out 4 bytes short (4,748 B / `c6e0bc0f…`): the chat
layer stripped trailing spaces from the four REM
header lines the v3 patch added (lines 7–10). Their
copy is otherwise byte-identical. v3 is therefore
committed to this branch at `bench/bareboot/BARE.BAT`
— git is the byte-exact channel; the staged blob
verifies 4,752 B / `db7da940…`, matching the pin.

## Bare-boot soak VERDICT (2026-12-21 09:39–~10:22 AST) — SURVIVED

BARE.BAT v3 (`db7da940…`, staged byte-exact from the
committed copy), boot option 2, FNDRIVE seat running,
owner at the machine. BARE.LOG shows the complete
clean sequence: FD01CHK resident=0, FRES/CARDBUS/ATH5K
loaded, ATHMEM arena=0, CBSTART status=0, ATHPROBE
status=0, **ATHCONN OK** (interactive, first try — the
PKT.BAT-verbatim leg), ATHSTATE connected, ATHINIT
status=0, ATHPKT status=0, BARE SETUP DONE. FNIPXDT
(.202→.148), then DOOM netplay for **~43 minutes —
past the 30-min target, 3.5× lock #11's 12:27** —
ending in a **clean exit**. Owner-read counters:
rx 47229, tx 23120, rx_drops 189 (0.4%), tx_retries 0,
tx_fails 0, netisr 18668. Part played, part idle at the
E1M2 exit (lockstep flow runs either way); wire
liveness verified live at 10:07 and 10:18.

**Verdict — the decision tree's top branch: ATH5K.JLM,
JemmEx, FNIPXDT and DOOM (DOS/4GW over VCPI) are
CLEARED. The hard freeze lives in Option 6's extra
residents.** Eleven locks' suspect set collapses to
the Option 6 delta: HDPMI32I.EXE, the VSBHDA/QPIEMU/
ALIASET audio complex, NECXWR, VBE, PMU, PREPFRES,
FNSTACK/FNDRIVED/AGENTD — all absent here.

Next split on the tree (owner's call, not yet
requested): bare + HDPMI32I.EXE -r alone — separates
HDPMI32i itself from the VSBHDA/shared-IRQ audio
complex. To be specced the same way when called for.

Loose ends, honestly recorded: attempt 2's status=7
stage suffix was never captured; the identical flow
connected first-try today, so it stands as an
intermittent connect-stage failure, unexplained at
stage level and not blocking. Wire record is partial:
coverage from 09:40:43 (512 MB circular), then the
12 GB unfiltered etl `capture-20261221-094311.etl`
retained on LAZYDOG unconverted (its pcapng would run
~27 GB); the verdict rests on the counters, the clean
exit and the liveness checks, not on the capture.
Raw BARE.LOG: LAZYDOG
C:\Users\kevst\fndrive-hw-stage\BARE-FULL.LOG.

## BARE.BAT v4 specced (2026-12-21, owner's ruling 10:35 via the FNDRIVE seat) — bare + HDPMI32I split

Post-verdict triage (external audit, spot-verified by
the FNDRIVE seat) cleared VBE.JLM and PMU.JLM from
source (no IRQ/timer hooks). Live suspects: HDPMI32I,
VSBHDA+QPIEMU+ALIASET, NECXWR. This run splits
HDPMI32i from the other two.

- **v4 = v3's floor verbatim + `C:\VSBTEST\HDPMI32I.EXE
  -r`** after ATHPKT/PWRCTL, before FNIPXDT and DOOM,
  so DOS/4GW runs under HDPMI32i (PM32) instead of its
  VCPI host. Nothing else added. The HDPMI copy is
  pinned: C:\VSBTEST\HDPMI32I.EXE, **v3.24**, 37,120 B,
  `5289ec1b…` — verified firsthand by AGENTD pull from
  the live machine today (matches the mirror; the root
  v3.20 copy is NOT used).
- **The 0xA1 instrument**: ATH5K hooks IRQ 11 only via
  VMM_HOOK_V86_INT_CHAIN, no real-mode IVT 73h handler;
  under HDPMI32i an unhooked PM32 IRQ 11 can reflect to
  the BIOS IVT 73h stub, which masks IRQ 11 on slave
  PIC port A1h bit 3 — ATH5K then silently survives on
  its 18.2 Hz timer polling and a survives verdict
  would be hollow. New tool **PICCHK.COM** (114 B,
  `ac980af7…`, NASM 2.16.03, source committed): reads
  port A1h, prints `PIC A1=XX IRQ11=UNMASKED/MASKED`,
  ERRORLEVEL = bit 3. Pure read, changes nothing.
  (FreeDOS DEBUG could read the port interactively but
  gives no pinnable, batch-loggable line — hence the
  tiny tool.) The batch records read (a) after HDPMI
  loads and read (b) after DOOM exits, both to BARE.LOG
  and screen; neither reading gates the run.
- **Structure change vs v3**: v4 launches DOOM itself
  (`IPXSETUP -nodes 2` from the batch) so read (b) and
  the FNIPXDT counter capture (step 19, no-arg report)
  cannot be forgotten. Film-the-screen discipline at
  ATHCONN carried over unchanged.
- **BARE.BAT v4: 6,635 B, CRLF, `d6e4e5c4…`** — written
  with zero trailing spaces (the v3 transit lesson) and
  committed with PICCHK.ASM/.COM under bench/bareboot/;
  git pull is the only transfer channel.
- Decision tree: locks → HDPMI32i↔ATH5K convicted
  without audio present; survives + bit 3 CLEAR at both
  reads → HDPMI32i genuinely cleared (next split:
  audio complex vs NECXWR); survives + bit 3 SET at
  read (b) → the PM32 IRQ 11 bypass is proven, HDPMI32i
  NOT cleared, the masking itself becomes the mechanism.

## Bare + HDPMI32I VERDICT (2026-12-21 10:57–~11:29 AST) — HDPMI32i CLEARED, two findings

BARE.BAT v4 as specced (`d6e4e5c4…`), boot option 2,
~32 min, clean DOOM exit through the batch wrapper.
BARE.LOG: floor clean, ATHCONN OK, HDPMI32I -r loaded,
**PIC read (a) A1=85 IRQ11 UNMASKED, PIC read (b)
after exit A1=85 IRQ11 UNMASKED.** The audit's PM32
masking bypass did not occur at either end — per the
commissioned tree the clearance is genuine, not a
polling fallback. **HDPMI32I.EXE -r is CLEARED.**

- **Finding 1 — recovered hitches (new phenotype).**
  Census of capture-20261221-105636.pcapng (coverage
  honestly scoped: the circular etl wrapped; the file
  holds 11:12:04–11:28:36 and pktmon reported 210,745
  events lost) shows **seven DynaBook gaps of
  0.91–1.30 s in three clusters** (11:13:21–25,
  11:20:55 + 11:21:17, 11:28:15 + 22), DOSBox paused
  through each in lockstep, cadence otherwise steady
  ~35 pkt/s with no decay. A ~1 s DynaBook-side stall
  that recovers: not felt or reported in the 43-min
  bare run, and never survivable in Option 6. Open
  question the next split bears on: benign
  HDPMI-adjacent stall, or the freeze mechanism in
  miniature that the audio complex feeds to a wedge.
- **Finding 2 — FNIPXDT tx counter unreliable under
  HDPMI32i (instrument defect).** Step-19 readout:
  rx 39927, tx 1158, rx_drops 114, tx_retries 0,
  tx_fails 0, netisr 18500. The wire refutes the tx
  figure: 35,391 unique DynaBook UDP packets in the
  censused half alone. The rx counter is consistent
  with the wire; the tx counter under-counts when
  sends are issued under HDPMI's PM context. Rule for
  future runs: under a DPMI host, FNIPXDT's tx counter
  is indicative only — the wire is truth. (The v3 bare
  run's counters were taken under VCPI, not HDPMI, and
  its verdict rests on survival + clean exit; not
  impeached by this finding.)

Suspect board: CLEARED — ATH5K.JLM, JemmEx, FNIPXDT,
DOOM, HDPMI32i, VBE.JLM, PMU.JLM. REMAINING: the
VSBHDA+QPIEMU+ALIASET audio complex (prime) vs
NECXWR.JLM. Natural next split (owner's call, not yet
requested): bare + HDPMI + the audio complex, NECXWR
still absent.

## BARE.BAT v5 specced (2026-12-21, owner's ruling 12:20 via the FNDRIVE seat) — audio-complex split

v5 = v4 verbatim (floor + PICCHK + FNIPXDT + wrapper)
PLUS the Option 6 audio complex, NECXWR still absent.
The complex's lines were extracted **verbatim from
the live AUTOEXEC.BAT** (STANDALONE block, pulled
2026-12-20, `b72f56aa…`), not reconstructed:

- Block (BARE steps 14–18, placed at v4's HDPMI slot,
  after the floor — the complex's INTERNAL order is
  Option 6's exactly; only its position relative to
  the floor differs, and the suspected interaction is
  at play time, when both arrangements have identical
  resident sets): CD \ALILIVE + existence preflights →
  JLOAD ALIASET.JLM (gate) → JLOAD QPIEMU.DLL (gate) →
  C:\VSBTEST\HDPMI32I.EXE -r (gate on ERRORLEVEL 3) →
  SET BLASTER=A220 I5 D1 H5 T6 P330 + verify →
  S6ALI.LOG freshness dance → **VSBHDA.EXE /FALITRACE
  /FALINATIVE /FALIMIDI /FALIVE /P330 /I5 /D1 /H5 /T6
  /B2 /PS2048 /F48000 /OPL1 >S6ALI.LOG** (gates, TYPE,
  GREP " moved=1 " check) → ALITRACE.COM (gate) →
  **VSBHDA.EXE /FLOAD:C:\SF2\SC55.SF2** →
  C:\S6TOOLS\S6CHECK.COM /A (gate) → CD \BENCH1.
  Gate conditions are Option 6's own; only the target
  label differs (BARE's :BADAUDIO — S6FAIL/S6AERR do
  not exist in BARE.BAT). A load-gate stop is a load
  finding, not a soak verdict.
- PICCHK: (a) step 19 after the FULL stack, (b) step
  22 after exit. With VSBHDA holding the PM32 INT 73h
  hook, the post-run A1 state is first-class evidence.
- Validity condition on the run card: DOOM runs its
  Option 6 sound config (C:\GAMES\DOOM's own
  DEFAULT.CFG) — music/SFX ON and audible, else the
  ALi DMA engine isn't streaming and the test is void.
  The closing screen asks for the audibility report.
- **Pins (all hashed live via AGENTD today)**:
  ALIASET.JLM `f8beafc1…`, QPIEMU.DLL `005ed2b7…`,
  VSBHDA.EXE `22b5185d…`, ALITRACE.COM `8569bafd…`
  (all C:\ALILIVE), SC55.SF2 `e3420bfd…` (C:\SF2),
  S6CHECK.COM `18e955b5…` (C:\S6TOOLS), JLOAD.EXE
  `26b56ec4…`; HDPMI32I stands at v4's pin
  (`5289ec1b…`, v3.24). All verify-only — the files
  already live on the machine.
- **BARE.BAT v5: 8,652 B, CRLF, `7f640978…`** (to be
  re-pinned at commit if the wording fix moved it —
  see the commit). Zero trailing spaces; git pull is
  the only transfer channel.
- Decision tree: locks → audio complex convicted
  (HDPMI present but cleared, NECXWR absent);
  survives clean → complex cleared, NECXWR convicted
  by elimination, confirmation run (add NECXWR) is
  the final step; survives with materially worse
  hitch clusters than v4's → graded evidence toward
  the complex, read with PICCHK (b) + corner pixels.

## BARE.BAT v5 run 1 (2026-12-21 ~12:28) — LOAD FINDING at step 17; diagnosed; v5.1 specced

v5's floor ran perfect (ATHCONN status=0 first try),
ALIASET and QPIEMU "loaded successfully", HDPMI32I -r
resident — then VSBHDA stopped at its gate.
C:\ALILIVE\S6ALI.LOG, verbatim: "ALINATIVE: pre-routed
ALi audio unavailable / Error: no soundcard found /
Error: VSBHDA not installed." A load finding, not a
verdict, exactly as the spec framed it.

**Diagnosis (firsthand sources):** /FALINATIVE needs
the ALi controller **pre-routed** (the ALINAT kits'
README: the build "uses the known existing ED00/IRQ11
route; a cold/unrouted or busy controller refuses. It
does not reset a cold codec or move PCI/IRQ
resources"), and the pre-route is registered by
ALIASET against **the FRES build it is paired with**.
Every proven ALi kit pins FRES+ALIASET as a pair and
loads its own FRES first: ALILIVE's own GO.BAT (the
PR #210 resolved-head launcher, pulled live today)
loads the FRES.JLM bundled beside ALIASET
(`fdfab17b…`). Six distinct FRES builds are now on
record (BENCH1/SAWIFI `783ef9be…`, ALINAT `2c24a685…`,
ALINAT2 `18ed6e92…`, ALINAT3 `8256a870…`, GUS258
`0b3ba728…`, ALILIVE `fdfab17b…`) — "FRES.JLM" is not
one thing. **v5 loaded ALIASET against BENCH1's FRES,
a build no audio run ever paired with it; JLOAD
accepted the module but the FD0D pre-route never
registered.** This seat's spec error: the ALILIVE
binaries were pinned, the FRES pairing was never
questioned. The seat's hypothesis (b) in its strong
form (FD01 core required) is refuted — GO.BAT runs on
the bare Option 2 profile with no FERRIC.JLM. Order
(audio after a live ATH5K) is NOT yet exonerated —
the README's "busy controller" clause gives it a
mechanism — but the pairing defect is sufficient on
its own and is what the kits' pinning discipline
names. One variable at a time: pairing first.

**v5.1 (9,616 B, CRLF, `3fff69f6…`)** — ONE change
from v5: step 2 loads **C:\NECX144\PREPFRES.JLM**
(`990ae941…`, live-verified via AGENTD today) instead
of BENCH1's FRES.JLM. PREPFRES is the only FRES host
Option 6 proves against BOTH sides: its SAWIFI floor
(the same ATHMEM/CBSTART/ATHPROBE/ATHCONN tool family)
runs after PREPFRES — FD01CHK included — and its
ALIASET loads after PREPFRES. Everything else in v5
is byte-identical, order included. Split: v5.1's
audio gates pass → pairing was the cause and the soak
proceeds; v5.1 refuses identically → pairing
exonerated, order convicted, v5.2 moves the audio
block ahead of the floor.

## BARE.BAT v5.1 runs (2026-12-21 ~12:3x) — pairing fix CONFIRMED; stop localized to step 17 auxiliaries; v5.2 specced

BARE.LOG pulled firsthand via AGENTD (this seat).
Two PREPFRES boots: the first died at ATHCONN (the
bench's known intermittent connect failure; status
not captured — no signal about PREPFRES either way),
the second ran the floor perfect and stopped in the
audio block. That run's S6ALI.LOG (mtime 12:35:42,
read firsthand) is a **complete VSBHDA success**:
"Found sound card: Ferric ALi M5451", ALIPAIR maps,
OPL3 enabled, SB emulation configured, "ALIKICK:
cso=0008/0007 moved=1", ALIMIDI bank ready, ALIFONT
ready. **The PREPFRES pairing fix worked** — the
pre-route registered and the kick moved. The owner's
initial "same errors" read was the repeated STOPPED
banner; the FNDRIVE seat corrected it on the log's
evidence.

**Stop localization (from BARE.LOG):** the run wrote
neither "Audio complex loaded" (the line after
ALITRACE's gate) nor any step-18 line, so the stop is
inside step 17, after the VSBHDA line — at one of:
VSBHDA's own ERRORLEVEL gate (ranked unlikely: the
identical gate passes in Option 6 daily, same binary
and flags), the GREP " moved=1 " gate, or the
ALITRACE gate. S6ALI.LOG's existence excludes the
NOT EXIST gate. The current record cannot separate
GREP from ALITRACE — the instrumentation gap.

**Cause-level reading:** neither candidate is part
of the qualified standalone load. ALILIVE's own
GO.BAT (the PR #210 launcher that qualified this
stack) contains no ALITRACE run, no GREP check, no
S6CHECK /A, no /FLOAD gate — those are Option 6
production-boot health checks that v5 imported
wholesale along with the load lines. At least one
refuses in the bare environment (different shell —
FreeCOM/XMSCMD vs 4DOS — and a different resident
set). The load itself is proven good by S6ALI.LOG.

**v5.2 (11,866 B, CRLF, `0ac79ed4…`)**: load steps
keep Option 6's hard gates; every hard gate is named
via SET GATE and logged OK to BARE.LOG as it passes;
the three auxiliaries (GREP moved=1, ALITRACE,
S6CHECK /A) become logged advisories that cannot
stop the run — their outcomes land in BARE.LOG as
data, which will also name which one refused in v5.1;
:AUDIOFAIL logs the gate name + %ERRORLEVEL% and
appends this run's S6ALI.LOG into BARE.LOG before
exiting; a successful block end appends S6ALI.LOG
too; the stale-log sweep moved to block entry so an
appended log is always the current run's own.
Everything else (PREPFRES step 2, placement, PICCHK,
wrapper, counters) is v5.1 verbatim.

## BARE-PM0.BAT v5.3 specced (2026-12-21, owner's ruling 13:23 via the FNDRIVE seat) — the /PM0 discriminator, staged-and-waiting

Commissioned NOW so it is staged before v5.2 runs:
if v5.2 locks, the follow-up needs no spec round-trip.
**v5.3 = v5.2 verbatim plus ONE functional change:
the VSBHDA main flags line gains /PM0.** Verified by
diff: the only other deltas are the identity line,
the v5.3 header note, and the BAREPM0 run markers in
BARE.LOG. Delivered as a SEPARATE file —
`bench/bareboot/BARE-PM0.BAT`, **12,755 B, CRLF,
`5406b245…`** — staged by the FNDRIVE seat as
C:\BENCH1\BAREPM0.BAT; v5.2 remains C:\BENCH1\BARE.BAT
and remains the next run.

Basis (upstream audit, FNDRIVE seat's firsthand
verification at the pinned VSBHDA source commit —
upstream d141496 pristine + ALI5451.DRV only):
PTRAP.C installs _hdpmi_CliHandler when bPM; MAIN.C
defaults /PM=true and Option 6 passes no /PM, so the
handler is armed in production; its STACKIO.ASM path
converts DOOM's pushfd;pop eax;cli (589Ch) into
INT 31h AX=0901h. /PM0 skips the CliHandler install
AND the PM port traps, while the 93.75 Hz PM32 IRQ 11
SwitchStackISR, ALi DMA and QPIEMU keep running —
separating Fault #1 from the Fault #2/#3 family
(IVT 0x73 hijack past ATH5K's V86 chain hook + VPIC
0xA1 refusal; SETIF=1 across PIC_SendEOI(11) and the
LPMS unwind). MAIN.C refuses /PM0 /RM0 together;
v5.3 flips /PM only.

Run card (commissioned wording): a v5.3 survival
convicts the /PM machinery with the CliHandler as
named prime (the port traps fall in the same stroke;
separating them is a further run). A v5.3 lock
exonerates Fault #1 and convicts the Fault #2/#3
shared-IRQ-11 family, with the audit's three fixes
(mask CLIENT_EFLAGS.IF in _net_drain_upcalls; SETIF=0
/ mask IF before EOI; IVT 0x73 bridge or ATH5K
polling-only) as the named next step.

## BARE.BAT v5.2 first runs (2026-12-21 ~13:4x, FNDRIVE seat firsthand from BARE.LOG) — the gate names itself; the refusal is INTERMITTENT

Two runs in the pulled log: one died at ATHCONN (the
known intermittent connect failure; residual gap
noted — ATHCONN's status line still lives only on
screen, worth capturing in a future revision). The
latest: floor perfect on PREPFRES; audio gates logged
PREFLIGHT OK, ALIASET OK, QPIEMU OK, HDPMI OK,
BLASTER OK — then **"AUDIO GATE FAILED: VSBHDA-MAIN
errorlevel=1"**, with this run's snapshotted
S6ALI.LOG carrying the ORIGINAL refusal text
("ALINATIVE: pre-routed ALi audio unavailable / no
soundcard found / VSBHDA not installed"). The v5.2
instrumentation did its job — the stop names itself.

**Consequence for the pairing diagnosis: it is
necessary-looking but not sufficient.** The identical
PREPFRES configuration registered fully at 12:35
(v5.1's success log) and refused here, with ALIASET's
own gate passing — the variance is in the
registration/pre-route state, not the load. Sample
sizes stay small (BENCH1 FRES: one refusal; PREPFRES:
one success, one refusal), so pairing is downgraded
from conviction to contributing factor. The FNDRIVE
seat's leading suspect: **controller state carried
across a warm reboot** — the owner cancelled one
attempt and rebooted between runs, and the ALINAT
rule (quoted in the v5.1 diagnosis) warns that a busy
controller refuses and a native session's clean exit
is full power-off, not a warm reboot; the v5.1 run
did open a native session before the machine was
rebooted for the AGENTD pulls. The prescribed
discriminator is with the owner: full power-off,
cold boot, one BARE run — a pass convicts state
carryover; a VSBHDA-MAIN refusal on a
guaranteed-cold controller convicts the registration
itself and returns here with gate + log. No spec
change requested; BAREPM0 (v5.3) remains staged
behind a v5.2 lock, as planned.

Retroactive narrowing, for the record: in the v5.1
run VSBHDA-MAIN demonstrably passed (its S6ALI.LOG
was a full success), so v5.1's unnamed stop remains
the GREP moved=1 gate or the ALITRACE gate. v5.2's
advisories will answer it on any run that gets past
VSBHDA-MAIN.

## Correction + diagnosis (2026-12-21 15:37) — warm-carryover WITHDRAWN; registration is nondeterministic; v5.4 specced (audio before floor)

The owner states directly: "I don't warm reboot.
Every restart involved shutting down the device."
The FNDRIVE seat's busy-controller / warm-carryover
suspect is **withdrawn in full** — every boot in the
v5.1/v5.2 sequence was a full shutdown, so the v5.2
run-2 refusal happened on a guaranteed-cold
controller, and the 12:35 v5.1 success was equally
cold. Corrected conclusion: **ALIASET's FD0D
pre-route registration is nondeterministic across
cold boots under the identical PREPFRES
configuration** (right pairing: registered once,
refused once; wrong pairing: never registered).
Pairing stands as necessary-looking, not sufficient,
not outcome-determining. (The ATHCONN-failed run in
the sequence was most likely a wrong SSID/passkey at
the hidden prompts, per the owner — no signal there.)

**Diagnosis from the binaries** (ALIASET source is
Brocolli's CI build, not in the public repos; the
pinned ALILIVE binaries were pulled via AGENTD and
read directly — hashes match the v5 pins):
VSBHDA.EXE `22b5185d…` carries **18 named
`ALINATIVE: fail=<stage>` strings** — reserve, bind,
route-recheck, idle (with port/value detail),
idle-read, controller-baseline, timer-ack,
local-audio-reset, post-reset-defaults, arm-input,
pre-isr, isr-init, post-isr, trap-install,
post-traps, int31-install, start, irq-delivery.
**Neither refusal log contains any of them.** Both
refusals are only the generic three lines
("pre-routed ALi audio unavailable" / "no soundcard
found" / "VSBHDA not installed"), which places the
refusal at the **first admission check** — the
pre-route's availability — upstream of every staged
check. The nondeterminism therefore lives in
ALIASET's one-time pre-route registration (or
VSBHDA's discovery of it), and ALIASET's JLOAD gate
passing provably does not mean the registration took
(v5 and v5.2 run 2 both). The exact registration
internals cannot be read from here; what the record
does establish is the arrangement correlation: every
historical success of this stack (Option 6 daily,
every ALi kit incl. GO.BAT) registers ALIASET on a
quiet machine with **no network stack resident**;
both bare attempts with ATH5K live split 1/1. The
candidate mechanisms consistent with the record —
ATH5K's resident IRQ/timer activity racing ALIASET's
registration window, or an ALIASET-internal race the
quiet arrangement never triggers — are both removed
by the same remedy.

**Remedy chosen: order, not retry, not settle.**
The kits' own law forbids an in-boot VSBHDA retry
("Do not retry VSBHDA in this boot; power off
first"), and a retry re-queries the same one-time
registration anyway. No source names a settle step —
GO.BAT waits for nothing; its distinguishing property
is quiet, not time, and a wait does not reproduce
quiet with ATH5K resident. **BARE.BAT v5.4
(13,121 B, CRLF, `b27b2319…`)** = v5.2 with ONE
structural change: the audio block loads **before**
the Wi-Fi floor — FD01CHK → PREPFRES → audio (steps
3–7) → floor (steps 8–17) → PWRCTL → PICCHK →
FNIPXDT → DOOM — reproducing Option 6's global load
order for everything that remains. Named gates,
advisories, AUDIOFAIL snapshot discipline unchanged;
one addition answering the seat's residual-gap note:
:CONNFAIL now logs ATHCONN's errorlevel. Noted on
the record: BAREPM0.BAT still carries the v5.2 order
— acceptable, since it runs only behind a lock, when
the load question is settled; a PM0 refusal would
name itself via AUDIOFAIL and a reordered PM0 variant
can be specced then.

## Corrections entry (2026-12-21 15:42, FNDRIVE seat review triage) — tx flag RETRACTED, earlier framing superseded, banners fixed

1. **The FNIPXDT tx-counter "instrument defect"
   (v4 verdict entry, Finding 2) is RETRACTED.**
   Verified firsthand in `fnipxd/src/fnipxd.asm`
   (branch agent/fnipx/fnipxd-direct): `stat_tx_pkts
   dw 0` at line 115, `inc word [stat_tx_pkts]` at
   line 1438 — and ALL FNIPXDT counters are 16-bit
   `dw`. The v4 readout tx=1,158 is one wrap plus
   1,158 = **66,694 sends ≈ 34.7 pkt/s over the
   32 minutes, matching the wire**. Counter and wire
   agree; there is no defect, under HDPMI or
   otherwise. Read all FNIPXDT counters modulo
   65,536. The flag originated in the FNDRIVE seat's
   11:47 note, was filed here in good faith, and is
   withdrawn by its originator and by this seat —
   with the correction that this seat repeated it
   into two batch headers and the v4 verdict without
   checking the counter's width, which was checkable
   at the time.
2. **The v5.2-runs entry (commit 1f2ab4c) carries
   the pre-correction carryover framing** ("leading
   suspect: controller state carried across a warm
   reboot"). That framing is superseded by the
   324d457 entry: the owner never warm-reboots; the
   refusal is nondeterministic across cold boots.
   Read 1f2ab4c's gate/instrumentation facts as
   standing and its suspect paragraph as withdrawn.
3. **Verb-5 sharpening (review disassembly, via the
   FNDRIVE seat):** ALIASET's registration resolves
   to FD0D identity + verb 0 passing and **verb 5
   readiness** as the intermittent branch, with
   ATH5K-live the untested variable — exactly what
   v5.4's audio-before-floor arrangement tests.
4. **Validity banners fixed in both batches**
   (commissioned): the audibility-as-void rule is
   removed. BARE.BAT (v5.4 lineage, now 13,358 B,
   `23ff672f…`): validity rests on S6ALI.LOG's
   success text incl. ALIKICK moved=1; audibility is
   corroboration only (several Option 6 locks
   happened with DOOM set to No Sound/GUS, so
   audibility was never the real gate). BARE-PM0.BAT
   (now 13,033 B, `db11596b…`): same machine-evidence
   basis, with audibility explicitly NOT required —
   under /PM0 the PM port traps are off and PM32 DOOM
   is silent BY DESIGN; the old banner would have
   falsely voided a clean run. Both headers also drop
   the retracted tx-defect note for the modulo-65536
   reading.

## v5.4 verdict + BAREPM0 void + vehicle ruling (2026-12-21 16:15, FNDRIVE seat's run reports; ruling by this seat)

**v5.4 (full flags, audio-before-floor): the order
fix works for the load, and the audio complex is
convicted of the in-play strangle.** Audio registered
on the quiet machine, MIDI played, floor connected
after. In play the machine degraded progressively
instead of locking: MIDI starved to silence,
framerate sub-1 FPS, owner exited DOOM cleanly
through the wrapper. Counters: rx=14126 tx=10277
**rx_drops=5532 (28%; healthy is 0.4%)**
tx_retries=0 tx_fails=0 netisr=24752. **PICCHK (b):
A1=8D — IRQ11 MASKED at exit** (the v4 no-audio run
read 85h at both ends; read (a) is in BARE.LOG, pull
pending an Option 6 boot). Reading: with the complex
resident, IRQ 11 ends up masked at the slave PIC;
ATH5K — sharing IRQ 11 — falls back to its 18.2 Hz
timer polling, deliveries collapse, the ring drops
28%, lockstep starves. That is the Fault #2/#3
family's fingerprint (the IVT 0x73 reflection /
VPIC mask mechanism the v4 spec documented),
measured on the machine. In the bare environment it
degraded rather than wedged; wire census of the
decay is with the FNDRIVE seat.

**BAREPM0: VOID as a discriminator.** VSBHDA died at
LOAD with HDPMI Exception 0D under /PM0 — not the
verb-5 refusal, a GPF. S6ALI.LOG's first line is new
to the record: "ALIFONT: /FALIVE needs hardware MIDI,
RM+PM base 220h, no /FSALT", followed by the
exception dump (EIP=00126620, bytes FF 1D … = an
indirect call through a pointer slot).

**Ruling on the vehicle (this seat, as asked):**
- *Where /PM0 died:* inside the main invocation's
  ALIFONT init — not at any /FALINATIVE admission
  stage (no fail= line, no refusal text in the log)
  and not in the /FLOAD step (never reached; the
  crash precedes it). The ALIFONT string family in
  the pinned binary is the bank-loader's vocabulary,
  and its requirement is the tell: it demands
  "RM+PM base 220h", and /PM0 by construction
  degrades the PM side. So the seat's option (b),
  refined: an ALIFONT-under-/PM0 interaction in the
  main load. Not (a): the /FALINATIVE path never got
  to speak. The indirect-call fault is consistent
  with an entry the skipped PM install would have
  filled (inference, labelled).
- */PM0 as specced is retired.* Not merely
  unreliable — structurally self-defeating for this
  stack: the flag removes support another armed
  component (/FALIVE's ALIFONT) requires. Do not
  re-run it.
- *No replacement batch is specced now,* because
  v5.4 answered the separation from the other side:
  PICCHK (b)=8D convicts the Fault #2/#3 mask family
  on direct machine evidence, which is what /PM0
  existed to separate. The ladder's next rung is
  the audit's three fixes (mask CLIENT_EFLAGS.IF in
  _net_drain_upcalls; SETIF=0 / mask IF before EOI;
  IVT 0x73 bridge or ATH5K polling-only), then a
  full-flags v5.4 re-run as verification. If the
  strangle persists with the mask fixed, Fault #1
  becomes prime and the vehicle then is /PM0 minus
  /FALIVE (dropping the flag whose requirements
  /PM0 cannot meet) — specced at that point, against
  the fixed stack, not parked now.

## Load-mask correction + ask-1 ruling (2026-12-21 16:17, BARE.LOG pulled and read firsthand by this seat)

**Correction to the v5.4 verdict as first filed:**
the mask was set during the LOAD, not during play.
The pulled BARE.LOG (18,486 B) shows the v5.4 run's
PIC read (a) — after the full stack, before DOOM —
already at **A1=8D**, read (b) 8D again. ATH5K ran
the whole session on its timer fallback; the
strangle was whole-session, not a decay. The same
log holds a second, earlier 8D pair: a v5.2-order
run that completed (audio registered with ATH5K
live, all gates and advisories OK — ALITRACE
included) and read (a)/(b) 8D/8D with a DOOM session
of rx=1, netisr=0 — starved from the first second.
And the v4 pair in the same log reads 85/85. So:
mask set in the audio load, in both orders, never
without audio. Also logged: v5.4 attempt 1 died at
ATHCONN **errorlevel=7** (the CONNFAIL capture
worked as specced), attempt 2 is the degraded run
above, its S6ALI snapshot a complete success;
BAREPM0's gate line reads VSBHDA-MAIN errorlevel=255
with the ALIFONT line + Exception 0D dump verbatim.

**Ask 1 — who masks IRQ 11: ruled from the pinned
binaries' own code** (all three pulled and read by
this seat; hashes match the v5 pins):
- **ALIASET.JLM — cleared as the writer.** Its only
  two port-A1h sites are READS: it samples the slave
  mask and the ELCR (port 4D1h) during route
  verification and branches on bit 3. It observes the
  mask; nowhere does it write it (no out-to-A1
  encoding exists in the module).
- **QPIEMU.DLL — cleared.** 2,560 B, no PIC-port
  code at all (zero A1/21/A0 access patterns).
- **VSBHDA.EXE — the only candidate that writes PIC
  mask state.** Its ALi-driver code only reads A1
  (the mask checks behind fail=start /
  fail=irq-delivery). But its PM trap core — the
  stack-switch trampoline at file offset 0x14C00 —
  restores the physical master mask (out 21h) from a
  supplied byte and re-enables virtual interrupts
  via INT 31h AX=0901h on exit, with a DX-addressed
  slave write in the same region: the VIRQ layer
  owns physical PIC state while traps are armed.
  The resting bit-3-set state is consistent with
  that layer programming the physical slave mask
  from its virtual mask image on the install/start
  path (the audit's strip-bit-3 rule covers
  game-originated trapped writes, not this path),
  or with it leaving in place a mask set by the V86
  reflection (BIOS IVT 0x73 stub) when the freshly
  started engine's first IRQ 11s arrived before the
  PM hook was fully armed. The binaries cannot fully
  separate those two sub-paths; both live inside
  "VSBHDA's VIRQ layer, at install/start" — which is
  the seat's candidate (VSBHDA's own doing at
  install). The fix surface is the audit's family
  #3 (SETIF/EOI + mask handling in that layer),
  with the IVT 0x73 bridge covering the reflection
  sub-path; the fix authors should look at the VIRQ
  layer's install-time mask image first.

Ask 2 (the /PM0 vehicle ruling) stands as delivered.

## URGENT CORRECTION (2026-12-21 16:33, FNDRIVE seat, verified against upstream VSBHDA d141496 source) — the 8D readings are the VPIC SHADOW; mask mechanism retracted; Fault #2 re-based on the IRQ 11 livelock

**The A1=8D readings are VSBHDA's virtual shadow,
not the physical PIC.** PICCHK runs in V86; with
VSBHDA resident its in-A1h traps to VPIC_Read, which
returns vpic.Mask[1] and never touches hardware
(VIRQ.C:117). VPIC_Init snapshots the cold A1 (0x8D)
at MAIN.C:544, BEFORE PIC_UnmaskIRQ(11) writes 0x85
to the real PIC via UntrappedIO_OUT (MAIN.C:607);
the shadow is never updated (VIRQ.C:168-169; a
trapped write likewise caches the caller's 0x8D at
VIRQ.C:54 before stripping bit 3 for hardware at
:61). **Physical A1 was 0x85, UNMASKED, in every
audio run** — proven in our own record: MIDI played
and ALIKICK reported moved=1, both impossible
without live hardware IRQ 11 service.

**Retracted:** the physical-mask claims in the
ba0f699 filing (v5.4 verdict's mechanism) and the
3c92cf1 ask-1 ruling in its physical claim ("the
mask writer is VSBHDA's VIRQ layer at
install/start"). What survives of 3c92cf1: the
ALIASET and QPIEMU writer-clearances (neither writes
the physical port — still true), the log facts
(reads, counters, drops), and the load-order fix.
This seat's share, owned: the ask-1 disassembly
walked through VPIC's shadow reads without
connecting them to PICCHK's own V86 reads, and the
MIDI-played contradiction was already in this seat's
evidence when the ruling was written.

**Fault #2's conviction STANDS, re-based** on the
review's mechanism: PM32 IRQ 11 → SwitchStackISR
chains via HDPMI's callrmproc to the BIOS INT 73h
stub (bypassing ATH5K's VMM_HOOK_V86_INT_CHAIN) →
BIOS A1 access traps through QPIEMU → VPIC round
trip → **AR2413 PISR never cleared → the unmasked
level line re-fires immediately**. A livelock per RX
frame: sub-1 FPS, MIDI starvation, 28% drops, the
rx=1 session, and Option 6's escalation to hard lock
all fit. v4's 85/85 pair remains the only physical
PIC reads in the log.

**The verification criterion is FALSIFIED.** V86
PICCHK prints 8D on any VSBHDA-resident run even
with all three fixes working. It must be replaced
before any verification run is specced: a Ring-0 A1
read (ATH5K-side, bypassing the V86 IOPB trap) or a
VSBHDA fix making VPIC_Init/PIC_UnmaskIRQ update
vpic.Mask[1]. **Both batches' PICCHK texts are
corrected in this commit** (BARE.BAT 13,840 B,
`7f8cee90…`; BARE-PM0.BAT 13,515 B, `4c58e30e…`):
the reads stay as shadow-state evidence, the headers
and branch lines now say so, and no verdict may rest
on them as physical mask state. No batch goes out
carrying "PICCHK 85h = pass."

**/PM0's crash is root-caused exactly** (review,
seat-verified): upstream MAIN.C:254 typo —
PTRAP_Uninstall_PortTraps(gvars.rm, gvars.rm) passes
rm as bPM; under /PM0 the HDPMI detect was skipped
(MAIN.C:491), HDPMIAPI_Entry null; ALIFONT refusal →
errexit → _hdpmi_set_cli_handler(NULL): mov ax,9
(EAX=9) + FF 1D through the null pointer — matching
the dump register-for-register. This seat's
(b)-refined filing was directionally right; the typo
is the mechanism. The review's cleaner Fault #1
vehicle: fix :254 and add a build switch to skip
the CliHandler install — tests #1 with full /FALIVE
and sound intact (a build-side vehicle, not a
batch).

**Fix order per the review:** (iii) first (IVT 0x73
bridge — mind HDPMI's 512-byte real-mode stack — or
polling-only as the 1-line proof), (i) mandatory
regardless, (ii) with the SETIF jitter caution.
**The v5.4 run cleared neither Fault #1 nor
NECXWR**; the post-fix 25–30 min soak decides both.

## Question 2 closed from source (2026-12-21 16:37, Neon delta review via the FNDRIVE seat, claims verified there at d141496)

Both sub-paths left open in the 3c92cf1 ruling are
**refuted from upstream source**:
- The file-offset 0x14C00 block this seat
  disassembled is STACKISR.ASM:85-92 — the /CF4
  CF_MASKPIT master-PIC PIT restore (port 21h only,
  inactive unless /CF4, a flag no run here passes).
  It is not a VIRQ mask-restore path.
- The MAIN.C install order (:544 VPIC_Init → :591
  SNDISR_Init → :597 traps armed → :607
  PIC_UnmaskIRQ → :608 AU_start) only reads A1 and
  clears bit 3, with hook + strip armed BEFORE
  unmask and DMA start — there is no window for an
  unhooked IRQ 11 to reach the BIOS stub, and
  **nobody writes a physical A1 mask at install**.

Question 2 is therefore closed completely: the
physical PIC was unmasked throughout every audio
run, and the only A1 state PICCHK ever reported
post-VSBHDA was the VPIC shadow. Interleaved V86
PICCHK is confirmed useless post-VSBHDA — no boot
will be spent on it (the stepped-PICCHK diagnostic
this seat contemplated at 16:17 was never specced,
and now never will be); the Ring-0 A1 read stands
as the verification instrument, as the corrected
batches (c316364) already record.
