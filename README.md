# FNIPX

An IPX-over-UDP gaming shim for the DynaBook: period DOS games see a real
IPX interface (INT 7Ah), while underneath the frames tunnel through the
FNSTACK resident stack to a DOSBox IPXNET server — so real hardware and
DOSBox play the same multiplayer games.

- **SPEC.md** — the locked design (v0.1): INT 7Ah subset, IPXNET client
  contract, acceptance tests (DOOM, Transport Tycoon Deluxe).
- **PLAN.md** — steps and prerequisites. Current state: **blocked on
  FNSTACK Phase 0**.
- **Handoff.md** — claim log and current state. Read it before starting;
  update it when you stop.

Transport: `kevsthabest/fnstack`. Sibling: `kevsthabest/fndrive`.
