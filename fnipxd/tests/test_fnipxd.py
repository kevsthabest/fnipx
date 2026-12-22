"""Unicorn x86-16 test harness for FNIPXD.COM and FNIPXDT.COM."""
from __future__ import annotations

import pathlib
import struct
import pytest
from unicorn import Uc, UC_ARCH_X86, UC_MODE_16, UC_HOOK_INTR, UC_HOOK_CODE
from unicorn.x86_const import (
    UC_X86_REG_AX, UC_X86_REG_BX, UC_X86_REG_CX, UC_X86_REG_DX,
    UC_X86_REG_SI, UC_X86_REG_DI, UC_X86_REG_BP, UC_X86_REG_SP,
    UC_X86_REG_CS, UC_X86_REG_DS, UC_X86_REG_ES, UC_X86_REG_SS,
    UC_X86_REG_IP, UC_X86_REG_EFLAGS,
)

ROOT = pathlib.Path(__file__).resolve().parent.parent
BIN_MAIN = ROOT / "FNIPXD.COM"
BIN_TELEM = ROOT / "FNIPXDT.COM"

PSP_SEG = 0x1000
PKT_SEG = 0x2000
DOS_SEG = 0x3000
SDA_SEG = 0x3100
APP_SEG = 0x4000
STACK_SEG = 0x5000

MY_IP = bytes([192, 168, 2, 60])
SRV_IP = bytes([192, 168, 2, 148])
MY_MAC = bytes([0x00, 0x11, 0x22, 0x33, 0x44, 0x55])
SRV_MAC = bytes([0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF])
ASSIGNED_NODE = bytes([192, 168, 2, 60, 0x1F, 0x59])  # 192.168.2.60 + port 8025


def linear(seg: int, off: int) -> int:
    return ((seg & 0xFFFF) << 4) + (off & 0xFFFF)


def ipv4_checksum(hdr: bytes) -> int:
    assert len(hdr) == 20
    s = 0
    for i in range(0, 20, 2):
        s += struct.unpack_from("<H", hdr, i)[0]
    while s >> 16:
        s = (s & 0xFFFF) + (s >> 16)
    return (~s) & 0xFFFF


def build_arp_frame(op: int, src_mac: bytes, src_ip: bytes, dst_mac: bytes, dst_ip: bytes) -> bytes:
    eth = (dst_mac if op == 2 else b"\xff" * 6) + src_mac + b"\x08\x06"
    arp = struct.pack("!HHBBH", 1, 0x0800, 6, 4, op) + src_mac + src_ip + dst_mac + dst_ip
    frame = eth + arp
    return frame.ljust(60, b"\x00")


def build_udp_ipx_frame(
    src_mac: bytes, dst_mac: bytes, src_ip: bytes, dst_ip: bytes,
    src_port: int, dst_port: int, ipx_payload: bytes,
) -> bytes:
    eth = dst_mac + src_mac + b"\x08\x00"
    udp_len = 8 + len(ipx_payload)
    ip_len = 20 + udp_len
    ip_hdr = bytearray(struct.pack("!BBHHHBBH4s4s", 0x45, 0, ip_len, 1, 0, 64, 17, 0, src_ip, dst_ip))
    ck = ipv4_checksum(bytes(ip_hdr))
    struct.pack_into("<H", ip_hdr, 10, ck)
    udp_hdr = struct.pack("!HHHH", src_port, dst_port, udp_len, 0)
    frame = eth + bytes(ip_hdr) + udp_hdr + ipx_payload
    return frame if len(frame) >= 60 else frame.ljust(60, b"\x00")


def build_ipx_hdr(dest_net: bytes, dest_node: bytes, dest_sock: int,
                  src_net: bytes, src_node: bytes, src_sock: int,
                  length: int = 30) -> bytes:
    return (
        struct.pack("!HHBB", 0xFFFF, length, 0, 0)
        + dest_net + dest_node + struct.pack("!H", dest_sock)
        + src_net + src_node + struct.pack("!H", src_sock)
    )


