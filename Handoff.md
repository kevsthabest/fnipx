# FNIPX — Handoff

Coordination file for everyone working on this project. Claim a step here
before starting it; leave the result here when you stop.

## Current state (2026-12-16)

- Spec locked: FNIPX v0.1 (SPEC.md). Packaging ruled: separate TSR, own
  repo. Acceptance titles ruled: DOOM + Transport Tycoon Deluxe.
- No code yet. Blocked on FNSTACK Phase 0 (the stack spike in
  `kevsthabest/fnstack`) and its API contract note.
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
| 2026-12-16 | FNIPX seat | PLAN Step 1 — DOSBox interop audit (source verification; live-instance check pending) | agent/fnipx/step1-interop-audit | claimed |
| — | — | Steps 2+ (blocked on FNSTACK Phase 0) | — | open |

## Open items

- DOSBox variant for the test peer (stock / Staging / -X) — pick at the
  interop audit; the wire target is the same.
