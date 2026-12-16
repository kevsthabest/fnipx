#!/usr/bin/env python3
"""Host peer for the FNIPX QEMU guest run.

One process plays three roles on the isolated 192.0.2.0/24 test LAN:

1. The wire: QEMU's socket netdev (stream mode, length-prefixed
   frames) connects here; this script answers ARP for 192.0.2.1 and
   shuttles UDP datagrams between the guest's ethernet frames and
   the IPXNET core. Guest UDP to 192.0.2.1:213 is fed to the core
   with the guest's own (ip, port) as its endpoint, exactly as a
   real server would observe it.
2. The server: tools/ipxnet_server.IpxnetCore, unmodified.
3. The other game: a host IPXNET client that registers, broadcasts
   a "FNIPX?" discovery until FNTEST answers "FNIPX!", then sends a
   unicast "DONE" to FNTEST's node and logs HOSTPEER PASS.

Guest-side evidence is FNTEST's own output (guest/FNTEST.ASM); this
script's log is the host half. See guest/README.md for the full run.
"""
import socket
import struct
import sys
import threading
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
from ipxnet_server import IpxnetCore, packed_ip  # noqa: E402

LISTEN = ("127.0.0.1", 10099)
HOST_IP = "192.0.2.1"
GUEST_IP = "192.0.2.2"
HOST_MAC = bytes.fromhex("525400120201")
IPXNET_PORT = 213
HOST_CLIENT = (HOST_IP, 40000)
GAME_SOCKET = 0x869B


def log(msg):
    print(f"[host_peer] {msg}", flush=True)


def checksum(data):
    if len(data) % 2:
        data += b"\x00"
    total = sum(struct.unpack(f">{len(data) // 2}H", data))
    total = (total >> 16) + (total & 0xFFFF)
    total += total >> 16
    return (~total) & 0xFFFF


_ip_id = [0x1000]


def udp_frame(src_ip, src_port, dst_ip, dst_port, payload, dst_mac):
    # Identification increments and the DF flag is set, matching the
    # frame shape FNSTACK's own guest peer (vpeer.py) proved against
    # this stack build.
    _ip_id[0] += 1
    udp_len = 8 + len(payload)
    pseudo = (socket.inet_aton(src_ip) + socket.inet_aton(dst_ip)
              + struct.pack(">BBH", 0, 17, udp_len))
    udp_hdr = struct.pack(">HHHH", src_port, dst_port, udp_len, 0)
    udp_sum = checksum(pseudo + udp_hdr + payload)
    udp_hdr = struct.pack(">HHHH", src_port, dst_port, udp_len, udp_sum)
    ip_len = 20 + udp_len
    ip_hdr = struct.pack(">BBHHHBBH", 0x45, 0, ip_len, _ip_id[0], 0x4000,
                         64, 17, 0)
    ip_hdr += socket.inet_aton(src_ip) + socket.inet_aton(dst_ip)
    ip_sum = checksum(ip_hdr)
    ip_hdr = struct.pack(">BBHHHBBH", 0x45, 0, ip_len, _ip_id[0], 0x4000,
                         64, 17, ip_sum)
    ip_hdr += socket.inet_aton(src_ip) + socket.inet_aton(dst_ip)
    return dst_mac + HOST_MAC + struct.pack(">H", 0x0800) + ip_hdr + udp_hdr + payload


def ipx_packet(dest_node, dest_socket, src_node, src_socket, payload=b""):
    total = 30 + len(payload)
    pkt = struct.pack(">HHBB", 0xFFFF, total, 0, 0)
    pkt += b"\x00" * 4 + dest_node + struct.pack(">H", dest_socket)
    pkt += b"\x00" * 4 + src_node + struct.pack(">H", src_socket)
    return pkt + payload


