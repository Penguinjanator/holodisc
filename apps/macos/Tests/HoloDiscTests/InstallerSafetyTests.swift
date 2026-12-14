import Foundation
import HoloDiscInstallerSupport
import Testing

struct InstallerSafetyTests {
    @Test func translocatedSuccessorDoesNotAskToInstallAgain() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let app = root.appendingPathComponent("AppTranslocation/UUID/d/HoloDisc.app")
        let system = root.appendingPathComponent("Applications/HoloDisc.app")
        let user = root.appendingPathComponent("Home/Applications/HoloDisc.app")
        let paths = ["Contents/Info.plist", "Contents/_CodeSignature/CodeResources", "Contents/MacOS/HoloDisc"]
        for path in paths {
            let file = app.appendingPathComponent(path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: file)
        }
        let binary = "Contents/MacOS/HoloDisc"
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app.appendingPathComponent(binary).path)
        let destinations = [system, user]
        #expect(!BundleInstall.alreadyInstalled(app, candidates: destinations))
        for destination in destinations {
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: app, to: destination)
            #expect(BundleInstall.alreadyInstalled(app, candidates: destinations))
            #expect(!BundleInstall.alreadyInstalled(destination, candidates: destinations))
            let installedBinary = destination.appendingPathComponent(binary).path
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: installedBinary)
            #expect(!BundleInstall.alreadyInstalled(app, candidates: destinations))
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: installedBinary)
            for path in paths {
                let file = destination.appendingPathComponent(path)
                try Data("other build".utf8).write(to: file)
                if path == binary { try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: installedBinary) }
                #expect(!BundleInstall.alreadyInstalled(app, candidates: destinations))
                try fm.removeItem(at: file)
                #expect(!BundleInstall.alreadyInstalled(app, candidates: destinations))
                try fm.createSymbolicLink(at: file, withDestinationURL: app.appendingPathComponent(path))
                #expect(!BundleInstall.alreadyInstalled(app, candidates: destinations))
                try fm.removeItem(at: file)
                try fm.copyItem(at: app.appendingPathComponent(path), to: file)
            }
            try fm.removeItem(at: destination)
            try fm.createSymbolicLink(at: destination, withDestinationURL: app)
            #expect(!BundleInstall.alreadyInstalled(app, candidates: destinations))
            try fm.removeItem(at: destination)
        }
    }

    @Test @MainActor func waitsForStudioWithoutATimeout() async throws {
        var delays = 0
        var waitingMessages = 0
        try await InstallGate.waitForExit(
            isOpen: { delays < 120 }, cancelled: { false },
            showWaiting: { waitingMessages += 1 }, pause: { delays += 1 }
        )
        #expect(delays == 120)
        #expect(waitingMessages == 1)
        try await InstallGate.waitForExit(
            isOpen: { false }, cancelled: { false },
            showWaiting: { Issue.record("Studio was already closed") },
            pause: { Issue.record("An idle install must not wait") }
        )
    }

    @Test @MainActor func cancellationWinsEvenIfStudioJustQuit() async throws {
        var stopped = false
        do {
            try await InstallGate.waitForExit(
                isOpen: { !stopped }, cancelled: { stopped },
                showWaiting: {}, pause: { stopped = true }
            )
            Issue.record("A cancelled installer proceeded")
        } catch is CancellationError {}
    }

    @Test @MainActor func zipWillNotQuitDuringBurnOrAfterSaveFailure() throws {
        var saves = 0
        for (other, burning) in [(true, false), (false, true), (true, true)] {
            do {
                try InstallGate.requireSafeHandoff(
                    otherStudioIsOpen: other, burnActive: burning, exportActive: false,
                    save: { saves += 1; return true }, saveError: ""
                )
                Issue.record("A running Studio or active job must block installation")
            } catch {
                #expect((error as NSError).code == 2)
            }
        }
        #expect(saves == 0)
        do {
            try InstallGate.requireSafeHandoff(
                otherStudioIsOpen: false, burnActive: false, exportActive: false,
                save: { false }, saveError: "Disk full"
            )
            Issue.record("A failed save must keep Studio open")
        } catch {
            #expect(error.localizedDescription == "Disk full")
        }
        try InstallGate.requireSafeHandoff(
            otherStudioIsOpen: false, burnActive: false, exportActive: false,
            save: { saves += 1; return true }, saveError: ""
        )
        #expect(saves == 1)
    }

    @Test @MainActor func zipWaitsForAnISOExportToFinish() throws {
        var saved = false
        do {
            try InstallGate.requireSafeHandoff(
                otherStudioIsOpen: false, burnActive: false, exportActive: true,
                save: { saved = true; return true }, saveError: ""
            )
            Issue.record("An export must block the handoff")
        } catch {
            #expect((error as NSError).code == 2)
        }
        #expect(!saved)
        try InstallGate.requireSafeHandoff(
            otherStudioIsOpen: false, burnActive: false, exportActive: false,
            save: { saved = true; return true }, saveError: ""
        )
        #expect(saved)
    }

    @Test @MainActor func wrappedBusyMountDoesNotOverrideCancellation() {
        let busy = NSError(domain: NSPOSIXErrorDomain, code: Int(EBUSY))
        let cause = [NSUnderlyingErrorKey: busy]
        #expect(InstallGate.isBusyMount(NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError, userInfo: cause)))
        #expect(!InstallGate.isBusyMount(NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError, userInfo: cause)))
        #expect(!InstallGate.isBusyMount(NSError(domain: NSOSStatusErrorDomain, code: -128, userInfo: cause)))
        #expect(!InstallGate.isBusyMount(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))))
    }

    @Test @MainActor func transientBusyMountRetriesOnlyTheLaunch() async throws {
        var attempts = 0
        var pauses = 0
        try await InstallGate.launchAfterReplacement(pause: { pauses += 1 }) {
            attempts += 1
            if attempts == 1 { throw NSError(domain: NSOSStatusErrorDomain, code: -47) }
        }
        #expect(attempts == 2)
        #expect(pauses == 1)
    }

    @Test @MainActor func persistentBusyMountStopsAndOtherFailuresNeverRetry() async {
        for (domain, code, limit) in [(NSOSStatusErrorDomain, -47, 2),
                                      (NSOSStatusErrorDomain, -128, 1),
                                      (NSCocoaErrorDomain, -47, 1)] {
            var attempts = 0
            do {
                try await InstallGate.launchAfterReplacement(pause: {}) {
                    attempts += 1
                    throw NSError(domain: domain, code: code)
                }
                Issue.record("Launch failure must reach the installer")
            } catch {
                #expect((error as NSError).domain == domain)
                #expect((error as NSError).code == code)
            }
            #expect(attempts == limit)
        }
    }

    @Test @MainActor func failedLaunchKeepsTheDownloadedCopy() async throws {
        var retired = false
        do {
            try await InstallGate.openInstalledCopy(launch: { throw CancellationError() }, retireSource: { retired = true })
            Issue.record("A rejected launch must stop the handoff")
        } catch is CancellationError {}
        #expect(!retired)
        do {
            try await InstallGate.openInstalledCopy(launch: { false }, retireSource: { retired = true })
            Issue.record("Focusing the downloaded instance is not a relaunch")
        } catch {
            #expect((error as NSError).code == 4)
        }
        #expect(!retired)
        try await InstallGate.openInstalledCopy(launch: { true }, retireSource: { retired = true })
        #expect(retired)
    }

    #if os(macOS)
    @Test func administratorPromptCompilesWithoutRunningIt() throws {
        let files = try Fixture()
        defer { files.clean() }
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/osacompile")
        command.arguments = ["-o", files.root.appendingPathComponent("Prompt.scpt").path,
                             "-e", BundleInstall.administratorScript]
        try command.run()
        command.waitUntilExit()
        #expect(command.terminationStatus == 0)
    }

    @Test func copyRechecksStudioAndPreservesThePreviousAppOnCancel() async throws {
        let files = try Fixture()
        defer { files.clean() }
        do {
            try await BundleInstall.copy(from: files.source, to: files.target) { throw CancellationError() }
            Issue.record("Installation continued after cancellation")
        } catch is CancellationError {}
        try files.expectVersion("old")
        try await BundleInstall.copy(from: files.source, to: files.target) {}
        try files.expectVersion("new")
        try FileManager.default.removeItem(at: files.target)
        try await BundleInstall.copy(from: files.source, to: files.target) {}
        try files.expectVersion("new")
    }
    #endif

    @Test func administratorCopyPreservesPreviousAppOnFailure() throws {
        let files = try Fixture()
        defer { files.clean() }
        let script = BundleInstall.administratorCommand(source: files.source, destination: files.target)
        // Run only in the fixture, without requesting elevation or inspecting real processes.
        let busy = script.replacingOccurrences(of: "/usr/bin/pgrep -x HoloDisc", with: "true")
        let idle = script.replacingOccurrences(of: "/usr/bin/pgrep -x HoloDisc", with: "false")
        #expect(try files.run(busy) == 75)
        try files.expectVersion("old")
        #expect(try files.run(idle.replacingOccurrences(of: "/usr/bin/ditto", with: "false")) != 0)
        try files.expectVersion("old")
        let failedMove = idle.replacingOccurrences(of: "/bin/mv -n \"$stage/HoloDisc.app\"", with: "false")
        #expect(try files.run(failedMove) != 0)
        try files.expectVersion("old")
        #expect(try files.run(idle) == 0)
        try files.expectVersion("new")
    }

    @Test func competingInstallDoesNotNestTheAppOrDeleteTheBackup() throws {
        let files = try Fixture()
        defer { files.clean() }
        let script = BundleInstall.administratorCommand(source: files.source, destination: files.target)
            .replacingOccurrences(of: "/usr/bin/pgrep -x HoloDisc", with: "false")
            .replacingOccurrences(of: "if ! /bin/mv -n", with: "mkdir \"$target\"\nif ! /bin/mv -n")
        #expect(try files.run(script) == 76)
        let fm = FileManager.default
        #expect(try fm.contentsOfDirectory(atPath: files.target.path).isEmpty)
        let stage = try #require(fm.contentsOfDirectory(at: files.root, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix(".HoloDisc.") })
        let old = stage.appendingPathComponent("Old.app/version")
        #expect(try String(contentsOf: old, encoding: .utf8) == "old")
    }

    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("HoloDisc QA's \(UUID())")
        var source: URL { root.appendingPathComponent("Source.app") }
        var target: URL { root.appendingPathComponent("HoloDisc.app") }

        init() throws {
            for (url, version) in [(source, "new"), (target, "old")] {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                try version.write(to: url.appendingPathComponent("version"), atomically: true, encoding: .utf8)
            }
        }

        func clean() { try? FileManager.default.removeItem(at: root) }

        func expectVersion(_ version: String) throws {
            let contents = try FileManager.default.contentsOfDirectory(atPath: root.path)
            #expect(contents.sorted() == ["HoloDisc.app", "Source.app"])
            #expect(try String(contentsOf: target.appendingPathComponent("version"), encoding: .utf8) == version)
        }

        func run(_ script: String) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            #if os(macOS)
            process.arguments = ["-c", script]
            #else
            process.arguments = ["-c", script.replacingOccurrences(of: "/usr/bin/ditto", with: "/bin/cp -R")]
            #endif
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }
    }
}
