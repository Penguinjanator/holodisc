import CryptoKit
import Darwin
import Foundation

public enum UpdateError: Error {
    case invalidRelease, invalidResponse, invalidPackage, insufficientSpace, collision
}

/// Only a validated GitHub release can produce a download request.
public struct StableUpdate: Sendable, Equatable {
    public let version: String
    public let url: URL
    let size: Int
    let digest: String
    static let metadataURL = URL(string: "https://api.github.com/repos/blosmo/holodisc/releases/latest")!
    static let metadataLimit = 1 << 20
    static let packageLimit = 512 << 20

    private struct Release: Codable {
        let tag_name: String
        let draft, prerelease: Bool
        let assets: [Asset]

        struct Asset: Codable {
            let name, state, browser_download_url: String
            let size: Int
            let digest: String?
        }
    }

    private static func components(_ value: String) throws -> [Int] {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { throw UpdateError.invalidRelease }
        return try parts.map {
            guard let n = Int($0), n >= 0, String(n) == $0 else { throw UpdateError.invalidRelease }
            return n
        }
    }

    static func select(from data: Data, current: String) throws -> StableUpdate? {
        guard data.count <= metadataLimit else { throw UpdateError.invalidResponse }
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard !release.draft, !release.prerelease, release.tag_name.hasPrefix("v") else {
            throw UpdateError.invalidRelease
        }
        let version = String(release.tag_name.dropFirst())
        let candidate = try components(version)
        let installed = try components(current)
        let name = "HoloDisc-\(version)-macOS-universal.dmg"
        let path = "https://github.com/blosmo/holodisc/releases/download/v\(version)/\(name)"
        let matches = release.assets.filter { $0.name == name }
        guard matches.count == 1, let asset = matches.first, asset.state == "uploaded",
              asset.browser_download_url == path, let url = URL(string: path),
              (1...packageLimit).contains(asset.size), let digest = asset.digest,
              digest.hasPrefix("sha256:"), digest.utf8.count == 71,
              digest.dropFirst(7).utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw UpdateError.invalidRelease }
        guard installed.lexicographicallyPrecedes(candidate) else { return nil }
        return StableUpdate(version: version, url: url, size: asset.size, digest: String(digest.dropFirst(7)))
    }

    /// Keep a small, validated reminder across restarts. Never persist an executable path.
    public var reminder: Data? {
        let asset = Release.Asset(name: url.lastPathComponent, state: "uploaded",
                                  browser_download_url: url.absoluteString, size: size, digest: "sha256:" + digest)
        return try? JSONEncoder().encode(Release(tag_name: "v" + version, draft: false,
                                                 prerelease: false, assets: [asset]))
    }

    public static func restored(_ data: Data?, current: String) -> StableUpdate? {
        guard let data else { return nil }
        return try? select(from: data, current: current)
    }

    public static func allowsUpdates(bundleID: String?, environment: [String: String]) -> Bool {
        bundleID == "org.holodisc.studio" &&
        ["HOLODISC_SNAPSHOT_QA", "HOLODISC_E2E_FLOW", "HOLODISC_SUPPORT_DIR", "HOLODISC_VERIFY_LIVE_ACTIVITY",
         "XCTestConfigurationFilePath", "XCTestBundlePath", "XCODE_RUNNING_FOR_PREVIEWS"].allSatisfy {
            environment[$0] == nil
        }
    }

    public static func dailyEnabled(_ preference: Bool?) -> Bool { preference ?? true }

    public static func checkDue(enabled: Bool, lastCheck: Date?, now: Date) -> Bool {
        enabled && (lastCheck.map { now < $0 || now.timeIntervalSince($0) >= 86_400 } ?? true)
    }

    public static func latest(current: String) async throws -> StableUpdate? {
        try await latest(current: current) { try await UpdateTransfer(package: nil).fetch() }
    }

    static func latest(current: String, fetch: () async throws -> Data) async throws -> StableUpdate? {
        try await select(from: fetch(), current: current)
    }

    public func download(progress: @escaping @Sendable (Int) -> Void) async throws -> URL {
        let directory = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: false)
        let file = try UpdateFile(update: self, directory: directory)
        defer { file.discard() }
        _ = try await UpdateTransfer(package: file, progress: progress).fetch()
        try Task.checkCancellation()
        return try file.publish()
    }

    /// Hash off the main thread. Keep the descriptor open through the final path
    /// identity check and the synchronous handoff to Launch Services.
    public func withVerifiedDownload(at file: URL, perform: @MainActor @Sendable (URL) -> Void) async throws {
        guard file.isFileURL, file.pathExtension == "dmg",
              try file.deletingLastPathComponent().resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
        else { throw UpdateError.invalidPackage }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw UpdateError.invalidPackage }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_size == size,
              fgetxattr(fd, "com.apple.quarantine", nil, 0, 0, 0) > 0 else { throw UpdateError.invalidPackage }
        var hash = SHA256()
        var remaining = size
        while remaining > 0 {
            try Task.checkCancellation()
            guard let data = try handle.read(upToCount: min(remaining, 1 << 20)), !data.isEmpty
            else { throw UpdateError.invalidPackage }
            hash.update(data: data)
            remaining -= data.count
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == digest
        else { throw UpdateError.invalidPackage }
        let original = info
        try await MainActor.run {
            try Task.checkCancellation()
            var current = stat()
            guard lstat(file.path, &current) == 0, current.st_dev == original.st_dev,
                  current.st_ino == original.st_ino, current.st_size == original.st_size,
                  current.st_ctimespec.tv_sec == original.st_ctimespec.tv_sec,
                  current.st_ctimespec.tv_nsec == original.st_ctimespec.tv_nsec
            else { throw UpdateError.invalidPackage }
            perform(file)
        }
    }
}

