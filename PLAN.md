# FNIPX — Plan

Status: spec locked 2026-12-16 (FNIPX v0.1, derived from FNSTACK-SPEC §5).
Acceptance titles ruled: DOOM (reference) and Transport Tycoon Deluxe.

## Prerequisites

1. **FNSTACK Phase 0 complete** (repo `kevsthabest/fnstack`), including
   its API contract note — FNIPX codes against the async upcall delivery
   model defined there.
2. **A test peer:** a DOSBox instance on LAZYDOG configured
   `IPXNET STARTSERVER`, with DOOM and Transport Tycoon Deluxe installed
   on both sides.

## Steps

1. **DOSBox interop audit.** Verify the IPXNET wire format against the
   DOSBox source and a live instance: registration handshake, node address
   assignment, frame relay, broadcast relay semantics. Write the verified
   framing back into SPEC.md as an amendment appendix — the spec's §4
   names the source + live instance as normative, not memory.
2. **Shim implementation.** FNIPX TSR on the FNSTACK API: INT 7Ah ECB
   subset (SPEC §3), completion/ESR strictly under FNSTACK's upcall
   discipline.
3. **First light:** two-player DOOM session, DynaBook hosting and joining,
   short session, logs collected both ends.
4. **Acceptance** (SPEC §6): DOOM deathmatch ≥ 20 min both hosting
   directions, no tunnel desync; Transport Tycoon Deluxe multiplayer via
   in-game discovery ≥ 20 min; combined S6CHECK /M measurement with
   FNSTACK recorded in Handoff.md.

## Standing constraints

- IPXNET is client-server relay — no LAN broadcast design, no bridge.
- ESRs are never invoked on the packet driver's interrupt stack
  (FNSTACK contract).
- SPX is out of v1 unless a target title proves to need it — if one does,
  stop and amend the spec with the title as evidence.
- Hardware claims require collected evidence (both ends' logs).
