#!/usr/bin/env python3
"""Build FNIPX.COM and the guest probe FNTEST.COM with NASM.

Cross-platform (Windows and Linux): only needs `nasm` on PATH.
Prints sizes and SHA-256 hashes so build evidence can be recorded
in Handoff.md verbatim.
"""
import hashlib
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
TARGETS = [
    (ROOT / "src" / "fnipx.asm", ROOT / "FNIPX.COM"),
    (ROOT / "src" / "fnipx.asm", ROOT / "FNIPXNC.COM"),
    (ROOT / "src" / "fnipx.asm", ROOT / "FNIPXNP.COM"),
    (ROOT / "src" / "fnipx.asm", ROOT / "FNIPXNP2.COM"),
    (ROOT / "guest" / "FNTEST.ASM", ROOT / "guest" / "FNTEST.COM"),
]


def main() -> int:
    for src, out in TARGETS:
        flags = {"FNIPXNC.COM": ["-DDIAG_NOCB"],
                 "FNIPXNP.COM": ["-DDIAG_NOCB", "-DDIAG_PUMP"],
                 "FNIPXNP2.COM": ["-DDIAG_NOCB", "-DDIAG_PUMP",
                                  "-DDIAG_NP2"]}.get(out.name, [])
        result = subprocess.run(
            ["nasm", *flags, "-f", "bin", "-o", str(out), str(src)],
            capture_output=True, text=True,
        )
        if result.returncode != 0:
            sys.stdout.write(result.stdout)
            sys.stderr.write(result.stderr)
            return result.returncode
        data = out.read_bytes()
        print(f"{out.name}: {len(data)} bytes")
        print(f"SHA-256:   {hashlib.sha256(data).hexdigest()}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
