# HackiOS GSI on Poco X3 NFC (`surya`) — Handoff Notes & Fixes

## DSU Image Files
- **Original unmodified image:** `C:\Users\2012h\Downloads\HackiOS-GSI-iOS27.2-arm64.img.xz` (1,057,019,852 bytes)
- **Current patched/booted image (`fix5`):** `C:\Users\2012h\.gemini\antigravity\scratch\surya-fix5-kit\hackios-surya-fix5.img.gz` (`1,259,872,757` B, `md5: 23926be7587fa7f1c7d364b0626b1a9a`, AVB pubkey sha1 `60dc88d0c686ee0c02592b96b8f25563379891ac`)
- **Build script for `fix5`:** `C:\Users\2012h\.gemini\antigravity\scratch\surya-fix5-kit\build_surya_fix5.sh`
- **Previous patched build (`fix4`):** `C:\Users\2012h\.gemini\antigravity\scratch\surya-android-kernel-research\hackios-surya-fix4.img.gz` (`1,262,025,388` B)
- **Previous patched build (`fix1`):** `C:\Users\2012h\.gemini\antigravity\scratch\surya-android-kernel-research\hackios-surya-fix1.img.gz` (`1,262,121,199` B)
- **Build script for `fix4`:** `C:\Users\2012h\.gemini\antigravity\scratch\surya-fix5-kit\build_surya_fix4.sh`

## Device & Current State
- **Device:** Xiaomi Poco X3 NFC (`surya`, `M2007J20CG`, SM7150-AC, Adreno 618 / `FD618`, Linux 4.14.357-openela-Stormbreaker)
- **Host ROM:** PixelOS 17 (`CP2A.260605.016`)
- **DSU Guest:** HackiOS GSI (`CP4A.261205.010`, **now running `fix5`**) with iOS 27.2 (10.4 GB) preserved intact in `userdata_gsi` (239/239 extents untouched).
- **DSU Update Gotcha (verified live):** PixelOS `/data` (`dm-45`) uses `default-key` metadata encryption while `gsid` creates `dm-linear` directly on `/dev/block/sda16` (`259:8`), bypassing `dm-45`. Writing `system_gsi.img.0000` through the filesystem encrypts blocks and invalidates `lp_metadata` (`invalid AVB footer`). Fix: update `/metadata/gsi/dsu/dsu/lp_metadata` with the new `FS_IOC_FIEMAP` extents for `system_gsi` (keeping all 239 `userdata_gsi` extents untouched) and stream the raw plaintext image directly to those exact `sda16` extents via `O_DIRECT`.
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

### 3. GPU (Hardware Metal LIVE in `fix5` — Arcturus Engine 2.0 on Adreno 618 Vulkan)
- **`fix5` baked & verified live on boot:** `gpud.fix10` (`2cca9e50b0a8666e7d6ceaeb2d971a4c`, 384 MiB cap), `start.sh` defaults to `DARWIN_GPU=vulkan` (`DARWIN_VULKAN_REGION_MB=512`, disable with `/data/local/tmp/darwin/novulkan`), `min_pwrlevel=0` / `default_pwrlevel=0` (**800 MHz** locked).
- **Live verified clients:** `backboardd`, `SpringBoard`, `iconservicesagent`, `cameracaptured`, `WidgetRenderer_Default`, `MercuryPosterExtension` all draw with `Adreno (TM) 618` (7504 KB pipeline cache). **0 GPU faults, 0 hangs, 0 `call 2 refused`, 0 `no room`.**
- **`fix5_extra.cil` active:** 0 `permissive=0` AVCs for `hal_camera`, `hal_bluetooth`, `surfaceflinger`, or `darwin`.
- **Cameras verified live:** `darwin-camerad: the camera server lists 8 cameras` (back=0, front=1 ran `1920x1440`, 82 frames).
- **PosterBoard:** Found `poster_collections=1` still present in `/data/local/tmp/darwin/bootargs` (logged `a hero poster asked of Mercury becomes the collections poster`). Removed `poster_collections=1` (left `metal_fps=passes`) for next restart.
- **`relish-ios27-build` (`NativeAdrenoMetal.bundle`) status:** Built on Intel macOS and pushed to repo (`24dd68f`), **not** inside DSU image because `kernel.gsi` only loads `DarwinMetal.bundle/ArcturusEngine` and speaks `gsi_kgsl` (no `SweetAccelerator` / `'NTNL'` tunnel ABI for `libvulkan_freedreno.dylib`).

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
