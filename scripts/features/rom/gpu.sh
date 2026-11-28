#!/bin/bash

# Mali r32p1 userspace, the vendor half of the GPU driver bump.
#
# kbase and the userspace GLES/Vulkan blob validate each other by version, so a
# kernel with the r32p1 driver and the stock r26p0 libraries leaves the device
# without any GPU. Both halves must ship together:
#
#   kernel  boot.img built with CONFIG_MTK_GPU_VERSION="mali valhall r32p1"
#   vendor  these libraries, plus the DTB node using "arm,mali-valhall"
#
# libGLES_mali.so carries OpenGL ES 3.2 and the Vulkan ICD (the vendor's
# vulkan.mt6768.so is a symlink to it), and libGLES_meow is the MediaTek EGL
# wrapper. Only the files that changed between r26p0 and r32p1 are shipped;
# everything else in the vendor keeps its original libraries.
#
# The guard keeps this off any vendor whose stock blob is not the r26p0 build
# this ROM was validated against, so other devices stay on their own stack.
#
# Opt out with: MALI_R32P1=false
rom_install_mali_r32p1() {
    local EXTRACTED_FIRM_DIR="$1"
    local SRC="LumiROM/Drivers/mali-r32p1"
    local DST64="$EXTRACTED_FIRM_DIR/vendor/lib64/egl"
    local DST32="$EXTRACTED_FIRM_DIR/vendor/lib/egl"
    local STOCK_SIZE=39386416

    if [ "${MALI_R32P1:-true}" != "true" ]; then
        echo "${YELLOW}MALI_R32P1 disabled, keeping the stock GPU stack${RESET}"
        return 0
    fi

    # Only the A32 family ships this stack: same vendor blobs and same kernel
    # boot image. Any other device keeps its own GPU driver untouched.
    case "${STOCK_DEVICE:-}" in
        SM-A325F|SM-A325M) ;;
        *)
            echo "${YELLOW}Mali r32p1 is A32-only, keeping the stock GPU stack${RESET}"
            return 0
            ;;
    esac

    if [ ! -f "$DST64/libGLES_mali.so" ]; then
        echo "${YELLOW}No vendor EGL stack, skipping Mali r32p1${RESET}"
        return 0
    fi

    local size
    size="$(stat -c %s "$DST64/libGLES_mali.so")"
    if [ "$size" = "39693840" ]; then
        echo "${GREEN}Mali r32p1 userspace already in place${RESET}"
        return 0
    fi
    if [ "$size" != "$STOCK_SIZE" ]; then
        echo "${YELLOW}Unexpected stock GLES blob ($size), skipping Mali r32p1${RESET}"
        return 0
    fi

    cp -f "$SRC/lib64/egl/"*.so "$DST64/"
    chmod 0644 "$DST64/"*.so

    if [ -f "$DST32/libGLES_mali.so" ]; then
        cp -f "$SRC/lib/egl/"*.so "$DST32/"
        chmod 0644 "$DST32/"*.so
    fi

    echo "${GREEN}Installed Mali r32p1 userspace (GLES 3.2 + Vulkan ICD)${RESET}"
}
