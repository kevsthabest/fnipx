# FNIPX

An IPX-over-UDP gaming shim for the DynaBook: period DOS games see a real
IPX interface (INT 7Ah), while underneath the frames tunnel through the
FNSTACK resident stack to a DOSBox IPXNET server — so real hardware and
DOSBox play the same multiplayer games.

- **SPEC.md** — the locked design (v0.1): INT 7Ah subset, IPXNET client
  contract, acceptance tests (DOOM, Transport Tycoon Deluxe).
  Appendix A is the Step 1 DOSBox interop audit: the verified IPXNET
  wire framing the shim is built against.
- **PLAN.md** — steps and prerequisites. Current state: **Step 2
  (shim implementation) in progress** — first build done, emulator
  tests green; see Handoff.md.
- **Handoff.md** — claim log and current state. Read it before starting;
  update it when you stop.

## Build and test

```
python3 build.py                    # NASM -> FNIPX.COM (size + SHA-256)
python3 -m pytest tests/ -q         # Unicorn harness, needs `unicorn`
```

Usage on a DOS machine with FNSTACK loaded:
`FNIPX <server-ipv4> [server-port] [local-port]` — defaults 213 and
8025. The shim registers with the IPXNET server at load time and goes
resident only after the server assigns its address.

Transport: `kevsthabest/fnstack`. Sibling: `kevsthabest/fndrive`.
