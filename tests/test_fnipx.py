#!/usr/bin/env python3
"""Unicorn-based tests for FNIPX.COM.

The harness loads FNIPX.COM as a DOS .COM at segment 0x1000 and mocks
the two interrupt services the TSR depends on:

- INT 21h: print, terminate, terminate-and-stay-resident, and
  get/set interrupt vector (vectors are kept in emulated memory).
- INT 2Fh AH=D7h: a mock FNSTACK implementing the draft API contract
  (query, consumer register, UDP open/send/receive). The mock plays
  the IPXNET server for the registration handshake: the first UDP
  send (the registration packet) is answered with a crafted ack whose
  dest node is the client's server-observed endpoint.

IPX calls after installation are made by far-calling the resident
entry point with an interrupt-style frame, exactly as a game would
through INT 7Ah or the INT 2Fh 7A00h entry. The FNSTACK deferred
callback is invoked the way the contract specifies: a far call with
BX=token, CX=handle and DS=ES=SS set to a stand-in FNSTACK segment.

Run:  python3 -m pytest tests/ -q      (needs the `unicorn` package)
"""
import struct
import sys
from collections import deque
from pathlib import Path

import pytest

unicorn = pytest.importorskip("unicorn")
from unicorn import Uc, UC_ARCH_X86, UC_MODE_16, UC_HOOK_INTR, UC_HOOK_CODE
from unicorn.x86_const import (
    UC_X86_REG_AX, UC_X86_REG_BX, UC_X86_REG_CX, UC_X86_REG_DX,
    UC_X86_REG_SI, UC_X86_REG_DI, UC_X86_REG_BP, UC_X86_REG_SP,
    UC_X86_REG_IP, UC_X86_REG_CS, UC_X86_REG_DS, UC_X86_REG_ES,
    UC_X86_REG_SS, UC_X86_REG_EFLAGS, UC_X86_REG_AL, UC_X86_REG_AH,
)

ROOT = Path(__file__).resolve().parent.parent
COM = ROOT / "FNIPX.COM"

TSR_SEG = 0x1000
GAME_SEG = 0x2000
STACK_SEG = 0x3000          # stand-in FNSTACK segment for callbacks
SENTINEL_SEG = 0x4000
SENTINEL_OFF = 0x0010

SERVER_IP = bytes([192, 168, 2, 10])
CLIENT_IP = bytes([192, 168, 2, 50])     # as the server observes us
PEER_IP = bytes([192, 168, 2, 60])
LOCAL_PORT = 8025
OUR_NODE = CLIENT_IP + struct.pack(">H", LOCAL_PORT)
PEER_NODE = PEER_IP + struct.pack(">H", LOCAL_PORT)

GAME_SOCKET = 0x869B
GAME_SOCKET_WIRE = struct.pack(">H", GAME_SOCKET)   # 86 9B on the wire


def lin(seg, off):
    return (seg << 4) + off


def ipx_header(dest_net, dest_node, dest_sock, src_net, src_node,
               src_sock, payload=b"", ptype=0):
    total = 30 + len(payload)
    hdr = struct.pack(">HHBB", 0xFFFF, total, 0, ptype)
    hdr += dest_net + dest_node + struct.pack(">H", dest_sock)
    hdr += src_net + src_node + struct.pack(">H", src_sock)
    return hdr + payload


class MockDos:
    """Interrupt mocks + FNSTACK/IPXNET server simulation."""

    def __init__(self, uc):
        self.uc = uc
        self.sent = []              # list of (peer_ip, peer_port, bytes)
        self.inbound = deque()      # datagrams waiting for UDP receive
        self.callback = None        # (seg, off) captured at UDP open
        self.token = 0x1111
        self.handle = 0x2222
        self.resident_paragraphs = None
        self.exit_code = None
        self.printed = []
        self.open_error = 0
        self.send_wouldblock_count = 0
        self.send_timeout_count = 0
        self.send_linkfail_count = 0
        self.recv_timeout_count = 0
        self.suppress_ack = False
        self.unregistered = False
        self.udp_closed = False
        self.teardown_order = []
        self.send_timeouts_seen = []

    # -- helpers ------------------------------------------------------
    def read(self, seg, off, size):
        return self.uc.mem_read(lin(seg, off), size)

    def request_block(self):
        ds = self.uc.reg_read(UC_X86_REG_DS)
        si = self.uc.reg_read(UC_X86_REG_SI)
        return ds, si, self.read(ds, si, 24)

    # -- interrupt dispatch -------------------------------------------
    def on_intr(self, uc, intno, _data):
        if intno == 0x21:
            self.int21()
        elif intno == 0x2F:
            self.int2f()
        elif intno == 0x28:
            tick = struct.unpack("<H", self.read(0, 0x046C, 2))[0]
            self.uc.mem_write(lin(0, 0x046C), struct.pack("<H", (tick + 1) & 0xFFFF))
        else:
            raise AssertionError(f"unexpected interrupt {intno:#x}")

    def int21(self):
        uc = self.uc
        ah = uc.reg_read(UC_X86_REG_AH)
        if ah == 0x5D:
            uc.reg_write(UC_X86_REG_DS, 0x5000)
            uc.reg_write(UC_X86_REG_SI, 0x100)
            uc.mem_write(lin(0x5000, 0x110), struct.pack("<H", GAME_SEG))
            uc.reg_write(UC_X86_REG_EFLAGS, uc.reg_read(UC_X86_REG_EFLAGS) & ~1)
        elif ah == 0x09:                       # print $-terminated string
            ds = uc.reg_read(UC_X86_REG_DS)
            dx = uc.reg_read(UC_X86_REG_DX)
            text = self.read(ds, dx, 128).split(b"$")[0]
            self.printed.append(text.decode("ascii", "replace"))
        elif ah == 0x25:                     # set vector
            al = uc.reg_read(UC_X86_REG_AL)
            ds = uc.reg_read(UC_X86_REG_DS)
            dx = uc.reg_read(UC_X86_REG_DX)
            uc.mem_write(lin(0, al * 4), struct.pack("<HH", dx, ds))
        elif ah == 0x35:                     # get vector
            al = uc.reg_read(UC_X86_REG_AL)
            off, seg = struct.unpack("<HH", self.read(0, al * 4, 4))
            uc.reg_write(UC_X86_REG_BX, off)
            uc.reg_write(UC_X86_REG_ES, seg)
        elif ah == 0x31:                     # go resident
            self.resident_paragraphs = uc.reg_read(UC_X86_REG_DX)
            uc.emu_stop()
        elif ah == 0x4C:                     # exit
            self.exit_code = uc.reg_read(UC_X86_REG_AL)
            uc.emu_stop()
        else:
            raise AssertionError(f"unmocked INT 21h AH={ah:#x}")

    def int2f(self):
        uc = self.uc
        ax = uc.reg_read(UC_X86_REG_AX)
        if ax == 0xD700:                     # FNSTACK query (AL=00h);
            # the real resident answers with the signature below in
            # AX/BX/CX/DX — the mock mirrors entry.S, not the contract
            # note's shorthand.
            uc.reg_write(UC_X86_REG_AX, 0xD7FF)
            uc.reg_write(UC_X86_REG_BX, 0x4E46)
            uc.reg_write(UC_X86_REG_CX, 0x5453)
            uc.reg_write(UC_X86_REG_DX, 0x0100)
            uc.reg_write(UC_X86_REG_SI, 1500)
            return
        if ax == 0x7A00:                     # IPX presence probe:
            # nothing is resident in the harness before install,
            # so AL=00h. The TX installer's already-resident
            # report branches on this answer, so it must be
            # honest rather than asserted away.
            uc.reg_write(UC_X86_REG_AX, 0)
            return
        ah = uc.reg_read(UC_X86_REG_AH)
        assert ah == 0xD7, f"unmocked INT 2Fh AX={ax:#x}"
        al = uc.reg_read(UC_X86_REG_AL)
        if al == 0x02:                       # register consumer
            assert uc.reg_read(UC_X86_REG_CX) == 1, "FNIPX is consumer 1"
            uc.reg_write(UC_X86_REG_BX, self.token)
            uc.reg_write(UC_X86_REG_AX, 0)
        elif al == 0x03:                     # unregister consumer
            assert uc.reg_read(UC_X86_REG_BX) == self.token
            self.unregistered = True
            self.teardown_order.append("unregister")
            uc.reg_write(UC_X86_REG_AX, 0)
        elif al == 0x10:                     # UDP open
            if self.open_error:
                uc.reg_write(UC_X86_REG_AX, self.open_error)
                return
            ds, si, blk = self.request_block()
            cb_off, cb_seg = struct.unpack_from("<HH", blk, 20)
            self.callback = (cb_seg, cb_off)
            uc.reg_write(UC_X86_REG_CX, self.handle)
            uc.reg_write(UC_X86_REG_AX, 0)
        elif al == 0x11:                     # UDP close
            assert uc.reg_read(UC_X86_REG_BX) == self.token
            assert uc.reg_read(UC_X86_REG_CX) == self.handle
            self.udp_closed = True
            self.callback = None
            self.teardown_order.append("udp_close")
            uc.reg_write(UC_X86_REG_AX, 0)
        elif al == 0x12:                     # UDP send
            ds, si, blk = self.request_block()
            timeout = struct.unpack_from("<H", blk, 2)[0]
            self.send_timeouts_seen.append(timeout)
            if self.send_wouldblock_count > 0:
                self.send_wouldblock_count -= 1
                uc.reg_write(UC_X86_REG_AX, 0xFF06)
                return
            if self.send_timeout_count > 0:
                self.send_timeout_count -= 1
                uc.reg_write(UC_X86_REG_AX, 0xFF07)
                return
            if self.send_linkfail_count > 0:
                self.send_linkfail_count -= 1
                uc.reg_write(UC_X86_REG_AX, 0xFF0A)
                return
            length = struct.unpack_from("<H", blk, 16)[0]
            peer_port = struct.unpack_from("<H", blk, 6)[0]
            peer_ip = blk[8:12]
            data_ptr = struct.unpack_from("<HH", blk, 12)
            data = self.read(data_ptr[1], data_ptr[0], length)
            self.sent.append((peer_ip, peer_port, bytes(data)))
            if len(self.sent) == 1 and not self.suppress_ack:
                # The registration packet: answer as the IPXNET
                # server would (SPEC Appendix A.3).
                ack = ipx_header(b"\0" * 4, OUR_NODE, 2,
                                 struct.pack(">I", 1), b"\0" * 4 + struct.pack(">H", 213), 2)
                self.inbound.append(ack)
            uc.reg_write(UC_X86_REG_AX, 0)
        elif al == 0x13:                     # UDP receive
            ds, si, blk = self.request_block()
            if self.recv_timeout_count > 0:
                self.recv_timeout_count -= 1
                uc.reg_write(UC_X86_REG_AX, 0xFF07)
                return
            if not self.inbound:
                uc.reg_write(UC_X86_REG_AX, 0xFF06)   # would block
                return
            data = self.inbound.popleft()
            data_ptr = struct.unpack_from("<HH", blk, 12)
            uc.mem_write(lin(data_ptr[1], data_ptr[0]), data)
            uc.mem_write(lin(ds, si + 18), struct.pack("<H", len(data)))
            uc.reg_write(UC_X86_REG_AX, 0)
        else:
            raise AssertionError(f"unmocked FNSTACK function AL={al:#x}")


