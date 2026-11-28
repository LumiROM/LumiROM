#!/bin/bash
#
# Repacks the A32 boot image for a LumiROM kernel build.
#
# The kernel Image does not carry the device tree: the boot image ships
# Samsung's prebuilt DTB (a DTBO container with the FDT inside). The GPU node
# in that DTB has to match the driver built into the kernel, so this script
# patches "arm,mali-bifrost" to "arm,mali-valhall" in place (both strings are
# 12 bytes, so every offset and size stays valid) and repacks.
#
# Usage: scripts/dev/repack_boot.sh <Image.gz> [base-boot.img] [output.img]
#
# Defaults: base = LumiROM/Devices/SM-A325F/boot.img, output = boot-a32-r32p1.img

set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1

KERNEL="${1:?usage: repack_boot.sh <Image.gz> [base-boot.img] [output.img]}"
BASE="${2:-LumiROM/Devices/SM-A325F/boot.img}"
OUT="${3:-boot-a32-r32p1.img}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

if [ ! -f "$KERNEL" ]; then
    echo "repack_boot: no such kernel image: $KERNEL" >&2
    exit 1
fi
if [ ! -f "$BASE" ]; then
    echo "repack_boot: no such base boot image: $BASE" >&2
    exit 1
fi

unpack_bootimg --boot_img "$BASE" --out "$WORK" >/dev/null 2>&1 || true
for f in ramdisk dtb; do
    if [ ! -f "$WORK/$f" ]; then
        echo "repack_boot: $BASE has no $f component" >&2
        exit 1
    fi
done

python3 - "$WORK/dtb" <<'PY'
import sys

path = sys.argv[1]
data = bytearray(open(path, 'rb').read())
old = b'arm,mali-bifrost\x00'
new = b'arm,mali-valhall\x00'
found = data.count(old)
if found != 1:
    raise SystemExit(f'repack_boot: expected one GPU compatible string, found {found}')
data = data.replace(old, new)
open(path, 'wb').write(data)
print('repack_boot: DTB GPU node now advertises arm,mali-valhall')
PY

mkbootimg \
    --kernel "$KERNEL" \
    --ramdisk "$WORK/ramdisk" \
    --dtb "$WORK/dtb" \
    --base 0x40000000 --kernel_offset 0x00080000 --ramdisk_offset 0x07c80000 \
    --tags_offset 0x0bc80000 --dtb_offset 0x0bc80000 --pagesize 2048 \
    --header_version 2 --os_version 12.0.0 --os_patch_level 2025-01 \
    --board SRPTL10A012 --cmdline 'bootopt=64S3,32N2,64N2 loop.max_part=7' \
    -o "$OUT"

truncate -s 33554432 "$OUT"
echo "repack_boot: wrote $OUT"
