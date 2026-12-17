# HoloDisc

[![License: Apache-2.0](https://img.shields.io/badge/License-Apache_2.0-0EA5E9?style=flat-square)](LICENSE)
[![Release](https://img.shields.io/github/v/release/blosmo/holodisc?style=flat-square&color=8B5CF6)](https://github.com/blosmo/holodisc/releases/latest)
[![macOS 14+ Universal (Apple Silicon & Intel)](https://img.shields.io/badge/macOS-14%2B%20Universal%20(Apple%20Silicon%20%26%20Intel)-111827?style=flat-square&logo=apple&logoColor=white)](https://github.com/blosmo/holodisc/releases/latest)
[![Windows 10/11 & Linux](https://img.shields.io/badge/Desktop-Windows%20%26%20Linux-0EA5E9?style=flat-square)](docs/ARCHITECTURE.md)
[![GitHub Stars](https://img.shields.io/github/stars/blosmo/holodisc?style=flat-square&color=F59E0B)](https://github.com/blosmo/holodisc/stargazers)
[![Local-First: Zero Telemetry](https://img.shields.io/badge/Local--First-Zero%20Telemetry-10B981?style=flat-square)](https://www.holodisc.app/privacy/)

**Burn real 3D rainbow holograms onto blank 25 GB Blu-ray discs (and 4.7 GB DVD-R discs)** on **macOS, Windows, and Linux** using an off-the-shelf USB optical writer.

Every bright pixel on a HoloDisc is a physical diffraction grating etched directly into the disc's spiral data track (`0.32 µm` ISO/IEC 30190 `1-7PP` on BD-R, or `0.74 µm` ECMA-267 `EFMPlus` on DVD-R), splitting white LED light into full-spectrum optical patterns and 3D stereo depth—no lasers or optical tables required.

Website: [holodisc.app](https://www.holodisc.app) · [Recommended Hardware Kit](https://www.holodisc.app/#hardware) · [Architecture](docs/ARCHITECTURE.md) · [Optical tests](docs/OPTICAL_TESTS.md) · [Linux Guide](docs/LINUX.md) · [Windows Guide](docs/WINDOWS.md) · [User guide](https://holodisc.mintlify.site)

<p align="center">
  <img src="apps/macos/docs/media/holodisc-studio.png" width="900" alt="HoloDisc macOS Metal Studio showing a real-time 3D Blu-ray hologram preview, layer stack, and optical inspector" />
</p>

---

## Choose a disc

Use single-layer 25 GB BD-R HTL for sharp 3D, 4.7 GB DVD-R or DVD+R for softer relief and 700 MB CD-R or blank CD-RW for flat line art. Avoid LTH, BD-RE and dual-layer discs. An M-DISC logo on the drive does not identify the blank.

[Find a Blu-ray calibration](https://www.holodisc.app/#calibration-directory). Match the full hub code before selecting a batch in Media Stock. For [the Archgon report](https://github.com/blosmo/holodisc/issues/5), only use Verbatim IMe with `MK-BX6A031 S-0824`. Other `VERBAT-IMe-000` batches can have different radii.

[Compare drive reports or share a result](https://www.holodisc.app/drives/). The [public data](docs/DRIVE_REPORTS.json) records individual tests. A successful write alone cannot confirm a visible image. To contribute, include the app version, OS, drive and firmware, enclosure, media ID, speed, write status and visible result. Remove personal details before posting. Maintainers check each public report against its source and leave missing fields null.

## Repository Layout

```text
holodisc/
├── core/
│   ├── optical/          # Shared TypeScript optical physics, spiral geometry, BD-R & DVD-R encoders, ISO-9660/Joliet writer
│   └── schema/           # Canonical .holodisc project schema shared across macOS, Windows, Linux, iOS, CLI, and MCP
├── cli/                  # Cross-platform Node.js CLI (`holodisc`)
├── apps/
│   ├── macos/            # Native macOS Studio (Swift 6, SwiftUI, Metal, IOKit SCSI, Live Activities, holodisc-mcp)
│   ├── desktop/          # Cross-platform Desktop Studio for Windows & Linux (Tauri v2, Rust Win32 SPTI & Linux SG_IO)
│   └── ios/              # Planned iOS companion sharing HoloDiscCore from apps/macos/
└── docs/                 # Multi-platform architecture, Linux/Windows guides, and optical physics docs
```

---

## Download

- **Intel and Apple silicon Macs:** The [universal Mac download](https://github.com/blosmo/holodisc/releases/latest/download/HoloDisc-macOS.dmg) works on both with macOS 14 or later.
  - On-device Depth Anything V2 (Core ML) needs Apple Silicon and macOS 15+. On Intel Macs, use cloud BYOK depth instead.
- **Windows & Linux:** Download `.msi` / `.exe` (Windows) and `.deb` / `.rpm` / `.AppImage` (Linux) builds from [GitHub Releases](https://github.com/blosmo/holodisc/releases).

---

## Update HoloDisc

After installing 2.2.6, finish the print queue and turn off **Auto** before updating. Click the download icon next to **Help** in the sidebar. HoloDisc verifies the update, checks for active burns, saves your work and restarts. Your system may ask for permission.

- **Mac** · Run HoloDisc from Applications.
- **Windows** · HoloDisc uses the installer that matches your current installation (MSI or EXE).
- **Linux** · Use a writable AppImage or the system package tools for DEB or RPM. Package updates require `pkexec` and either `apt-get` or `dnf`.

On Windows and Linux, if automatic installation is unavailable, open **Settings → About** to find the verified download. [Make an AppImage executable](docs/LINUX.md) before opening it.

You can check for updates manually or turn off daily checks in **Settings → About**. On Mac, you can also use **HoloDisc → Check for Updates…**.

## Print several discs

Add each design to the queue and keep working while it prints. Turn on **Auto** to start the next print when you insert a matching blank disc. You have **10 seconds** to cancel. Auto is off by default. Keep the queue visible and HoloDisc in focus for the countdown. Closing the app clears the queue.

## Build from Source

### macOS Studio (`apps/macos/`)

HoloDisc runs on macOS 14.0+ on Apple silicon and Intel Macs. For local development, use Xcode 26+ and Swift 6. Signed Apple silicon and universal releases need the macOS 27.3 SDK with ActivityKit. Release builds are Universal (`arm64` + `x86_64`). Debug builds use the native architecture.

```bash
cd apps/macos

# Build, sign, and launch HoloDisc.app
./script/build_and_run.sh

# Install Release build into /Applications/HoloDisc.app
./script/build_and_run.sh --install --release

# Build one architecture only (universal | arm64 | x86_64)
./script/build_and_run.sh --build-only --release --arch x86_64

# Run full E2E verification (hygiene checks, Swift tests, and GUI smoke test)
./script/e2e.sh
```

See [apps/macos/README.md](apps/macos/README.md) for architecture details, `.holodisc` project bundles, `holodisc-mcp`, and optional Bring-Your-Own-Key (BYOK) AI configuration.

### Desktop Studio for Windows & Linux (`apps/desktop/`)

Requires Node.js 22+ and Rust stable toolchain (WebKitGTK 4.1 on Linux; WebView2 on Windows):

```bash
cd apps/desktop
npm ci
npm run tauri dev
```

Build native packages (`deb`, `rpm`, `appimage` on Linux; `msi`, `nsis` on Windows) and run cross-platform Rust MMC-5 + transport tests:

```bash
cargo test --manifest-path src-tauri/Cargo.toml
npx tauri build
```

See [docs/LINUX.md](docs/LINUX.md) (including udev optical drive permissions), [docs/WINDOWS.md](docs/WINDOWS.md), [apps/desktop/README.md](apps/desktop/README.md), and [docs/DVD_VS_BLURAY.md](docs/DVD_VS_BLURAY.md).

### Core Optical Engine & CLI (`core/optical/`, `cli/`)

Requires Node.js 22+:

```bash
npm install
npm test
npm run typecheck
npm run holodisc -- --help
```

---

## Hardware You Need

**Recommended setup:** Browse the full [HoloDisc Hardware Kit](https://www.holodisc.app/#hardware) (USB Blu-ray writer, 25 GB HTL discs, 5000K point LED, acrylic stands, EVA storage binder, slim jewel cases, desk LED spotlight, and USB-C display turntable).

1. **USB Blu-ray or DVD writer.** We have seen a visible image with an LG `BP71N` and `CMCMAG BA5`. Drive model alone does not establish optical compatibility.
2. **25 GB single-layer BD-R HTL discs** for sharpest jet-black dark field and full 3D stereo depth (never LTH organic-dye, dual-layer BD-R DL, or BD-RE), or **4.7 GB DVD-R / DVD+R** for lower-cost contrast-modulated optical patterns
3. **Single-LED point light** (white penlight or phone LED — **never use lasers**)

### If a BD-R looks like a plain data disc

A completed write confirms that the drive accepted data. Even a matching
readback cannot confirm a visible image. Before you spend another blank,
check the image size and compare an existing ISO with a saved readback if
you have one. Use the original ISO where possible.

```sh
npm run holodisc -- diagnose --input image.iso --media-id "VERBAT IMe"
npm run holodisc -- diagnose --input image.iso --readback saved-disc.iso --media-id "CMCMAG/BA5/0"
```

The check reads regular files only. It samples up to 160 clusters of 64 KiB,
including the first and last. It reports the starting sector of each sampled
cluster that differs. The first cluster includes timestamps that can change
on re-export. Check any other differences before changing optical settings.
A 1,024-cluster BD-R image covers only about 0.15 mm near the hub.

- [Pioneer BDR-UD03 with CMCMAG BA5](https://github.com/blosmo/holodisc/issues/2)
  has a report of no visible image. The stock matches the BA5 preset. That
  does not verify the drive's optical response. See the [Linux guide](docs/LINUX.md).
- [Buffalo USB writer with VERBAT IMe](https://github.com/blosmo/holodisc/issues/3)
  has the same symptom. The enclosure name does not identify the internal
  drive or establish the cause. We have no measured preset for IMe. Do not
  assume the IMf or MKM settings apply.
- If the data checks pass and you want to test contrast, the following
  command creates a 2 GiB ISO with five broad rings. It does not write to a
  drive. The normal 64-cluster calibration image is too narrow for this test.

```sh
npm run holodisc -- calibrate --rings --out rings.iso
```

A physical test consumes one blank BD-R. Look for changes in brightness
between the five bands at radii of about 24–29 mm under a single LED.
The rings need no angular alignment. If they all look alike, stop before
another full burn. Shear adjusts the angle of visible features. It cannot
establish contrast. If the rings differ, check a spoke pattern for lean.
Record the app version, drive inquiry name, firmware, USB enclosure, media
ID, speed, preset, trim, readback result and a photo under the LED. Omit
serial numbers and personal files.

### Viewing & Lighting Guide

- **Eight-view Blu-ray stereo.** Hold the disc about 35 cm away and look straight at it. Put one small white LED about 55° to the left of your line of sight. Rotate the logo to the top of the disc. If edges look doubled, try moving the disc closer.
- **Two-view stereo.** Hold the disc about 35 cm away. Use one small white light about 40° to the left.
- **Sharper edges on flat logos.** In the eight-view Blu-ray preset, select the 3D model and choose **3D Depth → Focus front face**. This moves the model toward the disc surface and keeps its thickness. It can reduce colored edges. Repeat after changing the model’s rotation or depth, or moving the project between Mac and Windows or Linux.
- **Full-disc 360° turntable display:** Place a disc on a slow motorized USB-C turntable beneath a near-axis overhead pin LED. A small angle between the light and rotation axis lets the bright diffraction window sweep around the full 360° disc (planned dedicated 360° motorized display mode; binocular 3D stereo still peaks where tracks run horizontally at 12:00 and 6:00).

---

## How the Physics Works

1. **Track pitch & grating equation:** Blank BD-R tracks sit `0.32 µm` apart. Varying mark lengths encoded as `1-7PP` channel runs (`2T`–`8T`+) tunes the tangential period `Λ_t` along each track, steering escaping first-order wavelengths into calibrated rainbow hues across the CIE 1931 spectrum.
2. **Total internal reflection dark field:** High-frequency `2T`/`3T` carrier runs diffract light above the polycarbonate/air critical angle (`n = 1.62`), trapping stray reflections inside the disc cover so dark areas stay ink-black.
3. **3D binocular stereo parallax:** Azimuthal projection maps multi-view depth fields onto sectors around the spiral so your left and right eyes intercept slightly shifted parallax perspectives as you tilt the disc.

| Physical CIE 1931 Diffraction Simulation | `0.32 µm` BD-R Optical Bench |
| :---: | :---: |
| <img src="apps/macos/docs/media/holodisc-diffraction-preview.png" width="440" alt="Real-time 3D CIE 1931 diffraction simulation on a 25 GB Blu-ray disc" /> | <img src="apps/macos/docs/media/holodisc-optical-bench.png" width="440" alt="Interactive 0.32 um BD-R optical bench cross-section and 1-7PP grating solver" /> |

---

## License

Licensed under the **Apache License, Version 2.0** — see [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