class Harness:
    def __init__(self, com=COM):
        self.uc = Uc(UC_ARCH_X86, UC_MODE_16)
        self.uc.mem_map(0, 2 * 1024 * 1024)
        self.mock = MockDos(self.uc)
        self.uc.hook_add(UC_HOOK_INTR, self.mock.on_intr)
        # Mid-flight stop for interleave tests. The hook must be
        # registered before the first emu_start: a code hook added
        # later never sees already-translated blocks in this
        # Unicorn build, which silently disables the stop.
        self.stop_at = None
        self.stopped = []
        self.uc.hook_add(UC_HOOK_CODE, self._code_hook)
        image = com.read_bytes()
        self.uc.mem_write(lin(TSR_SEG, 0x100), image)
        # PSP command tail: " 192.168.2.10"
        tail = b" 192.168.2.10\r"
        self.uc.mem_write(lin(TSR_SEG, 0x80), bytes([len(tail) - 1]) + tail)
        self._set_seg_regs(TSR_SEG)
        self.uc.reg_write(UC_X86_REG_SP, 0xFFFE)

    def _code_hook(self, uc, address, size, _):
        if self.stop_at is not None and address == self.stop_at:
            self.stopped.append(address)
            uc.emu_stop()

    def _set_seg_regs(self, seg):
        for reg in (UC_X86_REG_CS, UC_X86_REG_DS, UC_X86_REG_ES, UC_X86_REG_SS):
            self.uc.reg_write(reg, seg)

    def run_install(self):
        # A DOS prompt runs with interrupts on; model that,
        # because the resident send path reads IF to decide
        # whether a timed retry can ever make progress.
        self.uc.reg_write(UC_X86_REG_EFLAGS, 0x0202)
        self.uc.emu_start(lin(TSR_SEG, 0x100), lin(SENTINEL_SEG, SENTINEL_OFF))

    # Call a resident far entry with an interrupt frame (IP, CS, FLAGS)
    # for ipx_entry_far, or a plain far frame (IP, CS) when retf=True.
    def far_call(self, seg, off, regs, retf=False):
        uc = self.uc
        sp = 0x8000
        stack_seg = GAME_SEG
        if retf:
            frame = struct.pack("<HH", SENTINEL_OFF, SENTINEL_SEG)
        else:
            frame = struct.pack("<HHH", SENTINEL_OFF, SENTINEL_SEG, 0x0202)
        uc.mem_write(lin(stack_seg, sp), frame)
        uc.reg_write(UC_X86_REG_SS, stack_seg)
        uc.reg_write(UC_X86_REG_SP, sp)
        for reg, value in regs.items():
            uc.reg_write(reg, value)
        # Foreground callers run with interrupts on (see
        # run_install); ESR-context tests clear IF themselves.
        uc.reg_write(UC_X86_REG_EFLAGS, 0x0202)
        # Unicorn resolves the start address through the current CS,
        # which a previous call's IRET left pointing at the sentinel
        # segment — set CS to the target segment first.
        uc.reg_write(UC_X86_REG_CS, seg)
        uc.emu_start(lin(seg, off), lin(SENTINEL_SEG, SENTINEL_OFF))
        return {reg: uc.reg_read(reg) for reg in regs}

    def ipx_call(self, function, **regs):
        """Call IPX through the INT 7Ah vector the installer hooked."""
        vec = self.uc.mem_read(0x7A * 4, 4)
        off, seg = struct.unpack("<HH", vec)
        name_map = {"ax": UC_X86_REG_AX, "cx": UC_X86_REG_CX,
                    "dx": UC_X86_REG_DX, "si": UC_X86_REG_SI,
                    "di": UC_X86_REG_DI, "es": UC_X86_REG_ES}
        all_regs = {UC_X86_REG_BX: function,
                    UC_X86_REG_DS: GAME_SEG, UC_X86_REG_ES: GAME_SEG}
        for reg in name_map.values():
            all_regs.setdefault(reg, 0)
        for name, value in regs.items():
            all_regs[name_map[name]] = value
        out = self.far_call(seg, off, all_regs)
        return {name: out[reg] for name, reg in name_map.items()}

    def fire_callback(self):
        """Invoke the FNSTACK deferred callback per the contract."""
        seg, off = self.mock.callback
        regs = {UC_X86_REG_BX: self.mock.token, UC_X86_REG_CX: self.mock.handle,
                UC_X86_REG_DS: STACK_SEG, UC_X86_REG_ES: STACK_SEG}
        uc = self.uc
        sp = 0x9000
        uc.mem_write(lin(STACK_SEG, sp), struct.pack("<HH", SENTINEL_OFF, SENTINEL_SEG))
        uc.reg_write(UC_X86_REG_SS, STACK_SEG)
        uc.reg_write(UC_X86_REG_SP, sp)
        for reg, value in regs.items():
            uc.reg_write(reg, value)
        uc.reg_write(UC_X86_REG_CS, seg)
        uc.emu_start(lin(seg, off), lin(SENTINEL_SEG, SENTINEL_OFF))

    # -- game-side helpers ---------------------------------------------
    def write_game(self, off, data):
        self.uc.mem_write(lin(GAME_SEG, off), data)

    def read_game(self, off, size):
        return self.uc.mem_read(lin(GAME_SEG, off), size)

    def make_ecb(self, ecb_off, socket_wire, frags, esr_off=0):
        """frags: list of (buffer_off, size). ESR stub at esr_off if set."""
        ecb = bytearray(36 + 6 * len(frags))
        if esr_off:
            struct.pack_into("<HH", ecb, 4, esr_off, GAME_SEG)
        ecb[8] = 0xFF                     # in-use: sending/listening
        ecb[10:12] = socket_wire
        struct.pack_into("<H", ecb, 34, len(frags))
        for i, (buf_off, size) in enumerate(frags):
            struct.pack_into("<HHH", ecb, 36 + 6 * i, buf_off, GAME_SEG, size)
        self.write_game(ecb_off, bytes(ecb))
        return ecb_off


@pytest.fixture()
def installed():
    h = Harness()
    h.run_install()
    assert h.mock.exit_code is None, f"installer exited: {h.mock.printed}"
    assert h.mock.resident_paragraphs is not None
    return h


def far_entry(h):
    """The far entry point from the resident INT 2Fh handler,
    fetched the way a game fetches it (AX=7A00h probe)."""
    vec = h.uc.mem_read(0x2F * 4, 4)
    off, seg = struct.unpack("<HH", vec)
    regs = {UC_X86_REG_AX: 0x7A00, UC_X86_REG_BX: 0, UC_X86_REG_CX: 0,
            UC_X86_REG_DX: 0, UC_X86_REG_SI: 0, UC_X86_REG_DI: 0,
            UC_X86_REG_DS: GAME_SEG, UC_X86_REG_ES: GAME_SEG}
    out = h.far_call(seg, off, regs)
    return out[UC_X86_REG_ES], out[UC_X86_REG_DI]


