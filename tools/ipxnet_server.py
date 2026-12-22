#!/usr/bin/env python3
"""A minimal IPXNET server implementing SPEC Appendix A.

This is the DOSBox IPXNET relay, re-implemented from the verified
framing in SPEC.md Appendix A (which was audited against the DOSBox
source, not against this file — this server is a test peer for FNIPX,
never the normative reference; the live-instance checks in Appendix
A.8 still belong to a real DOSBox STARTSERVER).

Behaviour, per Appendix A:
- One UDP datagram is one raw IPX packet; datagrams over 1424 bytes
  or of zero length are silently dropped.
- A packet whose dest socket is 2 and whose dest node host is 0 is a
  registration request: the sender's observed endpoint is stored in
  the first free of 16 slots and acknowledged with a header-only
  packet assigning network 0 and node = that observed endpoint.
  Registrations are never relayed, and slots are never freed.
- A packet whose dest node host is 0xFFFFFFFF is relayed to every
  registered client except the one matching the header's *source*
  PackedIP.
- Any other packet is relayed verbatim to the registered client whose
  observed endpoint equals the dest PackedIP; no match, no relay.

The relay logic lives in IpxnetCore.handle_datagram, a pure function
of (datagram, sender endpoint) -> [(datagram, endpoint)], so the
tests exercise the whole protocol without sockets. IpxnetServer is
the thin UDP wrapper used on a real network.

Usage: python3 tools/ipxnet_server.py [--port 213] [--host 0.0.0.0]
"""
import argparse
import socket
import struct
import sys

MAX_PACKET = 1424
SLOTS = 16
HDR = 30


def packed_ip(endpoint):
    """(host, port) -> the 6-byte PackedIP used in IPX node fields."""
    host, port = endpoint
    return socket.inet_aton(host) + struct.pack(">H", port)


def unpack_node(node):
    """6-byte node field -> (host, port)."""
    return (socket.inet_ntoa(node[0:4]), struct.unpack(">H", node[4:6])[0])


class IpxnetCore:
    def __init__(self, server_port=213, log=None):
        self.server_port = server_port
        self.clients = [None] * SLOTS   # observed endpoints, first-fit
        self.log = log or (lambda msg: None)

    def _register(self, endpoint):
        # First-fit allocation, scanning in slot order: a free slot
        # found before an existing entry for the same endpoint wins,
        # which is Appendix A.5's duplicate-slot hazard, reproduced
        # so tests and guests see DOSBox's real behaviour.
        for i, current in enumerate(self.clients):
            if current is None or current == endpoint:
                self.clients[i] = endpoint
                ack = struct.pack(">HHBB", 0xFFFF, HDR, 0, 0)
                ack += b"\x00" * 4                       # dest network 0
                ack += packed_ip(endpoint)               # dest node
                ack += struct.pack(">H", 2)              # dest socket 2
                ack += struct.pack(">I", 1)              # src network 1
                ack += b"\x00" * 4 + struct.pack(">H", self.server_port)
                ack += struct.pack(">H", 2)              # src socket 2
                self.log(f"registered {endpoint} in slot {i}")
                return [(ack, endpoint)]
        self.log(f"registration from {endpoint}: table full, no ack")
        return []

    def handle_datagram(self, data, endpoint):
        """One inbound datagram -> a list of (datagram, endpoint) sends."""
        if len(data) == 0 or len(data) > MAX_PACKET or len(data) < HDR:
            return []                                    # dropped (A.1)
        dest_node = data[10:16]
        dest_socket = struct.unpack(">H", data[16:18])[0]
        # Registration: the server's only two tests (A.3).
        if dest_socket == 2 and dest_node[0:4] == b"\x00" * 4:
            return self._register(endpoint)
        if dest_node[0:4] == b"\xff" * 4:
            # Broadcast: relay to all but the header-source PackedIP.
            source = unpack_node(data[22:28])
            return [(data, client) for client in self.clients
                    if client is not None and client != source]
        target = unpack_node(dest_node)
        return [(data, client) for client in self.clients
                if client == target]


class IpxnetServer:
    """UDP wrapper around IpxnetCore."""

    def __init__(self, host="0.0.0.0", port=213, log=None):
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.bind((host, port))
        self.host, self.port = self.sock.getsockname()
        self.core = IpxnetCore(server_port=self.port, log=log)

    def close(self):
        self.sock.close()

    def handle_one(self, timeout=None):
        self.sock.settimeout(timeout)
        try:
            data, endpoint = self.sock.recvfrom(2048)
        except socket.timeout:
            return False
        for payload, dest in self.core.handle_datagram(data, endpoint):
            self.sock.sendto(payload, dest)
        return True

    def serve_forever(self):
        print(f"IPXNET server on {self.host}:{self.port}", flush=True)
        while True:
            self.handle_one()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default="0.0.0.0")
    parser.add_argument("--port", type=int, default=213)
    args = parser.parse_args()
    server = IpxnetServer(args.host, args.port,
                          log=lambda m: print(m, flush=True))
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
