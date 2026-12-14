# Contributing to HoloDisc

Thank you for contributing to HoloDisc.

## Development Setup

### Requirements
- Universal (Apple Silicon & Intel, macOS 14.0+). On-device Depth Anything V2 (Core ML) needs Apple Silicon and macOS 15+; on Intel Macs, cloud BYOK depth works instead.
- To check Intel support on an Apple Silicon Mac, run `swift test --arch x86_64` (it runs under Rosetta 2).
- Xcode 26+ / Swift 6 toolchain

### Build & Run
```bash
# Build and launch HoloDisc.app (Release)
./script/build_and_run.sh

# Run full verification (hygiene checks + Swift Testing suite + live Release GUI check)
./script/e2e.sh
```

Always isolate test runs using `HOLODISC_SUPPORT_DIR` (handled automatically by `./script/e2e.sh`) so your personal projects and credentials stay untouched.

## Code Standards

- **Swift 6 strict concurrency:** Keep `HoloDiscCore` types `Sendable`, isolate UI state to `@MainActor`, and run heavy mesh/field/file work off the main actor.
- **Open-source hygiene:** Never commit API keys, personal bundle IDs, proprietary secret-manager hooks, or Keychain ACL calls (`SecItem*`). `./script/e2e.sh` enforces this automatically.
- **Native macOS UX:** Follow Apple HIG — progressive disclosure over control walls, zero layout shift on hover, keyboard shortcuts for primary flows, and full offline functionality without cloud keys.
- **Tests:** Add or update Swift Testing cases in `Tests/HoloDiscTests/` for any change to geometry, diffraction encoding, ISO packing, SCSI safety, importers, or agent clients.

## Pull Request Checklist

- [ ] `./script/e2e.sh` passes locally (hygiene check, all Swift tests, Release GUI launch check)
- [ ] No hardcoded secrets, personal paths, or temporary scratch files
- [ ] UI changes include a brief before/after screenshot or description
- [ ] `CHANGELOG.md` updated for user-visible features or fixes