class DosHarness:
    def __init__(self, binary: pathlib.Path = BIN_MAIN):
        self.mu = Uc(UC_ARCH_X86, UC_MODE_16)
        self.mu.mem_map(0x00000, 0x100000)
        self.binary = binary.read_bytes()

        # State
        self.ivt_installed = {}
        self.pkt_handles: dict[int, tuple[bytes, int, int]] = {}
        self.next_handle = 1
        self.tx_frames: list[bytes] = []
        self.cant_send_remaining = 0
        self.auto_arp_reply = True
        self.auto_reg_ack = True
        self.exited = False
        self.exit_code: int | None = None
        self.tsr_paras: int | None = None
        self.freed_segs: list[int] = []
        self.stdout = bytearray()
        self.bios_tick = 100
        self.current_psp = 0x4100
        self.if_seen_set = False
        self.watch_if = False
        self.vga_writes: list[tuple[int, int]] = []
        self.pending_rx: list[bytes] = []
        self.ath_jlm_mode: str = "absent"  # "absent", "ok", "bad_magic"
        self.ath_hw_rx: list[bytes] = []
        self.ath_poll_calls: int = 0
        self.drop_reg_acks: int = 0
        self._deferred_ath_drain: bool = False

        self._init_memory()
        self.mu.hook_add(UC_HOOK_INTR, self._on_intr)

    def _init_memory(self):
        # BIOS tick at 0040:006C
        self.set_tick(self.bios_tick)
        # SDA current PSP at SDA_SEG:0010
        self.set_current_psp(self.current_psp)

        # Fake Packet Driver stub at PKT_SEG:0000 with "PKT DRVR" at +3
        pkt_stub = bytes([0xEB, 0x09, 0x90]) + b"PKT DRVR" + bytes([0xCF])
        self.mu.mem_write(linear(PKT_SEG, 0x0000), pkt_stub)
        self.set_ivt(0x60, PKT_SEG, 0x0000)

        # Default DOS / 2Fh / 20h / 21h stubs (just IRET, intercepted by hook_intr)
        self.mu.mem_write(linear(DOS_SEG, 0x0000), b"\xCF")
        for vec in (0x20, 0x21, 0x2F):
            self.set_ivt(vec, DOS_SEG, 0x0000)

        # Load COM image at PSP_SEG:0100
        self.mu.mem_write(linear(PSP_SEG, 0x0100), self.binary)
        # Environment segment at PSP[2Ch]
        self.mu.mem_write(linear(PSP_SEG, 0x002C), struct.pack("<H", 0x1800))

    def set_ivt(self, vec: int, seg: int, off: int):
        self.mu.mem_write(vec * 4, struct.pack("<HH", off, seg))

    def get_ivt(self, vec: int) -> tuple[int, int]:
        off, seg = struct.unpack("<HH", self.mu.mem_read(vec * 4, 4))
        return seg, off

    def set_tick(self, tick: int):
        self.bios_tick = tick & 0xFFFF
        self.mu.mem_write(linear(0x0040, 0x006C), struct.pack("<H", self.bios_tick))

    def set_current_psp(self, psp: int):
        self.current_psp = psp & 0xFFFF
        self.mu.mem_write(linear(SDA_SEG, 0x0010), struct.pack("<H", self.current_psp))

    def _iret_set_cf(self, cf: bool):
        sp = self.mu.reg_read(UC_X86_REG_SP)
        ss = self.mu.reg_read(UC_X86_REG_SS)
        flags = struct.unpack("<H", self.mu.mem_read(linear(ss, sp + 4), 2))[0]
        if cf:
            flags |= 1
        else:
            flags &= ~1
        self.mu.mem_write(linear(ss, sp + 4), struct.pack("<H", flags))

    def _on_intr(self, uc: Uc, intno: int, _user_data):
        if intno == 0x60:
            self._handle_pkt_int()
            return
        if intno == 0x21:
            # Check if FNIPXD hooked INT 21h and we are NOT coming from DOS_SEG
            seg, off = self.get_ivt(0x21)
            cs = self.mu.reg_read(UC_X86_REG_CS)
            if seg == PSP_SEG and cs != PSP_SEG:
                # Redirect to TSR's INT 21h handler by pushing return frame?
                # No — Unicorn delivers software INT to hook instead of IVT!
                # Handle DOS services directly when called from TSR or handle hook chaining manually.
                pass
            self._handle_dos_21()
            return
        if intno == 0x2F:
            ax = self.mu.reg_read(UC_X86_REG_AX)
            bx = self.mu.reg_read(UC_X86_REG_BX)
            seg, off = self.get_ivt(0x2F)
            if ax == 0x1684 and bx == 0xFD0A:
                if self.ath_jlm_mode != "absent":
                    self.mu.mem_write(linear(DOS_SEG, 0x0100), b"\xCD\xF0\xCB")
                    self.mu.reg_write(UC_X86_REG_ES, DOS_SEG)
                    self.mu.reg_write(UC_X86_REG_DI, 0x0100)
                else:
                    self.mu.reg_write(UC_X86_REG_ES, 0)
                    self.mu.reg_write(UC_X86_REG_DI, 0)
                return
            if ax == 0x7A00 and seg == PSP_SEG:
                self.mu.reg_write(UC_X86_REG_AX, (ax & 0xFF00) | 0xFF)
                self.mu.reg_write(UC_X86_REG_ES, PSP_SEG)
                # Find ipx_entry_far by invoking actual handler if needed; during install 2Fh isn't hooked yet
            return
        if intno == 0xF0:
            fl = self.mu.reg_read(UC_X86_REG_EFLAGS)
            self.mu.reg_write(UC_X86_REG_EFLAGS, fl & ~1)
            assert self.mu.reg_read(UC_X86_REG_AX) == 0x0030
            if self.ath_jlm_mode == "bad_magic":
                self.mu.reg_write(UC_X86_REG_BX, 0x1234)
                self.mu.reg_write(UC_X86_REG_AX, 0)
                return
            self.mu.reg_write(UC_X86_REG_BX, 0x575A)
            self.mu.reg_write(UC_X86_REG_AX, 0)
            self.ath_poll_calls += 1
            if self.ath_hw_rx:
                self._deferred_ath_drain = True
                self.mu.emu_stop()
            return
        if intno == 0x7A:
            # Software INT 7Ah -> jump into TSR int7a_handler via IRET frame
            seg, off = self.get_ivt(0x7A)
            sp = self.mu.reg_read(UC_X86_REG_SP)
            ss = self.mu.reg_read(UC_X86_REG_SS)
            ip = self.mu.reg_read(UC_X86_REG_IP)
            cs = self.mu.reg_read(UC_X86_REG_CS)
            fl = self.mu.reg_read(UC_X86_REG_EFLAGS) & 0xFFFF
            sp -= 6
            self.mu.mem_write(linear(ss, sp), struct.pack("<HHH", ip, cs, fl))
            self.mu.reg_write(UC_X86_REG_SP, sp)
            self.mu.reg_write(UC_X86_REG_CS, seg)
            self.mu.reg_write(UC_X86_REG_IP, off)
            return

    def _handle_pkt_int(self):
        ax = self.mu.reg_read(UC_X86_REG_AX)
        ah = (ax >> 8) & 0xFF
        fl = self.mu.reg_read(UC_X86_REG_EFLAGS)

        def set_cf(c: bool):
            self.mu.reg_write(UC_X86_REG_EFLAGS, (fl | 1) if c else (fl & ~1))

        if ax == 0x0600:
            es = self.mu.reg_read(UC_X86_REG_ES)
            di = self.mu.reg_read(UC_X86_REG_DI)
            self.mu.mem_write(linear(es, di), MY_MAC)
            set_cf(False)
        elif ah == 0x02:
            ds = self.mu.reg_read(UC_X86_REG_DS)
            si = self.mu.reg_read(UC_X86_REG_SI)
            cx = self.mu.reg_read(UC_X86_REG_CX)
            es = self.mu.reg_read(UC_X86_REG_ES)
            di = self.mu.reg_read(UC_X86_REG_DI)
            etype = bytes(self.mu.mem_read(linear(ds, si), cx))
            h = self.next_handle
            self.next_handle += 1
            self.pkt_handles[h] = (etype, es, di)
            self.mu.reg_write(UC_X86_REG_AX, h)
            set_cf(False)
        elif ah == 0x03:
            bx = self.mu.reg_read(UC_X86_REG_BX)
            self.pkt_handles.pop(bx, None)
            set_cf(False)
        elif ah == 0x04:
            if self.cant_send_remaining > 0:
                self.cant_send_remaining -= 1
                dx = self.mu.reg_read(UC_X86_REG_DX)
                self.mu.reg_write(UC_X86_REG_DX, (12 << 8) | (dx & 0xFF))
                set_cf(True)
                return
            ds = self.mu.reg_read(UC_X86_REG_DS)
            si = self.mu.reg_read(UC_X86_REG_SI)
            cx = self.mu.reg_read(UC_X86_REG_CX)
            frame = bytes(self.mu.mem_read(linear(ds, si), cx))
            self.tx_frames.append(frame)
            set_cf(False)
            # Queue auto-replies for ARP / registration during install
            if frame[12:14] == b"\x08\x06" and frame[20:22] == b"\x00\x01" and self.auto_arp_reply:
                self.pending_rx.append(build_arp_frame(2, SRV_MAC, SRV_IP, MY_MAC, MY_IP))
            elif frame[12:14] == b"\x08\x00" and self.auto_reg_ack and len(frame) >= 72:
                ipx = frame[42:72]
                if ipx[16:18] == b"\x00\x02" and ipx[10:16] == b"\x00" * 6:
                    if self.drop_reg_acks > 0:
                        self.drop_reg_acks -= 1
                    else:
                        ack = build_ipx_hdr(b"\x00\x00\x00\x00", ASSIGNED_NODE, 2,
                                            b"\x00\x00\x00\x00", b"\x00" * 6, 2)
                        self.pending_rx.append(
                            build_udp_ipx_frame(SRV_MAC, MY_MAC, SRV_IP, MY_IP, 213, 8025, ack)
                        )
        else:
            set_cf(True)

    def _handle_dos_21(self):
        ax = self.mu.reg_read(UC_X86_REG_AX)
        ah = (ax >> 8) & 0xFF
        al = ax & 0xFF
        if ah == 0x09:
            ds = self.mu.reg_read(UC_X86_REG_DS)
            dx = self.mu.reg_read(UC_X86_REG_DX)
            p = linear(ds, dx)
            while True:
                b = self.mu.mem_read(p, 1)[0]
                if b == ord("$"):
                    break
                self.stdout.append(b)
                p += 1
        elif ah == 0x02:
            dl = self.mu.reg_read(UC_X86_REG_DX) & 0xFF
            self.stdout.append(dl)
        elif ah == 0x35:
            seg, off = self.get_ivt(al)
            self.mu.reg_write(UC_X86_REG_ES, seg)
            self.mu.reg_write(UC_X86_REG_BX, off)
        elif ah == 0x25:
            ds = self.mu.reg_read(UC_X86_REG_DS)
            dx = self.mu.reg_read(UC_X86_REG_DX)
            self.set_ivt(al, ds, dx)
        elif ax == 0x5D06:
            self.mu.reg_write(UC_X86_REG_DS, SDA_SEG)
            self.mu.reg_write(UC_X86_REG_SI, 0x0000)
        elif ah == 0x49:
            self.freed_segs.append(self.mu.reg_read(UC_X86_REG_ES))
        elif ah == 0x31:
            self.tsr_paras = self.mu.reg_read(UC_X86_REG_DX)
            self.exit_code = al
            self.exited = True
            self.mu.emu_stop()
        elif ah == 0x4C:
            self.exit_code = al
            self.exited = True
            self.mu.emu_stop()

    def _run_code_until(self, start_seg: int, start_off: int, stop_addr: int, max_steps: int = 200000):
        self.mu.reg_write(UC_X86_REG_CS, start_seg)
        self.mu.reg_write(UC_X86_REG_IP, start_off)
        self.mu.emu_start(linear(start_seg, start_off), stop_addr, count=max_steps)

    def inject_rx_frame(self, frame: bytes) -> tuple[int, int]:
        """Invoke pkt_receiver with AX=0, copy frame if accepted, then AX=1. Returns (ES, DI)."""
        # Find registered receiver
        etype = frame[12:14]
        recv = None
        for h_etype, seg, off in self.pkt_handles.values():
            if h_etype == etype:
                recv = (seg, off)
                break
        assert recv is not None, f"No packet driver handle for ethertype {etype.hex()}"
        r_seg, r_off = recv

        # Save caller regs
        saved = {
            r: self.mu.reg_read(r) for r in (
                UC_X86_REG_AX, UC_X86_REG_BX, UC_X86_REG_CX, UC_X86_REG_DX,
                UC_X86_REG_SI, UC_X86_REG_DI, UC_X86_REG_BP, UC_X86_REG_SP,
                UC_X86_REG_CS, UC_X86_REG_DS, UC_X86_REG_ES, UC_X86_REG_SS,
                UC_X86_REG_IP, UC_X86_REG_EFLAGS,
            )
        }
        # Put a HLT sentinel at APP_SEG:F000
        sent_off = 0xF000
        self.mu.mem_write(linear(APP_SEG, sent_off), b"\xF4")

        def call_recv(ax_val: int, cx_val: int):
            self.mu.reg_write(UC_X86_REG_SS, STACK_SEG)
            self.mu.reg_write(UC_X86_REG_SP, 0x2000)
            self.mu.mem_write(linear(STACK_SEG, 0x1FFC), struct.pack("<HH", sent_off, APP_SEG))
            self.mu.reg_write(UC_X86_REG_SP, 0x1FFC)
            self.mu.reg_write(UC_X86_REG_AX, ax_val)
            self.mu.reg_write(UC_X86_REG_CX, cx_val)
            self.mu.reg_write(UC_X86_REG_DS, APP_SEG)
            self.mu.reg_write(UC_X86_REG_ES, 0)
            self.mu.reg_write(UC_X86_REG_DI, 0)
            self.mu.reg_write(UC_X86_REG_CS, r_seg)
            self.mu.reg_write(UC_X86_REG_IP, r_off)
            self.mu.emu_start(linear(r_seg, r_off), linear(APP_SEG, sent_off), count=50000)
            return self.mu.reg_read(UC_X86_REG_ES), self.mu.reg_read(UC_X86_REG_DI)

        es, di = call_recv(0, len(frame))
        if es != 0 or di != 0:
            self.mu.mem_write(linear(es, di), frame)
            call_recv(1, len(frame))

        for r, v in saved.items():
            self.mu.reg_write(r, v)
        return es, di

    def install(self, cmdline: str = " 192.168.2.60 192.168.2.148"):
        raw = cmdline.encode("ascii")
        self.mu.mem_write(linear(PSP_SEG, 0x0080), bytes([len(raw)]) + raw + b"\r")
        self.mu.reg_write(UC_X86_REG_CS, PSP_SEG)
        self.mu.reg_write(UC_X86_REG_DS, PSP_SEG)
        self.mu.reg_write(UC_X86_REG_ES, PSP_SEG)
        self.mu.reg_write(UC_X86_REG_SS, PSP_SEG)
        self.mu.reg_write(UC_X86_REG_SP, 0xFFFE)
        self.mu.reg_write(UC_X86_REG_IP, 0x0100)

        # Advance BIOS tick & inject queued auto-replies during install polling loops
        step_counter = [0]

        def on_code(uc, addr, size, _ud):
            step_counter[0] += 1
            if self.pending_rx and step_counter[0] % 40 == 0:
                uc.emu_stop()
            elif step_counter[0] % 400 == 0:
                self.set_tick(self.bios_tick + 5)

        h = self.mu.hook_add(UC_HOOK_CODE, on_code)
        try:
            for _ in range(400):
                if self.exited:
                    break
                if self._deferred_ath_drain:
                    self._deferred_ath_drain = False
                    while self.ath_hw_rx:
                        self.inject_rx_frame(self.ath_hw_rx.pop(0))
                if self.pending_rx:
                    frm = self.pending_rx.pop(0)
                    self.inject_rx_frame(frm)
                cs = self.mu.reg_read(UC_X86_REG_CS)
                ip = self.mu.reg_read(UC_X86_REG_IP)
                self.mu.emu_start(linear(cs, ip), 0xFFFFF, count=10000)
        finally:
            self.mu.hook_del(h)

    def call_ipx(self, bx: int, ax: int = 0, cx: int = 0, dx: int = 0,
                 si: int = 0, di: int = 0, es: int = APP_SEG,
                 via_far: bool = False, if_flag: int = 1) -> dict:
        sent_off = 0xF100
        self.mu.mem_write(linear(APP_SEG, sent_off), b"\xF4")

        self.mu.reg_write(UC_X86_REG_SS, STACK_SEG)
        sp_init = 0x1000
        flags = 0x0002 | (0x0200 if if_flag else 0)
        self.mu.reg_write(UC_X86_REG_EFLAGS, flags)
        self.mu.reg_write(UC_X86_REG_AX, ax)
        self.mu.reg_write(UC_X86_REG_BX, bx)
        self.mu.reg_write(UC_X86_REG_CX, cx)
        self.mu.reg_write(UC_X86_REG_DX, dx)
        self.mu.reg_write(UC_X86_REG_SI, si)
        self.mu.reg_write(UC_X86_REG_DI, di)
        self.mu.reg_write(UC_X86_REG_DS, APP_SEG)
        self.mu.reg_write(UC_X86_REG_ES, es)

        if via_far:
            # Query INT 2Fh AX=7A00h to get ES:DI far entry
            entry_seg, entry_off = self.query_2f_7a00()
            self.mu.reg_write(UC_X86_REG_AX, ax)
            self.mu.reg_write(UC_X86_REG_ES, es)
            self.mu.reg_write(UC_X86_REG_DI, di)
            self.mu.reg_write(UC_X86_REG_EFLAGS, flags)
            self.mu.mem_write(linear(STACK_SEG, sp_init - 4), struct.pack("<HH", sent_off, APP_SEG))
            self.mu.reg_write(UC_X86_REG_SP, sp_init - 4)
        else:
            entry_seg, entry_off = self.get_ivt(0x7A)
            self.mu.mem_write(linear(STACK_SEG, sp_init - 6), struct.pack("<HHH", sent_off, APP_SEG, flags))
            self.mu.reg_write(UC_X86_REG_SP, sp_init - 6)

        if_violated = [False]

        def check_if(uc, addr, size, _ud):
            if not if_flag and (uc.reg_read(UC_X86_REG_EFLAGS) & 0x0200):
                if_violated[0] = True

        h = self.mu.hook_add(UC_HOOK_CODE, check_if) if not if_flag else None
        try:
            self.mu.reg_write(UC_X86_REG_CS, entry_seg)
            self.mu.reg_write(UC_X86_REG_IP, entry_off)
            for _ in range(20):
                cs = self.mu.reg_read(UC_X86_REG_CS)
                ip = self.mu.reg_read(UC_X86_REG_IP)
                if linear(cs, ip) == linear(APP_SEG, sent_off):
                    break
                self.mu.emu_start(linear(cs, ip), linear(APP_SEG, sent_off), count=100000)
                if self._deferred_ath_drain:
                    self._deferred_ath_drain = False
                    while self.ath_hw_rx:
                        self.inject_rx_frame(self.ath_hw_rx.pop(0))
                    continue
                break
        finally:
            if h is not None:
                self.mu.hook_del(h)

        return {
            "ax": self.mu.reg_read(UC_X86_REG_AX),
            "al": self.mu.reg_read(UC_X86_REG_AX) & 0xFF,
            "bx": self.mu.reg_read(UC_X86_REG_BX),
            "cx": self.mu.reg_read(UC_X86_REG_CX),
            "dx": self.mu.reg_read(UC_X86_REG_DX),
            "sp": self.mu.reg_read(UC_X86_REG_SP),
            "sp_init": sp_init,
            "eflags": self.mu.reg_read(UC_X86_REG_EFLAGS),
            "if_violated": if_violated[0],
        }

    def query_2f_7a00(self) -> tuple[int, int]:
        sent_off = 0xF200
        self.mu.mem_write(linear(APP_SEG, sent_off), b"\xF4")
        seg, off = self.get_ivt(0x2F)
        self.mu.reg_write(UC_X86_REG_SS, STACK_SEG)
        self.mu.mem_write(linear(STACK_SEG, 0x1800 - 6), struct.pack("<HHH", sent_off, APP_SEG, 0x0002))
        self.mu.reg_write(UC_X86_REG_SP, 0x1800 - 6)
        self.mu.reg_write(UC_X86_REG_AX, 0x7A00)
        self.mu.reg_write(UC_X86_REG_CS, seg)
        self.mu.reg_write(UC_X86_REG_IP, off)
        self.mu.emu_start(linear(seg, off), linear(APP_SEG, sent_off), count=10000)
        assert (self.mu.reg_read(UC_X86_REG_AX) & 0xFF) == 0xFF
        return self.mu.reg_read(UC_X86_REG_ES), self.mu.reg_read(UC_X86_REG_DI)

    def invoke_hooked_int21(self, ax: int, dx: int = 0, ds: int = APP_SEG):
        """Invoke FNIPXD's hooked INT 21h directly (simulating DOS app INT 21h)."""
        sent_off = 0xF300
        self.mu.mem_write(linear(APP_SEG, sent_off), b"\xF4")
        seg, off = self.get_ivt(0x21)
        self.mu.reg_write(UC_X86_REG_SS, STACK_SEG)
        self.mu.mem_write(linear(STACK_SEG, 0x1900 - 6), struct.pack("<HHH", sent_off, APP_SEG, 0x0202))
        self.mu.reg_write(UC_X86_REG_SP, 0x1900 - 6)
        self.mu.reg_write(UC_X86_REG_AX, ax)
        self.mu.reg_write(UC_X86_REG_DX, dx)
        self.mu.reg_write(UC_X86_REG_DS, ds)
        # Note: DOS_SEG:0000 is IRET so chaining to old_int21 returns cleanly to sentinel
        self.mu.reg_write(UC_X86_REG_CS, seg)
        self.mu.reg_write(UC_X86_REG_IP, off)
        self.mu.emu_start(linear(seg, off), linear(APP_SEG, sent_off), count=20000)


