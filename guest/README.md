# FNIPX guest run (QEMU / FreeDOS)

The Step 2 guest evidence: the real FNSTACK resident and FNIPX.COM
in a FreeDOS guest, talking IPX through the tunnel to a host peer —
the same shape as the DynaBook + DOSBox setup, with the host side
standing in for DOSBox until the Appendix A.8 live checks run
against a real STARTSERVER.

## Topology

```
FreeDOS guest (QEMU, ISA NE2000, packet driver at INT 60h)
  FNBENCH.COM   FNSTACK prototype, configured for 192.0.2.2,
                peer 192.0.2.1 (fnstack's configure.py)
  FNIPX.COM     the shim; registers with the IPXNET core at load
  FNTEST.COM    game-style probe: address check, broadcast receive,
                unicast reply, unicast receive (guest/FNTEST.ASM)
        |  ethernet frames over QEMU socket netdev (TCP :10099)
host_peer.py    ARP for 192.0.2.1 + UDP shuttle + IpxnetCore
                (tools/ipxnet_server.py) + a host IPXNET client
                playing the second game
```

Pass = the guest serial log shows `FNTEST PASS` (all four stages)
and the host log shows `HOSTPEER PASS`. Both logs plus the binary
hashes go into Handoff.md.

## Running it

Prerequisites: `qemu-system-i386`, `mtools`, `nasm`; a FNBENCH.COM
configured for the test lease; a bootable FreeDOS floppy image and
the Crynwr NE2000 driver (defaults in run.sh point at the paths the
FNSTACK 0.3j guest run proved in this sandbox; override with the
FNBENCH_COM / FREEDOS_IMG / NE2000_COM environment variables).

```
python3 build.py        # FNIPX.COM + guest/FNTEST.COM
./guest/run.sh
```

Notes:

- FNBENCH.COM is invoked directly, no EXEC shim — the 0.3k FreeCOM
  tail fix is what makes that possible, so this run also retests it.
- FNSTACK's configured peer is fixed, so the IPXNET core must live
  at 192.0.2.1 from the guest's point of view; host_peer.py is that
  peer at frame level because this sandbox has no tap device.
- This run does not replace the Appendix A.8 checks against a real
  DOSBox STARTSERVER on LAZYDOG; it proves FNIPX against the real
  FNSTACK and against the Appendix A core.
