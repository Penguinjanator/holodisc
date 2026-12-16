import AppKit
import Foundation
import HoloDiscCore
import MetalKit

/// In-app End-to-End verification harness executed when `HOLODISC_E2E_FLOW=1` is set
/// (always run with an isolated `HOLODISC_SUPPORT_DIR` so user projects are never touched).
/// Exercises the live SwiftUI/Metal app flows: project creation, layers, Platonic solids,
/// Templates, Files/Animate/Design modes, Zoetrope modal, Virtual Laser Burn + background
/// queue drawer, Review pack rendering, and (when `HOLODISC_E2E_LIVE_AGENTS=1`) live
/// AI Designer Assistant + Multi-Agent Review Council turns.
@MainActor
enum StudioE2EHarness {
    struct CheckResult: Codable {
        let name: String
        let passed: Bool
        let detail: String
        let elapsedMs: Int
    }

    struct Report: Codable {
        let passed: Bool
        let checks: [CheckResult]
    }

    static func runIfRequested() {
        let env = ProcessInfo.processInfo.environment
        if env["HOLODISC_VERIFY_LIVE_ACTIVITY"] == "1" {
            let reportPath = env["HOLODISC_E2E_REPORT"]
            let holdSeconds = Double(env["HOLODISC_LIVE_ACTIVITY_HOLD_SECONDS"] ?? "") ?? 8.0
            Task { @MainActor in
                let report = await executeLiveActivityVerification(holdSeconds: holdSeconds)
                writeReport(report, to: reportPath)
                for c in report.checks {
                    let mark = c.passed ? "✓" : "✗"
                    fputs("\(mark) [LiveActivityQA] \(c.name) (\(c.elapsedMs) ms): \(c.detail)\n", stderr)
                }
                fflush(stderr)
                exit(report.passed ? 0 : 1)
            }
            return
        }
        guard env["HOLODISC_E2E_FLOW"] == "1" else { return }
        let liveAgents = env["HOLODISC_E2E_LIVE_AGENTS"] == "1"
        let reportPath = env["HOLODISC_E2E_REPORT"]

        Task { @MainActor in
            let report = await execute(liveAgents: liveAgents)
            writeReport(report, to: reportPath)
            for c in report.checks {
                let mark = c.passed ? "✓" : "✗"
                fputs("\(mark) [E2E] \(c.name) (\(c.elapsedMs) ms): \(c.detail)\n", stderr)
            }
            fflush(stderr)
            exit(report.passed ? 0 : 1)
        }
    }

    private static func writeReport(_ report: Report, to reportPath: String?) {
        guard let reportPath, !reportPath.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(report) {
            try? data.write(to: URL(fileURLWithPath: reportPath), options: .atomic)
        }
    }

