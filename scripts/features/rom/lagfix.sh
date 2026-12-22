#!/bin/bash
#
# LumiROM features: MT6768 UI/scrolling lag workarounds.
# Part of scripts/features/LumiROM.sh (sourced by it); not meant to run alone.

# Patch the vendor HWC blob so it stops flushing every layer on every frame.
# Guarded by exact signature in scripts/utils/lagfix.py; unknown blobs are
# skipped with a warning instead of breaking the build.
rom_patch_hwcomposer_lagfix() {
    if [ "$#" -ne 1 ]; then
        echo "Usage: ${FUNCNAME[0]} <EXTRACTED_FIRM_DIR>"
        return 1
    fi

    local EXTRACTED_FIRM_DIR="$1"
    local FILE="$EXTRACTED_FIRM_DIR/vendor/lib64/hw/hwcomposer.mt6768.so"

    if [ ! -f "$FILE" ]; then
        echo "${YELLOW}[lagfix] hwcomposer.mt6768.so not found; skipping HWC patch${RESET}"
        return 0
    fi

    echo "${YELLOW}Patching hwcomposer lag workaround...${RESET}"
    if ! python3 scripts/utils/lagfix.py hwc "$FILE"; then
        echo "${YELLOW} - hwcomposer patch skipped for unsupported build${RESET}"
    fi
    return 0
}

# Patch SurfaceFlinger's frame-skip branch and use the matching 10.5 ms frame
# budget. If the binary is not the expected build, leave both the binary and
# the stock frame pacing untouched.
rom_apply_surfaceflinger_lagfix() {
    if [ "$#" -ne 1 ]; then
        echo "Usage: ${FUNCNAME[0]} <EXTRACTED_FIRM_DIR>"
        return 1
    fi

    local EXTRACTED_FIRM_DIR="$1"
    local FILE="$EXTRACTED_FIRM_DIR/system/system/bin/surfaceflinger"
    local PATCHED=0

    echo "${YELLOW}Patching SurfaceFlinger lag workaround...${RESET}"
    if [ ! -f "$FILE" ]; then
        echo "${YELLOW}[lagfix] surfaceflinger not found; skipping${RESET}"
        return 0
    fi

    if python3 scripts/utils/lagfix.py surfaceflinger "$FILE"; then
        PATCHED=1
    else
        echo "${YELLOW} - SurfaceFlinger patch skipped; keeping stock frame pacing${RESET}"
    fi

    if [ "$PATCHED" -ne 1 ]; then
        return 0
    fi

    # WorkDuration::validateSysprops() aborts SurfaceFlinger if any phase-offset
    # property is present while duration mode is enabled. Drop any conflicting
    # values from both build.prop files before enabling duration mode.
    local CONFLICTS=(
        debug.sf.early_phase_offset_ns
        debug.sf.early_gl_phase_offset_ns
        debug.sf.early_app_phase_offset_ns
        debug.sf.early_gl_app_phase_offset_ns
        debug.sf.high_fps_late_app_phase_offset_ns
        debug.sf.high_fps_late_sf_phase_offset_ns
        debug.sf.high_fps_early_phase_offset_ns
        debug.sf.high_fps_early_gl_phase_offset_ns
        debug.sf.high_fps_early_app_phase_offset_ns
        debug.sf.high_fps_early_gl_app_phase_offset_ns
        debug.sf.phase_offset_threshold_for_next_vsync_ns
        ro.surface_flinger.vsync_event_phase_offset_ns
        ro.surface_flinger.vsync_sf_event_phase_offset_ns
    )
    local PROP KEY
    for PROP in \
        "$EXTRACTED_FIRM_DIR/system/system/build.prop" \
        "$EXTRACTED_FIRM_DIR/vendor/build.prop"; do
        [ -f "$PROP" ] || continue
        for KEY in "${CONFLICTS[@]}"; do
            if grep -q "^${KEY}=" "$PROP"; then
                sed -i "/^${KEY}=/d" "$PROP"
                echo "${GREEN}Removed conflicting property ${KEY} from ${PROP#"$EXTRACTED_FIRM_DIR"/}${RESET}"
            fi
        done
    done

    # 10.5 ms SurfaceFlinger / 11.111111 ms app work durations. This matches
    # what the runtime backdoor 1047 used to reload when the frame-skip branch
    # was patched; setting it in build.prop makes SurfaceFlinger start with it.
    rom_build_prop "$EXTRACTED_FIRM_DIR" "debug.sf.use_phase_offsets_as_durations" "1"
    rom_build_prop "$EXTRACTED_FIRM_DIR" "debug.sf.late.sf.duration" "10500000"
    rom_build_prop "$EXTRACTED_FIRM_DIR" "debug.sf.late.app.duration" "11111111"
    rom_build_prop "$EXTRACTED_FIRM_DIR" "debug.sf.early.sf.duration" "10500000"
    rom_build_prop "$EXTRACTED_FIRM_DIR" "debug.sf.early.app.duration" "11111111"
    rom_build_prop "$EXTRACTED_FIRM_DIR" "debug.sf.earlyGl.sf.duration" "10500000"
    rom_build_prop "$EXTRACTED_FIRM_DIR" "debug.sf.earlyGl.app.duration" "11111111"
    return 0
}