def plain_call(h, entry, fn, overrides=None):
    """One plain far call to the IPX entry (the real consumer
    convention), asserting the return consumed exactly the 4-byte
    call frame and did not pop the canary word as FLAGS."""
    entry_seg, entry_off = entry
    regs = {UC_X86_REG_AX: 0, UC_X86_REG_BX: fn, UC_X86_REG_CX: 0,
            UC_X86_REG_DX: 0, UC_X86_REG_SI: 0, UC_X86_REG_DI: 0,
            UC_X86_REG_DS: GAME_SEG, UC_X86_REG_ES: GAME_SEG}
    if overrides:
        regs.update(overrides)
    h.uc.mem_write(lin(GAME_SEG, 0x8004), struct.pack("<H", 0xFFFF))
    out = h.far_call(entry_seg, entry_off, regs, retf=True)
    assert h.uc.reg_read(UC_X86_REG_SP) == 0x8004
    assert h.uc.reg_read(UC_X86_REG_EFLAGS) & 0xFFFF != 0xFFFF
    return out


def test_far_entry_plain_call_like_ipxsetup(installed):
    # Real IPX consumers reach IPX through the far entry handed out
    # by INT 2Fh AX=7A00h, and they call it with a PLAIN far call —
    # no PUSHF — function number in BX, expecting a RETF that
    # consumes exactly the 4-byte call frame. (IPXSETUP.EXE is the
    # dissected proof: six plain call sites, zero PUSHF, zero
    # INT 7Ah.) FNIPX once exited that entry with IRET, which pops
    # one word too many and destroyed DOOM's IPXSETUP on hardware:
    # the caller's saved BP became the FLAGS and the wrapper's
    # return unwound onto the socket argument as a code address.
    # The sharp discriminator is SP: a correct RETF leaves it at
    # frame+4; the IRET build leaves it 2 higher.
    h = installed
    entry = far_entry(h)
    assert entry[0] == TSR_SEG and entry[1] != 0

    def plain(fn, overrides=None):
        return plain_call(h, entry, fn, overrides)

    # IPXSETUP's init sequence, verbatim: OpenSocket (AL=0
    # short-lived, DX = socket 0x869B in network order 0x9B86),
    # GetLocalAddress, then ListenForPacket posts.
    out = plain(0x0000, {UC_X86_REG_DX: 0x9B86})
    assert out[UC_X86_REG_AX] & 0xFF == 0
    assert out[UC_X86_REG_DX] == 0x9B86
    plain(0x0009, {UC_X86_REG_SI: 0x3000})
    got = h.read_game(0x3000, 10)
    assert got[0:4] == b"\x00" * 4
    assert got[4:10] == OUR_NODE
    # Listen returns AL=0 on success even when the caller entered
    # with junk in AL (IPXSETUP printf's any non-zero AL).
    ecb = h.make_ecb(0x4000, struct.pack(">H", GAME_SOCKET),
                     [(0x5000, 600)])
    out = plain(0x0004, {UC_X86_REG_AX: 0x42, UC_X86_REG_SI: ecb})
    assert out[UC_X86_REG_AX] & 0xFF == 0


def test_send_returns_zero_al_like_ipxsetup_expects(installed):
    # IPXSETUP printfs "SendPacket: 0x%x" for any non-zero AL a
    # send returns, and DOSBox returns 0. On the DynaBook it
    # printed 0xa1 — IPXSETUP's own leftover AL — because
    # do_send_packet never wrote the saved frame's AL on any path.
    # IPXSETUP-shaped send: plain call, two fragments (header,
    # data), broadcast immediate address, AL seeded with junk.
    h = installed
    entry = far_entry(h)
    plain_call(h, entry, 0x0000, {UC_X86_REG_DX: 0x9B86})
    header = ipx_header(b"\0" * 4, b"\xff" * 6, GAME_SOCKET,
                        b"\0" * 4, OUR_NODE, GAME_SOCKET, b"")
    h.write_game(0x2000, header)
    h.write_game(0x2200, b"LOOK")
    ecb = h.make_ecb(0x1000, GAME_SOCKET_WIRE,
                     [(0x2000, len(header)), (0x2200, 4)])
    ecb_bytes = bytearray(h.read_game(ecb, 48))
    ecb_bytes[28:34] = b"\xff" * 6
    h.write_game(ecb, bytes(ecb_bytes))
    before = len(h.mock.sent)
    out = plain_call(h, entry, 0x0003,
                     {UC_X86_REG_AX: 0xA1, UC_X86_REG_SI: ecb})
    assert out[UC_X86_REG_AX] & 0xFF == 0
    assert len(h.mock.sent) == before + 1
    done = h.read_game(ecb, 36)
    assert done[8] == 0 and done[9] == 0


def _label_offset(name, defines=()):
    """Segment-relative runtime offset of an asm label in the
    built FNIPX.COM, taken from a NASM listing (listing address +
    the 100h .COM origin). `defines` assembles the listing with
    the same -D flags as a diagnostic variant build, for labels
    that only exist under those defines."""
    import re
    import shutil
    import subprocess
    import tempfile
    import os
    nasm = shutil.which("nasm")
    assert nasm, "nasm is required to locate labels"
    with tempfile.NamedTemporaryFile(suffix=".lst", delete=False) as tf:
        lst = tf.name
    subprocess.run([nasm, "-f", "bin",
                    *[f"-D{d}" for d in defines],
                    "-o", os.devnull, "-l", lst,
                    str(ROOT / "src" / "fnipx.asm")], check=True)
    lines = Path(lst).read_text(errors="replace").splitlines()
    define = re.compile(r"\b" + re.escape(name) +
                        r"\s*(?::|times\b|dw\b|db\b|resb\b)")
    for i, line in enumerate(lines):
        if define.search(line):
            m = re.match(r"\s*\d+\s+([0-9A-F]{8})\s", line)
            if m:
                return int(m.group(1), 16) + 0x100
            for nxt in lines[i + 1:]:
                m = re.match(r"\s*\d+\s+([0-9A-F]{8})\s", nxt)
                if m:
                    return int(m.group(1), 16) + 0x100
    raise AssertionError(f"label {name} not in listing")


def _instruction_offset(label, byte_needle):
    """Runtime offset of the first instruction at or after `label`
    whose NASM listing byte dump contains `byte_needle`."""
    import re
    import shutil
    import subprocess
    import tempfile
    import os
    nasm = shutil.which("nasm")
    assert nasm, "nasm is required to locate instructions"
    with tempfile.NamedTemporaryFile(suffix=".lst", delete=False) as tf:
        lst = tf.name
    subprocess.run([nasm, "-f", "bin", "-o", os.devnull, "-l", lst,
                    str(ROOT / "src" / "fnipx.asm")], check=True)
    lines = Path(lst).read_text(errors="replace").splitlines()
    in_range = False
    for line in lines:
        if line.rstrip().endswith(label + ":"):
            in_range = True
            continue
        if in_range:
            m = re.match(r"\s*\d+\s+([0-9A-F]{8})\s+(\S+)", line)
            if m and byte_needle in m.group(2):
                return int(m.group(1), 16) + 0x100
    raise AssertionError(f"no {byte_needle} instruction after {label}")


def test_callback_cannot_rewrite_an_inflight_request_block(installed):
    # udp_send_tx and the callback's udp_recv_rx build the SAME
    # FNSTACK request block. A callback landing after a foreground
    # send had built the block but before it issued the call
    # rewrote the block as a receive — the send then went out
    # with the receive's buffer and capacity, or vanished. The
    # callback now defers while a foreground FNSTACK call is in
    # flight; the packet waits in FNSTACK's queue for a later pass.
    h = installed
    entry = far_entry(h)
    plain_call(h, entry, 0x0000, {UC_X86_REG_DX: 0x9B86})
    listen_ecb = h.make_ecb(0x1000, GAME_SOCKET_WIRE, [(0x3000, 512)])
    plain_call(h, entry, 0x0004, {UC_X86_REG_SI: listen_ecb})
    inbound = ipx_header(b"\0" * 4, OUR_NODE, GAME_SOCKET,
                         b"\0" * 4, PEER_NODE, GAME_SOCKET, b"LOOK?")
    packet = ipx_header(b"\0" * 4, PEER_NODE, GAME_SOCKET,
                        b"\0" * 4, OUR_NODE, GAME_SOCKET, b"PINGPONG")
    h.write_game(0x2000, packet)
    send_ecb = h.make_ecb(0x1400, GAME_SOCKET_WIRE,
                          [(0x2000, len(packet))])

    block_off = _label_offset("request_block")
    h.stop_at = lin(TSR_SEG, _instruction_offset("udp_send_tx", "CD2F"))
    sp = 0x8000
    h.uc.mem_write(lin(GAME_SEG, sp),
                   struct.pack("<HH", SENTINEL_OFF, SENTINEL_SEG))
    h.uc.reg_write(UC_X86_REG_SS, GAME_SEG)
    h.uc.reg_write(UC_X86_REG_SP, sp)
    for reg, value in {UC_X86_REG_AX: 0, UC_X86_REG_BX: 0x0003,
                       UC_X86_REG_CX: 0, UC_X86_REG_DX: 0,
                       UC_X86_REG_SI: send_ecb, UC_X86_REG_DI: 0,
                       UC_X86_REG_DS: GAME_SEG,
                       UC_X86_REG_ES: GAME_SEG}.items():
        h.uc.reg_write(reg, value)
    h.uc.reg_write(UC_X86_REG_CS, entry[0])
    h.uc.emu_start(lin(entry[0], entry[1]),
                   lin(SENTINEL_SEG, SENTINEL_OFF))
    assert h.stopped, "send never reached its FNSTACK call"
    h.stop_at = None
    # The peer packet arrives only now, mid-send: queued any
    # earlier, the send call's own dispatch-entry drain would
    # (rightly) have delivered it before the send even started.
    h.mock.inbound.append(inbound)
    block_before = bytes(h.uc.mem_read(lin(TSR_SEG, block_off), 24))
    saved = {reg: h.uc.reg_read(reg) for reg in (
        UC_X86_REG_AX, UC_X86_REG_BX, UC_X86_REG_CX, UC_X86_REG_DX,
        UC_X86_REG_SI, UC_X86_REG_DI, UC_X86_REG_BP, UC_X86_REG_SP,
        UC_X86_REG_IP, UC_X86_REG_CS, UC_X86_REG_DS, UC_X86_REG_ES,
        UC_X86_REG_SS, UC_X86_REG_EFLAGS)}
    h.fire_callback()
    for reg, value in saved.items():
        h.uc.reg_write(reg, value)
    # Deferred: packet still queued, block byte-identical.
    assert len(h.mock.inbound) == 1
    assert bytes(h.uc.mem_read(lin(TSR_SEG, block_off), 24)) == block_before
    # Resume: the send completes normally.
    h.uc.emu_start(lin(saved[UC_X86_REG_CS], saved[UC_X86_REG_IP]),
                   lin(SENTINEL_SEG, SENTINEL_OFF))
    done = h.read_game(send_ecb, 36)
    assert done[8] == 0 and done[9] == 0
    # Next pass: the callback delivers the queued packet.
    h.fire_callback()
    got = h.read_game(0x3000, len(inbound))
    assert got[30:] == b"LOOK?"


