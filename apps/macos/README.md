<p align="center">
  <img src="docs/media/holodisc-icon.png" width="128" height="128" alt="HoloDisc app icon" />
</p>

<h1 align="center">HoloDisc</h1>

<p align="center">
  Native macOS studio for designing, previewing, and burning 3D optical holograms onto standard 25 GB single-layer BD-R discs — with optional playable ISO-9660 + Joliet data on the same disc.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14%2B%20Universal%20(Apple%20Silicon%20%26%20Intel)-111827?style=flat-square&logo=apple&logoColor=white" alt="macOS 14+ Universal (Apple Silicon &amp; Intel)" />
  <img src="https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6" />
  <img src="https://img.shields.io/badge/License-Apache%202.0-0EA5E9?style=flat-square" alt="Apache 2.0 License" />
  <img src="https://img.shields.io/badge/Local--First-Zero%20Telemetry-10B981?style=flat-square" alt="Local-First" />
</p>

<p align="center">
  <img src="docs/media/holodisc-studio.png" width="960" alt="HoloDisc macOS Studio window showing a live Metal BD-R hologram preview, sidebar layers, and inspector" />
</p>

---

## Highlights

- **Real-time Metal optical stage** — physically modeled BD-R diffraction grating shader with interactive camera orbit, camera axis locking (`Free`, `Horizontal Spin`, `Vertical Tilt`, `Locked`), studio lamp positioning (`Option`-drag), and polar ring/clock guides.
- **True 3D stereo parallax & tilt flipbooks** — multi-viewpoint 1-7PP channel encoding (`3D Stereo`, `Sculpted Relief`, `Crisp 2D`, and multi-frame tilt animations) with per-layer depth staging, symmetry arrays, and shimmer tints.
- **3D meshes, Gaussian splats, photos & curved text** — drag and drop `.usdz`, `.obj`, `.stl`, `.ply`, `.splat`, `.png`, `.svg`, or `.gif` files directly onto the stage; sculpt curved 3D rim lettering; or convert any photo/prompt into 3D relief.
- **Hybrid playable data discs (Files mode)** — drop music, video, photos, or extras anywhere on the canvas for automatic folder sorting (`/Audio/`, `/Video/`, `/Images/`, `/3D/`, `/Extras/`) into a real ISO-9660 + Joliet filesystem while filling the optical band with the hologram.
- **Direct USB BD-R authoring** — native IOKit `SCSITask` MMC-5 streaming writer with live Media ID probing, per-spindle spiral straightness calibration, and a built-in Virtual Dry-Run drive for hardware-free testing.
- **Zoetrope top-label studio** — 600 DPI PNG and 1:1 vector PDF decal export synchronized to turntable RPM and camera shutter speed.
- **Optional BYOK AI Designer & Multi-Agent Review** — connect Antigravity, Codex/ChatGPT, Claude, Gemini, or Meshy during onboarding or in **Settings (`⌘,`)** for prompt-to-3D relief, generative layouts, and automated optical/stereo burn critiques.

---

## Quick Start

HoloDisc runs on **macOS 14.0+** on Apple silicon and Intel Macs. To build from source, use **Xcode 26+ and Swift 6**.

On-device Depth Anything V2 (Core ML) requires Apple silicon and macOS 15+. On Intel Macs, use your own API key to get depth estimates from the cloud.

Release builds are Universal (`arm64` + `x86_64`). Debug builds use the native architecture (`uname -m`). Use `--arch universal|arm64|x86_64` or `HOLODISC_ARCHS="arm64 x86_64"` to choose.

```bash
# 1. Build, ad-hoc sign, and launch HoloDisc.app
./script/build_and_run.sh

# 2. Install Release build into /Applications/HoloDisc.app
./script/build_and_run.sh --install --release

# Build one architecture only, e.g. Intel
./script/build_and_run.sh --build-only --release --arch x86_64

# 3. Run the full E2E suite (hygiene gate + unit/E2E tests + live GUI launch check)
./script/e2e.sh
```

### Packaging & Verifying Releases

```bash
# Build a zipped Release artifact + SHA256SUMS.txt in dist/
./script/release.sh

# Verify a downloaded release archive against SHA256SUMS.txt
shasum -a 256 -c dist/SHA256SUMS.txt
```

