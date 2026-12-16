# shellcheck shell=sh
# shellcheck disable=SC2034  # read by mod_apply with grep, not by the shell
SKIPUNZIP=1

# Replace the A17 Bluetooth-related system libraries with the A34 set used by
# the A34 Bluetooth APEX. Remove the A17 versions first so nothing old remains.
SYS_ROOT="$(mod_partition_dir system)"

for REL in \
    lib64/libvkmanager.so \
    lib64/libbt-iopdb.so \
    lib64/libbt-iopdb_mod.so \
    lib64/vendor.samsung.hardware.security.vaultkeeper-V1-ndk.so \
    lib64/libbluetooth_jni.so \
    lib/libvkmanager.so \
    lib/vendor.samsung.hardware.security.vaultkeeper-V1-ndk.so \
    lib/libbluetooth_jni.so
do
    TARGET="$SYS_ROOT/$REL"
    if [ -e "$TARGET" ] || [ -L "$TARGET" ]; then
        sudo rm -f "$TARGET"
        echo "   Removed old A17 lib: $REL"
    fi
done

mod_copy_tree "$MODPATH" system
