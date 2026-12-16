#!/bin/bash
# FNIPX QEMU/FreeDOS guest run. See guest/README.md before running.
#
# Required inputs (environment or defaults):
#   FNBENCH_COM   path to a FNBENCH.COM configured for lease
#                 192.0.2.2 / peer 192.0.2.1 (fnstack's configure.py)
#   FREEDOS_IMG   a bootable FreeDOS floppy image to copy and modify
#   NE2000_COM    the Crynwr NE2000 packet driver
# Defaults match the paths the FNSTACK 0.3j guest run proved in this
# sandbox. Everything is staged into /tmp/fnipx-guest; the source
# image is never modified.
set -eu
cd "$(dirname "$0")/.."

FNBENCH_COM="${FNBENCH_COM:-$HOME/workspace/projects/fnstack/FNBENCH.COM}"
FREEDOS_IMG="${FREEDOS_IMG:-$HOME/workspace/dynabook-freedos/guest.img}"
NE2000_COM="${NE2000_COM:-$HOME/workspace/dynabook-freedos/FREEDOS/DRIVERS/CRYNWR/NE2000.COM}"
WORK=/tmp/fnipx-guest

for f in "$FNBENCH_COM" "$FREEDOS_IMG" "$NE2000_COM" FNIPX.COM guest/FNTEST.COM; do
    if [ ! -f "$f" ]; then echo "missing input: $f" >&2; exit 1; fi
done

rm -rf "$WORK" && mkdir -p "$WORK"
cp "$FREEDOS_IMG" "$WORK/guest.img"
cp "$FNBENCH_COM" "$WORK/FNBENCH.COM"

printf '@ECHO OFF\r\nECHO FNIPX GUEST TEST START > COM1\r\nNE2000.COM 0x60 > COM1\r\nFNBENCH.COM > COM1\r\nFNBENCH.COM > COM1\r\nFNIPX.COM 192.0.2.1 > COM1\r\nCTTY COM1\r\nFNTEST.COM\r\nCTTY CON\r\nECHO FNIPX GUEST TEST END > COM1\r\n' > "$WORK/AUTOEXEC.BAT"

mcopy -o -i "$WORK/guest.img" "$NE2000_COM" ::/NE2000.COM
mcopy -o -i "$WORK/guest.img" "$WORK/FNBENCH.COM" ::/FNBENCH.COM
mcopy -o -i "$WORK/guest.img" FNIPX.COM ::/FNIPX.COM
mcopy -o -i "$WORK/guest.img" guest/FNTEST.COM ::/FNTEST.COM
mcopy -o -i "$WORK/guest.img" "$WORK/AUTOEXEC.BAT" ::/AUTOEXEC.BAT

sha256sum FNIPX.COM guest/FNTEST.COM "$WORK/FNBENCH.COM" "$WORK/guest.img"

python3 guest/host_peer.py > "$WORK/host_peer.log" 2>&1 &
PEER_PID=$!
sleep 1
set +e
timeout 240 qemu-system-i386 -cpu pentium3 -machine pc -m 256 -accel tcg \
    -display none -serial "file:$WORK/guest.log" \
    -netdev socket,id=n0,connect=127.0.0.1:10099 \
    -device ne2k_isa,netdev=n0,iobase=0x300,irq=9 \
    -drive file="$WORK/guest.img",format=raw,if=floppy -boot a
set -e
kill $PEER_PID 2>/dev/null || true

echo "=== HOST PEER ==="
cat "$WORK/host_peer.log"
echo "=== GUEST ==="
cat "$WORK/guest.log" 2>/dev/null || true
echo "=== VERDICT ==="
if grep -q "FNTEST PASS" "$WORK/guest.log" && grep -q "HOSTPEER PASS" "$WORK/host_peer.log"; then
    echo "GUEST RUN PASS"
else
    echo "GUEST RUN INCOMPLETE — see logs above"
    exit 1
fi
