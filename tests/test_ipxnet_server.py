#!/usr/bin/env python3
"""Tests for the IPXNET relay core in tools/ipxnet_server.py.

Clients are simulated endpoints talking to IpxnetCore.handle_datagram
directly — this sandbox blocks loopback UDP sends, and the pure-core
tests are deterministic besides. The framing used here is SPEC
Appendix A, the same one FNIPX.COM implements in the guest; the UDP
wrapper itself is exercised by the guest run, not here.
"""
import struct
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
from ipxnet_server import IpxnetCore, packed_ip  # noqa: E402

A = ("10.0.0.1", 5001)
B = ("10.0.0.2", 5002)
GHOST = ("10.0.0.99", 59999)


def header(dest_node, dest_socket, src_node, src_socket, payload=b""):
    total = 30 + len(payload)
    pkt = struct.pack(">HHBB", 0xFFFF, total, 0, 0)
    pkt += b"\x00" * 4 + dest_node + struct.pack(">H", dest_socket)
    pkt += b"\x00" * 4 + src_node + struct.pack(">H", src_socket)
    return pkt + payload


def registration_packet():
    return header(b"\x00" * 6, 2, b"\x00" * 6, 2)


class Client:
    """A simulated IPXNET client: an endpoint plus its assigned node."""

    def __init__(self, core, endpoint):
        self.core = core
        self.endpoint = endpoint
        self.node = None

    def register(self):
        sends = self.core.handle_datagram(registration_packet(), self.endpoint)
        assert len(sends) == 1
        ack, dest = sends[0]
        assert dest == self.endpoint
        assert len(ack) == 30
        assert ack[6:10] == b"\x00" * 4          # network 0 (A.3)
        self.node = ack[10:16]
        # The assigned node is our own endpoint as the server saw it.
        assert self.node == packed_ip(self.endpoint)
        return ack

    def send(self, packet):
        return self.core.handle_datagram(packet, self.endpoint)


@pytest.fixture()
def core():
    return IpxnetCore(server_port=213)


@pytest.fixture()
def pair(core):
    a, b = Client(core, A), Client(core, B)
    a.register()
    b.register()
    return a, b


def test_registration_ack_shape(core):
    ack = Client(core, A).register()
    assert ack[0:2] == b"\xff\xff"
    assert struct.unpack(">H", ack[2:4])[0] == 30
    assert ack[16:18] == b"\x00\x02"              # dest socket 2
    assert ack[28:30] == b"\x00\x02"              # src socket 2


def test_unicast_relay_is_verbatim(pair):
    a, b = pair
    packet = header(b.node, 0x869B, a.node, 0x869B, b"HELLO-B")
    assert a.send(packet) == [(packet, B)]


def test_broadcast_reaches_others_not_sender(pair):
    a, b = pair
    packet = header(b"\xff" * 6, 0x869B, a.node, 0x869B, b"ANYONE?")
    assert a.send(packet) == [(packet, B)]       # sender excluded (A.4)


def test_ping_is_relayed_as_broadcast(pair):
    a, b = pair
    ping = header(b"\xff" * 4 + b"\xff\xff", 2, a.node, 2)
    assert a.send(ping) == [(ping, B)]


def test_oversize_datagram_dropped(pair):
    a, b = pair
    packet = header(b.node, 0x869B, a.node, 0x869B, b"x" * 1400)
    assert len(packet) > 1424
    assert a.send(packet) == []


def test_unregistered_destination_dropped(pair):
    a, _b = pair
    packet = header(packed_ip(GHOST), 0x869B, a.node, 0x869B, b"BOO")
    assert a.send(packet) == []


def test_registration_is_never_relayed(pair):
    a, _b = pair
    # A registration-shaped packet from a third endpoint is consumed
    # as a registration (and acked to itself), never relayed (A.3).
    c = ("10.0.0.3", 5003)
    sends = a.core.handle_datagram(registration_packet(), c)
    assert len(sends) == 1 and sends[0][1] == c
