# HANDOFF — HackiOS GSI on Poco X3 NFC (surya) → Gemini Antigravity

_Last updated: 2026-12-29 (from OpenCode session)_

> **User update (2026-12-29):** The user **deleted the repo to make a fresh start — NO FORKING**. Do not reuse/recreate a fork or point work at a forked repo; start fresh (from upstream/original, without forking). Any repo paths listed below may no longer exist.

## Objective
- Make **HackiOS GSI** (iOS 27.2 on XNU as a Linux process) render **stably and smoothly** on Poco X3 NFC (`surya`, SM7150, Adreno 618/FD618, PixelOS 17 host, kernel `4.14.357-openela-Stormbreaker`) via Android DSU.
- Persist all fixes into a **fix5** DSU system image. **DO NOT** flash PixelOS/host partitions; **DO NOT** touch `userdata_gsi.img.0000` (25,769,803,776 B). Only replace `system_gsi.img.0000` (target 2,617,786,368 B).
- User also wants: verbose diagnostics actually visible in iOS, Sileo installed once booted, wallpaper visible, cellular working, and the phone to "feel smooth as butter".
- Do not call it done until GPU is **stable for 10+ min** (zero hangs/faults/drops, smooth UI), not just briefly working.

## Device / Access
- adb: `C:\Users\2012h\Downloads\platform-tools-latest-windows\platform-tools\adb.exe`, serial `f1dda061`.
- GSI is **currently booted** (home screen); adb shell is root `uid=0`, SELinux context `u:r:su:s0`, SELinux Enforcing (`typepermissive darwin` only). `/system` mounted rw.
- GSI has **no Android `window` service**: `dumpsys window` → "Can't find service: window", `screencap` produces 0-byte output/hangs.
- Host PixelOS Magisk root via `su -c` (`u:r:magisk:s0`); `adb root` unavailable. Host Google Camera was disabled earlier (`pm disable-user --user 0 com.google.android.GoogleCamera`); re-enable with `pm enable`.
- Installing DSU image: host Magisk `su` + `/system/bin/gsi_tool` reading `gzip -dc` raw stream (VerificationActivity can't read `/sdcard` or `/data/local/tmp` — system_app SELinux EACCES).

## Live State on Device (all applied, NOT yet baked into fix5)
- `/system/bin/darwin-gpud` = **gpud.fix7** (md5 `a176de2135d5cf4e3d34381d1b89aada`); fix4 original backed up at `/data/local/tmp/darwin-gpud.fix4`.
- `/system/darwin/start.sh` = verbose block + `DARWIN_GPU_ANY_CHIP=1` for non-Vulkan (md5 `194f69958200645db4744e6f7a3cb4b1`).
- `/system/bin/cameraserver` = **cameraserver.patched2** (md5 `fafaa3e460835e0db45d7bf0e2ab23c7`); fix4 original at `/data/local/tmp/cameraserver.fix4` (also local `cameraserver.current`, md5 `3c4257bfb912e8116215c759882f5faf`).
- Extra CIL appended to `/system/etc/selinux/plat_sepolicy.cil` (backup `/data/local/tmp/plat_sepolicy.cil.fix4`; local `fix5_extra.cil`, md5 `0e4ef8b995b7376a4ab1aeaaa95f834f`). Validated: `secilc -N` RC=0 (1,346,958 B output); without `-N` fails on pre-existing neverallow violations. Rules add: surfaceflinger/darwin unix_stream_socket, hal_camera default_prop+proc_stat, hal_bluetooth vendor_diag_device, darwin gpu_device/vendor_sysfs_kgsl. **NOT ACTIVE YET — requires reboot.**
- `/data/local/tmp/darwin/` contains: `dump_ib.sh` (working), `monitor_gpu.sh`, `console.log`, `fault_ctx_lines.txt`, `ib_0_7098A0000.bin`, `ib_1_708490000.bin`, `ib_2_7098A0000.bin`, `/data/local/tmp/darwin/verbose` marker.
- Darwin relaunched with: `DARWIN_GPU=arcturus DARWIN_GPU_ANY_CHIP=1 ARCTURUS_ENGINE_PHASES=1 ARCTURUS_ENGINE_KEEP_SCRATCH=1 ARCTURUS_ENGINE_LISTING=1 ARCTURUS_ENGINE_NO_EARLY_DCE=1 DARWIN_WIFI_NETWORK=1`.
- Fresh iOS 27.2 (24B119) on DSU userdata: `identity.idnt` 6260 B, `system.apfs` 13,249,830,912 B, `var.apfs` 10,580,131,840 B. `/data` 24G total, 23G used, **0.9G free (96%)**. Memory: 5,332/5,540 MB used, 208 MB free, load ~8.6, 141 `darwin-stub` processes.

## GPU Bug — Evidence & Root Cause Progress
- **Crash reproduced live** ~934–956 s uptime on `darwin-gpud` pid 18448: 100+ `GPU PAGE FAULT`s, `gpu fault ctx 4 ctx_type GL ... status 00E51005 / 00E794C5 / 00C51005`, `kgsl: submission 0: Resource deadlock would occur: the context is gone` (~89×), `GPU hang detected`. fix7 hang-threshold patch works (`arcturus-hangs` marker NOT created), but GPU still faults.
- Example fault lines (newest generation, repeating every ~0.74 s):
  - `gpu fault ctx 4 ctx_type GL ts 1 status 00E794C5 rb 0108/0108 ib1 00000007098A0000/0378 ib2 00000007040F4000/0431`
  - `... ib1 0000000708490000/0378 ib2 00000007040F4000/0431`
  - `... status 00E51005 rb 0108/0108 ib1 0000000500030CA0/0000 ib2 0000000707A66000/0000` (ib1 is a raw data pointer, len 0)
  - `... ts 3 status 00E794C5 rb 020a/020a ib1 0000000702BD0000/036c ib2 00000007212D2000/0497`
- Recurring ib1 bases: `0x7098A0000`, `0x708490000`, `0x7040A0000`, `0x70B670000`, `0x702EC0000`, `0x719C30000`, `0x702BD0000`, lengths `0x378` or `0x36c` (0x149e / 0x3190 / 0x37c see older).
- **Fault mechanism:** recreated GL context (`ctx 4`) faults on its **first submission** (`ts 1`) after `EDEADLK`; gpud destroys context via `ioctl 0x4004_0914` (DRAWCTXT_DESTROY) and doesn't restore missing setup.
- **Known gpud patches (binary, fix7 image):**
  - fix6 removed `0x4b01` map `-34`.
  - fix6 window init at vaddr `0x29fa0` (file off `0x29fa0`? verify) `mov x8,#0x100000000` → `mov x8,#0x700000000`.
  - fix7 hang threshold `3` → `4095` at file off `0x2918c`.
  - gpud create ioctl (`0x946`) call sites: `0x27a68 / 0x27aa8 / 0x28760 / 0x28c50 / 0x294c8`; destroy/recreate `0x27844 / 0x297c4`; dead-context handler `0x290b8`; submit `0x29508`.
  - **Candidate UNVERIFIED patch:** skip-destroy at vaddr `0x297bc` (file off `0x287bc`) — not deployed.
- **IB capture breakthrough:** `/proc/<pid>/mem` reads fail EIO even root (only permissive ptrace AVC). But **`/proc/<pid>/map_files/<range>` works**. Arena is 16 KB pages from `0x700000000` in `/memfd:darwin-ram (deleted)`, e.g. `7098a0000-7098a4000 rw-s off=6a110000`. Read with `dd if=/proc/$PID/map_files/$range bs=4096 skip=$((0xoff/4096)) count=...`, slicing at page offset.
- Working capture script `dump_ib.sh` parses last 3 `gpu fault ctx` lines, collects overlapping VMA bytes into `/data/local/tmp/darwin/ib_<n>_<ibhex>.bin` (+ `ib_capture.txt`). Caveat: x86 shell 64-bit signed compare overflow causes extra `FAILED` lines for guard VMAs — harmless. First saved dumps: `ib_0_7098A0000.bin` and `ib_1_708490000.bin` (3568 B each, 3552 expected), local `C:\Users\2012h\AppData\Local\Temp\opencode\ibdump\`.
- **A6XX packet decoding started:** `ib_0` begins `703e8003 40080980 04a80000 00000007 70108000 70e30001 ...` then long series of type-4 reg writes `40xxxxxx <value>`, type-7 `70xxxxxx` / `48xxxxxx` packets. Not yet interpreted. Next: decode PM4 type-4/type-7 stream, identify state (VFD/TP/UCHE, GMEM/stream buffers) referencing faulting low addresses (`0x9A00`, `0x18E00`, `0x2E0C0`, `0x15A00`, `0x2DAC0`), correlate with recreated-context setup.
- **Arcturus/KGSL works:** ArcturusEngine 2.0, `chip 0x6030500`, feature profile 1 (Apple1/Apple2/Common1), `metal_luma_boost=1 draws it`, deferred command buffers, max 64 CBs, single ring/priority 4. `cameracaptured` logs present; camera only rejects `VarianceSharpening_kernel_5x5` compute pipeline.

## Other Reported Problems (still OPEN)
- **Severe lag / not smooth** (fps logs ~57 fps for a few frames only; load ~8.6; 141 darwin-stub procs; only 208 MB RAM free; /data 96% full). No performance tuning applied yet.
- **Wallpaper missing** (console: `GradientPosterEx[265]`, `mobileactivationd[258] ends by signal 6`, `backboardd[37] thread 375 caught burning CPU (>50% over 180s)`, `lsd[60] denied attempt to escape CPU monitor` spam).
- **Cellular not working** — status unknown; research subagent (`ses_d41631f3bffe58WFtsuN9oivou`) failed with "Free usage limit reached", so **cellular/modem/QMI/MHI/CommCenter research was NOT completed**. Needs manual research in `/home/hristo/hakios-surya`.
- **Verbose env not reaching iOS processes:** `stub /proc/<pid>/environ` is empty; no `phase:` lines in `console.log` despite `ARCTURUS_ENGINE_*`/`DARWIN_GPU_ANY_CHIP=1` in launcher & gpud. `ArcturusEngine[...]` lines are present (20 lines), just no `phase:` verbose. Need to find how start.sh env is (or isn't) forwarded to child iOS processes.
- **Sileo not verified:** supported in source (`/home/hristo/hakios-surya`: `tools/mk-jb.sh`, `userland/rc.jobs.sileo`, `userland/build.sh`, `userland/src/init.c`, `userland/src/inject_app.c`, `xnu/hakios.patch`, `tools/jb-preinstall.py`); `/jb` lives in boot volume; `sysimage/rootfs/var/jb` is empty locally. Current image's `/jb` status unknown. `mk-jb.sh` downloads `org.coolstar.sileo_2.5.1_iphoneos-arm64.deb`.

## Recommended Next Steps
1. Decode captured IBs offline (Python 3.14 at `C:\Users\2012h\AppData\Local\Programs\Python\Python314\python.exe`) → find bad GMEM/stream addresses → correlate with gpud context-recreate flow; test candidate skip-destroy patch (`0x297bc`) or implement context restore.
2. Capture more fault variants if needed (`sh /data/local/tmp/darwin/dump_ib.sh`; pull `ib_*.bin`).
3. **Reboot GSI** to activate appended CIL (camera HAL/Bluetooth AVC denials remain until then), clear dead GPU context, then run `/data/local/tmp/darwin/monitor_gpu.sh` and re-test stability for 10+ min. Note: reboot needed for CIL; verify it doesn't wipe live `/system` changes (they're in overlay? confirm persistence — they must be baked into fix5).
4. Investigate verbose env plumbing; check `/jb`/Sileo presence; research cellular + wallpaper in source; apply safe perf mitigations (memory pressure, CPU governor, background procs).
5. Build **fix5** from `build_surya_fix4.sh` including `cameraserver.patched2`, new `start.sh`, final `gpud.fix7`+, and `fix5_extra.cil`; install via host Magisk `su` + `gsi_tool`; re-test.

## Key Files
| Path | What |
|---|---|
| `C:\Users\2012h\.gemini\antigravity\scratch\surya-android-kernel-research\build_surya_fix4.sh` | Base build script for fix5 |
| `...\surya-android-kernel-research\cameraserver.patched2` | Patched camera binary |
| `...\surya-android-kernel-research\hackios-surya-fix4.img.gz` | Intact fix4 image (1,262,025,388 B, md5 `193dece1747f722f2159f87ef6d9b8ef`); no copy on phone (no space) |
| `...\surya-android-kernel-research\HANDOFF_NOTES.md` | Earlier investigation notes |
| `C:\Users\2012h\AppData\Local\Temp\opencode\gpud.fix7` | Fixed gpud (also `/home/hristo/gsi_work/gpud.fix7`) |
| `...\Temp\opencode\start.gsi.sh` | Verbose/ANY_CHIP start script |
| `...\Temp\opencode\fix5_extra.cil` | Extra CIL to bake into fix5 |
| `...\Temp\opencode\dump_ib.sh` | Working map_files IB capture script (pushed to `/data/local/tmp/darwin/`) |
| `...\Temp\opencode\monitor_gpu.sh` | On device at `/data/local/tmp/darwin/monitor_gpu.sh`, not yet run |
| `...\Temp\opencode\cameraserver.current` | Original fix4 cameraserver |
| `...\Temp\opencode\ibdump\` | Pulled IB dumps + `fault_ctx_lines.txt` |
| `/home/hristo/hakios-surya` (WSL) | HackiOS source tree (jb/Sileo, cellular, perf research) |
| `/data/local/tmp/darwin/console.log` (device) | Live iOS/GPUD log |
| `/data/local/tmp/darwin/` (device) | scripts, backups, IB captures, `verbose` marker |

## Dead Ends / Cautions
- No reims-vgpu/Vulkan gpud binary or source exists locally; GLES fallback breaks Metal/camera.
- gpud source absent for this GSI → binary analysis/patching only.
- `/proc/<pid>/mem` unusable (EIO) → use `map_files`.
- `dumpsys window`/`screencap` don't work on GSI (no window service) → use `console.log`/logs for UI verification.
- VerificationActivity can't read app storage → install DSU via host Magisk `su` + `gsi_tool` streaming `gzip -dc`.
- Appending CIL requires reboot to take effect.
- Avoid filling `/data` further (0.9 GB free).
