# FNIPX — Handoff

Coordination file for everyone working on this project. Claim a step here
before starting it; leave the result here when you stop.

## Current state (2026-12-16)

- Spec locked: FNIPX v0.1 (SPEC.md). Packaging ruled: separate TSR, own
  repo. Acceptance titles ruled: DOOM + Transport Tycoon Deluxe.
- No code yet. Shim implementation (PLAN Step 2+) blocked on FNSTACK
  Phase 0 (the stack spike in `kevsthabest/fnstack`) and its API
  contract note.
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
| — | — | Steps 2+ (blocked on FNSTACK Phase 0) | — | open |

## Open items

- DOSBox variant for the test peer: audit target was the vanilla /
  DOSBox Staging UDP lineage (SPEC Appendix A) — use Staging (or
  vanilla) for the LAZYDOG test peer so the live checks in Appendix A.8
  test the audited wire.
- Live-instance half of Step 1 (SPEC Appendix A.8, four checks) — owed
  when a DOSBox `IPXNET STARTSERVER` peer exists on LAZYDOG.
- FNSTACK input from this audit: FNIPX needs a **stable UDP source
  port** for a whole session (its server-observed endpoint *is* its IPX
  node address, SPEC Appendix A.3) — for the FNSTACK API contract note,
  via that project's handoff, when it is written.
