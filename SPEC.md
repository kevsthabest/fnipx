# FNIPX — IPX-over-UDP Gaming Shim

**Spec v0.1 — LOCKED 2026-12-16 (derived from FNSTACK-SPEC §5, ruled the same
day). Build authorization is separate; this lock freezes the design.**

## 1. Purpose

A DOS TSR that gives period games a real IPX interface (INT 7Ah) on the
DynaBook, tunnelling IPX over UDP via **FNSTACK** (separate project), wire-
compatible with **DOSBox IPXNET** — so real hardware and DOSBox instances play
the same multiplayer DOS games. The owner's stated use: gaming between the
DynaBook and DOSBox.

## 2. Shape

- A **separate TSR** on the FNSTACK API (ruled 2026-12-16): games-only boots
  load FNSTACK + FNIPX without FNDRIVE; drive boots are unaffected.
- FNIPX owns no IP code. All UDP goes through FNSTACK's asynchronous upcall
  delivery (ring buffer, stack-owned deferred path — FNSTACK-SPEC §3), which
  is the delivery shape IPX's ECB/ESR model requires.

## 3. DOS-facing interface

The INT 7Ah IPX API subset period games exercise, ECB-based:

- IPX open socket / close socket (including the socket numbers games expect:
  DOOM's 0x869B-era conventions are the game's business; the shim serves
  arbitrary socket numbers per the IPX API)
- Send packet (ECB with fragment descriptors)
- Listen for packet (post ECB; completion + ESR invocation under FNSTACK's
  upcall discipline — never on the packet driver's interrupt stack)
- Cancel event, get local target, IPX presence/relinquish control calls as
  games probe them

Implemented against real game behaviour, not just the API document: DOOM is
the reference title, Transport Tycoon Deluxe the second (both ruled
2026-12-16).

## 4. Wire contract — DOSBox IPXNET client

- UDP port **213**. FNIPX is an IPXNET **client**: it registers with an
  IPXNET server (a DOSBox instance in STARTSERVER mode) via the registration
  handshake; the server assigns FNIPX's virtual IPX node address and relays
  frames between registered clients, including broadcast frames (peer
  discovery is broadcast — this is load-bearing for games).
- **No raw LAN broadcast, no bridge.** Blasting IPX frames onto the LAN
  reaches no DOSBox instance; the relay protocol is the interop.
- The server can be the gaming peer's DOSBox instance, or a lightweight
  third DOSBox instance on LAZYDOG when the session shape prefers it.
- **Normative reference: the DOSBox source and a live DOSBox instance.**
  Exact framing, the registration exchange, and address assignment are
  verified against both as the build's first step; divergences found are
  written back into this spec as amendments.

## 5. Non-goals

- No SPX (reliable sequenced) in v1 unless a target title proves to need it;
  if one does, that's an amendment with the title as evidence.
- No IPX routing between networks; one IPXNET virtual network per session.
- No FNSTACK changes beyond its locked API; gaps found go through the
  FNSTACK project's handoff, not local workarounds.

## 6. Acceptance

- **DOOM deathmatch:** DynaBook (hardware, Option 6 profile) ↔ DOSBox on
  LAZYDOG; hosting from both sides; ≥ 20 minutes; no desync attributable to
  the tunnel.
- **Transport Tycoon Deluxe multiplayer:** same shape, session established
  via in-game discovery (broadcast path exercised), stable play ≥ 20 minutes.
- **Coexistence:** FNIPX + FNSTACK resident together measured under the
  combined S6CHECK /M gate (FNSTACK-SPEC §4).

## 7. Dependencies

- FNSTACK Phase 0 (the stack spike) complete and its API contract note
  published — FNIPX codes against that contract.
- A DOSBox instance on LAZYDOG configured IPXNET STARTSERVER for testing.

---

*End of FNIPX spec v0.1 (locked).*
