import AppKit
import HoloDiscCore
import SwiftUI

extension StudioModel {
    var updatesPaused: Bool {
        isBurnActive || autoPrint || printCountdown != nil || isCheckingPrint || showBurnSheet || isEjecting ||
        exportProgress != nil || AppInstallCoordinator.shared.isInstalling || AppInstallCoordinator.shared.showInstallSheet
    }

    func updateAdvice(opening: Bool) -> String? {
        if autoPrint || printCountdown != nil || (opening && !printQueue.isEmpty) {
            return "Finish the print queue and turn off Auto before opening the update."
        }
        if updatesPaused || (opening && isProbingDrive) { return "Finish the current task before updating." }
        if opening && hasUnsavedChanges { return "Save your project before opening the update." }
        return nil
    }
}

@MainActor
@Observable
final class AppUpdater {
    static let shared = AppUpdater()
    private static let dailyKey = "updates.daily"
    private static let lastKey = "updates.lastCheck"
    private static let reminderKey = "updates.pendingRelease"
    private let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    private var operation: Task<Void, Never>?
    private var generation = UUID()
    private var checkingDaily = false
    private(set) var release: StableUpdate? {
        didSet { UserDefaults.standard.set(release?.reminder, forKey: Self.reminderKey) }
    }
    private(set) var saved: URL?
    private(set) var message: String?
    private(set) var failed = false
    private(set) var percent: Int?
    private(set) var verifying = false
    var showResult = false
    var daily = StableUpdate.dailyEnabled(UserDefaults.standard.object(forKey: AppUpdater.dailyKey) as? Bool) {
        didSet {
            UserDefaults.standard.set(daily, forKey: Self.dailyKey)
            if !daily && checkingDaily { cancel() }
        }
    }

    private init() {
        if let current, enabled {
            release = StableUpdate.restored(UserDefaults.standard.data(forKey: Self.reminderKey), current: current)
        }
    }

    var enabled: Bool {
        #if HOLODISC_NIGHTLY
        false
        #else
        current != nil && StableUpdate.allowsUpdates(bundleID: Bundle.main.bundleIdentifier,
                                                     environment: ProcessInfo.processInfo.environment)
        #endif
    }

    var working: Bool { operation != nil }
    var title: String {
        if let percent { return "Downloading \(percent)%" }
        if verifying { return "Verifying…" }
        if saved != nil { return "Open update" }
        return "Update available"
    }

    func check(model: StudioModel, automatic: Bool = false, menu: Bool = false) {
        guard enabled, let current, !working, !model.updatesPaused else { return }
        let defaults = UserDefaults.standard
        if automatic {
            guard StableUpdate.checkDue(enabled: daily, lastCheck: defaults.object(forKey: Self.lastKey) as? Date,
                                        now: Date()) else { return }
        }
        checkingDaily = automatic
        operation = Task {
            defer {
                operation = nil
                checkingDaily = false
                if !Task.isCancelled && !model.updatesPaused {
                    defaults.set(Date(), forKey: Self.lastKey)
                    showResult = menu
                }
            }
            do {
                let latest = try await StableUpdate.latest(current: current)
                guard !Task.isCancelled, !model.updatesPaused else { return }
                if latest != release { saved = nil }
                release = latest
                failed = false
                if let latest {
                    message = saved == nil ? "HoloDisc \(latest.version) is available."
                        : "Saved HoloDisc \(latest.version) to Downloads."
                } else {
                    message = automatic ? nil : "HoloDisc is up to date."
                }
            } catch {
                guard !Task.isCancelled, !model.updatesPaused else { return }
                if !automatic {
                    message = "Couldn’t check for updates. Try again later."
                } else if saved == nil {
                    message = nil
                }
            }
        }
    }

    func download(model: StudioModel, menu: Bool = false, reportFailure: Bool = false) {
        guard enabled, !working, let current, let release, saved == nil, !model.updatesPaused else { return }
        failed = false
        message = nil
        percent = 0
        let token = UUID()
        generation = token
        operation = Task {
            defer {
                operation = nil
                percent = nil
                if (menu || reportFailure && failed) && !model.updatesPaused && !Task.isCancelled {
                    showResult = true
                }
            }
            do {
                // A notification can outlive a withdrawn or superseded release.
                // Never download from defaults, even when the version still matches.
                let fresh = try await StableUpdate.latest(current: current)
                guard !Task.isCancelled, !model.updatesPaused else { return }
                guard let fresh, fresh == release else {
                    self.release = fresh
                    failed = true
                    message = "The latest release changed. Check again."
                    if fresh == nil { showResult = true }
                    return
                }
                let url = try await fresh.download { [self] value in
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == token, let previous = self.percent, value > previous else { return }
                        self.percent = value
                    }
                }
                saved = url
                message = "Saved HoloDisc \(release.version) to Downloads."
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
                switch error {
                case UpdateError.insufficientSpace: message = "Make more space in Downloads and try again."
                case UpdateError.collision: message = "An item with this name already exists in Downloads."
                default: message = "Couldn’t verify or save the download. Try again later."
                }
            }
        }
    }

    func open(model: StudioModel, menu: Bool = false) {
        guard enabled, !working, let release, let saved, model.updateAdvice(opening: true) == nil else { return }
        verifying = true
        failed = false
        operation = Task {
            defer {
                operation = nil
                verifying = false
                if menu && failed && !Task.isCancelled { showResult = true }
            }
            do {
                try await release.withVerifiedDownload(at: saved) { url in
                    guard model.updateAdvice(opening: true) == nil else { return }
                    if !NSWorkspace.shared.open(url) {
                        self.failed = true
                        self.message = "Couldn’t open the update. Use Show in Finder in Settings."
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.saved = nil
                failed = true
                message = "The download changed or is missing. Download it again."
            }
        }
    }

    func reveal(model: StudioModel) {
        guard let saved, !working, !model.updatesPaused else { return }
        NSWorkspace.shared.activateFileViewerSelecting([saved])
    }

    func cancel() { operation?.cancel() }
}