def test_inbound_delivery_during_send_cannot_steal_the_send_ecb(installed):
    # Hardware lock, 2026-12-16: with both ends searching, a peer
    # look packet delivered by the FNSTACK callback while a
    # foreground send was in flight overwrote the send path's
    # work_ecb_* state (deliver_packet shared it), so the send ECB
    # was never completed and IPXSETUP spun on its InUse byte
    # forever — interrupts live, ESC never polled inside that
    # spin, Ctrl-Alt-Del still working. Reproduced here by
    # stopping a send at the FNSTACK transmit call, delivering an
    # inbound packet through the callback, then resuming.
    h = installed
    entry = far_entry(h)
    plain_call(h, entry, 0x0000, {UC_X86_REG_DX: 0x9B86})
    listen_ecb = h.make_ecb(0x1000, GAME_SOCKET_WIRE, [(0x3000, 512)])
    plain_call(h, entry, 0x0004, {UC_X86_REG_SI: listen_ecb})
    inbound = ipx_header(b"\0" * 4, OUR_NODE, GAME_SOCKET,
                         b"\0" * 4, PEER_NODE, GAME_SOCKET, b"LOOK?")
    header = ipx_header(b"\0" * 4, b"\xff" * 6, GAME_SOCKET,
                        b"\0" * 4, OUR_NODE, GAME_SOCKET, b"")
    h.write_game(0x2000, header)
    h.write_game(0x2200, b"LOOK")
    send_ecb = h.make_ecb(0x1400, GAME_SOCKET_WIRE,
                          [(0x2000, len(header)), (0x2200, 4)])
    ecb_bytes = bytearray(h.read_game(send_ecb, 48))
    ecb_bytes[28:34] = b"\xff" * 6
    h.write_game(send_ecb, bytes(ecb_bytes))

    h.stop_at = lin(TSR_SEG, _label_offset("udp_send_tx"))
    sp = 0x8000
    h.uc.mem_write(lin(GAME_SEG, sp),
                   struct.pack("<HH", SENTINEL_OFF, SENTINEL_SEG))
    h.uc.reg_write(UC_X86_REG_SS, GAME_SEG)
    h.uc.reg_write(UC_X86_REG_SP, sp)
    for reg, value in {UC_X86_REG_AX: 0, UC_X86_REG_BX: 0x0003,
                       UC_X86_REG_CX: 0, UC_X86_REG_DX: 0,
                       UC_X86_REG_SI: send_ecb, UC_X86_REG_DI: 0,
                       UC_X86_REG_DS: GAME_SEG,
                       UC_X86_REG_ES: GAME_SEG}.items():
        h.uc.reg_write(reg, value)
    h.uc.reg_write(UC_X86_REG_CS, entry[0])
    h.uc.emu_start(lin(entry[0], entry[1]),
                   lin(SENTINEL_SEG, SENTINEL_OFF))
    assert h.stopped, "send never reached the FNSTACK transmit call"
    h.stop_at = None
    # The peer packet arrives only now, mid-send (queued earlier,
    # the send call's dispatch-entry drain would have delivered
    # it before the send started — the interleave under test is
    # the callback landing in the transmit window).
    h.mock.inbound.append(inbound)
    # The callback preserves registers on hardware; the harness's
    # fire_callback does not, so snapshot and restore around it.
    saved = {reg: h.uc.reg_read(reg) for reg in (
        UC_X86_REG_AX, UC_X86_REG_BX, UC_X86_REG_CX, UC_X86_REG_DX,
        UC_X86_REG_SI, UC_X86_REG_DI, UC_X86_REG_BP, UC_X86_REG_SP,
        UC_X86_REG_IP, UC_X86_REG_CS, UC_X86_REG_DS, UC_X86_REG_ES,
        UC_X86_REG_SS, UC_X86_REG_EFLAGS)}
    h.fire_callback()
    for reg, value in saved.items():
        h.uc.reg_write(reg, value)
    h.uc.emu_start(lin(saved[UC_X86_REG_CS], saved[UC_X86_REG_IP]),
                   lin(SENTINEL_SEG, SENTINEL_OFF))
    # The send ECB must be completed — on the shared-state build
    # its completion went to the listen ECB and InUse stayed FFh,
    # which is the hardware lock.
    done = h.read_game(send_ecb, 36)
    assert done[8] == 0 and done[9] == 0
    # And the inbound packet must have reached the listener.
    got = h.read_game(0x3000, len(inbound))
    assert got[30:] == b"LOOK?"
    assert h.read_game(listen_ecb, 36)[9] == 0


def test_cancel_lives_on_function_6_not_5(installed):
    # DOSBox (the SPEC's normative reference) and the classic IPX
    # table agree: cancel is BX=0006; BX=0005/0007 are the AES
    # schedule functions. FNIPX once cancelled on 5 — a game
    # cancelling on 6 got "unknown function" and its ECB stayed
    # posted, and a game scheduling on 5 would have had its ECB
    # cancelled out from under it.
    h = installed
    entry = far_entry(h)
    plain_call(h, entry, 0x0000, {UC_X86_REG_DX: 0x9B86})
    ecb = h.make_ecb(0x1000, GAME_SOCKET_WIRE, [(0x3000, 512)])
    plain_call(h, entry, 0x0004, {UC_X86_REG_SI: ecb})
    # BX=5 must NOT cancel it — it schedules an AES event on the
    # ECB (far-future delay here), and the listen stays posted:
    # a packet still completes it as a receive, not a cancel.
    plain_call(h, entry, 0x0005,
               {UC_X86_REG_AX: 10000, UC_X86_REG_SI: ecb})
    assert h.read_game(ecb, 36)[9] != 0xFC
    packet = ipx_header(b"\0" * 4, OUR_NODE, GAME_SOCKET,
                        b"\0" * 4, PEER_NODE, GAME_SOCKET, b"STILL?")
    h.mock.inbound.append(packet)
    h.fire_callback()
    assert h.read_game(0x3000, len(packet))[30:] == b"STILL?"
    # BX=6 cancels: completion FCh, in-use cleared, AL=0. (A
    # fresh ECB address: the first ECB still has that far-future
    # AES event pending against its address, and cancelling
    # THAT would also be a successful cancel.)
    ecb = h.make_ecb(0x1400, GAME_SOCKET_WIRE, [(0x3000, 512)])
    plain_call(h, entry, 0x0004, {UC_X86_REG_SI: ecb})
    out = plain_call(h, entry, 0x0006, {UC_X86_REG_SI: ecb})
    assert out[UC_X86_REG_AX] & 0xFF == 0
    done = h.read_game(ecb, 36)
    assert done[8] == 0 and done[9] == 0xFC
    # Cancelling a non-pending ECB reports FFh.
    out = plain_call(h, entry, 0x0006, {UC_X86_REG_SI: ecb})
    assert out[UC_X86_REG_AX] & 0xFF == 0xFF


def test_listen_on_unopened_socket_is_refused(installed):
    # DOSBox refuses a listen on a socket that is not open:
    # AL=FFh, ECB completed with FFh (hardware error), not posted.
    h = installed
    entry = far_entry(h)
    ecb = h.make_ecb(0x1000, GAME_SOCKET_WIRE, [(0x3000, 512)])
    out = plain_call(h, entry, 0x0004,
                     {UC_X86_REG_AX: 0x42, UC_X86_REG_SI: ecb})
    assert out[UC_X86_REG_AX] & 0xFF == 0xFF
    done = h.read_game(ecb, 36)
    assert done[8] == 0 and done[9] == 0xFF


