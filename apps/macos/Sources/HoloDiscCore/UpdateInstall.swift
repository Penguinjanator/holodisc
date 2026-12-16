import Darwin
import Foundation

/// A private, same-volume stage. The updater can only exchange the running
/// HoloDisc.app with a newer signed Studio bundle, never an arbitrary path.
public struct UpdateInstall: Sendable {
    public let directory: URL
    public let destination: URL
    public let id: UUID
    public var staged: URL { directory.appendingPathComponent("HoloDisc.app") }

    public init(destination: URL, id: UUID = UUID()) {
        self.destination = destination
        self.id = id
        directory = destination.deletingLastPathComponent()
            .appendingPathComponent(".HoloDisc.update.\(id.uuidString)", isDirectory: true)
    }

    public var supported: Bool {
        let parent = destination.deletingLastPathComponent().standardizedFileURL.path
        let userApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        return destination.lastPathComponent == "HoloDisc.app" &&
            (parent == "/Applications" || parent == userApps.standardizedFileURL.path) &&
            destination.resolvingSymlinksInPath().path == destination.standardizedFileURL.path
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw UpdateError.invalidPackage
        }
    }

    public func prepare(_ update: StableUpdate, at archive: URL) async throws {
        try await update.withVerifiedDownload(at: archive) { url in
            try Self.run("/usr/bin/ditto", ["-x", "-k", "--qtn", url.path, directory.path])
        }
        try Task.checkCancellation()
        try validate(version: update.version)
    }

    private func validate(version: String) throws {
        var info = stat()
        guard supported, lstat(directory.path, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), info.st_mode & 0o077 == 0,
              staged.resolvingSymlinksInPath().path == staged.path else { throw UpdateError.invalidPackage }
        let requirement = #"anchor apple generic and identifier "org.holodisc.studio" and certificate leaf[subject.OU] = "43YJ24LCX2" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"#
        // The helper and widgets have their own identifiers. Check the Studio
        // requirement on the outer app, then verify every nested signature.
        try Self.run("/usr/bin/codesign", ["--verify", "--all-architectures", "-R=" + requirement, staged.path])
        try Self.run("/usr/bin/codesign", ["--verify", "--strict", "--deep", "--all-architectures", staged.path])
        try Self.run("/usr/sbin/spctl", ["--assess", "--type", "execute", staged.path])
        let data = try Data(contentsOf: staged.appendingPathComponent("Contents/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        guard plist?["CFBundleShortVersionString"] as? String == version,
              plist?["CFBundleIdentifier"] as? String == "org.holodisc.studio",
              plist?["CFBundleExecutable"] as? String == "HoloDisc" else { throw UpdateError.invalidPackage }
    }

    /// Exchange both directory entries in one filesystem operation. If Launch
    /// Services rejects the new app, exchange them back before reporting failure.
    private func exchange() throws {
        guard renamex_np(staged.path, destination.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func replaceAndLaunch(launch: (URL) throws -> Void) throws {
        try exchange()
        do {
            try launch(destination)
        } catch {
            try exchange()
            throw error
        }
    }

    public func finish(version: String, canReplace: () -> Bool) throws {
        try validate(version: version)
        guard canReplace() else { throw UpdateError.invalidPackage }
        try replaceAndLaunch { try Self.run("/usr/bin/open", ["-n", $0.path]) }
        try? FileManager.default.removeItem(at: directory)
    }
}
