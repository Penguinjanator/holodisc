# HoloDisc Desktop Studio (Windows & Linux)

Cross-platform desktop studio for **Windows (10/11)** and **Linux (x86_64 / arm64)**, built with **Tauri v2**, native **Rust MMC-5 SCSI** burners (`Win32 SPTI` on Windows, `SG_IO` on Linux), and the shared HoloDisc TypeScript optical encoder.

## Platform Transports

- **Windows (`src/transport/win32_spti.rs`)**: Direct `CreateFileW(\\.\X:)` + `DeviceIoControl(IOCTL_SCSI_PASS_THROUGH_DIRECT)` (`Win32 SPTI`).
- **Linux (`src/transport/linux_sgio.rs`)**: Direct `ioctl(fd, SG_IO, &sg_io_hdr)` on `/dev/srN` (auto-discovered via `/sys/class/block/sr*` SCSI type `5`) or `/dev/sgN`, with `O_EXCL` locking during active burns and sysfs `max_sectors_kb` batch capping.

Both platforms share:
- **BD-R 25 GB (`0x0041`) + DVD-R / DVD+R 4.7 GB (`0x0011` / `0x001B`)**: Unformatted BD-R (defect management disabled), `WRITE(12)` streaming (`0x80`) with automatic `WRITE(10)` fallback, ECMA-267 scrambler inversion, hybrid ISO-9660 + Joliet mixtape packing, and 64 KiB adapter fallback at LBA 0.
- **Portable `.holodisc` bundles**: Opens and saves projects matching `core/schema/holodisc-project.v1.schema.json`, compatible with HoloDisc for macOS.
- **Virtual Dry-Run Burner**: Deterministic `virtual://bdr` and `virtual://dvdr` responders for end-to-end verification without blank media.
- **Platform-native Linux UI (`GNOME HIG / Libadwaita Dark`)**: Automatically applies `Adwaita Sans` typography, `GtkSwitch` rows, `AdwPreferencesGroup` boxed settings, `.osd` canvas dock styling, AppStream metainfo (`org.holodisc.studio.metainfo.xml`), and `Ctrl+,` / `Ctrl+B` / `Escape` shortcuts on Linux while preserving identical workflow and macOS/Windows parity.

## Prerequisites

### Linux (Debian / Ubuntu / Fedora / Arch)

1. Node.js 22+ and Rust stable toolchain
2. WebKitGTK 4.1 + GTK 3 build dependencies (Ubuntu/Debian example):

```bash
sudo apt-get update && sudo apt-get install -y \
  libwebkit2gtk-4.1-dev libayatana-appindicator3-dev librsvg2-dev \
  libxdo-dev libudev-dev build-essential file \
  patchelf libgtk-3-dev libssl-dev libfuse2
```

3. USB optical drive permissions without `sudo`:
   - `.deb` / `.rpm` packages install `/usr/lib/udev/rules.d/70-holodisc-optical.rules` automatically. The rule gives optical writers (`/dev/sr*` and SCSI generic `/dev/sg*` type 5) `GROUP="cdrom"`, `MODE="0660"`, and the `uaccess` tag for the logged-in desktop user.
   - The rule number stays below 71 on purpose: systemd's `71-seat.rules` and `73-seat-late.rules` only grant access to devices that already carry the `uaccess` tag. The old `99-holodisc-optical.rules` name added the tag too late.
   - For `.AppImage` or source builds, run `./packaging/linux/install-udev-rules.sh` once. It installs `/etc/udev/rules.d/70-holodisc-optical.rules`, removes a stale `/etc/udev/rules.d/99-holodisc-optical.rules`, creates the `cdrom` group if it is missing, adds you to it, and reloads udev. Then re-plug the drive, or log out and back in. As a manual fallback, run `sudo usermod -aG cdrom "$USER"`. Arch Linux and Arch-based distros have no `cdrom` group, so run `sudo usermod -aG optical "$USER"` there instead.

### Windows (10 / 11 x64)

1. Node.js 22+
2. Rust stable toolchain with MSVC Build Tools (`Desktop development with C++`)
3. Microsoft Edge WebView2 Runtime (pre-installed on Windows 11)

## Develop & Build

```bash
cd apps/desktop   # or apps/holodisc/desktop in the monorepo
npm ci
npm run tauri dev
```

Build native packages:

```bash
# Linux (.deb, .rpm, .AppImage)
npx tauri build --bundles deb,rpm,appimage

# Windows (.msi, NSIS .exe)
npx tauri build --bundles msi,nsis
```

Run Rust MMC-5 CDB, `SG_IO` / SPTI transport, and virtual burner tests (runs on Linux, Windows, and macOS):

```bash
cargo test --manifest-path src-tauri/Cargo.toml
```