def test_aux_functions_return_their_cx_values(installed):
    # DOSBox: get local target returns CX=1 (expected transit
    # time); get packet size and get max packet size return CX=0.
    # FNIPX once left the caller's CX standing in all three.
    h = installed
    entry = far_entry(h)
    plain_call(h, entry, 0x0000, {UC_X86_REG_DX: 0x9B86})
    out = plain_call(h, entry, 0x0002,
                     {UC_X86_REG_CX: 0xBEEF, UC_X86_REG_SI: 0x3000,
                      UC_X86_REG_DI: 0x3100})
    assert out[UC_X86_REG_CX] == 1
    out = plain_call(h, entry, 0x000D, {UC_X86_REG_CX: 0xBEEF})
    assert out[UC_X86_REG_AX] == 1024 and out[UC_X86_REG_CX] == 0
    out = plain_call(h, entry, 0x001A, {UC_X86_REG_CX: 0xBEEF})
    assert out[UC_X86_REG_AX] == 1424 and out[UC_X86_REG_CX] == 0


def test_dynamic_socket_allocation_walks_up(installed):
    # DOSBox allocates dynamic sockets from 4002h upward, walking
    # past numbers already in use; FNIPX once failed the second
    # dynamic open with FFh (already open).
    h = installed
    entry = far_entry(h)
    out = plain_call(h, entry, 0x0000, {UC_X86_REG_DX: 0})
    assert out[UC_X86_REG_AX] & 0xFF == 0
    assert out[UC_X86_REG_DX] == 0x0240     # 4002h in high-low order
    out = plain_call(h, entry, 0x0000, {UC_X86_REG_DX: 0})
    assert out[UC_X86_REG_AX] & 0xFF == 0
    assert out[UC_X86_REG_DX] == 0x0340     # 4003h


def test_failed_send_returns_ff_in_al(installed):
    # DOSBox returns AL=FFh when a send fails (the ECB completion
    # keeps the specific code — FDh here for an oversized packet).
    h = installed
    entry = far_entry(h)
    plain_call(h, entry, 0x0000, {UC_X86_REG_DX: 0x9B86})
    packet = ipx_header(b"\0" * 4, PEER_NODE, GAME_SOCKET,
                        b"\0" * 4, OUR_NODE, GAME_SOCKET, b"")
    h.write_game(0x2000, packet)
    big = h.make_ecb(0x1000, GAME_SOCKET_WIRE,
                     [(0x2000, len(packet)), (0x2200, 1400)])
    h.write_game(0x2200, b"X" * 1400)
    out = plain_call(h, entry, 0x0003, {UC_X86_REG_SI: big})
    assert out[UC_X86_REG_AX] & 0xFF == 0xFF
    done = h.read_game(big, 36)
    assert done[8] == 0 and done[9] == 0xFD


def _set_bios_tick(h, tick):
    h.uc.mem_write(0x46C, struct.pack("<H", tick))


def test_aes_schedule_fires_and_calls_esr(installed):
    # BX=0005 schedules an IPX event: the ECB sits in-use FDh
    # (DOSBox's AES-count flag) until the delay elapses, then
    # completes with 0 and its ESR runs. Serviced from foreground
    # dispatch — a relinquish is the wait loop's call.
    h = installed
    entry = far_entry(h)
    h.write_game(0x0400, b"\x2e\xc6\x06\x00\x05\xaa\xcb")  # ESR stub
    ecb = h.make_ecb(0x1000, GAME_SOCKET_WIRE, [(0x3000, 64)],
                     esr_off=0x0400)
    _set_bios_tick(h, 1000)
    plain_call(h, entry, 0x0005,
               {UC_X86_REG_AX: 10, UC_X86_REG_SI: ecb})
    assert h.read_game(ecb, 36)[8] == 0xFD
    plain_call(h, entry, 0x000A, {})          # too early
    assert h.read_game(ecb, 36)[8] == 0xFD
    _set_bios_tick(h, 1009)
    plain_call(h, entry, 0x000A, {})
    assert h.read_game(ecb, 36)[8] == 0xFD
    _set_bios_tick(h, 1010)
    plain_call(h, entry, 0x000A, {})
    done = h.read_game(ecb, 36)
    assert done[8] == 0 and done[9] == 0
    assert h.read_game(0x0500, 1) == b"\xaa"   # ESR ran


def test_aes_special_event_and_cancel(installed):
    # BX=0007 is the same schedule for special events, and
    # BX=0006 cancels a pending AES event (completion FCh) —
    # DOSBox cancels across both its listen and AES lists.
    h = installed
    entry = far_entry(h)
    h.write_game(0x0400, b"\x2e\xc6\x06\x00\x05\xaa\xcb")
    ecb = h.make_ecb(0x1000, GAME_SOCKET_WIRE, [(0x3000, 64)],
                     esr_off=0x0400)
    _set_bios_tick(h, 2000)
    plain_call(h, entry, 0x0007,
               {UC_X86_REG_AX: 500, UC_X86_REG_SI: ecb})
    assert h.read_game(ecb, 36)[8] == 0xFD
    out = plain_call(h, entry, 0x0006, {UC_X86_REG_SI: ecb})
    assert out[UC_X86_REG_AX] & 0xFF == 0
    done = h.read_game(ecb, 36)
    assert done[8] == 0 and done[9] == 0xFC
    _set_bios_tick(h, 3000)                   # past the old due
    plain_call(h, entry, 0x000A, {})
    done = h.read_game(ecb, 36)               # never fires
    assert done[9] == 0xFC
    assert h.read_game(0x0500, 1) != b"\xaa"   # ESR never ran


def test_aes_reschedule_replaces_the_due_tick(installed):
    h = installed
    entry = far_entry(h)
    ecb = h.make_ecb(0x1000, GAME_SOCKET_WIRE, [(0x3000, 64)])
    _set_bios_tick(h, 500)
    plain_call(h, entry, 0x0005,
               {UC_X86_REG_AX: 1000, UC_X86_REG_SI: ecb})
    plain_call(h, entry, 0x0005,
               {UC_X86_REG_AX: 0, UC_X86_REG_SI: ecb})
    plain_call(h, entry, 0x000A, {})
    done = h.read_game(ecb, 36)
    assert done[8] == 0 and done[9] == 0


def test_pending_ping_reply_cannot_clobber_the_next_call(installed):
    # service_ping runs at dispatch entry, before the caller's
    # own function — so it must preserve the call's inputs. It
    # once left SI pointing at the FNSTACK request block, so a
    # send issued right after a ping arrived gathered its
    # "fragments" from the request block instead of the game's
    # ECB. Queue a ping, then send, and require both datagrams
    # to be exactly right.
    h = installed
    entry = far_entry(h)
    plain_call(h, entry, 0x0000, {UC_X86_REG_DX: 0x9B86})
    ping = ipx_header(b"\0" * 4, b"\xff" * 6, 2,
                      b"\0" * 4, PEER_NODE, 2, b"")
    h.mock.inbound.append(ping)
    h.fire_callback()                     # queues the ping reply
    packet = ipx_header(b"\0" * 4, PEER_NODE, GAME_SOCKET,
                        b"\0" * 4, OUR_NODE, GAME_SOCKET, b"GAMEDATA")
    h.write_game(0x2000, packet)
    ecb = h.make_ecb(0x1000, GAME_SOCKET_WIRE, [(0x2000, len(packet))])
    before = len(h.mock.sent)
    plain_call(h, entry, 0x0003, {UC_X86_REG_SI: ecb})
    assert len(h.mock.sent) == before + 2      # ping reply + game
    _, _, data = h.mock.sent[-1]
    assert data[30:] == b"GAMEDATA"
    assert data[28:30] == GAME_SOCKET_WIRE
    done = h.read_game(ecb, 36)
    assert done[8] == 0 and done[9] == 0


def test_foreground_calls_pump_the_receive_queue(installed):
    # DOOM eats 35 packets a second, but FNSTACK's callback
    # cadence is the ~18 Hz BIOS tick — delivering only from the
    # callback starves the game and overflows the stack's 2-deep
    # queue (hardware: DOOM connected but crawled on both
    # screens, 2026-12-16). Foreground IPX calls must therefore
    # drain the queue too: DOOM polls constantly, so delivery
    # tracks the game's own call rate. The drain is bounded per
    # call so one call stays a bounded unit of work.
    h = installed
    entry = far_entry(h)
    plain_call(h, entry, 0x0000, {UC_X86_REG_DX: 0x9B86})
    for i in range(6):
        ecb = h.make_ecb(0x1000 + 0x100 * i, GAME_SOCKET_WIRE,
                         [(0x3000 + 0x100 * i, 512)])
        plain_call(h, entry, 0x0004, {UC_X86_REG_SI: ecb})
    packets = []
    for i in range(6):
        p = ipx_header(b"\0" * 4, OUR_NODE, GAME_SOCKET,
                       b"\0" * 4, PEER_NODE, GAME_SOCKET,
                       b"TIC%d" % i)
        packets.append(p)
        h.mock.inbound.append(p)
    # No callback fired: one relinquish delivers a bounded batch
    # of 4, in order; the next relinquish delivers the rest.
    plain_call(h, entry, 0x000A, {})
    assert len(h.mock.inbound) == 2
    for i in range(4):
        got = h.read_game(0x3000 + 0x100 * i, len(packets[i]))
        assert got[30:] == b"TIC%d" % i
    plain_call(h, entry, 0x000A, {})
    assert len(h.mock.inbound) == 0
    for i in range(4, 6):
        got = h.read_game(0x3000 + 0x100 * i, len(packets[i]))
        assert got[30:] == b"TIC%d" % i


