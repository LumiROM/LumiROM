#!/bin/bash

# Utilities for the LumiROM auto-mod system.
#
# A mod is a directory with a module.prop file and, optionally, a set of
# partition trees (system/, system_ext/, product/, vendor/, odm/) and a
# customize.sh script. Only directories with module.prop are auto-applied;
# feature-specific folders handled by other scripts are ignored.

mod_prop_get() {
    local PROP_FILE="$1"
    local KEY="$2"

    [ -f "$PROP_FILE" ] || return 0
    grep -m1 "^${KEY}=" "$PROP_FILE" 2>/dev/null | cut -d= -f2- | tr -d '\r'
}

mod_is_disabled() {
    local MOD_DIR="$1"
    local DISABLED

    [ -f "$MOD_DIR/disable" ] && return 0

    DISABLED="$(mod_prop_get "$MOD_DIR/module.prop" disabled)"
    [ "$DISABLED" = "true" ] || [ "$DISABLED" = "1" ] || [ "$DISABLED" = "yes" ]
}

mod_device_match() {
    local MOD_DIR="$1"
    local DEVICES
    local DEV

    DEVICES="$(mod_prop_get "$MOD_DIR/module.prop" affected_devices)"
    if [ -z "$DEVICES" ]; then
        DEVICES="$(mod_prop_get "$MOD_DIR/module.prop" devices)"
    fi
    [ -z "$DEVICES" ] && return 0

    IFS=', ' read -r -a DEV_LIST <<< "$DEVICES"
    for DEV in "${DEV_LIST[@]}"; do
        [ -z "$DEV" ] && continue
        [ "$DEV" = "*" ] && return 0
        [ "$DEV" = "$STOCK_DEVICE" ] && return 0
        [ "$DEV" = "$TARGET_DEVICE" ] && return 0
    done

    return 1
}

# mod_partition_dir <partition>
# Prints the destination directory in the extracted firmware tree.
mod_partition_dir() {
    local PARTITION="$1"

    case "$PARTITION" in
        system)
            # Samsung's system.img contains a top-level system/ directory.
            if [ -d "$EXTRACTED_FIRM_DIR/system/system" ]; then
                echo "$EXTRACTED_FIRM_DIR/system/system"
            else
                echo "$EXTRACTED_FIRM_DIR/system"
            fi
            ;;
        system_ext)
            # rom_fix_system_ext merges system_ext into system when the device has
            # no separate system_ext partition. Prefer the separate partition
            # only when the device config says it is actually separate.
            if [ "$STOCK_HAS_SEPARATE_SYSTEM_EXT" = "TRUE" ] && [ -d "$EXTRACTED_FIRM_DIR/system_ext" ]; then
                echo "$EXTRACTED_FIRM_DIR/system_ext"
            elif [ -d "$EXTRACTED_FIRM_DIR/system/system_ext" ]; then
                echo "$EXTRACTED_FIRM_DIR/system/system_ext"
            elif [ -d "$EXTRACTED_FIRM_DIR/system_ext" ]; then
                echo "$EXTRACTED_FIRM_DIR/system_ext"
            else
                echo "$EXTRACTED_FIRM_DIR/system/system_ext"
            fi
            ;;
        product|vendor|odm|system_dlkm|vendor_dlkm|odm_dlkm)
            echo "$EXTRACTED_FIRM_DIR/$PARTITION"
            ;;
        *)
            return 1
            ;;
    esac
}

# mod_copy_tree <mod_dir> <partition>
# Copies the whole partition tree from the mod to the firmware.
mod_copy_tree() {
    local MOD_DIR="$1"
    local PARTITION="$2"
    local SRC="$MOD_DIR/$PARTITION"
    local DST

    [ -d "$SRC" ] || return 0

    # Catch the old double-partition layout before it creates /system/system
    # or /odm/odm entries inside the partition.
    if [ "$PARTITION" = "system" ] && [ -d "$SRC/system" ]; then
        echo "Legacy system/system layout in $MOD_DIR; move files to system/"
        return 1
    fi
    if [ "$PARTITION" = "odm" ] && [ -d "$SRC/odm" ]; then
        echo "Legacy odm/odm layout in $MOD_DIR; move files to odm/"
        return 1
    fi

    DST="$(mod_partition_dir "$PARTITION")" || {
        echo "Unknown partition: $PARTITION"
        return 1
    }

    local CP_FLAGS="-rfa"
    if [ "$(mod_prop_get "$MOD_DIR/module.prop" overwrite)" = "false" ]; then
        CP_FLAGS="-rfan"
    fi

    sudo mkdir -p "$DST" || return 1
    sudo cp $CP_FLAGS "$SRC/." "$DST/" || return 1
}

