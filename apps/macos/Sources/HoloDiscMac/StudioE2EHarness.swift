import AppKit
import Foundation
import HoloDiscCore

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

        func assertTrue(_ cond: Bool, _ msg: String) throws {
            if !cond {
                throw NSError(domain: "HoloDiscE2E", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
            }
        }

        // Wait briefly for window & AppDelegate setup to finish.
        try? await Task.sleep(for: .milliseconds(500))

        // 1. Studio window + bundle icon + v2.2.0 metadata
        await record("window-and-bundle") {
            let hasWindow = NSApp.windows.contains { $0.isVisible && $0.frame.width > 500 }
            try assertTrue(hasWindow, "Main HoloDisc window did not become visible")
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            let iconName = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconName") as? String ?? ""
            if Bundle.main.bundleURL.pathExtension == "app" {
                try assertTrue(version == "2.2.0", "Expected CFBundleShortVersionString 2.2.0, got \(version)")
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
            return "Zoetrope, Depth, and 3D modals opened and dismissed cleanly"
        }

        // 4. Metal Laser Burn Dry-Run + Background Queue Drawer lifecycle
        await record("laser-burn-and-queue-drawer") {
            model.selectedDrive = .virtualDryRun
            model.setDiscSpan(.band) // Fast 0.15 mm lab band for rapid dry-run E2E completion
            model.showBurnSheet = true
            try? await Task.sleep(for: .milliseconds(200))
            model.startBurn()
            try assertTrue(model.isBurnActive, "Burn did not enter active state")
            // Close Burn modal while active — burn must keep running in background queue drawer!
            model.showBurnSheet = false
            try assertTrue(model.hasBurnSession && !model.showBurnSheet, "Background burn queue state was lost on modal close")

            let deadline = Date().addingTimeInterval(20)
            while model.isBurnActive && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(150))
            }
            try assertTrue(model.isBurnCompleted, "Virtual dry-run did not reach .completed (stage: \(String(describing: model.burnProgress?.stage)))")
            let written = model.burnProgress?.clustersWritten ?? 0
            let total = model.burnProgress?.totalClusters ?? 0
            try assertTrue(written > 0 && written == total, "Unexpected cluster count \(written)/\(total)")
            model.clearBurnSession()
            try assertTrue(!model.hasBurnSession, "clearBurnSession did not clear burn state")
            model.setDiscSpan(.full)
            return "dry-run completed \(written)/\(total) clusters in background queue"
        }

        // 5. Designer Vision always-on + Review Council popover & optical pack synthesis
        await record("designer-and-review-wiring") {
            try assertTrue(model.designAgent.attachVisualAnalysis, "Designer visual analysis should always be enabled")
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
