# What's changed on LumiROM 9.1.0?

> [!IMPORTANT]
> LumiROM 9.1.0 rebases the ROM on the **Galaxy A17 4G** (`SM-A175F`, One UI 9 / Android 17, `A175FXXS8DZK3`) base. A clean flash is recommended when coming from 9.0.x; back up your data first.

## Features
- **New base: Galaxy A17 4G (`A175FXXS8DZK3`).** The ROM moves from the Galaxy A34 base to the A17 4G firmware, including its updated SystemUI, launcher and system apps.
- **Optical under-display fingerprint support on the A32 family.** The optical FOD changes are ported to the A17 base for `SM-A325F` and `SM-A325M`: the in-display sensor is reported by framework/services, SecSettings biometrics/fingerprint classes are adapted, and the optical SystemUI and BiometricSetting apps are included while FluidMotion is kept.
- **Simpler local builds.** The stock model is now the only required option. CSC defaults to `BASE_CSC` and IMEI to `BASE_IMEI` from `LumiROM/Devices/base.conf`, and both can still be overridden from `build_local.sh` or the TUI.

## Performance
- **Major MT6768 UI, scrolling and app-launch smoothness improvements.** The UI lag fixes are now baked into the ROM at build time:
  - Patched the vendor `hwcomposer.mt6768.so` so it stops flushing every layer on every frame, and patched SurfaceFlinger's frame-skip branch to use the matching 10.5 ms SurfaceFlinger / 11.1 ms app work durations.
  - Added the `lumi_sysui_boost` init service and SELinux cgroup rules to keep SystemUI's main and RenderThread in `/dev/stune/sysui` with `util.min=1024`.
  - Added prebuilt arm64 and arm framework ART boot images, built at build time under QEMU/bwrap and installed into `/system/framework`.
  - Added a first-boot AOT compile service for SystemUI, launcher and Settings, keyed by `ro.lumi.aot.id` so it recompiles when the framework boot image changes.
- **Smoother Quick Settings.** Removed the per-draw `View.setRequestedFrameRate` logging in `framework.jar` that built a stack trace for every Compose view draw and made Quick Settings janky, and disabled FluidMotion's Quick Settings fly-in animation.

## Fixes
- **Bluetooth compatibility on the A17 base.** Restored the Galaxy A34 Bluetooth stack on all supported devices: the A34 Bluetooth APEX, vaultkeeper HIDL libraries and Bluetooth JNI/IPDB libraries are used with the Android 12 vendor interface, and the stale system `libbluetooth_jni.so` override is removed.
- **Restored MediaTek Engmode.** Switched back to the A34 HIDL Engmode client libraries required by the MediaTek G80 vendor service, replacing the A17 NDK/AIDL client on all devices.
- **Fixed Knox Guard 3.0 locking the device with error 8135.** The hardened `KnoxGuard30Service` is disabled in SystemServer, `com.samsung.android.kgclient` and its permission/sysconfig files are removed, and its unused `system_ext` seapp context is dropped instead of patching the vendor passwd file.
- **Fixed the launcher dex version after the A17 rebase.** Rebuilt the launcher, SystemUI and SDHMS APKs with matching dex versions for the new base.
- **Fixed A17 base compatibility with the older target vendors.** Added the `vendor-ndk` version to the A17 `system_ext` VINTF manifest so the old target vendor matches the VNDK APEX installed by the port.
- **Fixed the M32 camera with the A17 Camera app.**
  - Avoided `java.lang.RuntimeException: 171 is not exist` by setting the M32 default back picture resolution to `4624x3468` (16 MP) instead of `9248x6936`.
  - Disabled the unsupported front high-resolution path (`5184x3888`) that caused `RESOLUTION_5184X3888 is not registered` in the A17 camera quick settings; the front camera stays at `4000x3000`.
