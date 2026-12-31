#!/usr/bin/env python3
"""Binary patches for the MT6768 UI/scrolling lag workarounds.

The vendor HWC blob and SurfaceFlinger are patched in the images at build
time instead of in memory from a Magisk module, so the fixes work without
root/Magisk and survive every boot.

Both patches are guarded by exact byte signatures: an unknown vendor blob or
SurfaceFlinger build is left untouched and the caller can warn instead of
shipping a broken binary.
"""

import argparse
import os
import sys
import tempfile

# vendor/lib64/hw/hwcomposer.mt6768.so -- ComposerHandler::set()
# Stock logic only checks the gralloc_extra type; Android 17 no longer tags
# buffers as GPU-produced, so every layer is flushed every frame. The patch
# keeps VIDEO/CAMERA handling but also treats buffers with SW_WRITE usage flags
# as needing a flush.
HWC_OFFSET = 608880  # 0x94a70
HWC_STOCK = bytes.fromhex(
    "28cf4bb9ffff06a9ff3f00f9e8c306fce94307fc"
    "08050012fff301391f050071e003883ce8079f1a"
)
HWC_FIXED = bytes.fromhex(
    "287b41b9ffff06a9ff3f00f9e8c306fce94307fc"
    "2acf4bb948051e331f111d72e003883ce8079f1a"
)

# /system/bin/surfaceflinger -- SurfaceFlinger::commit()
# Android 17 ignores debug.sf.disable_backpressure; this branch skips the
# next frame while the previous one is still pending. Turning the b.eq into a
# nop queues late frames instead of dropping them.
SF_STOCK = bytes.fromhex("98000037686344391f050071e0ae0054")
SF_FIXED = bytes.fromhex("98000037686344391f0500711f2003d5")
SF_NOP = bytes.fromhex("1f2003d5")


def write_preserving_mode(path: str, data: bytes) -> None:
    st = os.stat(path)
    directory = os.path.dirname(os.path.abspath(path))
    fd, tmp = tempfile.mkstemp(prefix=".lagfix-", dir=directory)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, st.st_mode & 0o7777)
        os.replace(tmp, path)
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def find_all(data: bytes, needle: bytes) -> list[int]:
    hits = []
    start = 0
    while True:
        idx = data.find(needle, start)
        if idx < 0:
            return hits
        hits.append(idx)
        start = idx + 1


def patch_hwc(path: str) -> int:
    try:
        with open(path, "rb") as f:
            data = bytearray(f.read())
    except OSError as exc:
        print(f"  [lagfix] cannot read {path}: {exc}")
        return 1

    end = HWC_OFFSET + len(HWC_STOCK)
    if len(data) < end:
        print(f"  [lagfix] hwcomposer is too small ({len(data)} bytes); skipping")
        return 1

    window = bytes(data[HWC_OFFSET:end])
    if window == HWC_FIXED:
        print("  [lagfix] hwcomposer patch already present")
        return 0
    if window != HWC_STOCK:
        print(
            "  [lagfix] unsupported hwcomposer build "
            f"(window at 0x{HWC_OFFSET:x} differs); skipping"
        )
        return 1

    data[HWC_OFFSET:end] = HWC_FIXED
    write_preserving_mode(path, bytes(data))
    print(f"  [lagfix] patched hwcomposer at 0x{HWC_OFFSET:x}")
    return 0


def patch_surfaceflinger(path: str) -> int:
    try:
        with open(path, "rb") as f:
            data = bytearray(f.read())
    except OSError as exc:
        print(f"  [lagfix] cannot read {path}: {exc}")
        return 1

    stock_hits = find_all(data, SF_STOCK)
    fixed_hits = find_all(data, SF_FIXED)

    if not stock_hits and len(fixed_hits) == 1:
        print("  [lagfix] SurfaceFlinger patch already present")
        return 0
    if len(stock_hits) != 1 or fixed_hits:
        print(
            "  [lagfix] unsupported SurfaceFlinger build "
            f"(stock={len(stock_hits)}, patched={len(fixed_hits)}); skipping"
        )
        return 1

    off = stock_hits[0] + 12
    data[off:off + len(SF_NOP)] = SF_NOP
    write_preserving_mode(path, bytes(data))
    print(f"  [lagfix] patched SurfaceFlinger at 0x{stock_hits[0]:x}")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=("hwc", "surfaceflinger"))
    parser.add_argument("path")
    args = parser.parse_args()

    if args.target == "hwc":
        return patch_hwc(args.path)
    return patch_surfaceflinger(args.path)


if __name__ == "__main__":
    sys.exit(main())