def test_callback_cannot_clobber_a_foreground_delivery(installed):
    # The busy flag used to drop when udp_recv_rx returned, but
    # the delivery that follows still reads the packet out of the
    # shared rx_buffer. A timer callback landing in that window
    # received the NEXT packet into the same buffer, so the
    # foreground delivery copied the wrong packet into the game's
    # ECB (and the callback's own delivery raced the same listen
    # table). Reproduced by stopping a foreground drain at
    # deliver_packet's entry — first packet in the buffer,
    # delivery not yet started — and firing the callback there.
    h = installed
    entry = far_entry(h)
    plain_call(h, entry, 0x0000, {UC_X86_REG_DX: 0x9B86})
    ecb_a = h.make_ecb(0x1000, GAME_SOCKET_WIRE, [(0x3000, 512)])
    plain_call(h, entry, 0x0004, {UC_X86_REG_SI: ecb_a})
    ecb_b = h.make_ecb(0x1400, GAME_SOCKET_WIRE, [(0x3400, 512)])
    plain_call(h, entry, 0x0004, {UC_X86_REG_SI: ecb_b})
    p1 = ipx_header(b"\0" * 4, OUR_NODE, GAME_SOCKET,
                    b"\0" * 4, PEER_NODE, GAME_SOCKET, b"FIRST!")
    p2 = ipx_header(b"\0" * 4, OUR_NODE, GAME_SOCKET,
                    b"\0" * 4, PEER_NODE, GAME_SOCKET, b"SECOND")
    h.mock.inbound.append(p1)

    # Drive a relinquish by hand so it can be stopped mid-drain.
    h.stop_at = lin(TSR_SEG, _label_offset("deliver_packet"))
    sp = 0x8000
    h.uc.mem_write(lin(GAME_SEG, sp),
                   struct.pack("<HH", SENTINEL_OFF, SENTINEL_SEG))
    h.uc.reg_write(UC_X86_REG_SS, GAME_SEG)
    h.uc.reg_write(UC_X86_REG_SP, sp)
    for reg, value in {UC_X86_REG_AX: 0, UC_X86_REG_BX: 0x000A,
                       UC_X86_REG_CX: 0, UC_X86_REG_DX: 0,
                       UC_X86_REG_SI: 0, UC_X86_REG_DI: 0,
                       UC_X86_REG_DS: GAME_SEG,
                       UC_X86_REG_ES: GAME_SEG}.items():
        h.uc.reg_write(reg, value)
    h.uc.reg_write(UC_X86_REG_CS, entry[0])
    h.uc.emu_start(lin(entry[0], entry[1]),
                   lin(SENTINEL_SEG, SENTINEL_OFF))
    assert h.stopped, "drain never reached its delivery"
    h.stop_at = None
    # The second packet arrives in exactly that window.
    h.mock.inbound.append(p2)
    saved = {reg: h.uc.reg_read(reg) for reg in (
        UC_X86_REG_AX, UC_X86_REG_BX, UC_X86_REG_CX, UC_X86_REG_DX,
        UC_X86_REG_SI, UC_X86_REG_DI, UC_X86_REG_BP, UC_X86_REG_SP,
        UC_X86_REG_IP, UC_X86_REG_CS, UC_X86_REG_DS, UC_X86_REG_ES,
        UC_X86_REG_SS, UC_X86_REG_EFLAGS)}
    h.fire_callback()
    for reg, value in saved.items():
        h.uc.reg_write(reg, value)
    # Deferred: second packet still queued, first ECB untouched.
    assert len(h.mock.inbound) == 1
    assert h.read_game(ecb_a + 8, 1) == b"\xfe"
    # Resume: the first delivery completes with the FIRST packet.
    h.uc.emu_start(lin(saved[UC_X86_REG_CS], saved[UC_X86_REG_IP]),
                   lin(SENTINEL_SEG, SENTINEL_OFF))
    got = h.read_game(0x3000, len(p1))
    assert got[30:] == b"FIRST!"
    # And the second packet is delivered by the next drain.
    plain_call(h, entry, 0x000A)
    got = h.read_game(0x3400, len(p2))
    assert got[30:] == b"SECOND"


def test_send_with_interrupts_off_makes_one_attempt(installed):
    # ESRs run with interrupts off, and an ESR may itself send.
    # In that context the BIOS tick cannot advance and ARP cannot
    # be serviced, so udp_send_tx's timed retry (three ~1 s slices
    # inside a 200-iteration cap) can only burn its whole budget
    # with the machine's interrupts dead. The send now checks IF
    # on entry and makes a single attempt there. The emulator's
    # mock collapses timed waits, so the discriminator is the
    # FNSTACK send-attempt count: 1, not 200.
    h = installed
    entry = far_entry(h)
    plain_call(h, entry, 0x0000, {UC_X86_REG_DX: 0x9B86})
    # The send the ESR will issue: unicast packet + ECB (no ESR).
    packet = ipx_header(b"\0" * 4, PEER_NODE, GAME_SOCKET,
                        b"\0" * 4, OUR_NODE, GAME_SOCKET, b"REPLY!")
    h.write_game(0x2000, packet)
    send_ecb = h.make_ecb(0x1800, GAME_SOCKET_WIRE,
                          [(0x2000, len(packet))])
    # ESR stub at game 0x0400: CLI; ES = game segment; far-call
    # the IPX entry (pointer stored at game 0x0500) with BX=3,
    # ES:SI = the send ECB; then mark game 0x0600 and RETF.
    h.uc.mem_write(lin(GAME_SEG, 0x0500),
                   struct.pack("<HH", entry[1], entry[0]))
    stub = bytes([
        0xFA,                               # cli
        0xB8, 0x00, 0x20,                   # mov ax, GAME_SEG
        0x8E, 0xC0,                         # mov es, ax
        0xBE, 0x00, 0x18,                   # mov si, 0x1800
        0xBB, 0x03, 0x00,                   # mov bx, 3 (send)
        0x30, 0xC0,                         # xor al, al
        0x26, 0xFF, 0x1E, 0x00, 0x05,       # call far es:[0x0500]
        0x26, 0xC6, 0x06, 0x00, 0x06, 0xAA,  # mov byte es:[0x0600], 0xAA
        0xCB,                               # retf
    ])
    h.write_game(0x0400, stub)
    listen_ecb = h.make_ecb(0x1000, GAME_SOCKET_WIRE,
                            [(0x3000, 512)], esr_off=0x0400)
    plain_call(h, entry, 0x0004, {UC_X86_REG_SI: listen_ecb})
    h.mock.send_wouldblock_count = 10000    # the neighbour never answers
    inbound = ipx_header(b"\0" * 4, OUR_NODE, GAME_SOCKET,
                         b"\0" * 4, PEER_NODE, GAME_SOCKET, b"LOOK?")
    h.mock.inbound.append(inbound)
    attempts_before = len(h.mock.send_timeouts_seen)
    plain_call(h, entry, 0x000A)            # drains -> ESR -> send
    assert h.read_game(0x0600, 1) == b"\xaa"   # the ESR got control back
    done = h.read_game(send_ecb, 36)
    assert done[8] == 0 and done[9] == 0xFE    # send completed, undeliverable
    assert len(h.mock.send_timeouts_seen) == attempts_before + 1


def test_socket_reopens_after_close(installed):
    # A second IPXSETUP run in the same boot must be able to open
    # the DOOM socket again after the first run closed it.
    h = installed
    entry = far_entry(h)
    out = plain_call(h, entry, 0x0000, {UC_X86_REG_DX: 0x9B86})
    assert out[UC_X86_REG_AX] & 0xFF == 0
    plain_call(h, entry, 0x0001, {UC_X86_REG_DX: 0x9B86})
    out = plain_call(h, entry, 0x0000, {UC_X86_REG_DX: 0x9B86})
    assert out[UC_X86_REG_AX] & 0xFF == 0
    assert out[UC_X86_REG_DX] == 0x9B86


def test_install_registers_and_goes_resident(installed):
    mock = installed.mock
    assert mock.printed and "registered" in mock.printed[-1]
    # Exactly one datagram sent: the registration packet (Appendix A.3).
    assert len(mock.sent) == 1
    peer_ip, peer_port, data = mock.sent[0]
    assert peer_ip == SERVER_IP and peer_port == 213
    assert len(data) == 30
    assert data[0:2] == b"\xff\xff"                 # checksum
    assert data[2:4] == b"\x00\x1e"                 # length 30, BE
    assert data[6:10] == b"\0" * 4                  # dest network 0
    assert data[10:16] == b"\0" * 6                 # dest node host 0
    assert data[16:18] == b"\x00\x02"               # dest socket 2
    assert data[18:22] == b"\0" * 4                 # src network 0
    assert data[22:28] == b"\0" * 6                 # src node 0
    assert data[28:30] == b"\x00\x02"               # src socket 2
    # Resident size is sane for a TSR of this shape.
    assert 0 < mock.resident_paragraphs * 16 < 8192


