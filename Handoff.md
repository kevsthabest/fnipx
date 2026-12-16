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
| — | — | (blocked on FNSTACK Phase 0) | — | open |
| 2026-12-16 | Luna (FNSTACK seat) | File DynaBook hardware findings against the Step 2 shim (evidence note, no code change) | agent/fnstack/hardware-findings | released |

## Open items

- DOSBox variant for the test peer (stock / Staging / -X) — pick at the
  interop audit; the wire target is the same.

## Hardware findings from FNSTACK Phase 0 (filed by the FNSTACK seat, 2026-12-16)

Evidence base: FNSTACK repo, Handoff entry 0.3t (DynaBook, Option 6 /
AGENTD profile, ATHPKT at INT 60h). The binary tested is this repo's
guest-verified build at de7847a: FNIPX.COM 5,317 bytes, SHA-256
965d2653bb666cfa9bcd559ff2f4f9bc8f38afe006432f44ecdb01f6ff4e158d,
staged to C:\FNTEST via AGENTD and hash-verified on the machine.

Finding 1 — install failure paths leak the FNSTACK consumer
registration and UDP socket. A run that registers with FNSTACK and
then fails (the no-ack exit, and apparently the open-fail exit) never
closes the socket (AL=11h) or unregisters (AL=03h). Reproduced on
hardware across three boots: after one failed install, FNIPX retries
fail at consumer registration ("FNSTACK consumer registration
failed"), and FNSTACK's own /T self-test also fails its lease check
in the same boot. The registered callback pointer is left dangling
into freed memory. Fix owed: close + unregister on every exit path
after a successful registration.

Finding 2 — the IPXNET registration exchange gets no reply on the
real link, while every other leg is proven. Setup: FNSTACK resident
(FNBENCH build, 192.168.2.60, peer 192.168.2.148), the Appendix A
relay (tools/ipxnet_server.py) listening on the host PC at
192.168.2.148:213, an inbound firewall allow for UDP 213 in place,
and the relay proven live by a local registration probe (30-byte ack,
slot logged). Across three boots, `lh fnipx.com 192.168.2.148`
printed "FNIPX: no registration reply from the IPXNET server." and
the relay's log shows no datagram from the DynaBook. In a clean boot
with no FNIPX attempt, FNSTACK /T passed on the same hardware and
link (peer log: TCP PASS, UDP PASS — ARP, TCP HEALTH, UDP echo).
The stack, the relay, the firewall and the network are each proven;
the fault is inside FNIPX's registration exchange on the real link
(packet construction, send/receive discipline, or timeout budget
against real ARP and Wi-Fi latency — the guest run exercised the
same code only against the in-process Appendix A core). Root-cause
work belongs to this seat.

Context for the S6CHECK /M acceptance evidence: baseline largest
free block 611 KiB; with FNSTACK resident 588 KiB. No combined
reading exists because FNIPX would not stay resident (Finding 2);
FNIPX's own resident size stands at 4,896 bytes from the guest
install.
