# HackiOS GSI on Poco X3 NFC (`surya`) — Handoff Notes & Fixes

## DSU Image Files
- **Original unmodified image:** `C:\Users\2012h\Downloads\HackiOS-GSI-iOS27.2-arm64.img.xz` (1,057,019,852 bytes)
- **Current patched/booted image (`fix4`):** `C:\Users\2012h\.gemini\antigravity\scratch\surya-android-kernel-research\hackios-surya-fix4.img.gz` (1,262,025,388 bytes)
- **Previous patched build (`fix1`):** `C:\Users\2012h\.gemini\antigravity\scratch\surya-android-kernel-research\hackios-surya-fix1.img.gz` (1,262,121,199 bytes)
- **Build script for `fix4`:** `C:\Users\2012h\.gemini\antigravity\scratch\surya-android-kernel-research\build_surya_fix4.sh`

## Device & Current State
- **Device:** Xiaomi Poco X3 NFC (`surya`, `M2007J20CG`, SM7150-AC, Adreno 618 / `FD618`, Linux 4.14.357-openela-Stormbreaker)
- **Host ROM:** PixelOS 17 (`CP2A.260605.016`)
- **DSU Guest:** HackiOS GSI (`CP4A.261205.010`, built with `fix4`) with iOS 27.2 (10.4 GB) already downloaded inside `userdata_gsi`.
- **Constraint:** Do not flash non-DSU partitions. Preserve `userdata_gsi.img.0000` (25,769,803,776 bytes) when updating `system_gsi.img.0000` (2,617,786,368 bytes).
- **DSU boot control (verified live on PixelOS):**
  - `/metadata/gsi/dsu/install_status` = `"0"` (bootable/active) or `"disabled"`
  - `/metadata/gsi/dsu/one_shot_boot` = `"1"` (single-boot `-s`)

## Verified Live Findings & Root Causes

### 1. Cameras (`darwin-camerad: the camera server lists 0 cameras`)
- `vendor.camera.provider` (`pid 1148`) and `cameraserver` (`pid 1559`) are running, CamX is alive, and Android camera properties are populated (`vendor.camera.boot_complete=true`, `vendor.camera.remapid=[0 1 21 22 25 61 100 101]`).
- **Root cause found in disassembly + live logcat:**
  - Running `/system/bin/darwin-camerad -l` triggers:
    - `W ACameraManager: operator(): Cannot get virtualdevice_native service`
    - `E CameraService: addListenerHelper: Failed to initialize service listener: Function not implemented (-38)`
  - `darwin-camerad` (`list_cameras` at `0x3dcc`) calls `ACameraManager_getCameraIdList@plt` (`libcamera2ndk.so` `0x4492c` -> `0x44618` -> `0x3e0cc`).
  - `cameraserver` `0x10efc8` calls helper `0x10fb08`, which at `0x10fef4` calls `IBinder::addFrozenStateChangeCallback` (`libbinder.so` `0x97050` -> `BpBinder::addFrozenStateChangeCallback` `0x63280` -> `0x637c4`).
  - Linux 4.14 lacks binder freeze notifications (`/dev/binderfs/features/` does not exist), so `addFrozenStateChangeCallback` returns `-ENOSYS` (`-38`).
  - `cameraserver` `0x10efd0: cbz w0, 0x10f118` branches to the error path (`0x10efd4..0x10f3ec`) and **never adds the listener** (`[x20, #0x2a8]`) or populates the caller's camera status list.
- **Additional `hal_camera_default` enforcing AVCs (`permissive=0` in `boot.log`):**
  - `('u:r:hal_camera_default:s0', 'u:object_r:default_prop:s0', 'file', 'read')`
  - `('u:r:hal_camera_default:s0', 'u:object_r:proc_stat:s0', 'file', 'read')`
- **Next fix (`fix5`):**
  - Patch `cameraserver` at `0x10efd0` (skip the `-38` failure branch so `0x10f118` still registers the listener) or return `0` in `0x10fb08` when `addFrozenStateChangeCallback` returns `-38` (`ENOSYS`).
  - Add SELinux `allow` rules for `hal_camera_default` on `default_prop` and `proc_stat`.
- **Note on `dumpsys media.camera`:** Fails with `FAILED_TRANSACTION` from `adb shell` (`u:r:su:s0`) due to `avc: denied { use } for scontext=u:r:cameraserver:s0 tcontext=u:r:su:s0 tclass=fd permissive=0`.