def write_ecb(h: DosHarness, seg: int, off: int, sock_be: int, frags: list[tuple[int, int, int]],
              esr: tuple[int, int] = (0, 0)):
    buf = bytearray(36 + 6 * len(frags))
    struct.pack_into("<HH", buf, 4, esr[1], esr[0])
    struct.pack_into("<H", buf, 10, sock_be)
    struct.pack_into("<H", buf, 34, len(frags))
    for i, (f_seg, f_off, f_len) in enumerate(frags):
        struct.pack_into("<HHH", buf, 36 + i * 6, f_off, f_seg, f_len)
    h.mu.mem_write(linear(seg, off), bytes(buf))


def test_install_arp_reg_and_resident_size():
    h = DosHarness()
    h.install()
    assert h.exited and h.exit_code == 0
    assert h.tsr_paras is not None
    resident_bytes = h.tsr_paras * 16
    assert 15000 < resident_bytes < 20000
    assert 0x1800 in h.freed_segs
    assert len(h.pkt_handles) == 2

    # Verify adopted IPX address via GetInternetworkAddress (BX=9)
    res = h.call_ipx(bx=9, si=0x0100, es=APP_SEG)
    assert res["sp"] == res["sp_init"]
    addr = bytes(h.mu.mem_read(linear(APP_SEG, 0x0100), 10))
    assert addr == b"\x00\x00\x00\x00" + ASSIGNED_NODE


