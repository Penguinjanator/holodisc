import Foundation
#if canImport(AppKit)
import AppKit
#endif

/// Studio owns the decision to quit. A pending burn or save sheet may keep it
/// open indefinitely. The installer observes the process and never signals it.
@MainActor
public enum InstallGate {
    #if canImport(AppKit)
    public static var otherStudioIsOpen: Bool {
        let currentPID = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: "org.holodisc.studio")
            .contains { $0.processIdentifier != currentPID && !$0.isTerminated }
    }
    #endif

    /// The ZIP app is itself a Studio process. It may have a job or unsaved
    /// changes even when no other instance is running.
    public static func requireSafeHandoff(
        otherStudioIsOpen: Bool, burnActive: Bool, exportActive: Bool, save: () -> Bool,
        saveError: @autoclosure () -> String
    ) throws {
        if otherStudioIsOpen || burnActive || exportActive {
            throw NSError(domain: "org.holodisc.install", code: 2, userInfo: [
                NSLocalizedDescriptionKey: otherStudioIsOpen
                    ? "Another copy of HoloDisc is open. Finish any burn, save your work and quit that copy, then try again."
                    : "Wait for the burn or export to finish before installing HoloDisc."
            ])
        }
        guard save() else {
            throw NSError(domain: "org.holodisc.install", code: 3, userInfo: [
                NSLocalizedDescriptionKey: saveError()
            ])
        }
    }

    /// Keep the downloaded app intact when launch was rejected or Launch
    /// Services only focused the temporary instance.
    public static func openInstalledCopy(
        launch: @MainActor () async throws -> Bool, retireSource: () throws -> Void
    ) async throws {
        guard try await launch() else {
            throw NSError(domain: "org.holodisc.install", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "The installed app didn’t open. This copy is still running. Try again."
            ])
        }
        try retireSource()
    }

    public static func isBusyMount(_ error: Error) -> Bool {
        var current = error as NSError
        for _ in 0..<6 {
            if current.domain == NSOSStatusErrorDomain { return current.code == -47 }
            if current.domain == NSPOSIXErrorDomain { return current.code == Int(EBUSY) }
            guard current.domain == NSCocoaErrorDomain,
                  current.code != NSUserCancelledError,
                  let cause = current.userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
            current = cause
        }
        return false
    }

    /// The previous app's translocation mount can still be busy after Studio quits.
    /// Retry the launch only. Never copy again or retry a rejected Open prompt.
    public static func launchAfterReplacement(
        pause: @MainActor () async throws -> Void = { try await Task.sleep(for: .seconds(1)) },
        launch: @MainActor () async throws -> Void
    ) async throws {
        do {
            try await launch()
        } catch where isBusyMount(error) {
            try await pause()
            try Task.checkCancellation()
            try await launch()
        }
    }

    public static func waitForExit(
        isOpen: () -> Bool, cancelled: () -> Bool, showWaiting: () -> Void,
        pause: @MainActor () async throws -> Void = { try await Task.sleep(for: .milliseconds(500)) }
    ) async throws {
        var waiting = false
        while true {
            try Task.checkCancellation()
            if cancelled() { throw CancellationError() }
            guard isOpen() else { return }
            if !waiting {
                showWaiting()
                waiting = true
            }
            try await pause()
        }
    }
}