- **Fixed JPEG decoding on the A22 and M32.** Their boot images now ship LumiROM kernels with the DMA-BUF heaps framework and the MediaTek mm heap exported as `/dev/dma_heap/mtk_mm`. The ODM rules give apps access to the node and re-enable the vendor optimized JPEG path, removing the `debug.jpegfull.opt.switch=0` workaround on both devices.
- **Fixed the SM-M325F boot fstab for EROFS system images.**
- **Kept the AppZygote / Chromium fix on the A17 base.** `ChromeFix` ships the patched A17 `libzygote.dylib.so`, skipping the `FileDescriptorRegistry` audit in `reset_for_subspecies()` so Chromium-based apps and other `android:useAppZygote` apps no longer freeze `system_server` and trigger a watchdog reset.
- **Removed the hardcoded FRP persistent partition path.** `ro.frp.pst` is no longer pointed at `/dev/block/by-name/persistent`, which does not exist on these ports.

## Known issues
- **M32:** Chromium-based browsers can still trigger a soft reboot (system_server watchdog reset) when spawning an AppZygote sandboxed process.

## More
- [Repo] Base configuration, firmware bucket and docs now use the Galaxy A17 4G (`SM-A175F`, `A175FXXS8DZK3`) firmware; the unpacked base is about 7.4 GB instead of 8.3 GB.
- [Repo] New `OpticalFOD` mod with optical SystemUI and BiometricSetting, gated to `SM-A325F`/`SM-A325M`, plus framework/services/SecSettings optical FOD patches.
- [Repo] New `EngmodeFix` mod with the A34 HIDL Engmode libraries for all devices.
- [Repo] New `BluetoothFix` mod with the A34 Bluetooth APEX, vaultkeeper HIDL libraries, `libbt-iopdb` and `customize.sh` cleanup; enabled for all supported devices.
- [Repo] `ODMFix` now configures `/dev/dma_heap/mtk_mm` for A32, A22 and M32, and only sets BBR on boot.
- [Repo] `ChromeFix` was rebased to `A175FXXS8DZK3`; the patched library is 321720 bytes and keeps the same `reset_for_subspecies()` patch at `0x27eb0`.
- [Repo] Kernel: the A22 and M32 configs use `-lumi418-a22` / `-lumi418-m32` local versions and enable `CONFIG_DMABUF_HEAPS` and `CONFIG_DMABUF_HEAPS_MTK_MM`; the A22 and M32 boot images were rebuilt with these kernels.
- [Repo] `scripts/dev/repack_boot.sh` was generalized for per-device kernel images.
- [Repo] New ROM lag/AOT build steps: `scripts/features/rom/lagfix.sh`, `scripts/utils/lagfix.py` and `scripts/utils/build_framework_aot.py`; `qemu-user-static` and `bubblewrap` are now build dependencies. HWC/SurfaceFlinger patches are signature-guarded and skipped on unsupported blobs, keeping stock frame pacing in that case.
- [Repo] Framework patch `0001-Silence-setRequestedFrameRate-logging.patch` removes the per-draw frame-rate logging, and the FluidMotion APK drops the Quick Settings fly-in.
- [Repo] Knox Guard 3.0 handling disables `KnoxGuard30Service`, removes `com.samsung.android.kgclient` and cleans its `system_ext_seapp_contexts` entry; `rom_add_vendor_kg_aid` was replaced by `rom_remove_kgclient_seapp`.
- [Repo] Removed the extra `wallpaper` mod and its `wallpaper-res.apk` payload.
- [Repo] Local builder and TUI accept missing CSC/IMEI and read `BASE_CSC`/`BASE_IMEI` from `LumiROM/Devices/base.conf`; scripts/features in `scripts/features/rom/` are executable and aligned with the new pipeline.
- [Repo] M32 camera feature XML updated so `BACK_CAMERA_RESOLUTION_4BY3_LARGE` is `4624x3468` and the unsupported front `5184x3888` high-resolution keys are removed.
- [Repo] Fixed a shellcheck warning in the framework patch helper.

# Download
[Download LumiROM 9.1.0](https://t.me/LumiROMs)