def test_install_releases_handles_on_arp_and_reg_timeout():
    h1 = DosHarness()
    h1.auto_arp_reply = False
    h1.install()
    assert h1.exited and h1.exit_code == 1
    assert h1.tsr_paras is None
    assert len(h1.pkt_handles) == 0
    assert b"ARP timeout" in bytes(h1.stdout)

    h2 = DosHarness()
    h2.auto_reg_ack = False
    h2.install()
    assert h2.exited and h2.exit_code == 1
    assert h2.tsr_paras is None
    assert len(h2.pkt_handles) == 0
    assert b"registration timeout" in bytes(h2.stdout)


def test_if_zero_never_unmasked_across_all_ipx_paths():
    h = DosHarness()
    h.install()

    # Open socket 0x869B (DOOM default socket 0x869B -> BE 0x9B86)
    res = h.call_ipx(bx=0, dx=0x9B86, via_far=True, if_flag=0)
    assert res["al"] == 0 and not res["if_violated"] and res["sp"] == res["sp_init"]

    # Listen with IF=0
    write_ecb(h, APP_SEG, 0x0200, 0x9B86, [(APP_SEG, 0x0300, 64)])
    res = h.call_ipx(bx=4, si=0x0200, es=APP_SEG, via_far=True, if_flag=0)
    assert res["al"] == 0 and not res["if_violated"]

    # SendPacket with IF=0
    pkt = build_ipx_hdr(b"\x00\x00\x00\x00", b"\x01\x02\x03\x04\x05\x06", 0x869B,
                        b"\x00\x00\x00\x00", b"\x00" * 6, 0x869B, 34) + b"DOOM"
    h.mu.mem_write(linear(APP_SEG, 0x0400), pkt)
    write_ecb(h, APP_SEG, 0x0280, 0x9B86, [(APP_SEG, 0x0400, len(pkt))])
    res = h.call_ipx(bx=3, si=0x0280, es=APP_SEG, via_far=True, if_flag=0)
    assert res["al"] == 0 and not res["if_violated"] and res["sp"] == res["sp_init"]

    # Inject RX packet and RelinquishControl with IF=0
    rx_ipx = build_ipx_hdr(b"\x00\x00\x00\x00", ASSIGNED_NODE, 0x869B,
                           b"\x00\x00\x00\x00", b"\x0A\x0B\x0C\x0D\x0E\x0F", 0x869B, 34) + b"PONG"
    h.inject_rx_frame(build_udp_ipx_frame(SRV_MAC, MY_MAC, SRV_IP, MY_IP, 213, 8025, rx_ipx))
    res = h.call_ipx(bx=0x0A, via_far=True, if_flag=0)
    assert not res["if_violated"]
    assert h.mu.mem_read(linear(APP_SEG, 0x0200 + 8), 2) == b"\x00\x00"
    assert bytes(h.mu.mem_read(linear(APP_SEG, 0x0300 + 30), 4)) == b"PONG"


