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

## Appendix A — Verified IPXNET wire framing (PLAN Step 1 amendment, 2026-12-16)

Added per §4 and PLAN Step 1. This appendix does not change the locked
design; it replaces §4's summary with the framing verified against the
DOSBox source, which §4 names as normative. Where this appendix and §4
differ in detail, this appendix governs Step 2.

**Sources read firsthand (2026-12-16):** DOSBox Staging, git
`59ea9c99286a5e1d54d5a22ab456defba34ed2e0` — `src/hardware/network/ipx.h`,
`ipx.cpp`, `ipxserver.h`, `ipxserver.cpp`, `net_defs.h`. These files carry
the 2002–2021 DOSBox Team lineage that vanilla DOSBox ships; the address
encoding below is independently corroborated by fragglet's `udpipx` /
`ipxbox` implementations of the same protocol. **Live-instance check:
PENDING** — no DOSBox is set up in the audit environment and the LAZYDOG
test peer (PLAN prerequisite 2) does not exist yet. The live checks owed
are listed in A.8; until they pass, this appendix is *source-verified,
not live-verified*.

### A.1 Transport and encapsulation

- One UDP datagram carries exactly one complete IPX packet: the raw IPX
  header (A.2) followed by the payload, with **no tunnel header, length
  prefix, or extra checksum**. The server relays the datagram **verbatim**
  — it rewrites no header field and forwards using the datagram's actual
  length, never the header's length field.
- Server endpoint: UDP port **213 by default**; `IPXNET STARTSERVER
  <port>` and `IPXNET CONNECT <host> <port>` both accept an alternate
  port, so FNIPX takes the port as configuration, defaulting to 213.
- Maximum IPX packet size is **1424 bytes total** (`IPXBUFFERSIZE`,
  header included). The server silently drops longer and zero-length
  datagrams; the DOSBox client refuses to send a packet that would
  exceed 1424 (completion `COMP_UNDELIVERABLE`).

### A.2 IPX header layout (30 bytes, all multi-byte fields big-endian)

| Offset | Size | Field |
|---|---|---|
| 0 | 2 | Checksum — always `0xFFFF` on packets DOSBox emits |
| 2 | 2 | Length — total packet size, header included |
| 4 | 1 | Transport control — 0 |
| 5 | 1 | Packet type — set by the game; the relay ignores it |
| 6 | 4 | Destination network |
| 10 | 6 | Destination node — in IPXNET this slot carries a **PackedIP**: 4 bytes IPv4 address (network order) + 2 bytes UDP port (network order) |
| 16 | 2 | Destination socket |
| 18 | 4 | Source network |
| 22 | 6 | Source node — PackedIP, same encoding as destination |
| 28 | 2 | Source socket |

The "IPX node address" in IPXNET is therefore not a MAC-like identifier:
it is the client's UDP endpoint (IPv4 + port) packed into the 6-byte node
field, and the server routes by unpacking it.

### A.3 Registration handshake

**Request** — the client sends one header-only packet (30 bytes) from an
ephemeral UDP source port to the server:

| Field | Value |
|---|---|
| Checksum / Length / TransControl | `0xFFFF` / 30 / 0 |
| Packet type | Not set by the DOSBox client (indeterminate) and not checked by the server; FNIPX sends 0 for determinism |
| Dest network / node / socket | 0 / host `0.0.0.0`, port 0 / **2** |
| Src network / node / socket | 0 / host `0.0.0.0`, port 0 / **2** |

The server recognises a registration packet by exactly two tests:
**destination socket == 2 and destination node host == 0**. Any datagram
meeting both is consumed as a registration and never relayed — socket 2
is therefore reserved on the virtual network. The client sends the
request once and waits up to **5 seconds** for the reply; there is no
automatic resend (see the duplicate-slot hazard in A.5 before adding one).

**Reply (ack)** — the server sends one header-only packet (30 bytes) to
the client's *actual UDP source endpoint as observed by the server* (not
to any address the request claimed):

| Field | Value |
|---|---|
| Checksum / Length / TransControl / Packet type | `0xFFFF` / 30 / 0 / 0 |
| Dest network | **0** |
| Dest node | PackedIP of the client, as observed by the server |
| Dest socket | 2 |
| Src network | 1 |
| Src node | PackedIP of the server identity: host `0.0.0.0`, port = server UDP port |
| Src socket | 2 |

**Address assignment:** the client adopts the reply's **destination node**
as its IPX node and the reply's **destination network (0)** as its IPX
network — so every client's internetwork address is network
`0x00000000`, node = its own server-observed IPv4:port. (The reply's
source network 1 is not adopted by the DOSBox Staging client.) The
DOSBox client accepts the first reply datagram of ≥ 30 bytes without
validating sender or fields; FNIPX need not copy that laxness, only the
address rule. Note the assigned node embeds the client's UDP source
port: if FNIPX's FNSTACK source port changes mid-session, its node
address changes with it and the server's registered endpoint goes stale
— FNIPX requires a stable FNSTACK UDP source port for the session
(feeds the FNSTACK contract, §5 of this spec).