class Bridge:
    def __init__(self, conn):
        self.conn = conn
        self.core = IpxnetCore(server_port=IPXNET_PORT, log=log)
        self.guest_mac = None
        self.host_node = None
        self.guest_node = None
        self.done_sent = False
        self.stop = False
        # The host client registers up front; its node is its own
        # endpoint packed, assigned by the core's ack.
        sends = self.core.handle_datagram(
            ipx_packet(b"\x00" * 6, 2, b"\x00" * 6, 2), HOST_CLIENT)
        for payload, _dest in sends:
            self.host_node = payload[10:16]
        log(f"host client registered, node {self.host_node.hex()}")

    # -- frame IO ------------------------------------------------------
    def send_frame(self, frame):
        self.conn.sendall(struct.pack(">I", len(frame)) + frame)

    def frames(self):
        buf = b""
        while not self.stop:
            try:
                chunk = self.conn.recv(65536)
            except OSError:
                return
            if not chunk:
                return
            buf += chunk
            while len(buf) >= 4:
                (size,) = struct.unpack(">I", buf[:4])
                if len(buf) < 4 + size:
                    break
                yield buf[4:4 + size]
                buf = buf[4 + size:]

    # -- core delivery ---------------------------------------------------
    def deliver(self, sends):
        for payload, dest in sends:
            if dest == HOST_CLIENT:
                self.host_inbox(payload)
            elif dest[0] == GUEST_IP:
                frame = udp_frame(HOST_IP, IPXNET_PORT, dest[0], dest[1],
                                  payload, self.guest_mac)
                log(f"-> guest UDP :{dest[1]} {len(payload)} bytes "
                    f"{payload[:16].hex()}")
                self.send_frame(frame)
            else:
                log(f"core send to unexpected endpoint {dest}, dropped")

    def host_inbox(self, packet):
        if len(packet) >= 36 and packet[30:36] == b"FNIPX!":
            self.guest_node = packet[22:28]
            log(f"reply from guest, node {self.guest_node.hex()}")
            if not self.done_sent:
                self.done_sent = True
                done = ipx_packet(self.guest_node, GAME_SOCKET,
                                  self.host_node, GAME_SOCKET, b"DONE")
                self.deliver(self.core.handle_datagram(done, HOST_CLIENT))
                log("HOSTPEER PASS")

    # -- guest frame handling --------------------------------------------
    def handle_frame(self, frame):
        if len(frame) < 14:
            return
        dst_mac, src_mac, ethertype = frame[0:6], frame[6:12], frame[12:14]
        self.guest_mac = src_mac
        if ethertype == b"\x08\x06":                       # ARP
            arp = frame[14:]
            if len(arp) >= 28 and arp[6:8] == b"\x00\x01":
                target_ip = socket.inet_ntoa(arp[24:28])
                if target_ip == HOST_IP:
                    reply = struct.pack(">HHBBH", 1, 0x0800, 6, 4, 2)
                    reply += HOST_MAC + socket.inet_aton(HOST_IP)
                    reply += src_mac + arp[14:18]
                    self.send_frame(src_mac + HOST_MAC + b"\x08\x06" + reply)
            return
        if ethertype != b"\x08\x00":                       # not IPv4
            return
        ip = frame[14:]
        ihl = (ip[0] & 0x0F) * 4
        if ip[9] != 17:                                    # not UDP
            return
        src_ip = socket.inet_ntoa(ip[12:16])
        dst_ip = socket.inet_ntoa(ip[16:20])
        src_port, dst_port = struct.unpack(">HH", ip[ihl:ihl + 4])
        udp_len = struct.unpack(">H", ip[ihl + 4:ihl + 6])[0]
        payload = ip[ihl + 8:ihl + udp_len]
        if dst_ip == HOST_IP and dst_port == IPXNET_PORT:
            log(f"<- guest UDP {src_ip}:{src_port} {len(payload)} bytes "
                f"{payload[:16].hex()}")
            sends = self.core.handle_datagram(payload, (src_ip, src_port))
            self.deliver(sends)
        else:
            log(f"guest UDP {src_ip}:{src_port} -> {dst_ip}:{dst_port} "
                f"({len(payload)} bytes) ignored")

    # -- discovery loop ----------------------------------------------------
    def discover(self):
        while not self.stop and not self.done_sent:
            pkt = ipx_packet(b"\xff" * 6, GAME_SOCKET, self.host_node,
                             GAME_SOCKET, b"FNIPX?")
            self.deliver(self.core.handle_datagram(pkt, HOST_CLIENT))
            time.sleep(2.0)

    def run(self):
        thread = threading.Thread(target=self.discover, daemon=True)
        thread.start()
        for frame in self.frames():
            self.handle_frame(frame)
        self.stop = True
        log("guest disconnected")


def main():
    listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind(LISTEN)
    listener.listen(1)
    log(f"listening on {LISTEN[0]}:{LISTEN[1]}")
    conn, _ = listener.accept()
    log("QEMU connected")
    Bridge(conn).run()
    return 0


if __name__ == "__main__":
    sys.exit(main())