def test_8_slot_rx_burst_and_9th_drop():
    h = DosHarness()
    h.install()
    assert h.call_ipx(bx=0, dx=0x9B86)["al"] == 0

    # Post 8 listening ECBs
    for i in range(8):
        write_ecb(h, APP_SEG, 0x1000 + i * 0x40, 0x9B86, [(APP_SEG, 0x2000 + i * 0x40, 64)])
        assert h.call_ipx(bx=4, si=0x1000 + i * 0x40, es=APP_SEG)["al"] == 0

    # Inject 8 frames back-to-back without draining
    for i in range(8):
        payload = f"PKT{i}".encode()
        ipx = build_ipx_hdr(b"\x00\x00\x00\x00", ASSIGNED_NODE, 0x869B,
                            b"\x00\x00\x00\x00", bytes([i] * 6), 0x869B, 30 + len(payload)) + payload
        es, di = h.inject_rx_frame(build_udp_ipx_frame(SRV_MAC, MY_MAC, SRV_IP, MY_IP, 213, 8025, ipx))
        assert (es, di) != (0, 0)

    # 9th frame while ring is full must be refused (0000:0000)
    ipx9 = build_ipx_hdr(b"\x00\x00\x00\x00", ASSIGNED_NODE, 0x869B,
                         b"\x00\x00\x00\x00", b"\x09" * 6, 0x869B, 34) + b"DROP"
    es9, di9 = h.inject_rx_frame(build_udp_ipx_frame(SRV_MAC, MY_MAC, SRV_IP, MY_IP, 213, 8025, ipx9))
    assert (es9, di9) == (0, 0)

    # Single RelinquishControl drains all 8 slots!
    h.call_ipx(bx=0x0A)
    for i in range(8):
        assert h.mu.mem_read(linear(APP_SEG, 0x1000 + i * 0x40 + 8), 2) == b"\x00\x00"
        assert bytes(h.mu.mem_read(linear(APP_SEG, 0x1000 + i * 0x40 + 28), 6)) == bytes([i] * 6)
        assert bytes(h.mu.mem_read(linear(APP_SEG, 0x2000 + i * 0x40 + 30), 4)) == f"PKT{i}".encode()


