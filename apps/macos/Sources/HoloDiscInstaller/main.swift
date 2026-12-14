import AppKit
import Foundation
import HoloDiscInstallerSupport

@MainActor
final class InstallerDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private var titleLabel: NSTextField!
    private var statusLabel: NSTextField!
    private var progressBar: NSProgressIndicator!
    private var actionButton: NSButton!
    private var cancelled = false
    private var busy = true
    private var replacing = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        buildWindow()
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        startInstall()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard busy else { return true }
        handleAction()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard busy else { return .terminateNow }
        handleAction()
        return .terminateCancel
    }

    private func buildWindow() {
        let rect = NSRect(x: 0, y: 0, width: 460, height: 248)
        let style: NSWindow.StyleMask = [.titled, .closable, .fullSizeContentView]
        window = NSWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
        window.delegate = self
        window.title = "Install HoloDisc"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(srgbRed: 0.055, green: 0.063, blue: 0.086, alpha: 1.0)
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true

        let content = NSView(frame: rect)
        content.wantsLayer = true
        window.contentView = content

        let iconView = NSImageView(frame: NSRect(x: 194, y: 150, width: 72, height: 72))
        iconView.image = NSApp.applicationIconImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        content.addSubview(iconView)

        titleLabel = NSTextField(labelWithString: "Installing HoloDisc")
        titleLabel.frame = NSRect(x: 28, y: 112, width: 404, height: 28)
        titleLabel.alignment = .center
        titleLabel.font = NSFont.systemFont(ofSize: 19, weight: .semibold)
        titleLabel.textColor = .white
        content.addSubview(titleLabel)

        statusLabel = NSTextField(labelWithString: "Preparing application bundle...")
        statusLabel.frame = NSRect(x: 28, y: 75, width: 404, height: 36)
        statusLabel.maximumNumberOfLines = 2
        statusLabel.alignment = .center
        statusLabel.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        statusLabel.textColor = NSColor(srgbRed: 0.65, green: 0.70, blue: 0.79, alpha: 1.0)
        statusLabel.lineBreakMode = .byWordWrapping
        content.addSubview(statusLabel)

        progressBar = NSProgressIndicator(frame: NSRect(x: 44, y: 58, width: 372, height: 12))
        progressBar.style = .bar
        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = 100
        progressBar.doubleValue = 10
        content.addSubview(progressBar)

        actionButton = NSButton(title: "Cancel", target: self, action: #selector(handleAction))
        actionButton.frame = NSRect(x: 344, y: 16, width: 88, height: 28)
        actionButton.bezelStyle = .rounded
        content.addSubview(actionButton)
    }

    @objc private func handleAction() {
        guard busy else { NSApp.terminate(nil); return }
        guard !replacing else { return }
        // Let the copy unwind so it can discard its own staging directory.
        cancelled = true
        actionButton.isEnabled = false
    }

    private func updateUI(title: String? = nil, status: String, progress: Double, indeterminate: Bool = false) {
        if let title { titleLabel.stringValue = title }
        statusLabel.stringValue = status
        progressBar.isIndeterminate = indeterminate
        if indeterminate {
            progressBar.startAnimation(nil)
        } else {
            progressBar.stopAnimation(nil)
            progressBar.doubleValue = progress
        }
    }

    private func startInstall() {
        guard let sourceApp = Bundle.main.url(forResource: "HoloDisc", withExtension: "app"),
              FileManager.default.fileExists(atPath: sourceApp.path) else {
            showFailure("Bundled HoloDisc.app was not found inside this installer.")
            return
        }

        let installerVolume = detectMountedDMGVolume()

        Task {
            do {
                try await waitForStudio()
                let installedURL = try await installApp(from: sourceApp)
                updateUI(title: "Opening HoloDisc", status: "Installed in \(installedURL.deletingLastPathComponent().path)", progress: 92)

                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                config.createsNewApplicationInstance = false
                do {
                    try await InstallGate.launchAfterReplacement {
                        _ = try await NSWorkspace.shared.openApplication(at: installedURL, configuration: config)
                    }
                } catch {
                    showLaunchFailure(at: installedURL, source: sourceApp, error: error)
                    return
                }

                busy = false
                updateUI(title: "HoloDisc Installed", status: "Ready in Applications.", progress: 100)
                actionButton.title = "Done"
                actionButton.isEnabled = true

                if let vol = installerVolume {
                    Self.scheduleVolumeDetach(vol)
                }

                try? await Task.sleep(for: .milliseconds(900))
                NSApp.terminate(nil)
            } catch {
                busy = false
                if cancelled || error is CancellationError {
                    NSApp.terminate(nil)
                } else {
                    showFailure(error.localizedDescription)
                }
            }
        }
    }

    private func showLaunchFailure(at url: URL, source: URL, error: Error) {
        busy = false
        updateUI(title: "HoloDisc Installed", status: url.path, progress: 100)
        actionButton.title = "Close"
        actionButton.isEnabled = true
        let alert = NSAlert()
        if InstallGate.isBusyMount(error), !InstallGate.otherStudioIsOpen {
            alert.messageText = "HoloDisc is installed. macOS is still using the old copy."
            alert.informativeText = "In Finder, drag the selected HoloDisc app into the open Applications folder. Choose Replace, then open HoloDisc from Applications. Keep this installer open until the copy finishes."
            alert.addButton(withTitle: "Open Finder")
            alert.addButton(withTitle: "Close")
            alert.beginSheetModal(for: window) { response in
                guard response == .alertFirstButtonReturn else { NSApp.terminate(nil); return }
                guard !InstallGate.otherStudioIsOpen else {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                    return
                }
                // Finder needs the signed source on the installer mount until the drag completes.
                self.updateUI(title: "Finish in Finder", status: "Drag the selected app into Applications and choose Replace.", progress: 100)
                NSWorkspace.shared.open(url.deletingLastPathComponent())
                NSWorkspace.shared.activateFileViewerSelecting([source])
            }
            return
        }
        alert.messageText = "HoloDisc is installed but couldn’t open."
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "Show in Finder")
        alert.addButton(withTitle: "Close")
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            NSApp.terminate(nil)
        }
    }

    private func showFailure(_ message: String) {
        busy = false
        actionButton.isEnabled = true
        updateUI(title: "Installation Failed", status: message, progress: 0)
        actionButton.title = "Close"
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Could Not Install HoloDisc"
        alert.informativeText = message
        alert.addButton(withTitle: "Close")
        alert.beginSheetModal(for: window) { _ in
            NSApp.terminate(nil)
        }
    }

    private func waitForStudio() async throws {
        try await InstallGate.waitForExit(
            isOpen: { InstallGate.otherStudioIsOpen },
            cancelled: { self.cancelled },
            showWaiting: {
                self.updateUI(title: "Waiting for HoloDisc to quit",
                              status: "Wait for any burn to finish. Save your changes and quit HoloDisc.",
                              progress: 20, indeterminate: true)
            }
        )
        updateUI(title: "Installing HoloDisc", status: "Copying HoloDisc to Applications...",
                 progress: 45, indeterminate: true)
    }

    private func beginReplacement() async throws {
        try await waitForStudio()
        replacing = true
        actionButton.isEnabled = false
    }

    private func installApp(from source: URL) async throws -> URL {
        let fm = FileManager.default
        var directory = URL(fileURLWithPath: "/Applications", isDirectory: true)
        if !fm.isWritableFile(atPath: directory.path) {
            let target = directory.appendingPathComponent("HoloDisc.app")
            try await beginReplacement()
            if try await Self.installWithAdminPrivileges(from: source, to: target) {
                return target
            }
            // If admin approval was declined, retain the per-user install option.
            replacing = false
            actionButton.isEnabled = true
            try await waitForStudio()
            directory = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let target = directory.appendingPathComponent("HoloDisc.app")
        try await BundleInstall.copy(from: source, to: target) { try await self.beginReplacement() }
        return target
    }

    nonisolated private static func installWithAdminPrivileges(from source: URL, to target: URL) async throws -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", BundleInstall.administratorScript, BundleInstall.administratorCommand(source: source, destination: target)]
        let output = Pipe()
        proc.standardOutput = output
        proc.standardError = output
        try proc.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let result = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if proc.terminationStatus == 0 {
            if result == "installed" { return true }
            if result == "declined" { return false }
        }
        let message = switch result {
        case "busy": "HoloDisc is still open. Wait for any burn to finish. Save your changes, quit HoloDisc and try again."
        case "conflict": "A different copy of HoloDisc appeared in Applications during the update. We kept your previous copy."
        case "": "HoloDisc couldn’t finish the update. Quit HoloDisc and try again."
        default: result
        }
        throw NSError(domain: "org.holodisc.installer", code: Int(proc.terminationStatus),
                      userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func detectMountedDMGVolume() -> String? {
        let bundlePath = Bundle.main.bundleURL.standardizedFileURL.path
        if bundlePath.hasPrefix("/Volumes/") {
            let parts = bundlePath.split(separator: "/")
            if parts.count >= 2 {
                return "/Volumes/\(parts[1])"
            }
        }
        // Under Gatekeeper App Translocation, check if a mounted "Install HoloDisc" DMG volume exists.
        if let volumes = try? FileManager.default.contentsOfDirectory(atPath: "/Volumes") {
            if let match = volumes.first(where: { $0.hasPrefix("Install HoloDisc") }) {
                return "/Volumes/\(match)"
            }
        }
        return nil
    }

    nonisolated private static func scheduleVolumeDetach(_ volumePath: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "sleep 2 && /usr/bin/hdiutil detach -quiet -- \"$1\"", "_", volumePath]
        try? proc.run()
    }
}

let app = NSApplication.shared
let delegate = InstallerDelegate()
app.delegate = delegate
app.run()
