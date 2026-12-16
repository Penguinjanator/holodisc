import Darwin
import Foundation
import Testing
@testable import HoloDiscCore

struct AppUpdaterTests {
    private let name = "HoloDisc-2.10.0-macOS-universal.zip"
    private var asset: String {
        """
        {"name":"\(name)","state":"uploaded","size":3,
         "digest":"sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
         "browser_download_url":"https://github.com/blosmo/holodisc/releases/download/v2.10.0/\(name)"}
        """
    }

    private func release(_ assets: String) -> String {
        """
        {"draft":false,"prerelease":false,"tag_name":"v2.10.0","assets":[\(assets)]}
        """
    }

    private func select(_ json: String, current: String = "2.9.9") throws -> StableUpdate? {
        try StableUpdate.select(from: Data(json.utf8), current: current)
    }

    @Test func onlyStableNewerReleasesWithAnExactPackage() throws {
        let json = release(asset)
        #expect(try select(json)?.version == "2.10.0")
        #expect(try select(json, current: "2.10.0") == nil)
        #expect(try select(json, current: "3.0.0") == nil)
        for tag in ["v2.10.0-beta", "2.10.0", "v2.010.0", "v2.10", "v2.+10.0", "v2.10.0.0"] {
            #expect(throws: UpdateError.self) {
                try select(json.replacingOccurrences(of: "v2.10.0", with: tag))
            }
        }
        for bad in [release(""), release(asset.replacingOccurrences(of: ".zip", with: ".dmg")), release("\(asset),\(asset)"),
                    json.replacingOccurrences(of: "draft\":false", with: "draft\":true"),
                    json.replacingOccurrences(of: "prerelease\":false", with: "prerelease\":true"),
                    json.replacingOccurrences(of: "uploaded", with: "pending"),
                    json.replacingOccurrences(of: "github.com", with: "github.com.evil.example"),
                    json.replacingOccurrences(of: "sha256", with: "sha512"),
                    json.replacingOccurrences(of: "size\":3", with: "size\":536870913")] {
            #expect(throws: UpdateError.self) { try select(bad, current: "2.10.0") }
        }
        #expect(throws: UpdateError.self) {
            try StableUpdate.select(from: Data(count: 1_048_577), current: "2.9.9")
        }
    }

    @Test func remindersAreValidatedAfterRestartAndComparedBeforeDownload() throws {
        let offer = try #require(try select(release(asset)))
        #expect(StableUpdate.restored(offer.reminder, current: "2.9.9") == offer)
        #expect(StableUpdate.restored(offer.reminder, current: "2.10.0") == nil)
        #expect(StableUpdate.restored(Data("{}".utf8), current: "2.9.9") == nil)
        let newer = release(asset).replacingOccurrences(of: "2.10.0", with: "2.10.1")
        #expect(try select(newer) != offer)
        #expect(try select(release(asset.replacingOccurrences(of: "ba7816", with: "aa7816"))) != offer)
        let withdrawn = release(asset).replacingOccurrences(of: "2.10.0", with: "2.9.9")
        #expect(try select(withdrawn) == nil)
    }

    @Test func stableBuildsCheckDailyUnlessDisabled() {
        let now = Date()
        #expect(StableUpdate.dailyEnabled(nil))
        #expect(StableUpdate.dailyEnabled(true))
        #expect(!StableUpdate.dailyEnabled(false))
        #expect(StableUpdate.checkDue(enabled: true, lastCheck: now.addingTimeInterval(3600), now: now))
        #expect(!StableUpdate.checkDue(enabled: false, lastCheck: nil, now: now))
        #expect(StableUpdate.checkDue(enabled: true, lastCheck: nil, now: now))
        #expect(!StableUpdate.checkDue(enabled: true, lastCheck: now.addingTimeInterval(-86_399), now: now))
        #expect(StableUpdate.checkDue(enabled: true, lastCheck: now.addingTimeInterval(-86_400), now: now))
        #expect(!StableUpdate.allowsUpdates(bundleID: "org.holodisc.studio.nightly", environment: [:]))
        for key in ["HOLODISC_E2E_FLOW", "HOLODISC_SUPPORT_DIR", "HOLODISC_SNAPSHOT_QA",
                    "XCTestConfigurationFilePath", "XCODE_RUNNING_FOR_PREVIEWS"] {
            #expect(!StableUpdate.allowsUpdates(bundleID: "org.holodisc.studio", environment: [key: "1"]))
        }
    }

    @Test func failedRelaunchRestoresTheInstalledApp() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let install = UpdateInstall(destination: root.appendingPathComponent("HoloDisc.app"))
        #expect(!install.supported)
        try manager.createDirectory(at: install.staged, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: install.destination, withIntermediateDirectories: false)
        func marker(_ app: URL) -> URL { app.appendingPathComponent("version") }
        try Data("old".utf8).write(to: marker(install.destination))
        try Data("new".utf8).write(to: marker(install.staged))
        #expect(throws: CancellationError.self) {
            try install.replaceAndLaunch { app in
                let installed = try Data(contentsOf: marker(app))
                #expect(installed == Data("new".utf8))
                throw CancellationError()
            }
        }
        #expect(try Data(contentsOf: marker(install.destination)) == Data("old".utf8))
        #expect(try Data(contentsOf: marker(install.staged)) == Data("new".utf8))
        try install.replaceAndLaunch { app in
            #expect(app == install.destination)
            let installed = try Data(contentsOf: marker(app))
            #expect(installed == Data("new".utf8))
        }
        #expect(try Data(contentsOf: marker(install.destination)) == Data("new".utf8))
    }

    @Test func offlineIsAnError() async {
        await #expect(throws: URLError.self) {
            try await StableUpdate.latest(current: "2.9.9") { throw URLError(.notConnectedToInternet) }
        }
    }

    @Test func redirectsStayOnTheExpectedHosts() throws {
        #expect(UpdateTransfer.permits(StableUpdate.metadataURL, binary: false))
        #expect(!UpdateTransfer.permits(StableUpdate.metadataURL, binary: true))
        let cdn = try #require(URL(string: "https://release-assets.githubusercontent.com/file?signature=123"))
        #expect(UpdateTransfer.permits(cdn, binary: true))
        #expect(!UpdateTransfer.permits(cdn, binary: false))
        for value in ["http://github.com", "https://github.com:123", "https://github.com.example",
                      "https://user:token@github.com", "https://github.com@evil.example"] {
            let url = try #require(URL(string: value))
            #expect(!UpdateTransfer.permits(url, binary: true))
        }
    }

    @Test func swappingThePartialCannotPublishOrDeleteTheReplacement() throws {
        let update = try #require(try select(release(asset)))
        let manager = FileManager.default
        let dir = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: dir) }
        let file = try UpdateFile(update: update, directory: dir)
        try file.append(Data("abc".utf8))
        let partial = try #require(try manager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)
        try manager.removeItem(at: partial)
        try Data("xyz".utf8).write(to: partial)
        #expect(throws: UpdateError.self) { try file.publish() }
        file.discard()
        #expect(try Data(contentsOf: partial) == Data("xyz".utf8))
        #expect(!manager.fileExists(atPath: dir.appendingPathComponent(name).path))
    }

    @Test func verifiedFileIsQuarantinedAndCannotReplaceFilesOrSymlinks() throws {
        let update = try #require(try select(release(asset)))
        let manager = FileManager.default
        let dir = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: dir) }
        let existing = dir.appendingPathComponent(name)
        try Data("keep".utf8).write(to: existing)
        let stem = existing.deletingPathExtension().lastPathComponent
        let symlink = dir.appendingPathComponent("\(stem) (1).zip")
        try manager.createSymbolicLink(at: symlink, withDestinationURL: dir.appendingPathComponent("absent"))
        for bad in ["ab", "bad", "abcd"] {
            let partial = try UpdateFile(update: update, directory: dir)
            defer { partial.discard() }
            #expect(throws: UpdateError.self) {
                try partial.append(Data(bad.utf8))
                _ = try partial.publish()
            }
        }
        #expect(try manager.contentsOfDirectory(atPath: dir.path).count == 2)
        let file = try UpdateFile(update: update, directory: dir)
        defer { file.discard() }
        #expect(file.percent == 0)
        try file.append(Data("a".utf8))
        #expect(file.percent == 33)
        try file.append(Data("bc".utf8))
        #expect(file.percent == 100)
        let saved = try file.publish()
        #expect(saved.lastPathComponent == "\(stem) (2).zip")
        #expect(try Data(contentsOf: existing) == Data("keep".utf8))
        #expect(try manager.destinationOfSymbolicLink(atPath: symlink.path) == dir.appendingPathComponent("absent").path)
        #expect(try Data(contentsOf: saved) == Data("abc".utf8))
        #expect(getxattr(saved.path, "com.apple.quarantine", nil, 0, 0, 0) > 0)
    }

    @Test func openingRequiresTheOriginalQuarantinedBytesAndARegularFile() async throws {
        let update = try #require(try select(release(asset)))
        let manager = FileManager.default
        let dir = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: dir) }
        let file = try UpdateFile(update: update, directory: dir)
        defer { file.discard() }
        try file.append(Data("abc".utf8))
        let saved = try file.publish()
        try await update.withVerifiedDownload(at: saved) { url in
            #expect(url == saved)
        }

        let link = dir.appendingPathComponent("redirect.zip")
        try manager.createSymbolicLink(at: link, withDestinationURL: saved)
        for url in [link, dir.appendingPathComponent("missing.zip")] {
            await #expect(throws: UpdateError.self) {
                try await update.withVerifiedDownload(at: url) { _ in Issue.record("Unexpected open") }
            }
        }

        let writer = try FileHandle(forWritingTo: saved)
        defer { try? writer.close() }
        for bytes in ["xyz", "abcd", "a"] {
            try writer.truncate(atOffset: 0)
            try writer.write(contentsOf: Data(bytes.utf8))
            await #expect(throws: UpdateError.self) {
                try await update.withVerifiedDownload(at: saved) { _ in Issue.record("Unexpected open") }
            }
        }
    }
}