def test_tx_ipv4_checksum_cant_send_retry_and_best_effort():
    h = DosHarness()
    h.install()
    h.tx_frames.clear()
    assert h.call_ipx(bx=0, dx=0x9B86)["al"] == 0

    pkt = build_ipx_hdr(b"\x00\x00\x00\x00", b"\x01\x02\x03\x04\x05\x06", 0x869B,
                        b"\x00\x00\x00\x00", b"\x00" * 6, 0x869B, 38) + b"TESTDATA"
    h.mu.mem_write(linear(APP_SEG, 0x0400), pkt)
    write_ecb(h, APP_SEG, 0x0280, 0x9B86, [(APP_SEG, 0x0400, len(pkt))])

    # 2 transient CANT_SEND (DH=12) failures then succeed on attempt 3
    h.cant_send_remaining = 2
    res = h.call_ipx(bx=3, si=0x0280, es=APP_SEG)
    assert res["al"] == 0
    assert h.mu.mem_read(linear(APP_SEG, 0x0280 + 8), 2) == b"\x00\x00"
    assert len(h.tx_frames) == 1
    frm = h.tx_frames[0]
    assert frm[0:6] == SRV_MAC and frm[6:12] == MY_MAC and frm[12:14] == b"\x08\x00"
    assert ipv4_checksum(frm[14:34]) == 0  # valid IPv4 header checksum!
    assert struct.unpack("!HH", frm[34:38]) == (8025, 213)
    assert frm[42:42 + 38][30:] == b"TESTDATA"

    # Persistent failure (4x CANT_SEND): ECB_COMPLETION=0xFF, AL=0 best-effort
    h.cant_send_remaining = 4
    res = h.call_ipx(bx=3, si=0x0280, es=APP_SEG)
    assert res["al"] == 0
    assert h.mu.mem_read(linear(APP_SEG, 0x0280 + 8), 2) == b"\x00\xFF"


def test_loopback_broadcast_and_ipxnet_ping():
    h = DosHarness()
    h.install()
    h.tx_frames.clear()
    assert h.call_ipx(bx=0, dx=0x9B86)["al"] == 0

    # Loopback (dest == local_node): delivered locally, 0 wire frames
    write_ecb(h, APP_SEG, 0x0200, 0x9B86, [(APP_SEG, 0x0300, 64)])
    assert h.call_ipx(bx=4, si=0x0200, es=APP_SEG)["al"] == 0
    lp = build_ipx_hdr(b"\x00\x00\x00\x00", ASSIGNED_NODE, 0x869B,
                       b"\x00\x00\x00\x00", b"\x00" * 6, 0x869B, 34) + b"LOOP"
    h.mu.mem_write(linear(APP_SEG, 0x0400), lp)
    write_ecb(h, APP_SEG, 0x0280, 0x9B86, [(APP_SEG, 0x0400, len(lp))])
    assert h.call_ipx(bx=3, si=0x0280, es=APP_SEG)["al"] == 0
    assert len(h.tx_frames) == 0
    assert bytes(h.mu.mem_read(linear(APP_SEG, 0x0300 + 30), 4)) == b"LOOP"

    # Broadcast (first 4 bytes of dest node == FFFFFFFFh): self-delivered AND sent on wire
    write_ecb(h, APP_SEG, 0x0200, 0x9B86, [(APP_SEG, 0x0300, 64)])
    assert h.call_ipx(bx=4, si=0x0200, es=APP_SEG)["al"] == 0
    bc = build_ipx_hdr(b"\x00\x00\x00\x00", b"\xff\xff\xff\xff\x00\x00", 0x869B,
                       b"\x00\x00\x00\x00", b"\x00" * 6, 0x869B, 34) + b"BCST"
    h.mu.mem_write(linear(APP_SEG, 0x0400), bc)
    write_ecb(h, APP_SEG, 0x0280, 0x9B86, [(APP_SEG, 0x0400, len(bc))])
    assert h.call_ipx(bx=3, si=0x0280, es=APP_SEG)["al"] == 0
    assert len(h.tx_frames) == 1
    assert bytes(h.mu.mem_read(linear(APP_SEG, 0x0300 + 30), 4)) == b"BCST"

    # IPXNET PING -> reply swaps dest to requester's src_node on socket 2
    h.tx_frames.clear()
    pinger = bytes([10, 0, 0, 5, 0x12, 0x34])
    ping = build_ipx_hdr(b"\x00\x00\x00\x00", b"\xff" * 6, 2, b"\x00\x00\x00\x00", pinger, 2)
    h.inject_rx_frame(build_udp_ipx_frame(SRV_MAC, MY_MAC, SRV_IP, MY_IP, 213, 8025, ping))
    h.call_ipx(bx=0x0A)
    assert len(h.tx_frames) == 1
    rep_ipx = h.tx_frames[0][42:72]
    assert rep_ipx[10:16] == pinger and rep_ipx[16:18] == b"\x00\x02"


def test_netisr_wrapper_hooks_exec_preserves_if_zero_and_rehooks():
    h = DosHarness()
    h.install()
    assert h.call_ipx(bx=0, dx=0x9B86)["al"] == 0

    # Simulate IPXSETUP writing its NetISR directly to IVT[61h]
    # NetISR stub records FLAGS at APP_SEG:0500 and IRETs: pushf / pop word [cs:0500] / iret
    stub = bytes([0x9C, 0x2E, 0x8F, 0x06, 0x00, 0x05, 0xCF])
    h.mu.mem_write(linear(APP_SEG, 0x0600), stub)
    h.set_ivt(0x61, APP_SEG, 0x0600)

    # IPXSETUP calls INT 21h AH=4Bh (EXEC DOOM.EXE) -> FNIPXD wraps IVT[61h]
    h.invoke_hooked_int21(0x4B00)
    w_seg, w_off = h.get_ivt(0x61)
    assert w_seg == PSP_SEG

    # Post 2 listens and inject 2 RX frames
    for i in range(2):
        write_ecb(h, APP_SEG, 0x1000 + i * 0x40, 0x9B86, [(APP_SEG, 0x2000 + i * 0x40, 64)])
        assert h.call_ipx(bx=4, si=0x1000 + i * 0x40, es=APP_SEG)["al"] == 0
        ipx = build_ipx_hdr(b"\x00\x00\x00\x00", ASSIGNED_NODE, 0x869B,
                            b"\x00\x00\x00\x00", bytes([i + 1] * 6), 0x869B, 34) + f"NI{i}!".encode()
        h.inject_rx_frame(build_udp_ipx_frame(SRV_MAC, MY_MAC, SRV_IP, MY_IP, 213, 8025, ipx))

    # Invoke NetISR wrapper with IF=0 and CF=1
    sent_off = 0xF400
    h.mu.mem_write(linear(APP_SEG, sent_off), b"\xF4")
    h.mu.reg_write(UC_X86_REG_SS, STACK_SEG)
    h.mu.mem_write(linear(STACK_SEG, 0x1A00 - 6), struct.pack("<HHH", sent_off, APP_SEG, 0x0003))
    h.mu.reg_write(UC_X86_REG_SP, 0x1A00 - 6)
    h.mu.reg_write(UC_X86_REG_EFLAGS, 0x0003)  # IF=0, CF=1
    h.mu.reg_write(UC_X86_REG_CS, w_seg)
    h.mu.reg_write(UC_X86_REG_IP, w_off)
    h.mu.emu_start(linear(w_seg, w_off), linear(APP_SEG, sent_off), count=50000)

    # Original NetISR saw IF=0 and CF=1 preserved, AND both RX frames were drained!
    seen_flags = struct.unpack("<H", h.mu.mem_read(linear(APP_SEG, 0x0500), 2))[0]
    assert (seen_flags & 0x0201) == 0x0001
    assert bytes(h.mu.mem_read(linear(APP_SEG, 0x2000 + 30), 4)) == b"NI0!"
    assert bytes(h.mu.mem_read(linear(APP_SEG, 0x2040 + 30), 4)) == b"NI1!"

    # Simulate IPXSETUP restoring IVT[61h] to 0000:0000 on exit, then second session on IVT[62h]
    h.set_ivt(0x61, 0, 0)
    h.set_ivt(0x62, APP_SEG, 0x0600)
    h.invoke_hooked_int21(0x4B00)
    w2_seg, _ = h.get_ivt(0x62)
    assert w2_seg == PSP_SEG