# Keep SystemUI's main and RenderThread in a dedicated schedtune group with
# util.min=1024. The MT6769 kernel boots without any schedtune boost groups,
# so Android's own UI boost has nowhere to go. The init service runs in the
# shell domain as root; the policy rules appended below let it manage the
# cgroup files.
rom_install_sysui_boost() {
    if [ "$#" -ne 1 ]; then
        echo "Usage: ${FUNCNAME[0]} <EXTRACTED_FIRM_DIR>"
        return 1
    fi

    local EXTRACTED_FIRM_DIR="$1"
    local SCRIPT="$EXTRACTED_FIRM_DIR/system/system/bin/lumi_sysui_boost.sh"
    local RC="$EXTRACTED_FIRM_DIR/system/system/etc/init/lumi_sysui_boost.rc"
    local CIL="$EXTRACTED_FIRM_DIR/system/system/etc/selinux/plat_sepolicy.cil"

    if [ ! -f "$CIL" ]; then
        echo "${YELLOW}[lagfix] plat_sepolicy.cil not found; skipping SystemUI boost${RESET}"
        return 0
    fi

    cat > "$SCRIPT" <<'EOF'
#!/system/bin/sh
# Keep SystemUI's main and RenderThread boosted in /dev/stune/sysui.
G=/dev/stune/sysui
[ -f /dev/stune/schedtune.util.min ] || exit 0
[ -d "$G" ] || mkdir "$G" || exit 0
echo 1024 > "$G/schedtune.util.min"
LAST=; MAIN=; REND=
while :; do
    P=$(pidof com.android.systemui | cut -d' ' -f1)
    if [ -n "$P" ] && [ "$P" != "$LAST" ]; then
        RT=$(grep -lx RenderThread /proc/$P/task/*/comm 2>/dev/null | head -n 1 | cut -d/ -f5)
        if [ -n "$RT" ]; then
            echo "$P" > "$G/tasks"
            echo "$RT" > "$G/tasks"
            LAST=$P; MAIN=$P; REND=$RT
        fi
    fi
    # New threads inherit the group from their creator: keep only those two.
    for t in $(cat "$G/tasks"); do
        [ "$t" = "$MAIN" ] || [ "$t" = "$REND" ] || echo "$t" > /dev/stune/tasks 2>/dev/null
    done
    sleep 20
done
EOF
    chmod 0755 "$SCRIPT"

    cat > "$RC" <<'EOF'
# Applies the SystemUI schedtune boost once boot has completed.
# init creates the cgroup directory because the shell domain lacks DAC_OVERRIDE
# to create it under /dev/stune; readproc is needed to see SystemUI's /proc
# entries under hidepid=2.
service lumi_sysui_boost /system/bin/sh /system/bin/lumi_sysui_boost.sh
    class late_start
    user root
    group root readproc
    seclabel u:r:shell:s0
    oneshot
    disabled

on property:sys.boot_completed=1
    mkdir /dev/stune/sysui 0755 root root
    start lumi_sysui_boost
EOF
    chmod 0644 "$RC"

    if ! grep -q 'LumiROM sysui boost' "$CIL"; then
        cat >> "$CIL" <<'EOF'

;; LumiROM sysui boost: allow the shell-domain init service to manage schedtune
(allow shell cgroup (dir (ioctl read write create getattr setattr lock open add_name remove_name reparent search rmdir)))
(allow shell cgroup (file (ioctl read write getattr lock append map open)))
EOF
        echo "${GREEN}Added SystemUI boost service and schedtune SELinux rule${RESET}"
    else
        echo "${GREEN}SystemUI boost service already configured${RESET}"
    fi
    return 0
}

# Recompile the main UI apps against the newly built framework boot image once
# per boot-image change. ro.lumi.aot.id is written by build_framework_aot.py;
# a stamp in /data/local/tmp avoids doing the work on every boot while still
# redoing it after a ROM update replaces the boot image.
rom_install_aot_app_compile() {
    if [ "$#" -ne 1 ]; then
        echo "Usage: ${FUNCNAME[0]} <EXTRACTED_FIRM_DIR>"
        return 1
    fi

    local EXTRACTED_FIRM_DIR="$1"
    local SCRIPT="$EXTRACTED_FIRM_DIR/system/system/bin/lumi_aot_compile.sh"
    local RC="$EXTRACTED_FIRM_DIR/system/system/etc/init/lumi_aot_compile.rc"

    cat > "$SCRIPT" <<'EOF'
#!/system/bin/sh
STAMP=/data/local/tmp/.lumi_aot_stamp
ID="$(getprop ro.lumi.aot.id)"
[ -n "$ID" ] || exit 0
[ -f "$STAMP" ] && [ "$(cat "$STAMP" 2>/dev/null)" = "$ID" ] && exit 0
for attempt in 1 2 3 4 5 6; do
    ok=1
    for p in com.android.systemui com.sec.android.app.launcher com.android.settings; do
        cmd package compile -m speed -f "$p" >/dev/null 2>&1 || ok=0
    done
    if [ "$ok" = 1 ]; then
        echo "$ID" > "$STAMP" && exit 0
    fi
    sleep 15
done
exit 1
EOF
    chmod 0755 "$SCRIPT"

    cat > "$RC" <<'EOF'
# Recompiles SystemUI, launcher and Settings after the framework boot image changes.
# Runs as the shell user so /data/local/tmp and the package manager command work
# exactly like an adb shell invocation.
service lumi_aot_compile /system/bin/sh /system/bin/lumi_aot_compile.sh
    class late_start
    user shell
    group shell
    seclabel u:r:shell:s0
    oneshot
    disabled

on property:sys.boot_completed=1
    start lumi_aot_compile
EOF
    chmod 0644 "$RC"
    echo "${GREEN}Added first-boot app AOT compile service${RESET}"
    return 0
}