### 2. Flashlight (Torch)
- Working at the HAL/service level: `CameraService` logs `Torch for camera id 0 turned on/off for client PID 2006` (`darwin-sensord` driving `/sys/class/leds/led:torch_0/brightness` and `led:torch_1/brightness` up to 200).
- `darwin-camerad` / `cameracaptured` also routes `/dev/darwin-torch`. Re-verify from UI after camera listener fix.

### 3. GPU (Currently OpenGL ES 3.2 fallback, no Metal)
- `darwin-gpud` detects `FD618` (`0xa706010800`, 512 KB GMEM, UBWC mode 2 swizzle `0x6`), rejects it as `"not one Arcturus Engine drives"`, and falls back to OpenGL ES 3.2 (`no Metal`).
- `start.sh` does **not** export `DARWIN_GPU_ANY_CHIP=1`.
- `/data/local/tmp/darwin/vulkan-pipelines.next` exists (8.6 MB), but `/data/local/tmp/darwin/vulkan` flag is not present.
- **Next fix (`fix5`):** Build `hackios-surya-fix5.img.gz` with `cameraserver.patched2`, `gpud.fix10`, updated `start.gsi.sh` (`DARWIN_VULKAN_REGION_MB=512`), and `fix5_extra.cil` (+ `hal_audio_default` `default_prop` rule).
- **Latest GPU findings (2026-12-29):**
  - **Vulkan (`vulkan.adreno.so`):** Stable (**0 GPU faults** over 15+ min, boots cleanly to home screen). `gpud.fix10` raises the `0x2eae8` per-process cap from `256 MiB` (`0x10000000`) to `384 MiB` (`0x18000000`). Tradeoff: ~12–19 FPS steady (`96–135 ms` GPU wait) and moving pixel glitches on Metal elements.
  - **Direct KGSL:** Patching `root26-ios.apfs` (`FD618` `fd_dev_info` + magic registers in `TABLE_1`/`TABLE_2`) loaded cleanly (`CodeDirectory` 2515/2515 SHA-256 valid) and reached `15–16 FPS` briefly, but still hit `ctx 4` hangs (`0x00E59005` / `0x00E794C5`); restored original `root26-ios.apfs` (`5d32de62a2cf59556151619acf15efce`).
  - **Project Relish (`relish-gpu-main.zip`):** Inspected in `scratch/relish-gpu/`. Not drop-in for HackiOS GSI (uses `SweetAccelerator` / `relish-xnu-sm8150` + Mesa gallium `freedreno` a6xx). Key applicable lessons: deferred BO frees (prevents stale/wrong-pitch pixel blocks) and GMEM fb-fetch flushes (`patches/mesa/0021-0022`).
  - **Verbose logs:** `/data/local/tmp/darwin/verbose` re-enabled.

### 4. Bluetooth (Partially working — only 1 device found)
- `darwin-btd.dex` is purely a packet bridge between Darwin (`/dev/gsi-bt` -> `bluetoothd`) and Android HIDL `IBluetoothHci@1.0`.
- `console_latest.log` shows HCI initialized cleanly (`5a:19:ba:45:52:65`, `bt_quirks=0xff`, `0xfe37 -> 0x2041`, `0xfe29 -> 0x2042`, 700+ tx/rx packets, 0 dropped).
- Observed warning in `console_latest.log`:
  - `darwin: corebluetooth Preferences[180]: a barrier not done in 100 ms, gone on without it (bluetoothd does not answer)`
- Enforcing AVC (`permissive=0` in `boot.log`):
  - `('u:r:hal_bluetooth_default:s0', 'u:object_r:vendor_diag_device:s0', 'chr_file', 'read write')`
- **Next step:** Allow `hal_bluetooth_default` `read write` on `vendor_diag_device`, and inspect `bt_quirks` / `libdarwin-bluetool.dylib` + `bluetoothd` HCI scan filtering.

## Key Saved Files & Logs
- Local logs: `C:\Users\2012h\.gemini\antigravity\scratch\surya-android-kernel-research\live_logs\` (`console_latest.log`, `logcat_all.txt`, `boot.log`, `start.log`)
- Clean analysis outputs: `live_analysis.txt`, `dis_cam2_clean.txt`, `dis_cam3_clean.txt`, `dis_cam4_clean.txt`, `dis_cam5_clean.txt`
- Pulled library: `libcamera2ndk.so`
- WSL inspection dir: `/home/hristo/dbg_inspect/` (`cameraserver`, `darwin-camerad`, `darwin-gpud`, `darwin-btd.dex`, `darwin-sensord.dex`, `darwin-standin`, `darwin-launcher`, `start.sh`)
- Note: Use Python to write UTF-8 files directly when invoking `wsl`; PowerShell `>` redirection creates UTF-16LE files.
