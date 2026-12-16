import AppKit
import HoloDiscCore
import HoloDiscInstallerSupport
import SwiftUI

extension StudioModel {
    var updatesPaused: Bool {
        isBurnActive || autoPrint || printCountdown != nil || isCheckingPrint || showBurnSheet || isEjecting ||
        exportProgress != nil || AppInstallCoordinator.shared.isInstalling || AppInstallCoordinator.shared.showInstallSheet
    }

    var updateAdvice: String? {
        if autoPrint || printCountdown != nil || !printQueue.isEmpty {
            return "Finish the print queue and turn off Auto before updating."
        }
        if updatesPaused || isProbingDrive { return "Finish the current task before updating." }
        if !UpdateInstall(destination: Bundle.main.bundleURL).supported { return "Install HoloDisc in Applications before updating." }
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
    private var pending: UpdateInstall?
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
                release = latest
                failed = false
                if let latest {
                    message = "HoloDisc \(latest.version) is available."
                } else {
                    message = automatic ? nil : "HoloDisc is up to date."
                }
            } catch {
                guard !Task.isCancelled, !model.updatesPaused else { return }
                if !automatic {
                    message = "Couldn’t check for updates. Try again later."
                } else {
                    message = nil
                }
            }
        }
    }

    func install(model: StudioModel, reportFailure: Bool = false) {
        guard enabled, !working, let current, let release, model.updateAdvice == nil else { return }
        failed = false
        message = nil
        percent = 0
        let token = UUID()
        generation = token
        operation = Task {
            defer {
                operation = nil
                percent = nil
                if reportFailure && failed && !model.updatesPaused && !Task.isCancelled {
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
                let stage = UpdateInstall(destination: Bundle.main.bundleURL)
                guard stage.supported, mkdir(stage.directory.path, 0o700) == 0 else {
                    throw UpdateError.invalidPackage
                }
                defer {
                    if pending == nil { try? FileManager.default.removeItem(at: stage.directory) }
                    verifying = false
                }
                let url = try await fresh.download(in: stage.directory) { [self] value in
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == token, let previous = self.percent, value > previous else { return }
                        self.percent = value
                    }
                }
                percent = nil
                verifying = true
                try await stage.prepare(fresh, at: url)
                try Task.checkCancellation()
                // No suspension between final preflight and AppKit's quit delegate.
                pending = stage
                NSApp.terminate(nil)
                pending = nil // termination was vetoed
                failed = true
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
                if case UpdateError.insufficientSpace = error {
                    message = "Make more space and try again."
                } else {
                    message = "Couldn’t install the update. HoloDisc has kept your current version."
                }
            }
        }
    }

    /// The update quit path cannot enter the regular “Cancel Burn & Quit”
    /// confirmation, even when a new burn started during verification.
    func approveRestart(model: StudioModel) -> Bool? {
        guard let pending, let release else { return nil }
        if let advice = model.updateAdvice { message = advice; return false }
        guard !InstallGate.otherStudioIsOpen else {
            message = "Close other copies of HoloDisc before updating."
            return false
        }
        guard model.saveNowSync(), !model.hasUnsavedChanges else {
            message = "Couldn’t save your project. Save it before updating."
            return false
        }
        do {
            try UpdateRelaunch.start(stage: pending, release: release)
            return true
        } catch {
            message = "Couldn’t install the update. HoloDisc has kept your current version."
            return false
        }
    }

    func cancel() { operation?.cancel() }
}
