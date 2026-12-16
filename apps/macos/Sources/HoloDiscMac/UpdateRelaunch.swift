import AppKit
import SwiftUI
import HoloDiscCore
import HoloDiscInstallerSupport

/// The signed executable also acts as a short-lived, windowless relauncher.
/// It receives no target path. The destination is always its own app bundle.
@MainActor
enum UpdateRelaunch {
    static let flag = "--finish-holodisc-update"

    static func start(stage: UpdateInstall, release: StableUpdate) throws {
        guard let executable = Bundle.main.executableURL, let reminder = release.reminder else {
            throw UpdateError.invalidPackage
        }
        let helper = Process()
        helper.executableURL = executable
        helper.arguments = [flag, String(getpid()), stage.id.uuidString, reminder.base64EncodedString()]
        helper.currentDirectoryURL = FileManager.default.temporaryDirectory
        helper.standardInput = FileHandle.nullDevice
        try helper.run()
    }

    static func finish(_ arguments: [String]) {
        guard Bundle.main.bundleIdentifier == "org.holodisc.studio", arguments.count == 5, let parent = pid_t(arguments[2]), parent > 1,
              let id = UUID(uuidString: arguments[3]),
              let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let release = StableUpdate.restored(Data(base64Encoded: arguments[4]), current: current)
        else { return }
        let stage = UpdateInstall(destination: Bundle.main.bundleURL, id: id)
        guard stage.supported else { return }
        // Never signal or force-quit Studio. Abort if termination stalls.
        for _ in 0..<300 {
            if kill(parent, 0) == -1 && errno == ESRCH { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard kill(parent, 0) == -1 && errno == ESRCH, !InstallGate.otherStudioIsOpen else { return }
        do {
            try stage.finish(version: release.version) { !InstallGate.otherStudioIsOpen }
        } catch {
            // Keep the staging area on failure in case rollback itself failed.
            let alert = NSAlert()
            alert.messageText = "HoloDisc couldn’t restart. Open it from Applications."
            alert.runModal()
        }
    }
}

extension HoloDiscApp {
    public static func launch() {
        let arguments = CommandLine.arguments
        if arguments.dropFirst().first == UpdateRelaunch.flag {
            UpdateRelaunch.finish(arguments)
        } else {
            main()
        }
    }
}
