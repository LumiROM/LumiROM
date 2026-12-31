# shellcheck shell=sh
# shellcheck disable=SC2034  # read by mod_apply with grep, not by the shell
SKIPUNZIP=1

SYS_ROOT="$(mod_partition_dir system)"

# Remove the A17 NDK/AIDL Engmode client so the A34 HIDL stack is the only
# Engmode interface exposed by the system partition.
for REL in \
    lib/vendor.samsung.hardware.security.engmode-V1-ndk.so \
    lib64/vendor.samsung.hardware.security.engmode-V1-ndk.so
do
    TARGET="$SYS_ROOT/$REL"
    if [ -e "$TARGET" ] || [ -L "$TARGET" ]; then
        sudo rm -f "$TARGET"
        echo "   Removed old A17 lib: $REL"
    fi
done

mod_copy_tree "$MODPATH" system || return 1