/// One writer, owned by a serial URLSession delegate until the transfer finishes.
final class UpdateFile {
    let update: StableUpdate
    private let partial: URL
    private let handle: FileHandle
    private var hash = SHA256()
    private var written = 0

    init(update: StableUpdate, directory: URL) throws {
        self.update = update
        let values = try directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                            .volumeAvailableCapacityKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true,
              (values.volumeAvailableCapacityForImportantUsage ?? Int64(values.volumeAvailableCapacity ?? 0)) >= update.size
        else { throw UpdateError.insufficientSpace }
        partial = directory.appendingPathComponent(".HoloDisc-\(UUID().uuidString).partial")
        let fd = open(partial.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw UpdateError.invalidPackage }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    var percent: Int { written * 100 / update.size }

    func append(_ data: Data) throws {
        guard data.count <= update.size - written else { throw UpdateError.invalidPackage }
        try handle.write(contentsOf: data)
        hash.update(data: data)
        written += data.count
    }

    private func owns(_ url: URL, size: Int? = nil) -> Bool {
        var source = stat()
        var target = stat()
        guard fstat(handle.fileDescriptor, &source) == 0, lstat(url.path, &target) == 0,
              target.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              source.st_dev == target.st_dev, source.st_ino == target.st_ino else { return false }
        return size.map { target.st_size == $0 } ?? true
    }

    func publish() throws -> URL {
        guard written == update.size, owns(partial, size: written),
              hash.finalize().map({ String(format: "%02x", $0) }).joined() == update.digest
        else { throw UpdateError.invalidPackage }

        // Quarantine the verified inode before it gets a visible .dmg name. Fail closed
        // on filesystems that cannot retain quarantine or publish without replacing.
        let quarantine = "0081;\(String(Int(Date().timeIntervalSince1970), radix: 16));HoloDisc;\(UUID().uuidString)"
        let result = quarantine.withCString {
            fsetxattr(handle.fileDescriptor, "com.apple.quarantine", $0, quarantine.utf8.count, 0, XATTR_CREATE)
        }
        guard result == 0 else { throw UpdateError.invalidPackage }
        try handle.synchronize()
        let stem = update.url.deletingPathExtension().lastPathComponent
        for index in 0..<100 {
            let name = index == 0 ? "\(stem).dmg" : "\(stem) (\(index)).dmg"
            let destination = partial.deletingLastPathComponent().appendingPathComponent(name)
            // link(2) is atomic and treats even a dangling destination symlink as occupied.
            guard owns(partial, size: written) else { throw UpdateError.invalidPackage }
            if link(partial.path, destination.path) == 0 {
                guard owns(destination, size: written) else { throw UpdateError.invalidPackage }
                return destination
            }
            guard errno == EEXIST else { throw UpdateError.invalidPackage }
        }
        throw UpdateError.collision
    }

    func discard() {
        if owns(partial) { unlink(partial.path) }
        try? handle.close()
    }
}
