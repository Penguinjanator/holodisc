# HoloDisc for Linux

HoloDisc Desktop runs natively on Linux (`x86_64` and `aarch64`) using **WebKitGTK 4.1** and a direct **Linux SCSI Generic (`SG_IO`)** kernel transport (`ioctl(fd, SG_IO)`), issuing raw MMC-5 CDBs straight to `/dev/srN` (or `/dev/sgN`) without external `xorriso` or `cdrskin` binaries.

## Install

Download `.deb` (Debian/Ubuntu), `.rpm` (Fedora/RHEL/openSUSE), or `.AppImage` from [GitHub Releases](https://github.com/blosmo/holodisc/releases). `.deb` and `.rpm` packages ship FreeDesktop AppStream metadata at `/usr/share/metainfo/org.holodisc.studio.metainfo.xml` alongside the desktop entry.

## Native Linux UI & Workflow Parity

HoloDisc Desktop keeps full 3-column Studio workflow parity with macOS and Windows (sidebar layers, optical diffraction stage, inspector, templates, and burn laser chamber) while adapting controls on Linux to the **GNOME HIG / Libadwaita Dark (`Adwaita`)** design language:

- **`Adwaita Sans` typography & control sizing:** Uses 34 px standard buttons and selects, circular dialog close buttons, matte Adwaita header/dock surfaces (`.osd`), and `#3584e4` / `#78aeed` accent states while preserving the obsidian `#050507` optical stage.
- **Native desktop patterns:** `AdwPreferencesGroup`-style boxed settings lists, pill `GtkSwitch` toggles, compositor-safe opaque popovers/backdrops for WebKitGTK smoothness, and standard shortcuts (`Ctrl+,` for Settings, `Ctrl+B` for Burn Disc, `Escape` to close modals, `Space` to play or pause the turntable in Design and Files, or Auto-Rock in Motion).

## Optical Drive Permissions (`udev`)

`.deb` and `.rpm` packages automatically install `/usr/lib/udev/rules.d/70-holodisc-optical.rules`, granting logged-in desktop users (`uaccess`) and `cdrom` group members read/write access (`0660`) to optical writers.

If you run the `.AppImage` or build from source:

```bash
cd apps/desktop
./packaging/linux/install-udev-rules.sh
```

Or manually add your user to the group that owns optical drives. Run only the line for your distro:

```bash
# Debian, Ubuntu, Fedora, openSUSE
sudo usermod -aG cdrom "$USER"
# Arch Linux and Arch-based distros (no cdrom group; optical drives belong to the optical group)
sudo usermod -aG optical "$USER"
# Then log out and back in, or replug your USB Blu-ray drive
```

If a previously burned disc is auto-mounted and returns `Device or resource busy`, unmount it before starting a burn:

```bash
udisksctl unmount -b /dev/sr0
```

## Build from Source

Install system packages (Debian/Ubuntu example):

```bash
sudo apt-get update && sudo apt-get install -y \
  libwebkit2gtk-4.1-dev libayatana-appindicator3-dev librsvg2-dev \
  libxdo-dev libudev-dev build-essential file \
  patchelf libgtk-3-dev libssl-dev libfuse2
```

Fedora example:

```bash
sudo dnf install -y webkit2gtk4.1-devel openssl-devel gtk3-devel \
  libappindicator-gtk3-devel librsvg2-devel patchelf gcc file
```

Then build and test:

```bash
cd apps/desktop
npm ci
cargo test --release --manifest-path src-tauri/Cargo.toml
npx tauri build --bundles deb,rpm,appimage
```

## CLI Alternative (`xorriso` / `cdrskin`)

Write the exported ISO as the disc image in one session starting at sector
zero. Do not put it inside a new filesystem. The image already contains the
optical data. The native burner also checks the disc profile, blank state,
starting address and spare areas. Confirm those conditions before using an
external writer. The [cdrskin manual](https://manpages.debian.org/testing/cdrskin/cdrskin.1.en.html)
says the drive can ignore `stream_recording=on`. The flag alone does not
confirm the physical layout.

For CMC BA5 stock, select the preset explicitly. Use a measured shear value
only if a visible test pattern leans. The example creates an ISO first.
The second command writes a physical disc.

```bash
npm run holodisc -- encode --model star --stock cmcmagBA5 --full-disc --out holodisc.iso
cdrskin -v dev=/dev/sr0 stream_recording=on -dao holodisc.iso
```

For a blank-looking burn, start with the [offline checks](../README.md#if-a-bd-r-looks-like-a-plain-data-disc).
