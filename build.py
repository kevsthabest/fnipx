#!/usr/bin/env python3
"""Build FNIPX.COM from src/fnipx.asm with NASM.

Cross-platform (Windows and Linux): only needs `nasm` on PATH.
Prints the binary size and SHA-256 so build evidence can be recorded
in Handoff.md verbatim.
"""
import hashlib
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
SRC = ROOT / "src" / "fnipx.asm"
OUT = ROOT / "FNIPX.COM"


def main() -> int:
    result = subprocess.run(
        ["nasm", "-f", "bin", "-o", str(OUT), str(SRC)],
        capture_output=True, text=True,
    )
    if result.returncode != 0:
        sys.stdout.write(result.stdout)
        sys.stderr.write(result.stderr)
        return result.returncode
    data = OUT.read_bytes()
    print(f"FNIPX.COM: {len(data)} bytes")
    print(f"SHA-256:   {hashlib.sha256(data).hexdigest()}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
