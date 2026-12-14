# HoloDisc for Linux

HoloDisc Desktop runs natively on Linux (`x86_64` and `aarch64`) using **WebKitGTK 4.1** and a direct **Linux SCSI Generic (`SG_IO`)** kernel transport (`ioctl(fd, SG_IO)`), issuing raw MMC-5 CDBs straight to `/dev/srN` (or `/dev/sgN`) without external `xorriso` or `cdrskin` binaries.

## Install

The [Linux downloads](https://github.com/blosmo/holodisc/releases) are for 64-bit Intel and AMD computers. On Debian or Ubuntu, choose the DEB. On Fedora, RHEL or openSUSE, choose the RPM. Both install the drive rules and a desktop entry. On other distributions, try the AppImage.

### Open the AppImage

1. Download the AppImage and open its **Properties** in your file manager.
2. In **Permissions**, allow the file to run as a program.
3. Double-click the file to open HoloDisc.

If Linux reports a FUSE error, open a terminal in the download folder. Replace the filename below with the name of your download. This [AppImage option](https://docs.appimage.org/user-guide/troubleshooting/fuse.html) extracts temporary files and removes them when you close the app.

```bash
./HoloDisc_2.2.2_amd64.AppImage --appimage-extract-and-run
```

## Native Linux UI & Workflow Parity

HoloDisc Desktop keeps full 3-column Studio workflow parity with macOS and Windows (sidebar layers, optical diffraction stage, inspector, templates, and burn laser chamber) while adapting controls on Linux to the **GNOME HIG / Libadwaita Dark (`Adwaita`)** design language:

- **`Adwaita Sans` typography & control sizing:** Uses 34 px standard buttons and selects, circular dialog close buttons, matte Adwaita header/dock surfaces (`.osd`), and `#3584e4` / `#78aeed` accent states while preserving the obsidian `#050507` optical stage.
- **Native desktop patterns:** `AdwPreferencesGroup`-style boxed settings lists, pill `GtkSwitch` toggles, compositor-safe opaque popovers/backdrops for WebKitGTK smoothness, and standard shortcuts (`Ctrl+,` for Settings, `Ctrl+B` for Burn Disc, `Escape` to close modals, `Space` to play or pause the turntable in Design and Files, or Auto-Rock in Motion).

## Optical Drive Permissions (`udev`)

Open **Burn Disc** and select **Refresh drives**. If your burner appears and HoloDisc can read the disc, you’re ready. A virtual dry run works without a burner.

DEB and RPM packages install `/usr/lib/udev/rules.d/70-holodisc-optical.rules`. Reconnect your USB drive after installation. The rule grants access to the active desktop user through `uaccess` and to members of the `cdrom` group.

The AppImage is a single file. It doesn’t include the setup script. If the AppImage can’t access your drive, download **Source code (zip)** for your version from [GitHub Releases](https://github.com/blosmo/holodisc/releases). Extract it and open a terminal in the extracted folder. Review the script and rules first. The script requires administrator permission.

```bash
cd apps/desktop
bash packaging/linux/install-udev-rules.sh
```

The script installs a rule for optical drives, adds your account to the `cdrom` group and reloads the device rules. Sign out and back in after a group change. Open HoloDisc as your regular user.

If access still fails, check your group membership and the device name and permissions.

```bash
id -nG
ls -l /dev/sr*
```

If an auto-mounted disc returns `Device or resource busy`, unmount it. Replace `/dev/sr0` with the device name of your optical drive.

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