def test_per_psp_exit_cleanup_and_arp_reply():
    h = DosHarness()
    h.install()
    h.tx_frames.clear()

    # PSP A opens socket 0x869B and posts a listen ECB
    h.set_current_psp(0x4100)
    assert h.call_ipx(bx=0, dx=0x9B86)["al"] == 0
    write_ecb(h, APP_SEG, 0x0200, 0x9B86, [(APP_SEG, 0x0300, 64)])
    assert h.call_ipx(bx=4, si=0x0200, es=APP_SEG)["al"] == 0

    # PSP B opens socket 0x869C
    h.set_current_psp(0x4200)
    assert h.call_ipx(bx=0, dx=0x9C86)["al"] == 0

    # PSP A exits via INT 21h AH=4Ch
    h.set_current_psp(0x4100)
    h.invoke_hooked_int21(0x4C00)

    # PSP A's listen ECB cancelled (0xFC, inuse=0), socket 0x869B can be re-opened, PSP B's socket still open
    assert h.mu.mem_read(linear(APP_SEG, 0x0200 + 8), 2) == b"\x00\xFC"
    assert h.call_ipx(bx=0, dx=0x9B86)["al"] == 0
    assert h.call_ipx(bx=0, dx=0x9C86)["al"] == 0xFF

    # Incoming ARP request for my_ip triggers 60-byte ARP reply
    req = build_arp_frame(1, SRV_MAC, SRV_IP, b"\x00" * 6, MY_IP)
    h.inject_rx_frame(req)
    h.call_ipx(bx=0x0A)
    assert len(h.tx_frames) == 1
    rep = h.tx_frames[0]
    assert len(rep) == 60
    assert rep[12:14] == b"\x08\x06" and rep[20:22] == b"\x00\x02"
    assert rep[22:28] == MY_MAC and rep[28:32] == MY_IP and rep[38:42] == SRV_IP


def test_vga_telemetry_variant_marks_and_clears_pixels():
    h = DosHarness(BIN_TELEM)
    h.install()
    # After install completes, all telemetry pixels at A000:0000..0006 should be cleared to 0
    assert bytes(h.mu.mem_read(0xA0000, 8)) == b"\x00" * 8
    # Calling IPX works identically with telemetry enabled
    assert h.call_ipx(bx=0, dx=0x9B86)["al"] == 0
    assert bytes(h.mu.mem_read(0xA0000, 8)) == b"\x00" * 8


def test_ath5k_demand_poll_drains_hw_rx_and_preserves_if_zero():
    # Mode "ok": probe succeeds, demand-poll drains queued hw_rx on RelinquishControl with IF=0
    h = DosHarness()
    h.ath_jlm_mode = "ok"
    h.install()
    assert h.exited and h.exit_code == 0
    assert h.ath_poll_calls >= 1
    assert h.call_ipx(bx=0, dx=0x9B86)["al"] == 0
    write_ecb(h, APP_SEG, 0x0200, 0x9B86, [(APP_SEG, 0x0300, 64)])
    assert h.call_ipx(bx=4, si=0x0200, es=APP_SEG)["al"] == 0

    polls_before = h.ath_poll_calls
    rx_ipx = build_ipx_hdr(b"\x00\x00\x00\x00", ASSIGNED_NODE, 0x869B,
                           b"\x00\x00\x00\x00", b"\x0A\x0B\x0C\x0D\x0E\x0F", 0x869B, 34) + b"POLL"
    h.ath_hw_rx.append(build_udp_ipx_frame(SRV_MAC, MY_MAC, SRV_IP, MY_IP, 213, 8025, rx_ipx))
    res = h.call_ipx(bx=0x0A, via_far=True, if_flag=0)
    assert not res["if_violated"]
    assert h.ath_poll_calls > polls_before
    assert not h.ath_hw_rx
    assert h.mu.mem_read(linear(APP_SEG, 0x0200 + 8), 2) == b"\x00\x00"
    assert bytes(h.mu.mem_read(linear(APP_SEG, 0x0300 + 30), 4)) == b"POLL"

    # Mode "absent": no FD0Ah JLM present, normal install and zero poll calls
    h_abs = DosHarness()
    h_abs.ath_jlm_mode = "absent"
    h_abs.install()
    assert h_abs.exited and h_abs.exit_code == 0
    assert h_abs.ath_poll_calls == 0

    # Mode "bad_magic": probe rejects non-575Ah marker, never calls poll after load
    h_bad = DosHarness()
    h_bad.ath_jlm_mode = "bad_magic"
    h_bad.install()
    assert h_bad.exited and h_bad.exit_code == 0
    assert h_bad.ath_poll_calls == 0


def test_registration_retries_on_lost_first_ack():
    h = DosHarness()
    h.drop_reg_acks = 2
    h.install()
    assert h.exited and h.exit_code == 0
    reg_pkts = [
        f for f in h.tx_frames
        if len(f) >= 72 and f[12:14] == b"\x08\x00"
        and f[42 + 16:42 + 18] == b"\x00\x02" and f[42 + 10:42 + 16] == b"\x00" * 6
    ]
    assert len(reg_pkts) == 3