### A.4 Relay semantics

- **Unicast:** the server forwards the datagram to the registered client
  whose observed endpoint equals the destination PackedIP (host *and*
  port) in the header. Network fields are never consulted. No matching
  registration → the packet is silently dropped.
- **Broadcast:** if the destination node **host** is `0xFFFFFFFF`, the
  server forwards the datagram to **every registered client except the
  sender**. The port half of the destination node, the destination
  network, and the destination socket are not tested for this decision.
  Sender exclusion compares the header's *source* PackedIP against each
  registration (host and port) — so a sender whose source node field is
  not exactly its assigned PackedIP may receive its own broadcast back
  or cause another client to be skipped. FNIPX, like the DOSBox client,
  must overwrite the source network/node/socket in every outgoing packet
  with its assigned address and the ECB's socket (DOSBox does this in
  fragment 0 at send time; the game-supplied source fields are ignored).
- The server does **not** check that a relayed packet's sender is
  registered; registration only creates the routing entry.
- **Receiving clients dispatch on destination socket only** — not on
  network or node — to a listening ECB for that socket; a packet for a
  socket with no listening ECB is dropped ("RX Packet loss" in DOSBox).

### A.5 Server registration table — limits and quirks

- **16 slots** (`SOCKETTABLESIZE` in `ipxserver.h`), first-fit. The
  server host's own DOSBox consumes one slot: `STARTSERVER` self-connects
  as a client to `localhost`, leaving 15 for remote clients.
- **No deregistration and no timeout exist.** A slot, once connected, is
  held until the server stops; `IPXNET DISCONNECT` is purely local to the
  client. The 17th registration receives no ack and the client times out.
- **Duplicate registration hazard:** the server's scan allocates the
  first free slot *before* it tests later slots for a reconnect match, so
  re-registering while any slot is free consumes an **additional** slot
  rather than refreshing the existing one. The reconnect path (matched
  on the PackedIP claimed in the request's *source* node, which a DOSBox
  client sends as 0:0 — so it effectively never matches) is only reached
  when all earlier slots are occupied, and even then it updates only the
  stored port, not the host. Operational rule for FNIPX: **register
  exactly once per session**; treat a lost ack as a failed session, not
  as a cue to retry blindly.
- **Live confirmation (A.8 check 4, 2026-12-16, DOSBox 0.74):**
  re-registering from the same endpoint (192.168.2.60:8025) after a
  reboot consumed a second slot — `IPXNET STATUS` listed the
  endpoint twice. The hazard is real on the live build, exactly as
  the source reading predicted.

### A.6 Ping (IPXNET PING)

A header-only packet: destination network 0, destination node host
`0xFFFFFFFF` port `0xFFFF`, destination socket 2, source network 0,
source node = sender's assigned node, source socket 2, packet type 0.
The server relays it as a broadcast (A.4). A receiving client intercepts
a socket-2 packet whose destination host is `0xFFFFFFFF` and port is
`0xFFFF` (it is **not** delivered to an ECB) and answers with the same
header shape addressed back to the original source PackedIP. FNIPX
should implement the ping reply: DOSBox peers use `IPXNET PING` as their
connectivity check, and a FNIPX node that never answers looks dead.

### A.7 Client behaviours FNIPX mirrors (DOSBox client, for game fidelity)

- Outgoing: checksum forced to `0xFFFF`; length field rewritten to the
  true total size; source address/socket overwritten per A.4.
- A packet addressed to the client's own network+node is looped back
  locally and **not** sent to the server; a broadcast packet is sent to
  the server *and* delivered locally to the sender's own listening ECBs.
  FNIPX mirrors both — games may listen for their own broadcasts.
- SPX install check (INT 7Ah function 0x10) returns "not installed",
  consistent with SPEC §5.

### A.8 Live checks owed (when the LAZYDOG DOSBox peer exists)

1. Registration against a live `STARTSERVER` (Staging and, if chosen,
   vanilla) — capture the ack and confirm A.3 byte-for-byte, including
   the adopted network value.
2. Broadcast discovery between two live DOSBox clients with FNIPX
   observing the relayed frames unchanged.
3. `IPXNET PING` from a DOSBox peer answered by FNIPX (A.6).
4. Re-registration behaviour (A.5) confirmed or corrected against the
   live build actually chosen as the test peer.

*End of FNIPX spec v0.1 (locked), with Appendix A added 2026-12-16.*
