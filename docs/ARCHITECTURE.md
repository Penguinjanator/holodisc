# HoloDisc Multi-Platform Architecture

HoloDisc is organized around a shared optical encoding core and a portable `.holodisc` project package so macOS, Windows, Linux, CLI/MCP automation, and a planned iOS companion stay interoperable.

## Repository Layout

```text
holodisc/
├── core/
│   ├── optical/          # TypeScript optical physics, spiral geometry, BD-R (1-7PP) & DVD-R (EFMPlus) encoders, ISO-9660/Joliet writer
│   └── schema/           # Canonical .holodisc project.json JSON Schema (v1)
├── cli/                  # Cross-platform Node.js CLI (spectrum, calibrate, encode)
├── apps/
│   ├── macos/            # Native macOS Studio (Swift 6, SwiftUI, Metal, IOKit SCSI MMC-5, Live Activities, holodisc-mcp)
│   ├── desktop/          # Cross-platform Windows & Linux Studio (Tauri v2, WebGL2 preview, Rust MMC-5 SPTI & SG_IO burner)
│   │   ├── src/          # React + TypeScript studio UI
│   │   ├── src-tauri/    # Rust backend (`mmc.rs`, `burner.rs`, `iso_encoder.rs`, `project.rs`, `transport/{win32_spti,linux_sgio,mod}.rs`)
│   │   └── packaging/    # Linux udev rules (`70-holodisc-optical.rules`)
│   └── ios/              # Planned iOS companion (imports HoloDiscCore SwiftPM library from apps/macos/)
└── docs/                 # Architecture, Linux/Windows setup guides, and optical physics docs
```

## Shared Contracts

1. **`.holodisc` Project Bundle (`core/schema/holodisc-project.v1.schema.json`)**
   - Every platform reads and writes the same directory bundle (`project.json` + embedded binary mesh/artwork assets).
   - A project created on iOS, Windows, or Linux opens directly on macOS Studio (and vice versa) with identical layer geometry, disc format (`bdr25` or `dvdr47`), and optical presets.
2. **Optical Parity (`core/optical/` ↔ `apps/macos/Sources/HoloDiscCore/`)**
   - Physical constants, Archimedean spiral arc-length inversion, BD-R ISO/IEC 30190 1-7PP modulation, and DVD-R ECMA-267 EFMPlus modulation are kept in parity across the TypeScript core (used by CLI and Desktop) and Swift `HoloDiscCore` (used by macOS and future iOS).
3. **Direct SCSI MMC-5 Burning**
   - **macOS (`apps/macos/Sources/CSCSIBurner` + `OpticalBurner.swift`)**: `IOKit` `SCSITaskUserClient` exclusive authoring transport.
   - **Windows (`apps/desktop/src-tauri/src/transport/win32_spti.rs`)**: Win32 `DeviceIoControl` with `IOCTL_SCSI_PASS_THROUGH_DIRECT` (SPTI).
   - **Linux (`apps/desktop/src-tauri/src/transport/linux_sgio.rs`)**: Linux kernel `SG_IO` (`ioctl(fd, SG_IO)`) on `/dev/srN` / `/dev/sgN` with sysfs type-5 optical discovery and `max_sectors_kb` batch capping.
   - All three desktop transports issue the exact same MMC-5 CDB sequence (`TEST UNIT READY`, `GET CONFIGURATION`, `READ DISC INFORMATION`, `READ TRACK INFORMATION`, `SET STREAMING`, `SEND OPC`, `WRITE(12)`/`WRITE(10)`, `SYNCHRONIZE CACHE`, `CLOSE TRACK/SESSION`).
4. **Future iOS Companion (`apps/ios/`)**
   - `HoloDiscCore` is structured as a standalone SwiftPM library inside `apps/macos/Package.swift` with hardware-specific IOKit SCSI code isolated behind `CSCSIBurner` so an iOS target can directly import `HoloDiscCore` for on-device 3D capture, photo-to-depth preview, and AirDrop/iCloud handoff of `.holodisc` packages to a desktop burner.