def test_get_internetwork_address(installed):
    installed.ipx_call(0x0009, si=0x0600)
    addr = installed.read_game(0x0600, 10)
    assert addr[0:4] == b"\0" * 4                   # network 0 (A.3)
    assert addr[4:10] == OUR_NODE                   # server-observed node


def test_open_socket_roundtrip(installed):
    out = installed.ipx_call(0x0000, dx=0x9B86)     # 0x869B high-low
    assert out["ax"] & 0xFF == 0
    assert out["dx"] == 0x9B86
    out = installed.ipx_call(0x0000, dx=0x9B86)     # again: already open
    assert out["ax"] & 0xFF == 0xFF


def test_receive_completes_listening_ecb(installed):
    h = installed
    h.ipx_call(0x0000, dx=0x9B86)
    # ESR stub: mark a flag byte (CS-relative, since the ESR's DS is
    # the driver's, not the game's), return far.
    h.write_game(0x0400, b"\x2e\xc6\x06\x00\x05\xaa\xcb")
    ecb = h.make_ecb(0x1000, GAME_SOCKET_WIRE, [(0x2000, 512)], esr_off=0x0400)
    h.ipx_call(0x0004, si=ecb)
    packet = ipx_header(b"\0" * 4, OUR_NODE, GAME_SOCKET,
                         b"\0" * 4, PEER_NODE, GAME_SOCKET, b"HELLO")
    h.mock.inbound.append(packet)
    h.fire_callback()
    assert h.read_game(0x2000, len(packet)) == packet
    done = h.read_game(ecb, 36)
    assert done[8] == 0 and done[9] == 0            # in-use, completion
    assert done[28:34] == PEER_NODE                 # immediate = source
    assert h.read_game(0x0500, 1) == b"\xaa"        # ESR ran


def test_send_patches_source_and_delivers(installed):
    h = installed
    h.ipx_call(0x0000, dx=0x9B86)
    packet = ipx_header(b"\0" * 4, PEER_NODE, GAME_SOCKET,
                         b"\xde\xad" * 2, b"\xde\xad" * 3, 0x1234, b"PINGPONG")
    h.write_game(0x2000, packet)
    ecb = h.make_ecb(0x1000, GAME_SOCKET_WIRE, [(0x2000, len(packet))])
    before = len(h.mock.sent)
    h.ipx_call(0x0003, si=ecb)
    assert len(h.mock.sent) == before + 1
    _, _, data = h.mock.sent[-1]
    assert data[0:2] == b"\xff\xff"
    assert struct.unpack(">H", data[2:4])[0] == len(packet)
    assert data[18:22] == b"\0" * 4                 # src network = ours
    assert data[22:28] == OUR_NODE                  # src node overwritten
    assert data[28:30] == GAME_SOCKET_WIRE          # src socket from ECB
    assert data[30:] == b"PINGPONG"
    done = h.read_game(ecb, 36)
    assert done[8] == 0 and done[9] == 0


def test_broadcast_self_delivery(installed):
    h = installed
    h.ipx_call(0x0000, dx=0x9B86)
    recv_ecb = h.make_ecb(0x1000, GAME_SOCKET_WIRE, [(0x3000, 512)])
    h.ipx_call(0x0004, si=recv_ecb)
    packet = ipx_header(b"\0" * 4, b"\xff" * 6, GAME_SOCKET,
                         b"\0" * 4, OUR_NODE, GAME_SOCKET, b"ANYONE?")
    h.write_game(0x2000, packet)
    send_ecb = h.make_ecb(0x1400, GAME_SOCKET_WIRE, [(0x2000, len(packet))])
    # The wire destination is broadcast even with a zero immediate address.
    h.ipx_call(0x0003, si=send_ecb)
    got = h.read_game(0x3000, len(packet))
    assert got[30:] == b"ANYONE?"
    assert h.read_game(recv_ecb, 36)[9] == 0
    # The SEND ECB must also complete: delivery once overwrote
    # the send path's ECB pointer, so the send ECB's InUse stayed
    # FFh and a game polling it (DOOM does) spun forever.
    done = h.read_game(send_ecb, 36)
    assert done[8] == 0 and done[9] == 0


def test_ping_is_answered_on_next_foreground_call(installed):
    h = installed
    ping = ipx_header(b"\0" * 4, b"\xff" * 6, 2,
                      b"\0" * 4, PEER_NODE, 2)
    h.mock.inbound.append(ping)
    h.fire_callback()
    before = len(h.mock.sent)
    h.ipx_call(0x000A)                              # relinquish = service point
    assert len(h.mock.sent) == before + 1
    _, _, data = h.mock.sent[-1]
    assert len(data) == 30
    assert data[10:16] == PEER_NODE                 # reply to the sender
    assert data[16:18] == b"\x00\x02"
    assert data[22:28] == OUR_NODE                  # from us
    assert data[28:30] == b"\x00\x02"


if __name__ == "__main__":
    sys.exit(pytest.main([__file__, "-q"]))


# ---------------------------------------------------------------------------
# Hardware Finding 1 & Finding 2 regression tests (2026-12-16)
# ---------------------------------------------------------------------------

def test_open_fail_unregisters_consumer():
    """Finding 1: UDP open failure must unregister the FNSTACK consumer."""
    h = Harness()
    h.mock.open_error = 0xFF05
    h.run_install()
    assert h.mock.exit_code == 1
    assert h.mock.resident_paragraphs is None
    assert h.mock.teardown_order == ["unregister"]


def test_no_ack_closes_socket_and_unregisters():
    """Finding 1: registration timeout must close UDP socket then unregister."""
    h = Harness()
    h.mock.suppress_ack = True
    h.run_install()
    assert h.mock.exit_code == 1
    assert h.mock.resident_paragraphs is None
    assert h.mock.teardown_order == ["udp_close", "unregister"]


def test_send_uses_timed_wait_and_retries_across_slow_arp():
    """Finding 2: udp_send_tx must pass RQ_TIMEOUT > 0 and survive slow ARP."""
    h = Harness()
    h.mock.send_timeout_count = 5
    h.run_install()
    assert h.mock.resident_paragraphs is not None
    assert len(h.mock.sent) == 1
    assert all(t > 0 for t in h.mock.send_timeouts_seen)


def test_ack_wait_survives_early_fnstack_attempt_timeout():
    """Finding 2: installer must keep waiting across BIOS ticks if wait.S returns FF07h early."""
    h = Harness()
    h.mock.recv_timeout_count = 4
    h.run_install()
    assert h.mock.resident_paragraphs is not None
    assert h.mock.exit_code is None


# ---------------------------------------------------------------------------
# Hard-freeze concurrency & interrupt-context regression tests (2026-12-17)
# ---------------------------------------------------------------------------

def _call_with_flags(h, seg, off, regs, eflags):
    uc = h.uc
    sp = 0x8000
    uc.mem_write(lin(GAME_SEG, sp), struct.pack("<HH", SENTINEL_OFF, SENTINEL_SEG))
    uc.reg_write(UC_X86_REG_SS, GAME_SEG)
    uc.reg_write(UC_X86_REG_SP, sp)
    for reg, value in regs.items():
        uc.reg_write(reg, value)
    uc.reg_write(UC_X86_REG_EFLAGS, eflags)
    uc.reg_write(UC_X86_REG_CS, seg)
    uc.emu_start(lin(seg, off), lin(SENTINEL_SEG, SENTINEL_OFF))


def test_ipx_entry_survives_df_set_and_preserves_flags(installed):
    """Entering IPX with DF=1 must not copy backwards and must preserve DF."""
    h = installed
    entry = far_entry(h)
    _call_with_flags(h, entry[0], entry[1], {
        UC_X86_REG_AX: 0, UC_X86_REG_BX: 0x0009, UC_X86_REG_CX: 0,
        UC_X86_REG_DX: 0, UC_X86_REG_SI: 0x0500, UC_X86_REG_DI: 0,
        UC_X86_REG_DS: GAME_SEG, UC_X86_REG_ES: GAME_SEG,
    }, 0x0602)   # IF=1, DF=1
    assert bytes(h.read_game(0x0500, 10)) == b"\0\0\0\0" + OUR_NODE
    assert (h.uc.reg_read(UC_X86_REG_EFLAGS) & 0x0400) != 0, "DF was not preserved"


