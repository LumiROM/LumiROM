#!/bin/bash

# Graphics workaround for the Telegram login screen.
#
# On this platform (MT6768 + Mali-G52 with the MediaTek GLES stack) Telegram's
# login UI can push the GPU into a state where it stays at 100% with no frames
# coming out: the whole phone stalls for seconds per frame until the app is
# force-stopped. Reproduced with both the stock r26p0 driver and the newer
# r32p1 one, so it is not something a driver bump fixes.
#
# Rendering the same UI through ANGLE (GLES on Vulkan, shipped in /system)
# avoids it completely: 0-3% GPU on the same screen. Android supports selecting
# the GL driver per package through two global settings, so we set them at boot.
#
# Opt out for testing with: setprop persist.lumi.angle_telegram 0

rom_force_angle_telegram() {
    local EXTRACTED_FIRM_DIR="$1"
    local INIT_DIR="$EXTRACTED_FIRM_DIR/system/system/etc/init"
    local SCRIPT="$EXTRACTED_FIRM_DIR/system/system/bin/lumi_angle.sh"

    if [ "${ANGLE_TELEGRAM:-true}" != "true" ]; then
        return 0
    fi

    if [ ! -d "$INIT_DIR" ]; then
        echo "${YELLOW}No system init dir, skipping ANGLE workaround${RESET}"
        return 0
    fi

    cat > "$SCRIPT" <<'EOF'
#!/system/bin/sh
# Force ANGLE for Telegram so its login screen cannot hang the GPU.
# Opt out with: setprop persist.lumi.angle_telegram 0

[ "$(getprop persist.lumi.angle_telegram)" = "0" ] && exit 0

want_pkgs="org.telegram.messenger,org.telegram.messenger.web"

cur_pkgs="$(settings get global angle_gl_driver_selection_pkgs 2>/dev/null)"
cur_vals="$(settings get global angle_gl_driver_selection_values 2>/dev/null)"

case ",$cur_pkgs," in
    *",org.telegram.messenger,"*) exit 0 ;;
    *",org.telegram.messenger.web,"*) exit 0 ;;
esac

if [ -z "$cur_pkgs" ] || [ "$cur_pkgs" = "null" ] || [ -z "$cur_vals" ] || [ "$cur_vals" = "null" ]; then
    settings put global angle_gl_driver_selection_pkgs "$want_pkgs"
    settings put global angle_gl_driver_selection_values "angle,angle"
    exit 0
fi

# Keep whatever the user already selected and append Telegram to both lists.
settings put global angle_gl_driver_selection_pkgs "$cur_pkgs,$want_pkgs"
settings put global angle_gl_driver_selection_values "$cur_vals,angle,angle"
EOF
    chmod 0755 "$SCRIPT"

    cat > "$INIT_DIR/lumi_angle.rc" <<'EOF'
# Applies the per-package ANGLE selection once the settings provider is up.
service lumi_angle /system/bin/sh /system/bin/lumi_angle.sh
    class late_start
    user root
    group root
    seclabel u:r:shell:s0
    oneshot
    disabled

on property:sys.boot_completed=1
    start lumi_angle
EOF
    chmod 0644 "$INIT_DIR/lumi_angle.rc"

    echo "${GREEN}Added ANGLE workaround for Telegram${RESET}"
}