    private static func executeLiveActivityVerification(holdSeconds: Double) async -> Report {
        let model = StudioModel.shared
        model.showOnboardingSheet = false
        AppInstallCoordinator.shared.showInstallSheet = false

        var checks: [CheckResult] = []
        let start = ContinuousClock.now
        NSApp.setActivationPolicy(.regular)
        let activeDeadline = Date().addingTimeInterval(5)
        while !NSApp.isActive && Date() < activeDeadline {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first?.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .milliseconds(200))
        }
        NSApp.windows.first?.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(350))

        model.newProject()
        model.applyTemplate(.celestialMandala)
        model.selectedDrive = .virtualDryRun
        model.setDiscSpan(.track)
        model.burnSpeed = .x2
        model.showBurnSheet = false
        model.startBurn()

        let controller = BurnLiveActivityController.shared
        let activationDeadline = Date().addingTimeInterval(10)
        while !controller.isActivityKitActive
            && (controller.lastActivityKitError == nil || controller.lastActivityKitError?.contains("visibility") == true)
            && Date() < activationDeadline
        {
            try? await Task.sleep(for: .milliseconds(100))
        }

        let active = controller.isActivityKitActive
        let count = controller.activeActivityKitCount
        let err = controller.lastActivityKitError ?? "none"
        let elapsedWaitMs = Int(((ContinuousClock.now - start) / .milliseconds(1)).rounded())
        checks.append(CheckResult(
            name: "activitykit-start",
            passed: active && count > 0,
            detail: "isActivityKitActive=\(active) activeCount=\(count) isActive=\(NSApp.isActive) error=\(err)",
            elapsedMs: elapsedWaitMs
        ))

        if holdSeconds > 0 {
            try? await Task.sleep(for: .seconds(holdSeconds))
        }

        let holdProgress = controller.currentSnapshot.map { "\($0.percent)% \($0.stageLabel)" }
            ?? (model.burnProgress.map { "\(Int(($0.fraction * 100).rounded()))%" } ?? "none")
        checks.append(CheckResult(
            name: "live-activity-hold",
            passed: true,
            detail: "snapshot=\(holdProgress) isBurnActive=\(model.isBurnActive) hasFallbackStatusItem=\(controller.isActivityKitActive ? "suppressed" : "active")",
            elapsedMs: Int(((ContinuousClock.now - start) / .milliseconds(1)).rounded())
        ))

        let finishDeadline = Date().addingTimeInterval(25)
        while model.isBurnActive && Date() < finishDeadline {
            try? await Task.sleep(for: .milliseconds(150))
        }
        if model.isBurnActive {
            model.cancelBurn()
            try? await Task.sleep(for: .milliseconds(400))
        }
        model.clearBurnSession()

        return Report(passed: checks.allSatisfy(\.passed), checks: checks)
    }

    private static func assertTrue(_ cond: Bool, _ msg: String) throws {
        if !cond {
            throw NSError(domain: "HoloDiscE2E", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    private static func open(_ url: URL, in model: StudioModel) async throws {
        var opened = false
        model.openProject(at: url) { opened = true }
        let deadline = Date().addingTimeInterval(10)
        while !opened && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        try assertTrue(opened, "Opening \(url.lastPathComponent) timed out")
    }

    @discardableResult
    private static func checkVisibleGeometry(
        _ model: StudioModel, spinningFrom start: Double? = nil
    ) async throws -> BenchMTKView {
        let expected = model.project.layers.map(MultiviewProjector.PlacedMeshIdentity.init)
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline {
            if model.placedPreviewLayers.map(\.identity) == expected {
                for window in NSApp.windows where window.isVisible {
                    if let root = window.contentView,
                       let canvas = StudioSnapshotQA.findMTKView(in: root),
                       canvas.submittedSceneVersion == model.sceneVersion,
                       let coordinator = canvas.delegate as? MetalDiscView.Coordinator,
                       let drawn = coordinator.renderer?.settings,
                       drawn.cameraYawDeg == model.render.cameraYawDeg,
                       drawn.cameraPitchDeg == model.render.cameraPitchDeg {
                        if let start {
                            guard !canvas.isPaused && drawn.spinDeg != start else { continue }
                        } else if !canvas.isPaused || drawn.spinDeg != model.render.spinDeg {
                            continue
                        }
                        return canvas
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw NSError(domain: "HoloDiscE2E", code: 4, userInfo: [
            NSLocalizedDescriptionKey: "The live canvas did not draw \(model.documentName) at the current camera angle"
        ])
    }

    private static func checkCameraAndPlayback(_ model: StudioModel, canvas: BenchMTKView) async throws {
        // A stale Metal layer can sit behind responsive SwiftUI controls.
        // Exercise both the static camera and playback after a second open.
        model.orbitCamera(dx: 60, dy: 20)
        let rotatedCanvas = try await checkVisibleGeometry(model)
        try assertTrue(rotatedCanvas === canvas, "Orbit replaced the live Metal surface")
        model.orbitCamera(dx: -60, dy: -20)
        try await checkVisibleGeometry(model)
        do {
            let start = model.render.spinDeg
            model.spinning = true
            defer { model.resetView() }
            try assertTrue(MetalDiscView.Frame(model, reduceMotion: true).spinRate == 8 &&
                           MetalDiscView.Frame(model, reduceMotion: false).spinRate == 18,
                           "Unexpected playback speed")
            let active = try await checkVisibleGeometry(model, spinningFrom: start)
            let angle = (active.delegate as? MetalDiscView.Coordinator)?.renderer?.settings.spinDeg
            try assertTrue(model.displayedRender.spinDeg == angle && model.render.spinDeg == start,
                           "The guides and Metal renderer used different playback angles")
            model.spinning = false
            try assertTrue(model.render.spinDeg == angle && angle != start && model.playbackOffsetDeg == 0,
                           "Pausing lost the displayed angle")
            try await checkVisibleGeometry(model)
            model.spinning = true
            try await checkVisibleGeometry(model, spinningFrom: model.render.spinDeg)
            model.resetView()
            try assertTrue(!model.spinning && model.render.spinDeg == 0 && model.playbackOffsetDeg == 0,
                           "Reset while spinning retained the old angle")
        }
        try await checkVisibleGeometry(model)
    }

    private static func checkInterruptedDrag(
        _ model: StudioModel, support: URL, original: DiscProject, layer: DiscLayer,
        from first: SIMD2<Double>, to last: SIMD2<Double>
    ) async throws {
        // Open a second saved project before mouse-up. The two copies
        // intentionally share a layer ID to expose stale gesture events.
        var copy = original
        copy.mediaFiles = []
        copy.layers = [layer]
        let source = support.appending(path: "Moving-\(UUID().uuidString).holodisc")
        let destination = support.appending(path: "Cover-\(UUID().uuidString).holodisc")
        try ProjectStore.save(copy, to: source)
        copy.layers[0].fillMode = .cover
        try ProjectStore.save(copy, to: destination)
        let destinationManifest = destination.appending(path: "project.json")
        let cleanBytes = try Data(contentsOf: destinationManifest)
        try await open(source, in: model)
        model.resetView()
        let owner = try await checkVisibleGeometry(model)
        try assertTrue(model.beginDiscPress(view: first, aspect: 1), "Could not grab the saved layer")
        model.dragDisc(view: last, aspect: 1)
        let pending = model.project.layers[0]
        try assertTrue(model.hasUnsavedChanges && pending.radiusMm != layer.radiusMm,
                       "Drag was not recorded before mouse-up")
        try await open(destination, in: model)
        try await checkVisibleGeometry(model)
        owner.onLayerDragEnd?()
        let previous = try ProjectStore.load(from: source).project
        try assertTrue(previous.layers.first?.radiusMm == pending.radiusMm &&
                       previous.layers.first?.angleDeg == pending.angleDeg,
                       "Switching documents lost the pending movement")
        let unchanged = try Data(contentsOf: destinationManifest)
        try assertTrue(!model.hasUnsavedChanges && unchanged == cleanBytes,
                       "A late mouse-up edited the next document")
        model.setCoverOffset(layerID: layer.id, x: 2, y: -3, debounce: true)
        model.commitCoverPan()
        try assertTrue(model.hasUnsavedChanges && model.saveNowSync(), "Cover movement was not saved")
        let cover = try ProjectStore.load(from: destination).project
        try assertTrue(cover.layers.first?.coverOffsetXMm == 2 && cover.layers.first?.coverOffsetYMm == -3,
                       "Cover movement did not survive reopen")
        model.newProject()
    }

    private static func checkDocumentSwitches(_ model: StudioModel, support: URL) async throws {
        model.newProject()
        model.project.lightElevationDeg = 53
        model.project.lightAzimuthDeg = 231
        model.resetView()
        try assertTrue(model.project.lightElevationDeg == 53 && model.project.lightAzimuthDeg == 231 &&
                       model.render.lightElevationDeg == 53 && model.render.lightAzimuthDeg == 231,
                       "Reset Camera changed the project lamp")
        model.cameraAxisLock = .free
        let yaw = model.render.cameraYawDeg, pitch = model.render.cameraPitchDeg
        model.orbitCamera(dx: 60, dy: 20)
        try assertTrue(model.render.cameraYawDeg == yaw - 24 && model.render.cameraPitchDeg == pitch + 6,
                       "Orbit direction changed")
        model.orbitCamera(dx: -60, dy: -20)
        try assertTrue(model.render.cameraYawDeg == yaw && model.render.cameraPitchDeg == pitch,
                       "Reversing the orbit did not restore the camera")
        model.project.layers = []
        model.addShape(.icosahedron)
        model.project.layers[0].angleDeg = 90
        model.project.layers[0].zOffsetMm = 2
        model.render.showOverlay = true
        let before = model.project.layers[0]
        let height = before.zOffsetMm + model.render.overlayLiftMm + 0.7
        let first = model.render.viewPoint(disc: SIMD2(0, before.radiusMm), height: height, aspect: 1)
        let last = model.render.viewPoint(disc: SIMD2(10, 34), height: height, aspect: 1)
        guard let first, let last, model.beginDiscPress(view: first, aspect: 1) else {
            throw NSError(domain: "HoloDiscE2E", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missed the visible mesh"])
        }
        model.dragDisc(view: last, aspect: 1)
        model.endDiscDrag()
        let moved = model.project.layers[0]
        try assertTrue(moved.angleDeg < 90 && moved.radiusMm < before.radiusMm, "Layer drag did not follow the cursor")
        model.undo()
        try assertTrue(model.project.layers.first == before, "Drag undo failed")
        model.redo()
        try assertTrue(model.project.layers.first == moved, "Drag redo failed")
        model.checkpoint()
        let focused = model.project.focusingFrontFace(moved)
        model.binding(for: moved.id)?.wrappedValue = focused
        try assertTrue(focused.zOffsetMm != moved.zOffsetMm && model.project.layers.first == focused, "Focus failed")
        model.undo()
        try assertTrue(model.project.layers.first == moved, "Focus undo failed")
        let saved = support.appending(path: "Drag-\(UUID().uuidString).holodisc")
        try ProjectStore.save(model.project, to: saved)
        let movedCanvas = try await checkVisibleGeometry(model)
        model.newProject()
        try assertTrue(!model.placedPreviewLayers.contains { $0.layerID == moved.id },
                       "New kept the previous layer on the canvas")
        let newCanvas = try await checkVisibleGeometry(model)
        try await open(saved, in: model)
        try assertTrue(model.project.layers.first?.id == moved.id &&
            model.project.layers.first?.radiusMm == moved.radiusMm && !model.canUndo,
            "Reopen did not restore the moved layer with clean history")
        let reopenedCanvas = try await checkVisibleGeometry(model)
        try assertTrue(movedCanvas !== newCanvas && newCanvas !== reopenedCanvas &&
                       movedCanvas !== reopenedCanvas,
                       "New or Open reused the previous Metal surface")
        try await checkCameraAndPlayback(model, canvas: reopenedCanvas)
        let clip = support.appending(path: "Spokes-\(UUID().uuidString).bin")
        try Data([1, 2, 3]).write(to: clip)
        model.project.mediaFiles = [MediaFile(url: clip, discPath: "CLIP.BIN", sizeBytes: 3)]
        try assertTrue(model.saveNowSync(), "Could not save attachment before preview")
        let manifest = saved.appending(path: "project.json")
        let originalBytes = try Data(contentsOf: manifest)
        model.previewCalibrationSpokes()
        try await checkVisibleGeometry(model)
        try assertTrue(model.currentDocumentURL == nil && !model.canUndo &&
                       model.project.title == "CALIBRATION" && model.project.mediaFiles.isEmpty,
                       "Calibration preview reused the open document")
        model.project.title = "Edited preview"
        try assertTrue(model.saveNowSync(), "Could not flush the edited preview")
        let reopened = try ProjectStore.load(from: saved).project
        let savedBytes = try Data(contentsOf: manifest)
        try assertTrue(savedBytes == originalBytes && reopened.layers.first?.id == moved.id &&
                       reopened.mediaFiles.first?.discPath == "CLIP.BIN",
                       "Preview changed the original design or attachment")
        try await checkInterruptedDrag(model, support: support, original: reopened, layer: before,
                                       from: first, to: last)
        model.applyTemplate(.celestialMandala)
    }

    private static func execute(liveAgents: Bool) async -> Report {
        let model = StudioModel.shared
        model.showOnboardingSheet = false
        AppInstallCoordinator.shared.showInstallSheet = false

        var checks: [CheckResult] = []
        func record(_ name: String, _ block: () async throws -> String) async {
            let start = ContinuousClock.now
            do {
                let detail = try await block()
                let ms = Int(((ContinuousClock.now - start) / .milliseconds(1)).rounded())
                checks.append(CheckResult(name: name, passed: true, detail: detail, elapsedMs: ms))
            } catch {
                let ms = Int(((ContinuousClock.now - start) / .milliseconds(1)).rounded())
                checks.append(CheckResult(name: name, passed: false, detail: error.localizedDescription, elapsedMs: ms))
            }
        }

        // Wait briefly for window & AppDelegate setup to finish.
        try? await Task.sleep(for: .milliseconds(500))

        // 1. Studio window + bundle icon + v2.2.5 metadata
        await record("window-and-bundle") {
            let hasWindow = NSApp.windows.contains { $0.isVisible && $0.frame.width > 500 }
            try assertTrue(hasWindow, "Main HoloDisc window did not become visible")
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            let iconName = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconName") as? String ?? ""
            if Bundle.main.bundleURL.pathExtension == "app" {
                try assertTrue(version == "2.2.5", "Expected CFBundleShortVersionString 2.2.5, got \(version)")
                try assertTrue(iconName == "HoloDisc", "Expected CFBundleIconName HoloDisc, got \(iconName)")
                let assetsCar = Bundle.main.resourceURL?.appending(path: "Assets.car").path ?? ""
                try assertTrue(FileManager.default.fileExists(atPath: assetsCar), "Missing Icon Composer Assets.car")
            }
            return "window visible · v\(version.isEmpty ? "dev" : version) · icon \(iconName.isEmpty ? "dev" : iconName)"
        }

        // 2. Project creation, Curved Text auto-focus, Platonic Solid, Symmetry Spacing, Templates
        await record("design-tools-and-modes") {
            model.newProject()
            try assertTrue(!model.showHome, "Expected showHome == false after newProject")
            let beforeFocus = model.focusCurvedTextToken
            model.addCurvedText()
            try assertTrue(model.focusCurvedTextToken > beforeFocus, "Curved text did not trigger auto-focus token")
            model.addShape(.icosahedron)
            try assertTrue(model.project.layers.count >= 2, "Expected >= 2 layers after adding text + icosahedron")
            try assertTrue(StudioMode.mixtape.label == "Files" && StudioMode.mixtape.symbol == "folder",
                           "Expected Files mode label and folder icon")
            model.mode = .animate
            model.mode = .mixtape
            model.mode = .design
            model.applyTemplate(.celestialMandala)
            let field = await model.ensureFullResField(burnMaster: false)
            try assertTrue(field.radialBins > 0 && field.angularBins > 0, "Full-res hologram field is empty")
            return "\(model.project.layers.count) layers · field \(field.radialBins)×\(field.angularBins)"
        }

        if let support = HoloDiscPaths.overrideDirectory() {
            await record("absolute-pointer") {
                let surface = BenchMTKView(frame: NSRect(x: 0, y: 0, width: 440, height: 520), device: nil)
                var orbit = CGPoint.zero
                var lamp = CGPoint.zero
                surface.onOrbit = { dx, dy in orbit.x += dx; orbit.y += dy }
                surface.onLamp = { dx, dy in lamp.x += dx; lamp.y += dy }
                func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat,
                           _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
                    guard let e = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y),
                                                     modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                                                     context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
                    else { throw NSError(domain: "HoloDiscE2E", code: 3) }
                    return e
                }
                surface.mouseDown(with: try event(.leftMouseDown, 90, 110))
                surface.mouseDragged(with: try event(.leftMouseDragged, 136, 126))
                surface.mouseDragged(with: try event(.leftMouseDragged, 150, 130))
                try assertTrue(orbit == CGPoint(x: 60, y: -20), "Absolute camera drag lost motion")
                surface.mouseDragged(with: try event(.leftMouseDragged, 90, 110))
                surface.mouseUp(with: try event(.leftMouseUp, 90, 110))
                surface.mouseDown(with: try event(.leftMouseDown, 260, 100, .option))
                surface.mouseDragged(with: try event(.leftMouseDragged, 247, 89, .option))
                surface.mouseUp(with: try event(.leftMouseUp, 247, 89, .option))
                try assertTrue(orbit == .zero && lamp == CGPoint(x: -13, y: 11),
                               "Camera reversal or new lamp drag retained stale motion")
                return "Absolute camera movement, reversal and independent Option-drag"
            }
            await record("orbit-edit-focus-reopen") {
                try await checkDocumentSwitches(model, support: support)
                return "Orbit, spin, reset, undo/redo, focus, reopening, interrupted drag, cover pan and separate calibration"
            }

            await record("cancel-and-reselect") {
                model.selectDrive(.virtualDryRun)
                model.startBurn(expectedDrive: .virtualDryRun)
                try assertTrue(model.burnPreparing, "Dry run did not enter preparation")
                model.cancelBurn()
                await model.waitForBurnToFinish()
                try assertTrue(!model.hasBurnSession && model.burnedDrive == nil && !model.burnPreparing,
                               "Cancelled preparation retained a drive")
                // Change only a value. Never enumerate, probe or open hardware in this harness.
                var other = OpticalDrive.virtualDryRun
                other.id = 42
                other.isVirtual = false
                model.selectedDrive = other
                let displayMatched = model.displayedBurnDrive == other
                model.selectDrive(.virtualDryRun)
                let virtual = try await model.burner.probe(.virtualDryRun)
                let ready = BurnSheetView.readySummary(virtual, format: .bdr25, issue: nil)
                var unsupported = virtual
                unsupported.bdPolarity = .lth
                try assertTrue(ready?.contains(virtual.profileName) == true &&
                               BurnSheetView.readySummary(virtual, format: .dvdr47, issue: nil) == nil &&
                               BurnSheetView.readySummary(virtual, format: .bdr25, issue: "No artwork") == nil &&
                               BurnSheetView.readySummary(unsupported, format: .bdr25, issue: nil) == nil,
                               "Burn setup showed a misleading disc readiness summary")
                let previous = model.drives
                model.drives = [other, .virtualDryRun]
                model.driveProbe = virtual
                let isolated = model.connectedDrive == other && model.connectedProbe == nil
                model.drives = previous
                model.startBurn(expectedDrive: other)
                try assertTrue(displayMatched && isolated && !model.isBurnActive, "Stale drive or readiness after cancellation")
                for (format, label) in [(DiscFormat.bdr25, "BD-R"), (.dvdr47, "DVD+R"), (.cdr700, "CD-RW")] {
                    let hint = BurnSheetView.humanReadableProbeIssue("No medium", driveName: "Drive", format: format)
                    try assertTrue(hint.contains(label), "Empty-drive advice did not match \(format)")
                }
                return "Cancelled preparation clears its target and stale actions cannot start another job"
            }

            await record("cancel-virtual-write") {
                model.setDiscSpan(.track)
                model.burnSpeed = .x2
                model.selectDrive(.virtualDryRun)
                model.startBurn(expectedDrive: .virtualDryRun)
                let deadline = Date().addingTimeInterval(30)
                while model.isBurnActive && (model.burnProgress?.clustersWritten ?? 0) == 0 && Date() < deadline {
                    try await Task.sleep(for: .milliseconds(20))
                }
                let written = model.burnProgress?.clustersWritten ?? 0
                model.cancelBurn()
                let held = model.isBurnActive && model.burnCancelling
                await model.waitForBurnToFinish()
                let final = model.burnProgress
                model.clearBurnSession()
                try assertTrue(held && written > 0 && final?.stage == .cancelled && (final?.clustersWritten ?? 0) >= written,
                               "Cancellation lost progress or the terminal event")
                return "Kept the progress stream open through cancellation after \(written) clusters"
            }
        }

        // 3. Modals smoke: Zoetrope, Burn, Depth, Meshy
        await record("modals-open-close") {
            model.showZoetropeSheet = true
            try? await Task.sleep(for: .milliseconds(250))
            model.showZoetropeSheet = false

            model.showDepthSheet = true
            try? await Task.sleep(for: .milliseconds(200))
            model.showDepthSheet = false

            model.showMeshySheet = true
            try? await Task.sleep(for: .milliseconds(200))
            model.showMeshySheet = false

            let beforeCalibration = model.project
            model.openDriveCalibration()
            try? await Task.sleep(for: .milliseconds(200))
            let opened = model.showBurnSheet && model.showingDriveCalibration
            model.showBurnSheet = false
            try assertTrue(opened && !model.showingDriveCalibration && !model.hasBurnSession &&
                           model.project == beforeCalibration, "Calibration changed the project, started a burn, or left the sheet in calibration mode")
            return "Zoetrope, Depth, 3D, and Drive Calibration opened and dismissed cleanly"
        }

        // 4. Metal Laser Burn Dry-Run + Background Queue Drawer lifecycle
        await record("laser-burn-and-queue-drawer") {
            model.selectDrive(.virtualDryRun)
            model.setDiscSpan(.band)
            model.showBurnSheet = true
            try? await Task.sleep(for: .milliseconds(200))
            model.startBurn(expectedDrive: .virtualDryRun)
            try assertTrue(model.isBurnActive, "Burn did not enter active state")
            model.openDriveCalibration()
            try assertTrue(!model.showingDriveCalibration, "Calibration must not replace a live burn")
            // Close Burn modal while active — burn must keep running in background queue drawer!
            model.showBurnSheet = false
            try assertTrue(model.hasBurnSession && !model.showBurnSheet, "Background burn queue state was lost on modal close")

            // Runner speed varies. Limit time without forward progress, and
            // still require the complete band and a successful terminal event.
            var lastWritten = 0
            var stallDeadline = ContinuousClock.now.advanced(by: .seconds(45))
            while model.isBurnActive && ContinuousClock.now < stallDeadline {
                try await Task.sleep(for: .milliseconds(150))
                let written = model.burnProgress?.clustersWritten ?? 0
                if written > lastWritten {
                    lastWritten = written
                    stallDeadline = ContinuousClock.now.advanced(by: .seconds(45))
                }
            }
            if model.isBurnActive {
                model.cancelBurn()
                await model.waitForBurnToFinish()
            }
            let written = model.burnProgress?.clustersWritten ?? 0
            let total = model.burnProgress?.totalClusters ?? 0
            try assertTrue(model.isBurnCompleted && total == 1_024 && written == total,
                           "Virtual dry-run ended at \(written)/\(total) clusters (stage: \(String(describing: model.burnProgress?.stage)))")
            model.clearBurnSession()
            try assertTrue(!model.hasBurnSession, "clearBurnSession did not clear burn state")
            model.setDiscSpan(.full)
            return "dry-run completed \(written)/\(total) clusters in background queue"
        }

        // 5. Designer Vision always-on + Review Council popover & optical pack synthesis
        await record("designer-and-review-wiring") {
            try assertTrue(model.designAgent.attachVisualAnalysis, "Designer visual analysis should always be enabled")
            model.inspectorTab = .inspector
            model.showInspector = false
            let previousFocus = model.focusAgentInputToken
            model.openDesignAgent()
            try assertTrue(model.showInspector && model.inspectorTab == .agent &&
                           model.focusAgentInputToken != previousFocus, "Designer did not open and request input focus")
            model.inspectorTab = .inspector
            model.openReviewPanel()
            try assertTrue(model.inspectorTab == .agent, "openReviewPanel did not switch to Designer tab")
            try assertTrue(model.showReviewCouncilPopover, "openReviewPanel did not open Review Council popover")
            model.showReviewCouncilPopover = false

            let pack = try await Task.detached(priority: .userInitiated) { [project = model.project, field = model.field] in
                try HologramReviewRenderer.renderReviewPack(project: project, field: field)
            }.value
            defer { try? FileManager.default.removeItem(at: pack.directoryURL) }
            try assertTrue(pack.opticalMultiAnglePNG.count > 1_000, "Multi-angle review sheet PNG is empty")
            try assertTrue(pack.anaglyphDepthPNG.count > 1_000, "Anaglyph & depth review sheet PNG is empty")
            return "vision always-on · review pack \(pack.opticalMultiAnglePNG.count / 1024) KB + \(pack.anaglyphDepthPNG.count / 1024) KB"
        }

        // 6. Optional Live Agent E2E: real AI Designer Assistant + real Multi-Agent Review Council
        if liveAgents {
            await record("live-agent-discovery") {
                model.subscriptions.refreshAll()
                let deadline = Date().addingTimeInterval(15)
                while model.subscriptions.refreshing && Date() < deadline {
                    try? await Task.sleep(for: .milliseconds(200))
                }
                let connected = model.subscriptions.connectedProviders
                try assertTrue(!connected.isEmpty, "No connected subscription agents (Antigravity/Codex/Claude) detected")
                return "connected: \(connected.map(\.displayName).joined(separator: ", "))"
            }

            await record("live-ai-assistant-turn") {
                let connected = model.subscriptions.connectedProviders
                try assertTrue(!connected.isEmpty, "Skipped: no connected agents")
                // Prefer fastest connected provider for deterministic E2E turnaround
                if connected.contains(.antigravity) {
                    model.designAgent.preferredBackend = .antigravity
                } else if connected.contains(.codex) {
                    model.designAgent.preferredBackend = .codex
                } else if connected.contains(.claude) {
                    model.designAgent.preferredBackend = .claude
                }
                let beforeCount = model.project.layers.count
                model.designAgent.prompt = "Add one small star shape at 36 mm radius and 45 degrees angle. Keep summary under 10 words."
                model.designAgent.send(model: model)
                let deadline = Date().addingTimeInterval(120)
                while model.designAgent.busy && Date() < deadline {
                    try? await Task.sleep(for: .milliseconds(300))
                }
                try assertTrue(!model.designAgent.busy, "Live AI Designer turn timed out after 120s")
                let last = model.designAgent.entries.last
                if let err = last?.error {
                    throw NSError(domain: "HoloDiscE2E", code: 2, userInfo: [NSLocalizedDescriptionKey: "Assistant error: \(err)"])
                }
                try assertTrue(last?.role == .assistant && !(last?.text.isEmpty ?? true), "Assistant returned no reply")
                let afterCount = model.project.layers.count
                return "backend \(model.designAgent.preferredBackend.rawValue) · layers \(beforeCount)→\(afterCount) · \"\(last?.text ?? "")\""
            }

            await record("live-review-council") {
                let connected = model.subscriptions.connectedProviders
                try assertTrue(!connected.isEmpty, "Skipped: no connected agents")
                model.review.runReview(model: model)
                let deadline = Date().addingTimeInterval(150)
                while model.review.isRunning && Date() < deadline {
                    try? await Task.sleep(for: .milliseconds(400))
                }
                try assertTrue(!model.review.isRunning, "Live Review Council timed out after 150s")
                var completedParts: [String] = []
                var failedParts: [String] = []
                for (kind, state) in model.review.agentStates.sorted(by: { $0.key.displayName < $1.key.displayName }) {
                    switch state {
                    case .completed(let v):
                        completedParts.append("\(kind.displayName)=\(v.decision.label)(\(String(format: "%.1f", v.score)))")
                    case .failed(let msg):
                        failedParts.append("\(kind.displayName): \(msg)")
                    default:
                        failedParts.append("\(kind.displayName): \(state)")
                    }
                }
                if !failedParts.isEmpty {
                    throw NSError(domain: "HoloDiscE2E", code: 3, userInfo: [
                        NSLocalizedDescriptionKey: "Review Council had failed reviewers (\(failedParts.joined(separator: " | "))) — completed: [\(completedParts.joined(separator: ", "))]",
                    ])
                }
                guard let consensus = model.review.consensus, consensus.totalCount > 0 else {
                    throw NSError(domain: "HoloDiscE2E", code: 3, userInfo: [
                        NSLocalizedDescriptionKey: "Review Council produced no consensus",
                    ])
                }
                return "consensus \(consensus.decision.label) \(String(format: "%.1f", consensus.averageScore))/10 · \(completedParts.joined(separator: ", "))"
            }
        }

        let allPassed = checks.allSatisfy(\.passed)
        return Report(passed: allPassed, checks: checks)
    }
}