def test_callback_preserves_flags_and_handles_df_set(installed):
    """FNSTACK contract: callback must preserve FLAGS and survive DF=1."""
    h = installed
    entry = far_entry(h)
    plain_call(h, entry, 0x0000, {UC_X86_REG_DX: 0x9B86})
    ecb = h.make_ecb(0x1000, GAME_SOCKET_WIRE, [(0x3000, 512)])
    plain_call(h, entry, 0x0004, {UC_X86_REG_SI: ecb})
    pkt = ipx_header(b"\0" * 4, OUR_NODE, GAME_SOCKET,
                     b"\0" * 4, PEER_NODE, GAME_SOCKET, b"DFCHECK!")
    h.mock.inbound.append(pkt)
    cb_seg, cb_off = h.mock.callback
    _call_with_flags(h, cb_seg, cb_off, {
        UC_X86_REG_BX: h.mock.token,
        UC_X86_REG_CX: h.mock.handle,
        UC_X86_REG_DS: STACK_SEG,
        UC_X86_REG_ES: STACK_SEG,
    }, 0x0602)   # IF=1, DF=1
    assert bytes(h.read_game(0x3000, len(pkt))) == pkt
    assert (h.uc.reg_read(UC_X86_REG_EFLAGS) & 0x0400) != 0, "callback clobbered DF"


def test_send_with_if_clear_passes_zero_timeout(installed):
    """Sending with IF=0 (ESR context) must pass RQ_TIMEOUT=0 so FNSTACK wait.S never runs."""
    h = installed
    entry = far_entry(h)
    plain_call(h, entry, 0x0000, {UC_X86_REG_DX: 0x9B86})
    pkt = ipx_header(b"\0" * 4, PEER_NODE, GAME_SOCKET,
                     b"\0" * 4, OUR_NODE, GAME_SOCKET, b"CLI_SEND")
    h.write_game(0x2000, pkt)
    ecb = h.make_ecb(0x1400, GAME_SOCKET_WIRE, [(0x2000, len(pkt))])
    h.mock.send_timeouts_seen.clear()
    h.mock.send_wouldblock_count = 1
    _call_with_flags(h, entry[0], entry[1], {
        UC_X86_REG_AX: 0, UC_X86_REG_BX: 0x0003, UC_X86_REG_CX: 0,
        UC_X86_REG_DX: 0, UC_X86_REG_SI: ecb, UC_X86_REG_DI: 0,
        UC_X86_REG_DS: GAME_SEG, UC_X86_REG_ES: GAME_SEG,
    }, 0x0002)   # IF=0
    assert h.mock.send_timeouts_seen == [0], f"expected [0], got {h.mock.send_timeouts_seen}"


def test_broadcast_self_delivery_holds_fnstack_busy(installed):
    """Broadcast self-delivery must hold fnstack_busy so INT 1Ch callback defers."""
    h = installed
    entry = far_entry(h)
    plain_call(h, entry, 0x0000, {UC_X86_REG_DX: 0x9B86})
    listen_ecb = h.make_ecb(0x1000, GAME_SOCKET_WIRE, [(0x3000, 512)])
    plain_call(h, entry, 0x0004, {UC_X86_REG_SI: listen_ecb})
    bcast_pkt = ipx_header(b"\0" * 4, b"\xff" * 6, GAME_SOCKET,
                           b"\0" * 4, OUR_NODE, GAME_SOCKET, b"BCAST!")
    h.write_game(0x2000, bcast_pkt)
    send_ecb = h.make_ecb(0x1400, GAME_SOCKET_WIRE, [(0x2000, len(bcast_pkt))])
    h.write_game(send_ecb + 28, b"\xff" * 6)   # ECB_IMMED = broadcast
    h.stop_at = lin(TSR_SEG, _label_offset("deliver_packet"))
    _call_with_flags(h, entry[0], entry[1], {
        UC_X86_REG_AX: 0, UC_X86_REG_BX: 0x0003, UC_X86_REG_CX: 0,
        UC_X86_REG_DX: 0, UC_X86_REG_SI: send_ecb, UC_X86_REG_DI: 0,
        UC_X86_REG_DS: GAME_SEG, UC_X86_REG_ES: GAME_SEG,
    }, 0x0202)
    assert h.stopped, "broadcast self-delivery never reached deliver_packet"
    busy_val = h.uc.mem_read(lin(TSR_SEG, _label_offset("fnstack_busy")), 1)[0]
    assert busy_val > 0, "fnstack_busy was 0 during broadcast self-delivery!"


@pytest.mark.parametrize("vector,ax", [(0x21, 0x4C01), (0x21, 0), (0x20, 0)])
def test_exit_forgets_only_terminating_psp(vector, ax):
    h = Harness()
    h.uc.mem_write(vector*4, struct.pack("<HH", SENTINEL_OFF, SENTINEL_SEG))
    h.run_install()
    h.ipx_call(0, dx=0x9B86)
    recv = h.make_ecb(0x1000, GAME_SOCKET_WIRE, [(0x3000, 512)])
    h.ipx_call(4, si=recv)
    event = h.make_ecb(0x1100, GAME_SOCKET_WIRE, [(0x3100, 64)])
    h.ipx_call(5, ax=100, si=event)
    psp = lin(0x5000, 0x110)
    h.uc.mem_write(psp, struct.pack("<H", GAME_SEG + 1))
    h.ipx_call(0, dx=0x9C86)
    h.uc.mem_write(psp, struct.pack("<H", GAME_SEG))
    off, seg = struct.unpack("<HH", h.uc.mem_read(vector * 4, 4))
    h.far_call(seg, off, {UC_X86_REG_AX: ax})
    for name in ("listen_count", "aes_count"):
        assert h.uc.mem_read(lin(TSR_SEG, _label_offset(name)), 2) == bytes(2)
    assert h.ipx_call(0, dx=0x9B86)["ax"] & 255 == 0
    assert h.ipx_call(0, dx=0x9C86)["ax"] & 255 == 255


def test_reserved_socket_and_short_or_wrapping_frame(installed):
    h = installed
    assert h.ipx_call(0, dx=0x0200)["ax"] & 255 == 255
    h.ipx_call(0, dx=0x9B86)
    for fragments in ([(0x2000, 29)], [(0x2000, 64), (0, 65535)]):
        ecb = h.make_ecb(0x1000, GAME_SOCKET_WIRE, fragments)
        assert h.ipx_call(3, si=ecb)["ax"] & 255 == 255
        assert h.read_game(ecb, 10)[9] == 0xFD


@pytest.mark.parametrize("port", [0, 65536, 65537, 999999])
def test_bad_port_rejected(port):
    h = Harness()
    tail = f" 192.168.2.10 {port}\\r".encode()
    h.uc.mem_write(lin(TSR_SEG, 0x80), bytes([len(tail)-1])+tail)
    h.run_install()
    assert h.mock.exit_code and not h.mock.resident_paragraphs


TX_COM = ROOT / "FNIPXTX.COM"


@pytest.fixture()
def installed_tx():
    h = Harness(TX_COM)
    h.run_install()
    assert h.mock.exit_code is None, f"installer exited: {h.mock.printed}"
    assert h.mock.resident_paragraphs is not None
    return h


def _tx_word(h, name):
    off = _label_offset(name, defines=("DIAG_TX",))
    return struct.unpack("<H", h.uc.mem_read(lin(TSR_SEG, off), 2))[0]


def _game_send_ecb(h):
    packet = ipx_header(b"\0" * 4, PEER_NODE, GAME_SOCKET,
                        b"\0" * 4, OUR_NODE, GAME_SOCKET, b"")
    h.write_game(0x2000, packet)
    h.write_game(0x2200, b"PING")
    return h.make_ecb(0x1000, GAME_SOCKET_WIRE,
                      [(0x2000, len(packet)), (0x2200, 4)])


def test_tx_linkfail_retries_ride_through(installed_tx):
    # H-TX-ERROR diagnostic: CANT_SEND (FF0Ah) is retried a
    # bounded number of times inside udp_send_tx, so a
    # transient driver-busy never reaches the game at all —
    # and a send that ultimately succeeds is not counted.
    h = installed_tx
    entry = far_entry(h)
    plain_call(h, entry, 0x0000, {UC_X86_REG_DX: 0x9B86})
    ecb = _game_send_ecb(h)
    h.mock.send_linkfail_count = 2
    attempts = len(h.mock.send_timeouts_seen)
    out = plain_call(h, entry, 0x0003, {UC_X86_REG_SI: ecb})
    assert out[UC_X86_REG_AX] & 0xFF == 0
    assert len(h.mock.send_timeouts_seen) == attempts + 3
    assert len(h.mock.sent) == 2        # registration + this packet
    done = h.read_game(ecb, 36)
    assert done[8] == 0 and done[9] == 0
    assert _tx_word(h, "tx_fail_count") == 0


def test_tx_persistent_linkfail_hidden_from_game_and_counted(installed_tx):
    # A send that still fails after the retries completes its
    # ECB with FEh as usual, but the call itself returns AL=0 —
    # the whole point of the TX build — and the failure lands
    # in the resident counters the installer can report.
    h = installed_tx
    entry = far_entry(h)
    plain_call(h, entry, 0x0000, {UC_X86_REG_DX: 0x9B86})
    ecb = _game_send_ecb(h)
    h.mock.send_linkfail_count = 100
    attempts = len(h.mock.send_timeouts_seen)
    out = plain_call(h, entry, 0x0003, {UC_X86_REG_SI: ecb})
    assert out[UC_X86_REG_AX] & 0xFF == 0
    assert len(h.mock.send_timeouts_seen) == attempts + 4
    done = h.read_game(ecb, 36)
    assert done[8] == 0 and done[9] == 0xFE
    assert _tx_word(h, "tx_fail_count") == 1
    assert _tx_word(h, "last_tx_err") == 0xFF0A
