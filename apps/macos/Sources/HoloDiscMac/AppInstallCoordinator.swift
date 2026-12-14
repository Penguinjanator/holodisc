import AppKit
import HoloDiscInstallerSupport
import SwiftUI

/// Handles ChatGPT-style zero-drag, one-click installation into `/Applications`
/// when `HoloDisc.app` is launched from a DMG, Downloads, Desktop, or Gatekeeper
/// App Translocation path.
@MainActor
@Observable
final class AppInstallCoordinator {
    static let shared = AppInstallCoordinator()

    var showInstallSheet = false
    private(set) var isInstalling = false
    private(set) var installStatus: String?
    private(set) var errorMessage: String?

    private static let dismissedPathKey = "HoloDisc.dismissedInstallPath.v1"

    // Both the app menu and the launch sheet use this decision. Check a
    // translocated bundle once, never on every SwiftUI redraw.
    let isOutsideApplications: Bool

    private init() {
        #if HOLODISC_NIGHTLY
        isOutsideApplications = false
        #else
        isOutsideApplications = Self.needsInstallPrompt(
            bundleURL: Bundle.main.bundleURL,
            environment: ProcessInfo.processInfo.environment
        )
        #endif
    }

    var isLaunchedFromDiskImage: Bool {
        Bundle.main.bundleURL.standardizedFileURL.path.hasPrefix("/Volumes/")
    }

    nonisolated static func needsInstallPrompt(
        bundleURL: URL,
        environment: [String: String]
    ) -> Bool {
        guard bundleURL.pathExtension == "app" else { return false }
        if environment["HOLODISC_SNAPSHOT_QA"] == "1"
            || environment["HOLODISC_E2E_FLOW"] == "1"
            || environment["HOLODISC_SUPPORT_DIR"] != nil {
            return false
        }
        let path = bundleURL.standardizedFileURL.path
        // Already installed in system or user Applications.
        if path.hasPrefix("/Applications/") { return false }
        let userApps = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Applications", directoryHint: .isDirectory).standardizedFileURL.path
        if path.hasPrefix(userApps + "/") { return false }

        // Skip local developer builds & CI worktrees.
        let devMarkers = ["/DerivedData/", "/.build/", "/dist/HoloDisc.app", "/_worktrees/"]
        if devMarkers.contains(where: { path.contains($0) }) { return false }

        return !BundleInstall.alreadyInstalled(bundleURL, candidates: [
            URL(fileURLWithPath: "/Applications/HoloDisc.app"),
            URL(fileURLWithPath: userApps).appendingPathComponent("HoloDisc.app")
        ])
    }

    /// Evaluates once after launch whether to offer the one-click Install modal
    /// (fallback when a user opens `HoloDisc.app` directly from a DMG or Downloads).
    func checkOnLaunch() {
        guard isOutsideApplications else { return }
        let currentPath = Bundle.main.bundleURL.standardizedFileURL.path
        if UserDefaults.standard.string(forKey: Self.dismissedPathKey) == currentPath {
            return
        }
        showInstallSheet = true
    }

    func keepHere() {
        let currentPath = Bundle.main.bundleURL.standardizedFileURL.path
        UserDefaults.standard.set(currentPath, forKey: Self.dismissedPathKey)
        showInstallSheet = false
    }

    /// Move the temporary copy only when other instances are closed and this
    /// instance can safely hand off its work to the installed application.
    func installAndOpen() {
        #if !HOLODISC_NIGHTLY
        guard !isInstalling else { return }
        isInstalling = true
        errorMessage = nil
        installStatus = "Preparing installation…"

        let sourceURL = Bundle.main.bundleURL.standardizedFileURL
        let destinationURL = URL(fileURLWithPath: "/Applications/HoloDisc.app")

        Task {
            do {
                try Self.requireSafeHandoff()
                installStatus = "Installing to Applications…"
                let installedURL = try Self.installDestination(preferred: destinationURL)
                try await BundleInstall.copy(from: sourceURL, to: installedURL) {
                    try Self.requireSafeHandoff()
                }
                try Self.requireSafeHandoff()

                installStatus = "Opening HoloDisc…"

                try await InstallGate.openInstalledCopy {
                    let config = NSWorkspace.OpenConfiguration()
                    config.createsNewApplicationInstance = true
                    config.activates = true
                    let launched = try await NSWorkspace.shared.openApplication(at: installedURL, configuration: config)
                    return !launched.isTerminated && launched.processIdentifier != ProcessInfo.processInfo.processIdentifier
                } retireSource: {
                    // A save, export or burn may have started while macOS asked for launch consent.
                    try Self.requireSafeHandoff(successorLaunched: true)
                    let sourcePath = sourceURL.path
                    if sourcePath.hasPrefix("/Volumes/"), let volume = Self.dmgVolumeRoot(for: sourceURL) {
                        let detach = Process()
                        detach.executableURL = URL(fileURLWithPath: "/bin/sh")
                        detach.currentDirectoryURL = FileManager.default.temporaryDirectory
                        detach.arguments = Self.dmgDetachArguments(for: volume.path)
                        try? detach.run()
                    } else if !sourcePath.contains("/AppTranslocation/") {
                        try? FileManager.default.trashItem(at: sourceURL, resultingItemURL: nil)
                    }
                    showInstallSheet = false
                    exit(0)
                }
            } catch {
                isInstalling = false
                installStatus = nil
                errorMessage = error.localizedDescription
            }
        }
        #endif
    }

