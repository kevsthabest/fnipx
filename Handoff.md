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

- `src/fnipx.asm` (NASM, single file) → `FNIPX.COM`: **5,342 bytes,
  SHA-256 `d91878f63db9e64787a54bb8071479731ec03c8b372ea08d6a5b74a5cf3ca96a`**
  (rebuilt with DOSBox-style ECB in-use marking on listen/send);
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
- Guest run prepared, not yet run: `tools/ipxnet_server.py` (an
  Appendix A IPXNET core, pure `handle_datagram`, + UDP wrapper;
  7 core tests pass — this sandbox blocks loopback UDP sends, so the
  wrapper is exercised by the guest run itself), `guest/FNTEST.ASM`
  → FNTEST.COM (1,551 bytes, SHA-256
  `a65e8457f9e8702c5dc478006be7542258a3a3ca029d627af9b86d688a36e839`),
  `guest/host_peer.py` (frame-level ARP/UDP bridge + IPXNET core +
  host client playing the second game), `guest/run.sh` and
  `guest/README.md` (topology, inputs, pass criteria: guest log
  `FNTEST PASS` + host log `HOSTPEER PASS`). Running it is a
  script-bearing guest stage and waits on the owner's typed go in
  this chat.

## Do not redo / do not re-derive

- IPXNET is a client-server relay (DOSBox STARTSERVER, UDP 213) with a
  registration handshake — not raw LAN broadcast. Settled; do not re-open.
- FNIPX owns no IP code; all UDP goes through FNSTACK's upcall model.
- DOSBox source + a live instance are the normative reference for the wire
  format — verify, don't paraphrase.

## Claim log

| Date | Who | Step claimed | Branch | State |
|---|---|---|---|---|
| 2026-12-16 | FNIPX seat | PLAN Step 1 — DOSBox interop audit (source verification; live-instance check pending) | agent/fnipx/step1-interop-audit | in progress — source audit done (SPEC Appendix A), live check pending the LAZYDOG DOSBox peer |
| 2026-12-16 | FNIPX seat | PLAN Step 2 — shim implementation against the FNSTACK API contract (draft PR #1, as-is) | agent/fnipx/step2-shim | in progress — first build + emulator tests done (below); guest run with the real FNSTACK.COM and the Step 1 live checks still owed |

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