# mod_copy_file <mod_dir> <partition> <source> <destination>
# Copies a single file or directory from the mod to the firmware.
# Paths are relative to the partition root.
mod_copy_file() {
    local MOD_DIR="$1"
    local PARTITION="$2"
    local SRC_REL="$3"
    local DST_REL="$4"
    local SRC="$MOD_DIR/$PARTITION/$SRC_REL"
    local DST_ROOT
    local DST

    if [ ! -e "$SRC" ]; then
        echo "File not found: $SRC"
        return 1
    fi

    if [ -z "$DST_REL" ]; then
        DST_REL="$SRC_REL"
    fi

    DST_ROOT="$(mod_partition_dir "$PARTITION")" || {
        echo "Unknown partition: $PARTITION"
        return 1
    }
    DST="$DST_ROOT/$DST_REL"

    local CP_FLAGS="-rfa"
    if [ "$(mod_prop_get "$MOD_DIR/module.prop" overwrite)" = "false" ]; then
        CP_FLAGS="-rfan"
    fi

    sudo mkdir -p "$(dirname "$DST")" || return 1
    sudo cp $CP_FLAGS "$SRC" "$DST" || return 1
}

# mod_apply <mod_dir>
# Applies a single mod: partition trees, optional customize.sh and logging.
mod_apply() {
    local MOD_DIR="$1"
    local MOD_NAME
    local PARTITION
    local SKIP_AUTO_COPY=0
    local MOD_PARTITIONS=(system system_ext product vendor odm system_dlkm vendor_dlkm odm_dlkm)

    MOD_NAME="$(mod_prop_get "$MOD_DIR/module.prop" name)"
    [ -z "$MOD_NAME" ] && MOD_NAME="$(basename "$MOD_DIR")"

    echo "${YELLOW} - Adding ${MOD_NAME}${RESET}"

    if mod_is_disabled "$MOD_DIR"; then
        echo "   disabled"
        return 0
    fi

    if ! mod_device_match "$MOD_DIR"; then
        echo "   skipped for $STOCK_DEVICE"
        return 0
    fi

    if [ -f "$MOD_DIR/customize.sh" ] && grep -q '^SKIPUNZIP=1$' "$MOD_DIR/customize.sh"; then
        SKIP_AUTO_COPY=1
    fi

    if [ "$SKIP_AUTO_COPY" -eq 0 ]; then
        for PARTITION in "${MOD_PARTITIONS[@]}"; do
            [ -d "$MOD_DIR/$PARTITION" ] || continue
            mod_copy_tree "$MOD_DIR" "$PARTITION" || return 1
        done
    fi

    if [ -f "$MOD_DIR/customize.sh" ]; then
        MODPATH="$MOD_DIR"
        export MODPATH
        . "$MOD_DIR/customize.sh" || return 1
        unset MODPATH SKIPUNZIP
    fi

    return 0
}

# mod_list <mods_dir>
# Prints "order<TAB>path" for every directory with a module.prop, sorted by
# order and then by path.
mod_list() {
    local MODS_DIR="$1"
    local MOD_DIR
    local ORDER

    while IFS= read -r -d '' MOD_DIR; do
        [ -f "$MOD_DIR/module.prop" ] || continue

        ORDER="$(mod_prop_get "$MOD_DIR/module.prop" order)"
        [ -z "$ORDER" ] && ORDER=50

        printf '%s\t%s\n' "$ORDER" "$MOD_DIR"
    done < <(find "$MODS_DIR" -mindepth 1 -maxdepth 1 -type d -print0) | \
        sort -n -k1,1 -k2,2
}