    nonisolated static func dmgDetachArguments(for volumePath: String) -> [String] {
        // Pass the volume name as data, outside of the shell script.
        ["-c", "sleep 1.2 && /usr/bin/hdiutil detach -quiet -- \"$1\"", "_", volumePath]
    }

    private nonisolated static func dmgVolumeRoot(for url: URL) -> URL? {
        let comps = url.standardizedFileURL.pathComponents
        guard comps.count >= 3, comps[0] == "/", comps[1] == "Volumes" else { return nil }
        return URL(fileURLWithPath: "/Volumes/\(comps[2])")
    }

    private static func requireSafeHandoff(successorLaunched: Bool = false) throws {
        let studio = StudioModel.shared
        try InstallGate.requireSafeHandoff(
            otherStudioIsOpen: !successorLaunched && InstallGate.otherStudioIsOpen,
            burnActive: studio.isBurnActive, exportActive: studio.exportProgress != nil,
            save: { studio.saveNowSync() },
            saveError: studio.saveFailure ?? "The project couldn’t be written to disk."
        )
    }

    private static func installDestination(preferred: URL) throws -> URL {
        let fm = FileManager.default
        if fm.isWritableFile(atPath: preferred.deletingLastPathComponent().path) { return preferred }
        let userApps = fm.homeDirectoryForCurrentUser.appending(path: "Applications", directoryHint: .isDirectory)
        try fm.createDirectory(at: userApps, withIntermediateDirectories: true)
        return userApps.appending(path: "HoloDisc.app")
    }
}

// MARK: - Minimal One-Click Install Sheet

/// Fallback one-click install prompt shown if `HoloDisc.app` is launched directly from
/// a DMG or Downloads folder instead of dragging to `/Applications`.
struct InstallHoloDiscSheet: View {
    @Bindable var installer: AppInstallCoordinator

    private var subtitle: String {
        if installer.isLaunchedFromDiskImage {
            return "Moves HoloDisc to your Applications folder, ejects this disk image, and reopens HoloDisc."
        }
        return "Moves HoloDisc to your Applications folder so Spotlight, updates, and .holodisc files work smoothly."
    }

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(Theme.accent.opacity(0.14))
                    .frame(width: 96, height: 96)
                    .blur(radius: 16)

                if let icon = AppIconManager.shared.previewImage(for: AppIconManager.shared.selected, pointSize: 76) {
                    Image(nsImage: icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 76, height: 76)
                        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                        .shadow(color: .black.opacity(0.26), radius: 12, y: 5)
                } else {
                    Image(systemName: "opticaldisc")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(Theme.accent)
                }
            }
            .padding(.top, 6)

            VStack(spacing: 6) {
                Text("Install HoloDisc")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.primary)

                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 320)
            }

            if let error = installer.errorMessage {
                NativeBanner(text: error, symbol: "exclamationmark.triangle.fill", tone: .warn)
            }

            VStack(spacing: 8) {
                Button {
                    installer.installAndOpen()
                } label: {
                    HStack(spacing: 8) {
                        if installer.isInstalling {
                            ProgressView().controlSize(.small)
                        }
                        Text(installer.installStatus ?? "Install & Open")
                            .font(.system(size: 13.5, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(installer.isInstalling)
                .keyboardShortcut(.defaultAction)

                Button("Keep Here") {
                    installer.keepHere()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .disabled(installer.isInstalling)
                .padding(.top, 2)
            }
            .frame(maxWidth: 260)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .frame(width: 400)
        .interactiveDismissDisabled(installer.isInstalling)
    }
}
