# HoloDisc for Windows

HoloDisc Desktop runs natively on Windows 10 and Windows 11 (`x64`) using **WebView2** and a direct **Win32 SCSI Pass-Through Interface (SPTI)** kernel transport (`CreateFileW(\\.\X:)` + `IOCTL_SCSI_PASS_THROUGH_DIRECT`), issuing raw MMC-5 CDBs directly to optical drives.

## Install

Download the `.msi` installer or `.exe` (NSIS) setup from [GitHub Releases](https://github.com/blosmo/holodisc/releases).

## Build from Source

Requires Windows 10/11 (x64), [Node.js 22+](https://nodejs.org/), Rust stable with MSVC Build Tools (`Desktop development with C++`), and WebView2 Runtime:

```powershell
cd apps\desktop
npm ci
cargo test --release --manifest-path src-tauri/Cargo.toml
npx tauri build --bundles msi,nsis
```

## Optical Drive Access Notes

Windows requires Administrator privileges (and no active Explorer burn wizard locking the drive) to open `\\.\X:` with `GENERIC_READ | GENERIC_WRITE` for raw `IOCTL_SCSI_PASS_THROUGH_DIRECT` transfers. USB optical bridges on `USBSTOR` automatically cap multi-cluster `WRITE(12)` transfers cleanly to 64 KiB when required.