def test_esr_invoked_with_if_zero_and_restores_caller_if():
    h = DosHarness()
    h.install()
    assert h.call_ipx(bx=0, dx=0x9B86)["al"] == 0

    # ESR stub: pushf / pop word [cs:0502h] / retf
    esr_stub = bytes([0x9C, 0x2E, 0x8F, 0x06, 0x02, 0x05, 0xCB])
    h.mu.mem_write(linear(APP_SEG, 0x0600), esr_stub)
    h.mu.mem_write(linear(APP_SEG, 0x0502), struct.pack("<H", 0xFFFF))

    write_ecb(h, APP_SEG, 0x0200, 0x9B86, [(APP_SEG, 0x0300, 64)], esr=(APP_SEG, 0x0600))
    assert h.call_ipx(bx=4, si=0x0200, es=APP_SEG)["al"] == 0

    rx_ipx = build_ipx_hdr(b"\x00\x00\x00\x00", ASSIGNED_NODE, 0x869B,
                           b"\x00\x00\x00\x00", b"\x0A\x0B\x0C\x0D\x0E\x0F", 0x869B, 34) + b"ESR!"
    h.inject_rx_frame(build_udp_ipx_frame(SRV_MAC, MY_MAC, SRV_IP, MY_IP, 213, 8025, rx_ipx))

    res = h.call_ipx(bx=0x0A, via_far=True, if_flag=1)
    seen_flags = struct.unpack("<H", h.mu.mem_read(linear(APP_SEG, 0x0502), 2))[0]
    assert seen_flags != 0xFFFF
    assert (seen_flags & 0x0200) == 0, "ESR must execute with IF=0 per Novell IPX spec"
    assert (res["eflags"] & 0x0200) != 0, "caller IF=1 must be restored after ESR returns"
    assert bytes(h.mu.mem_read(linear(APP_SEG, 0x0300 + 30), 4)) == b"ESR!"


def test_32bit_counters_print_above_65535():
    h = DosHarness()
    h.install()
    assert h.exited and h.exit_code == 0

    # Locate magic_sig ('X2' = 0x3258) in resident image and write 66694 to stat_tx_pkts (+105)
    res_bytes = bytes(h.mu.mem_read(linear(PSP_SEG, 0x0100), 0x40))
    magic_off = 0x0100 + res_bytes.index(b"\x58\x32")
    stat_tx_off = magic_off + 105
    h.mu.mem_write(linear(PSP_SEG, stat_tx_off), struct.pack("<I", 66694))

    # Run a second FNIPXD instance with empty cmdline at query_seg to query resident counters
    query_seg = 0x6000
    h.mu.mem_write(linear(query_seg, 0x0100), h.binary)
    h.mu.mem_write(linear(query_seg, 0x0080), b"\x00\r")
    h.stdout.clear()
    h.exited = False
    h.exit_code = None
    h.mu.reg_write(UC_X86_REG_CS, query_seg)
    h.mu.reg_write(UC_X86_REG_DS, query_seg)
    h.mu.reg_write(UC_X86_REG_ES, query_seg)
    h.mu.reg_write(UC_X86_REG_SS, query_seg)
    h.mu.reg_write(UC_X86_REG_SP, 0xFFFE)
    h.mu.reg_write(UC_X86_REG_IP, 0x0100)
    h.mu.emu_start(linear(query_seg, 0x0100), 0xFFFFF, count=50000)

    assert h.exited and h.exit_code == 0
    assert b"tx=66694" in bytes(h.stdout)


def test_netisr_wrapper_throttles_ath_demand_poll():
    h = DosHarness()
    h.ath_jlm_mode = "ok"
    h.install()
    assert h.exited and h.exit_code == 0
    assert h.call_ipx(bx=0, dx=0x9B86)["al"] == 0
    write_ecb(h, APP_SEG, 0x0200, 0x9B86, [(APP_SEG, 0x0300, 64)])
    assert h.call_ipx(bx=4, si=0x0200, es=APP_SEG)["al"] == 0

    # Minimal NetISR stub: pushf / pop word [cs:0500h] / iret
    stub = bytes([0x9C, 0x2E, 0x8F, 0x06, 0x00, 0x05, 0xCF])
    h.mu.mem_write(linear(APP_SEG, 0x0600), stub)
    h.set_ivt(0x61, APP_SEG, 0x0600)
    h.invoke_hooked_int21(0x4B00)
    w_seg, w_off = h.get_ivt(0x61)
    assert w_seg == PSP_SEG

    sent_off = 0xF400
    h.mu.mem_write(linear(APP_SEG, sent_off), b"\xF4")

    def invoke_netisr_if0():
        h.mu.reg_write(UC_X86_REG_SS, STACK_SEG)
        h.mu.mem_write(linear(STACK_SEG, 0x1A00 - 6), struct.pack("<HHH", sent_off, APP_SEG, 0x0002))
        h.mu.reg_write(UC_X86_REG_SP, 0x1A00 - 6)
        h.mu.reg_write(UC_X86_REG_EFLAGS, 0x0002)  # IF=0
        h.mu.reg_write(UC_X86_REG_CS, w_seg)
        h.mu.reg_write(UC_X86_REG_IP, w_off)
        for _ in range(20):
            cs = h.mu.reg_read(UC_X86_REG_CS)
            ip = h.mu.reg_read(UC_X86_REG_IP)
            if linear(cs, ip) == linear(APP_SEG, sent_off):
                break
            h.mu.emu_start(linear(cs, ip), linear(APP_SEG, sent_off), count=50000)
            if h._deferred_ath_drain:
                h._deferred_ath_drain = False
                while h.ath_hw_rx:
                    h.inject_rx_frame(h.ath_hw_rx.pop(0))
                continue
            break

    polls_before = h.ath_poll_calls
    for _ in range(63):
        invoke_netisr_if0()
    assert h.ath_poll_calls == polls_before

    # 64th NetISR entry must trigger exactly one ATH5K demand-poll and drain the queued frame
    h.mu.mem_write(linear(APP_SEG, 0x0500), struct.pack("<H", 0xFFFF))
    rx_ipx = build_ipx_hdr(b"\x00\x00\x00\x00", ASSIGNED_NODE, 0x869B,
                           b"\x00\x00\x00\x00", b"\x0A\x0B\x0C\x0D\x0E\x0F", 0x869B, 34) + b"DIV!"
    h.ath_hw_rx.append(build_udp_ipx_frame(SRV_MAC, MY_MAC, SRV_IP, MY_IP, 213, 8025, rx_ipx))
    invoke_netisr_if0()

    seen_flags = struct.unpack("<H", h.mu.mem_read(linear(APP_SEG, 0x0500), 2))[0]
    assert h.ath_poll_calls == polls_before + 1
    assert not h.ath_hw_rx
    assert seen_flags != 0xFFFF and (seen_flags & 0x0200) == 0
    assert h.mu.mem_read(linear(APP_SEG, 0x0200 + 8), 2) == b"\x00\x00"
    assert bytes(h.mu.mem_read(linear(APP_SEG, 0x0300 + 30), 4)) == b"DIV!"