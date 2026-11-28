# What's changed on LumiROM 9.0.4?

> [!NOTE]
> LumiROM 9.0.4 is a performance update for UI smoothness, video playback and graphics, plus a maintenance pass over the build system.

## Performance
- **schedutil is now the default CPU governor.** The kernel was being built with `conservative`, which ramps frequency slowly; that was the main cause of the stutter in animations, scrolling and app transitions. Every core now uses `schedutil`, and the new A32/A32M boot images include it.
- **Lower swappiness (130 → 80).** The MediaTek vendor init forced the kernel to swap aggressively, so the CPU spent time compressing memory instead of drawing the UI. It now writes 80: zram is still used, but without the constant churn. In testing this freed about 100 MB of RAM and reduced swapped data.
- **YouTube no longer drops frames.** The vendor codec list advertised the software AV1 decoder, so YouTube picked AV1 on a chip that can only decode it in software. That entry is gone, so the app falls back to VP9, which the MediaTek decoder handles in hardware.
- **Newer GPU driver on the A32/A32M (Mali r32p1).** The phone moves from the 2019 driver to the 2021 one, both the kernel part and the matching vendor libraries, plus the boot image change that tells the kernel to use it. OpenGL ES 3.2 and Vulkan come from the same blob, so both move forward.

## Fixes
- **Brief pop-ups work again.** Samsung's compact "Brief" notification pop-ups were being turned off by the build: the same step that disables Galaxy AI also disabled the flag that enables them, so the edge lighting service started and gave up ("not Support"). The flag is now always on and Brief shows its pop-up again. The "Detailed" style was never affected.
- **No more freezes with Telegram.** Opening Telegram's login screen ("Start Messaging") could leave the GPU at 100 % with nothing being drawn: the whole phone crawled at seconds per frame until Telegram was force-stopped. Telegram now renders through ANGLE (the GLES-on-Vulkan layer already in the system), which keeps that same screen at 0-3 %. Everything else keeps the normal driver.
- One boot-time error is gone: the Samsung eSE daemon (`sem_daemon`) could not start on this port and logged a fatal linker failure on every boot. It is no longer started, since it has nothing to run against here. NFC itself is unaffected.
- The incremental OTA now really flashes `boot.img` when it differs from the previous build. It used to ship the file and never install it, so a kernel update could be missed.
- `build_info.txt` records the real `kernel_version` (read from the device boot image) and `base_firmware_version` (taken from the base firmware itself when the local image cache is used).
- The recovery banner for the SM-A325M now says `a32m` instead of `a32`, matching the package name and the OTA manifest.
- Builds without OTA signing keys (forks) no longer fail at the end: the package is published unsigned. Official builds still fail if the key is missing.
- Target files without block maps, and a missing device config, are now reported instead of being skipped silently.

## More
- [Repo] `SEC_FLOATING_FEATURE_SYSTEMUI_SUPPORT_BRIEF_NOTIFICATION` was in the list of feature flags the AI-disable path switched off. It is not an AI flag: it gates `EdgeLightingService.checkEdgeLightingAvailable()`, so brief pop-ups logged `edgelighting is not availabe now : not Support` and were never drawn. `rom_apply_floating_feature` now forces it `TRUE` and the AI step no longer touches it.
- [Repo] The A32 family ships the r32p1 stack: `build_kernel.sh` picks the driver per device, the matching vendor libraries live in `LumiROM/Drivers/mali-r32p1`, and `scripts/dev/repack_boot.sh` regenerates the boot image with the DTB GPU node rewritten to `arm,mali-valhall`. kbase and the blob validate each other by version, so both halves are installed together and only for `SM-A325F`/`SM-A325M`.
- [Repo] The ANGLE selection is applied by a `late_start` init service (`scripts/features/rom/angle.sh`) on `boot_completed`. It only sets the per-package driver list, appends to whatever was already selected, and can be disabled with `persist.lumi.angle_telegram=0`. A `MALI_R32P1=false` build ships the stock GPU driver again.
- [Repo] `scripts/dev/gpu_lag_report.sh` samples the GPU and captures the ftrace `gpu`/`mali` events plus the kbase log. That is what located the stall: logcat says nothing, the evidence is in the driver.
- [Repo] The build is fail-fast: every step goes through `run()`, which reads `PIPESTATUS` and aborts with the failing command, and parallel apktool jobs are collected by `wait_jobs`. A failed decompile or zip step used to be ignored and produced a broken package.
- [Repo] `updater-script` is rendered from a template with `@PLACEHOLDER@` tokens and `#@IF` blocks instead of being rewritten by five chained `sed` calls. A missing value is an error, and the incremental OTA uses the same renderer.
- [Repo] The pipeline is defined once in `scripts/ci/steps.sh` (27 ordered steps). The workflows call `steps.sh <name>` and `build_local.sh` walks the same list; a check fails the lint if they drift. `build-rom.yml` is a reusable workflow and the two entry workflows only forward inputs.
- [Repo] The base firmware is mirrored, already unpacked, in a public Hugging Face bucket. CI pulls it instead of downloading 8.3 GB from Samsung per leg (firmware stage 18m20s → ~2m12s), and falls back to Samsung when the bucket is unavailable.
- [Repo] Every shell function is named after its module (`fw_`, `rom_`, `knox_`, `pkg_`, `ota_`...), `LumiROM.sh` was split into `scripts/features/rom/*.sh`, and `docs/ARCHITECTURE.md` documents the pipeline, layout and conventions.
- [Repo] New lint workflow: `bash -n`, shellcheck at warning severity (currently 0 findings), actionlint, plus checks that the mod sed patches still apply, every `boot.img` reports a kernel version, the vendor tuning is idempotent and the pipeline steps match.
- [Repo] The two vendor tweaks live in `scripts/features/rom/performance.sh` and run in the vendor step, so they are applied on every build and survive vendor image updates.
- [Repo] The TUI reads the device list and the base firmware from the repository (`LumiROM/Devices`, `base.conf`) instead of keeping its own copies, and its internals are documented.

# Download
[Download LumiROM 9.0.4](https://t.me/LumiROMs)
