# HackiOS for Poco X3 NFC (Surya)

> **Experimental project — use at your own risk.**
>
> This project has successfully reached the HackiOS home screen on the Poco X3 NFC (`surya`), but it remains unfinished and unstable. Features, startup behavior, and the device state may change with every build.

## Project Overview

HackiOS runs an iOS 27.2 userspace on a Poco X3 NFC through Android DSU (Dynamic System Updates). The Android host and userdata are preserved while HackiOS is launched in a separate GSI environment.

The project aims to provide:

- An iOS 27.2 HackiOS userspace on Surya
- Surya-specific kernel and GPU fixes
- A running SpringBoard and home screen
- Wi-Fi support
- RAM-only `/private/var` storage
- Preservation of the Android PixelOS host and userdata

## Current Status

This is an early, experimental port. A build has booted and reached the home screen, but the implementation is not complete and it is not suitable as a daily driver.

### Confirmed / Mostly Working

- HackiOS boots through the Darwin/launchd runtime
- The system reaches SpringBoard and the home screen
- The window server and PosterBoard can initialize
- Wi-Fi has been detected and configured
- Surya kernel scanout fixes have improved framebuffer handling
- The Adreno 618 GPU has been initialized by Gpu Engine
- RAM-only `/private/var` storage is supported
- Android PixelOS/host userdata is preserved by the normal DSU flow

### In Development / Not Reliable

- Pixel settings and system configuration
- Smooth, sustained homescreen rendering
- Home-screen wallpaper and poster stability
- GPU rendering after long uptime
- Cellular data and voice
- Bluetooth
- Camera and Portrait processing
- Sileo and persistent jailbreak package state
- Account and activation services
- Memory pressure, crash loops, and process cleanup

Do not assume that a successful boot or homescreen display means the build is stable.

## How It Works

### Android DSU

The HackiOS GSI is installed through Dynamic System Updates rather than written directly over the normal Android system partitions.

The normal flow is:

1. Boot a rooted Android host system.
2. Place the GSI image in `/data/local/tmp`.
3. Use the root `gsi_tool` DSU installer.
4. Keep Android userdata on the existing userdata partition.
5. Reboot into the DSU session.

Only the GSI system image should be replaced. PixelOS and the normal Android userdata partition must not be flashed separately.

### Surya Runtime

The booted system uses the Surya kernel and HackiOS launcher to start the iOS userspace. It loads components such as:

- `darwin-launcher`
- `darwin-gpud`
- `darwin-wifid`
- `darwin-modemd`
- `root26-ios.apfs`
- XNU launchd
- SpringBoard
- backboardd
- PosterBoard

### GPU and Display

HackiOS uses a Vulkan/Gpu Engine bridge for the Adreno 618 display and rendering pipeline. Surya-specific kernel changes are required for compatible framebuffer/scanout geometry.

The current kernel fix adjusts the scanout sizing used by the 828×1840 framebuffer. A build should not be considered smooth or complete until the homescreen remains responsive and GPU faults or hangs remain at zero during sustained testing.

### RAM-Only Private Storage

The iOS `/private/var` volume is kept in memory through:

```text
/data/local/tmp/darwin/var-in-memory
```

This prevents iOS private data from permanently replacing Android userdata. The tradeoff is that private iOS state resets between boots.

## Requirements

- Poco X3 NFC (`surya`)
- Unlocked bootloader
- Rooted Android host
- Working Magisk `su`
- `gsi_tool`
- Android DSU support
- Working USB debugging
- A backup of important Android data
- Enough internal storage for the GSI image

## Installation

The image name may change as builds are updated. The following example is the normal root DSU installation flow:

```sh
gzip -dc /data/local/tmp/hackios-surya-fix7.img.gz |
  /system/bin/gsi_tool install \
  --gsi-size 2617786368 \
  --userdata-size 25769803776
```

Do not add `--wipe`, and do not use raw partition-writing commands to flash the GSI or userdata partition.

## Preserving the Host and Userdata

This project requires separate handling for the GSI, Android userdata, and PixelOS host:

- GSI system image: replace with the HackiOS GSI
- Android userdata: preserve the existing userdata partition
- PixelOS/host: do not erase or overwrite
- iOS `/private/var`: keep RAM-only

Before installing, back up important files independently. DSU failures or incorrect raw flash commands can still damage the device or installation state.

## Known Issues

- Homescreen rendering may be incomplete or freeze despite a successful boot
- Some pixel settings, visual elements, or UI layers may appear incorrect
- PosterBoard and wallpaper creation may fail or remain idle
- Camera and Portrait-processing daemons may crash repeatedly
- Account and activation daemons may crash
- Cellular support is incomplete
- Memory pressure can become severe
- Some widgets and background services consume large amounts of memory
- Bluetooth may report no valid MAC address or no available Bluetooth hardware
- Sileo is not persistent when `/private/var` is RAM-only

## Diagnostics

Useful live logs are stored under:

```text
/data/local/tmp/darwin/
```

Important files include:

- `console.log`
- `start.log`
- `bootargs`
- `kernel.scanfix`
- `var-in-memory`

Check whether the runtime is alive:

```sh
adb shell "ps -A | grep -E 'darwin-launcher|SpringBoard|backboardd|PosterBoard|wifid|cameracaptured'"
```

Check memory:

```sh
adb shell free -m
```

Check scanout activity:

```sh
adb shell grep -aE 'MiniIOMobileFramebuffer: (flipping|swap|the last swap)' /data/local/tmp/darwin/console.log | tail -30
```

Check GPU faults:

```sh
adb shell dmesg | grep -iE 'gpu fault|gpu hang|GPU PAGE FAULT'
```

Check crash loops:

```sh
adb shell grep -aE 'crash .*signal|ends by signal' /data/local/tmp/darwin/console.log | tail -30
```

## Testing Target

A build is not considered stable unless:

- The launcher and window server remain alive
- SpringBoard, PosterBoard, and backboardd remain responsive
- The homescreen remains visible and usable
- GPU faults and hangs stay at zero
- Memory pressure does not trigger repeated process kills
- Crash-loop counts stop growing
- The system survives at least 10 minutes of active use

## Repository Files

Typical project artifacts may include:

- GSI build scripts
- Kernel scanout patches
- Root26/HackiOS injection configuration
- GPU engine binaries
- Screen capture tools
- DSU installation scripts
- Diagnostic scripts
- README documentation

Keep build artifacts, original images, logs, and checksums separate so a failed experiment can be compared with the previous working build.

## Credits and Support

This project is maintained as an experimental Surya/HackiOS port.

- Device: **Poco X3 NFC (surya)**
- For bugs or unexpected behavior, please open a GitHub issue and include relevant logs, device state, and build details.

## Disclaimer

This project is supplied without a guarantee of compatibility or safety. It may:

- Reboot unexpectedly
- Stop cellular or Wi-Fi connectivity
- Lose RAM-only iOS data
- Increase storage wear or heat
- Cause software corruption
- Interfere with Android services
- Become unable to boot

Only test this on a device and userdata set that you are prepared to recover or replace.