Set `DEVELOPER_ID_APP` and `NOTARY_PROFILE` to sign with Hardened Runtime, notarize via `xcrun notarytool`, and staple the ticket automatically.

---

## Hardware Compatibility

Physical burning is optional — every design, Metal preview, `.iso` export, and Virtual Dry-Run feature works without a burner.

| Component | Recommended / Tested | Notes |
|---|---|---|
| **USB BD-R Drive** | LG `BU40N`, `WP50NB40`, `BP71N`, Pioneer `BDR-XD08` | Standard MMC-5 USB BD-R writers supporting raw track-at-once streaming |
| **Disc Media** | 25 GB single-layer BD-R (`CMCMAG BA5`, `VERBATIM`, `RITEK`) | Must be blank with zero spare areas (`NWA = 0`, 12,219,392 sectors) |
| **Viewing Light** | Single point light (phone flashlight held near your head/disc axis, or overhead pin LED) | Widens the bright sweet spot and reveals crisp 3D binocular depth; pair with a motorized turntable + near-axis pin LED for 360° rotating-window display |

---

## Privacy, Security & Optional AI Connections

HoloDisc is **local-first with zero telemetry**. Core design, 3D/splat import, curved text, Metal preview, Zoetrope decals, hybrid `.iso` export, and physical BD-R burning work 100% offline.

Credentials are never written to macOS Keychain (preventing repeated ACL dialogs on ad-hoc builds) and are never logged or transmitted except directly to the provider you choose. Local credentials are stored with owner-only `0600` permissions in `~/Library/Application Support/HoloDisc/credentials.json` (override with `HOLODISC_SUPPORT_DIR`).

| Provider / Feature | Setup in **Settings (`⌘,`)** | Environment Variable |
|---|---|---|
| **Antigravity** (Gemini 4 Carbon / Neon / Hydrogen) | Connect local CLI or API key | `ANTIGRAVITY_API_KEY` |
| **Codex / ChatGPT** (Sol 6.2 / Astra 6.2) | Single ChatGPT OAuth sign-in or CLI | `OPENAI_API_KEY` |
| **Claude** (Sonnet 5.5 / Opus 5.5 / Fable 5.2) | Connect local Claude CLI or API key | `ANTHROPIC_API_KEY` |
| **Gemini** (AI Disc Designer & Image/Depth) | Paste API key | `GEMINI_API_KEY` / `GOOGLE_API_KEY` |
| **Vercel AI Gateway** (optional routing) | Paste API key | `AI_GATEWAY_API_KEY` |
| **Meshy** (Text/Image → 3D mesh) | Paste API key | `MESHY_API_KEY` |

See [SECURITY.md](SECURITY.md) for the full threat model, SCSI device-access notes, and private vulnerability reporting.

---

## Architecture

```mermaid
flowchart LR
  UI["HoloDiscMac\nSwiftUI + MetalKit"] --> Core["HoloDiscCore\nSolvers · ISO · Metal · AI"]
  Core --> Fast["CHoloDiscFast\nC EDC · Scrambler · 1-7PP"]
  Core --> SCSI["CSCSIBurner\nIOKit SCSITask MMC-5"]
  Core --> Disk[".holodisc Package\nproject.json + assets/"]
```

Read [ARCHITECTURE.md](ARCHITECTURE.md) for the complete target layout, optical pipeline, and threading/memory model.

---

## Project Documentation

- [ARCHITECTURE.md](ARCHITECTURE.md) — module boundaries, optical pipeline, and project bundle format
- [CONTRIBUTING.md](CONTRIBUTING.md) — local setup, coding guidelines, and PR checklist
- [SECURITY.md](SECURITY.md) — security policy, credential storage, and private vulnerability disclosure
- [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md) — community participation standards
- [CHANGELOG.md](CHANGELOG.md) — release history
- [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) — third-party components and optical/format attributions
- [docs/github-templates/](docs/github-templates/) — OpenSSF-hardened CI workflow, Dependabot config, and GitHub issue/PR templates ready for standalone repository publishing

## License

Apache License 2.0 — see [LICENSE](LICENSE).
