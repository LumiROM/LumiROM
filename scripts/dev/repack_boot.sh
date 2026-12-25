#!/bin/bash
#
# Repacks a device boot image with a freshly built kernel Image.gz.
#
# The kernel Image does not carry the device tree: the boot image ships
# Samsung's prebuilt DTB (a DTBO container with the FDT inside). The A32
# family's Mali r32p1 driver needs the DTB GPU node to advertise
# "arm,mali-valhall" instead of stock "arm,mali-bifrost" (both 12 bytes), so
# that string is patched in place for those bases. Other devices keep the
# stock GPU compatible string and stock GPU driver.
#
# Usage: scripts/dev/repack_boot.sh <Image.gz> [base-boot.img] [output.img]
#
# Defaults: base = LumiROM/Devices/SM-A325F/boot.img, output = boot-a32-r32p1.img
# Override the DTB GPU mode with REPACK_GPU=valhall|stock|auto (default: auto,
# which patches only SM-A325F/SM-A325M base paths).

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1

KERNEL="${1:?usage: repack_boot.sh <Image.gz> [base-boot.img] [output.img]}"
BASE="${2:-LumiROM/Devices/SM-A325F/boot.img}"
OUT="${3:-boot-a32-r32p1.img}"

if [ ! -f "$KERNEL" ]; then
    echo "repack_boot: no such kernel image: $KERNEL" >&2
    exit 1
fi
if [ ! -f "$BASE" ]; then
    echo "repack_boot: no such base boot image: $BASE" >&2
    exit 1
fi

GPU_MODE="${REPACK_GPU:-auto}"
if [ "$GPU_MODE" = "auto" ]; then
    case "$BASE" in
        *SM-A325F*|*SM-A325M*) GPU_MODE="valhall" ;;
        *) GPU_MODE="stock" ;;
    esac
fi
case "$GPU_MODE" in
    valhall|stock) ;;
    *)
        echo "repack_boot: invalid REPACK_GPU=$GPU_MODE (expected auto, valhall or stock)" >&2
        exit 1
        ;;
esac

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Unpack the base and capture the exact mkbootimg arguments for its header,
# ramdisk, cmdline, offsets and board name.
ARGS_STR="$(unpack_bootimg --boot_img "$BASE" --out "$WORK" --format=mkbootimg)"

if [ "$GPU_MODE" = "valhall" ]; then
    python3 - "$WORK/dtb" <<'PY'
import sys

path = sys.argv[1]
data = bytearray(open(path, 'rb').read())
old = b'arm,mali-bifrost\x00'
new = b'arm,mali-valhall\x00'
found_old = data.count(old)
found_new = data.count(new)
if found_old == 1 and found_new == 0:
    data = data.replace(old, new)
    open(path, 'wb').write(data)
    print('repack_boot: DTB GPU node now advertises arm,mali-valhall')
elif found_old == 0 and found_new == 1:
    print('repack_boot: DTB GPU node already advertises arm,mali-valhall')
else:
    raise SystemExit(
        f'repack_boot: expected one GPU compatible string, '
        f'found bifrost={found_old}, valhall={found_new}'
    )
PY
else
    echo "repack_boot: keeping stock DTB GPU compatible string"
fi

python3 - "$ARGS_STR" "$KERNEL" "$OUT" "$BASE" <<'PY'
import os
import shlex
import subprocess
import sys

args = shlex.split(sys.argv[1])
kernel, out, base = sys.argv[2:5]

if '--kernel' not in args:
    raise SystemExit('repack_boot: mkbootimg arguments have no --kernel')
args[args.index('--kernel') + 1] = kernel

subprocess.run(['mkbootimg', *args, '-o', out], check=True)
base_size = os.path.getsize(base)
if os.path.getsize(out) < base_size:
    with open(out, 'ab') as f:
        f.truncate(base_size)
PY

echo "repack_boot: wrote $OUT"
