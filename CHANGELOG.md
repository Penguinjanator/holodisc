# Changelog

All notable changes to HoloDisc are documented in this file. Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [2.2.7] - 2026-12-17

- **Windows** — The MSI installer now accepts the default HoloDisc folder if Windows Installer returns no drive check result. Custom folders still have to pass the check.
- **Windows and Linux** — If a Blu-ray sector doesn’t match after burning, HoloDisc reads it again directly from the disc. Two consecutive reads must match the original data. Otherwise, verification fails and the tray stays closed. This checks the data. You’ll still need to look at the disc to check the artwork.
- **Mac** — No change to how HoloDisc burns discs.

## [2.2.6] - 2026-12-16

- Choose **Blu-ray, DVD or CD** below your project name in Studio.
- **Burn Disc** shows how much of the disc Quick, Half and Full each use. Compare them before you burn.
- Open a private report from **Burn History**. Review the details in your browser and add a photo or short video before sending.
- Install 2.2.6 the usual way. For future updates on **Mac, Windows and Linux**, finish the print queue, turn off Auto and click the update icon. HoloDisc checks for active burns, installs the update and restarts. Your system may ask for permission. If automatic installation is unavailable, open the verified download to finish.

## [2.2.5] - 2026-12-16

- Drive Calibration guides you through Prepare, Burn, Inspect and Save. Start with a blank BD-R or check a disc you already burned.
- Preview the five-ring test before you confirm the burn. Compare your disc with pictures of straight bars, curved bars and circles.
- If you see only circles, copy the burn details and open the GitHub report form. You choose what to post.

## [2.2.4] - 2026-12-15

- On first launch, choose **Check my setup** or **Start designing**. You can calibrate later.
- Open **Drive calibration → Guide me** on Mac, Windows or Linux. Start with a disc you already burned. If you see only circles, the guide walks you through lighting and checks before you use another blank.
- Prepare the five-ring test in Studio for recognized 25 GB HTL BD-R media. Allow 9 GiB of free space. You approve the write. Photos and reports stay on your device.
- Check **Burn History** for drive errors and record what you saw. A successful data check alone cannot tell you whether the image is visible.
- **Burn Disc** checks readiness and keeps advanced settings out of the way. HoloDisc blocks detected LTH discs. Auto pauses if the saved calibration changes.
- Select a measured BD-R batch or enter measured spiral endpoints. Matching media IDs alone cannot identify the batch.

## [2.2.3] - 2026-12-14

- **Windows and Linux** · HoloDisc now closes the DVD track before closing the session. This addresses the `5/72/03` error some drives reported at 100%. The fix passed simulated burns. We have not tested it on a physical Pioneer drive.
- **Mac, Windows and Linux** · Open **Burn Disc → Drive calibration → Import photo** to analyze a photo of an existing five-ring BD-R test. You don’t need to load a blank disc.
- If the spokes curve beyond the test range, HoloDisc can suggest a correction for one burn. Check the print before saving the correction for that drive, firmware, media and speed. Your project stays unchanged.

## [2.2.2] - 2026-12-14

### Fixed

- **Mac** · Opening the calibration pattern no longer risks overwriting your project.
- The Mac installer waits for you to save your work and quit HoloDisc. It no longer forces the app to close.
- The Mac preview refreshes when you switch projects. Side panels fit smaller screens. Saving during a drag keeps the latest position.
- **Windows and Linux** · Opening and saving projects preserves custom models, images and animation frames. Reset Camera keeps your light settings.
- DVD-R and DVD+R now use DVD-specific patterns and apply the spiral adjustment. The burn window shows which frame will print as a still. Use BD-R for motion and stereo.
- Calibration discs leave out your artwork and files. HoloDisc checks the drive and disc again before writing. The preview shows where the art and files fit.
- Virtual burns no longer mark a real disc as printed. The MCP tool directs you to Studio to export or burn your artwork.

We tested the DVD changes in software. We haven’t verified them on a physical DVD. DVD-RW and DVD+RW remain unsupported.

## [2.0.0] - 2026-12-10

### Added
- Native SwiftUI + MetalKit macOS studio (`Design`, `Motion`, `Mixtape`) with real-time BD-R diffraction preview, Full Disc 2D panning, and camera axis locking.
- True binocular 3D stereo parallax encoding (`StereoParallax3D`), sculpted relief (`Sculpted3D`), crisp 2D holograms, and multi-frame tilt flipbooks.
- Direct IOKit `SCSITask` MMC-5 BD-R writer with live media ID detection (`CMCMAG BA5`, `VERBATIM`, `RITEK`), per-spindle spiral straightness calibration, Smart Outer-Ring Trim, native macOS Live Activities + Notifications, and Virtual Dry-Run mode.
- Hybrid playable ISO-9660 + Joliet filesystem writer (`Mixtape` mode) with automatic file sorting into `/Audio/`, `/Video/`, `/Images/`, `/3D/`, and `/Extras/`.
- 3D Gaussian Splat importer (`.ply` and `.splat`) and mesh Trim & Straighten sheet with orbiting crop box, marquee keep/erase, and brush eraser tools; STL/OBJ/USDZ import; curved 3D text with on-demand Google Fonts; and 600 DPI / vector PDF Zoetrope top-label decal exporter.
- Headless MCP + MCP Apps server (`holodisc-mcp`) with 1-click Connect in Settings for Claude Code, Claude Desktop, Cursor, Codex CLI, and Antigravity.
- Optional BYOK AI tools: on-device Apache-2.0 Depth Anything V2 Core ML & Nano Banana 3 depth/normal relief, Meshy 3D, unified Antigravity / Codex / Claude onboarding, AI Disc Designer with visual analysis, and Multi-Agent Pre-Burn Review.
- Four bundled photorealistic Real-BD-R macOS app icons (`Cat Scan` default) with live Dock switching in Settings (`⌘,`).
- Open-source hygiene gate (`./script/e2e.sh`), `SECURITY.md`, `CONTRIBUTING.md`, `ARCHITECTURE.md`, `THIRD_PARTY_NOTICES.md`, and reproducible release packager (`./script/release.sh`).
