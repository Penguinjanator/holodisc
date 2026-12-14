import CryptoKit
import Foundation
import simd

// MARK: - Errors

public enum ProjectStoreError: Error, LocalizedError, Equatable {
    /// The named item is not a `.holodisc` package folder, or nothing is there.
    case notAProject(String)
    /// The package lacks a file it needs; the value is its path inside the package, e.g. `project.json`.
    case missingFile(String)
    /// The package was saved with a newer schema than `ProjectStore.schemaVersion`.
    case unsupportedSchema(Int)
    /// A file of the package cannot be used: bad JSON, magic, counts, bounds or length.
    case corrupt(file: String, reason: String)
    /// A save or archive did not happen and what was on disk is untouched; the value is the message to show.
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notAProject(let name): "“\(name)” can’t be found or is not a HoloDisc project."
        case .missingFile(let path): "This project is incomplete: “\(path)” is missing."
        case .unsupportedSchema(let version):
            "This project was saved by a newer version of HoloDisc (format \(version)). Update HoloDisc to open it."
        case .corrupt(let file, let reason): "“\(file)” in this project is damaged: \(reason)."
        case .writeFailed(let message): message
        }
    }
}

// MARK: - Project store

/// What `ProjectStore.load` read back.
public struct ProjectDocument: Sendable, Hashable {
    public var project: DiscProject
    /// When the package was written (kept to the second).
    public var savedAt: Date
    public var schemaVersion: Int

    public init(project: DiscProject, savedAt: Date, schemaVersion: Int = ProjectStore.schemaVersion) {
        self.project = project
        self.savedAt = savedAt
        self.schemaVersion = schemaVersion
    }
}

/// HoloDisc projects on disk. A project is a `<Name>.holodisc` package folder holding `project.json`
/// (settings, layers, animation, media references) and `assets/` with one binary file per mesh, bitmap
/// and flipbook frame. A save replaces the package as a whole and never leaves it half-written.
public struct ProjectStore: Sendable, Hashable {
    public static let fileExtension = "holodisc"
    public static let schemaVersion = 1
    public static let maxRecentProjects = 10
    /// Uniform type identifier of a `.holodisc` package.
    public static let contentTypeIdentifier = "org.holodisc.project"

    static let projectFileName = "project.json"
    static let assetsFolder = "assets"
    /// Largest side `decodeBitmap` accepts and `save` stores.
    static let maxBitmapDimension = 16_384

    /// Root of the app's data (`~/Library/Application Support/HoloDisc`; tests pass a temp directory).
    public let baseDirectory: URL

    public init(baseDirectory: URL = HoloDiscPaths.applicationSupport()) {
        self.baseDirectory = baseDirectory
    }

    /// The store in the app's own data directory.
    public static let standard = ProjectStore()

    public var projectsDirectory: URL { baseDirectory.appending(path: "Projects", directoryHint: .isDirectory) }
    /// Where unnamed work is auto-saved.
    public var autosaveURL: URL { projectsDirectory.appending(path: "Autosave.\(Self.fileExtension)") }
    /// Where `archiveAutosave` keeps earlier unnamed projects.
    public var archiveDirectory: URL { projectsDirectory.appending(path: "Archive", directoryHint: .isDirectory) }
    public var recentProjectsURL: URL { baseDirectory.appending(path: "RecentProjects.json") }
    public static var autosaveURL: URL { standard.autosaveURL }
}

// MARK: - Package I/O

extension ProjectStore {
    /// How one save put the project's asset files in place.
    struct SaveSummary: Equatable {
        /// Files cloned from the package being replaced because their bytes had not changed.
        var reusedAssets = 0
        var writtenAssets = 0
    }

    /// True when the URL has the `.holodisc` extension, in any case. Does not look at the disk.
    public static func isProjectPackage(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == fileExtension
    }

    /// Writes `project` as the package at `url`, replacing a package already there in a single step:
    /// the new one is staged next to it and swapped in, so a failure at any point leaves the previous
    /// package complete. Asset files that have not changed are cloned from it instead of rewritten.
    /// Media files are referenced where they are, not copied. Synchronous; safe to call from any thread.
    ///
    /// Every failure is a `.writeFailed` with the message to show: `url` does not name a `.holodisc`
    /// package, the disk refuses, or a layer holds data that could not be read back.
    public static func save(_ project: DiscProject, to url: URL, savedAt: Date = Date()) throws {
        try save(project, to: url, savedAt: savedAt, beforeCommit: { _ in })
    }

    /// `save(_:to:savedAt:)` with a hook for tests: `beforeCommit` gets the completely staged package
    /// just before it is swapped in, and can throw to make the save fail at that point.
    @discardableResult
    static func save(_ project: DiscProject, to url: URL, savedAt: Date,
                     beforeCommit: (_ staging: URL) throws -> Void) throws -> SaveSummary {
        guard url.isFileURL else { throw saveFailure("“\(url.absoluteString)” is not a place on a disk.") }
        let target = try packageLocation(url)
        let fm = FileManager.default
        let staging = target.deletingLastPathComponent()
            .appending(path: ".tmp-\(UUID().uuidString).\(fileExtension)", directoryHint: .isDirectory)
        do {
            let assets = staging.appending(path: assetsFolder, directoryHint: .isDirectory)
            try fm.createDirectory(at: assets, withIntermediateDirectories: true)
            var stager = AssetStager(directory: assets,
                                     previous: target.appending(path: assetsFolder, directoryHint: .isDirectory))
            let file = try ProjectFile(project, savedAt: savedAt, assets: &stager)
            let json = staging.appending(path: projectFileName)
            try makeEncoder().encode(file).write(to: json)
            // Every staged file is synced; the barrier after this last one keeps the swap below, which
            // removes the previous package, from reaching the disk ahead of them if the power fails.
            try sync(json, barrier: true)
            try beforeCommit(staging)
            try commit(staging, to: target)
            return stager.summary
        } catch {
            try? fm.removeItem(at: staging)
            if let error = error as? ProjectStoreError { throw error }
            // Cocoa names the hidden staging folder; the user only knows the package it was to become.
            throw saveFailure(writeFailureReason(error).replacingOccurrences(of: staging.lastPathComponent,
                                                                             with: target.lastPathComponent))
        }
    }

    /// Puts the staged package in place in one step: a rename when nothing is there yet, a swap when
    /// there is. One at a time: of two first saves of one package, the later rename would fail.
    private static func commit(_ staging: URL, to target: URL) throws {
        try commitLock.withLock {
            let fm = FileManager.default
            if fm.fileExists(atPath: target.path) {
                _ = try fm.replaceItemAt(target, withItemAt: staging)
            } else {
                try fm.moveItem(at: staging, to: target)
            }
        }
    }

    private static let commitLock = NSLock()

    private static func saveFailure(_ cause: String) -> ProjectStoreError {
        .writeFailed("The project couldn’t be saved. \(cause)")
    }

    /// Reads the package at `url`. All or nothing: a missing or damaged file throws (`.notAProject`,
    /// `.missingFile`, `.unsupportedSchema`, `.corrupt`) rather than returning part of the project.
    /// Media files are not checked for existence. Synchronous; safe to call from any thread.
    public static func load(from url: URL) throws -> ProjectDocument {
        guard url.isFileURL, isProjectPackage(url), isDirectory(url.path) else {
            throw ProjectStoreError.notAProject(url.lastPathComponent)
        }
        let json = try read(projectFileName, in: url)
        let file: ProjectFile
        do {
            file = try makeDecoder().decode(ProjectFile.self, from: json)
        } catch let error as DecodingError {
            throw ProjectStoreError.corrupt(file: projectFileName, reason: jsonDefect(error, in: json))
        }
        var assets = AssetLoader(package: url)
        let project = try file.project(assets: &assets)
        // A file without a readable `savedAt` is dated by the file itself.
        let written = try? FileManager.default.attributesOfItem(atPath: url.appending(path: projectFileName).path)
        let savedAt = file.savedAt ?? (written?[.modificationDate] as? Date) ?? .distantPast
        return ProjectDocument(project: project, savedAt: savedAt, schemaVersion: file.schemaVersion)
    }

    /// Where the package to write really is. Anything but a `.holodisc` is refused, before the disk is
    /// touched: the swap replaces whatever is at the target, and that must never be an ordinary folder.
    /// A symlinked package is replaced at its destination, because `replaceItemAt` cannot swap through
    /// a link — and only when the destination is a `.holodisc` too.
    private static func packageLocation(_ url: URL) throws -> URL {
        let name = url.lastPathComponent
        guard isProjectPackage(url) else {
            throw saveFailure("“\(name)” is not a “.\(fileExtension)” project file.")
        }
        guard fileType(url) == .typeSymbolicLink else { return url }
        let destination = url.resolvingSymlinksInPath()
        // A link that leads nowhere resolves to itself.
        guard fileType(destination) != .typeSymbolicLink else {
            throw saveFailure("“\(name)” is a link to a project that can’t be found.")
        }
        guard isProjectPackage(destination) else {
            throw saveFailure("“\(name)” is a link to “\(destination.lastPathComponent)”, which is not a project file.")
        }
        return destination
    }

    /// What is at `url` itself (a link is not followed); nil when nothing is.
    private static func fileType(_ url: URL) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
    }

    /// Hands a staged file's data to the disk; with `barrier`, ahead of everything written after it.
    fileprivate static func sync(_ file: URL, barrier: Bool = false) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        // The barrier request syncs the file as well. A volume without barriers refuses it.
        if !barrier || fcntl(handle.fileDescriptor, F_BARRIERFSYNC) != 0 { try handle.synchronize() }
    }

    /// One file of a package, by its path inside it: `.missingFile` when absent, `.corrupt` when it is
    /// not a plain file in plain folders (a link could lead out of the package, a pipe would never end).
    fileprivate static func read(_ path: String, in package: URL) throws -> Data {
        var url = package
        let components = path.split(separator: "/")
        for (position, component) in components.enumerated() {
            url = url.appending(path: component)
            guard let type = fileType(url) else { throw ProjectStoreError.missingFile(path) }
            guard type == (position == components.count - 1 ? .typeRegular : .typeDirectory) else {
                throw ProjectStoreError.corrupt(file: path, reason: "it is not a regular file inside the project")
            }
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            throw ProjectStoreError.corrupt(file: path, reason: "it cannot be read")
        }
        return data
    }

    /// True for `assets/<name>` with `<name>` a single path component. References come from
    /// `project.json` and are untrusted; they are checked on the UTF-8 bytes the file system sees.
    static func isPlainAssetReference(_ reference: String) -> Bool {
        let prefix = Array("\(assetsFolder)/".utf8)
        let bytes = Array(reference.utf8)
        guard bytes.starts(with: prefix) else { return false }
        let name = bytes.dropFirst(prefix.count)
        return !name.isEmpty && !name.contains(UInt8(ascii: "/")) && !name.contains(0)
            && !name.elementsEqual(".".utf8) && !name.elementsEqual("..".utf8)
    }

    /// Stops a save before it stores data that `load` would refuse to read back.
    fileprivate static func requireStorable(_ defect: String?, in owner: String) throws {
        guard let defect else { return }
        throw saveFailure("\(owner) has damaged data: \(defect). Remove it or import it again.")
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        // A stray NaN in one slider value must not make the whole project unsaveable.
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "Infinity",
                                                                      negativeInfinity: "-Infinity", nan: "NaN")
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "Infinity",
                                                                        negativeInfinity: "-Infinity", nan: "NaN")
        return decoder
    }

    /// What is wrong with the `project.json` text `json`, in terms of its own keys.
    private static func jsonDefect(_ error: DecodingError, in json: Data) -> String {
        func name(_ path: [any CodingKey]) -> String {
            path.reduce(into: "") { text, key in
                if let index = key.intValue {
                    text += "[\(index)]"
                } else {
                    text += (text.isEmpty ? "" : ".") + key.stringValue
                }
            }
        }
        switch error {
        case .keyNotFound(let key, let context):
            return "“\(name(context.codingPath + [key]))” is missing"
        case .dataCorrupted(let context) where context.codingPath.isEmpty:
            // The decoder reports a number it cannot hold (2.5 copies) the same way as broken syntax.
            let isJSON = (try? JSONSerialization.jsonObject(with: json, options: .fragmentsAllowed)) != nil
            return isJSON ? "a number in it is too large or is not a whole number" : "it is not valid JSON"
        case .valueNotFound(_, let context), .typeMismatch(_, let context), .dataCorrupted(let context):
            guard !context.codingPath.isEmpty else { return "it does not describe a project" }
            return "“\(name(context.codingPath))” is not valid"
        @unknown default:
            return "it cannot be read"
        }
    }

    /// The cause of a failed write, in plainer words than Cocoa's for the causes a user can act on.
    private static func writeFailureReason(_ error: Error) -> String {
        switch (error as? CocoaError)?.code {
        case .fileWriteOutOfSpace: "The disk is full."
        case .fileWriteNoPermission: "You don’t have permission to save in that folder."
        case .fileWriteVolumeReadOnly: "The disk is read-only."
        default: error.localizedDescription
        }
    }
}

// MARK: - Asset codecs

extension ProjectStore {
    private static let meshMagic = Array("HDM1".utf8)
    private static let bitmapMagic = Array("HDB1".utf8)
    /// Magic plus two `UInt32` fields.
    private static let assetHeaderSize = 12

    /// `HDM1`: `"HDM1"`, `UInt32` vertex count, `UInt32` index count, then three `Float32` per vertex
    /// position, three per vertex normal and the `UInt32` indices — all little-endian. Normals are
    /// recomputed first when the mesh does not hold one per vertex.
    public static func encodeMesh(_ mesh: TriangleMesh) -> Data {
        let normals = storedNormals(mesh)
        var data = Data(count: assetHeaderSize + mesh.positions.count * 24 + mesh.indices.count * 4)
        data.withUnsafeMutableBytes { raw in
            raw.copyBytes(from: meshMagic)
            var offset = 4
            func put(_ word: UInt32) {
                raw.storeBytes(of: word.littleEndian, toByteOffset: offset, as: UInt32.self)
                offset += 4
            }
            put(UInt32(clamping: mesh.positions.count))
            put(UInt32(clamping: mesh.indices.count))
            for vectors in [mesh.positions, normals] {
                for v in vectors {
                    put(v.x.bitPattern)
                    put(v.y.bitPattern)
                    put(v.z.bitPattern)
                }
            }
            for index in mesh.indices { put(index) }
        }
        return data
    }

    /// Hard upper bounds on binary mesh assets so untrusted `.holodisc` files cannot exhaust memory.
    private static let maxMeshVertices: UInt32 = 10_000_000
    private static let maxMeshIndices: UInt32 = 30_000_000

    /// Reads `HDM1` data back, keeping the stored normals. Throws `.corrupt(file:reason:)` unless the
    /// magic matches, the length is exactly what the header promises, the indices form whole triangles
    /// of existing vertices and every position is finite.
    public static func decodeMesh(_ data: Data, file: String = "mesh") throws -> TriangleMesh {
        let (vertexCount, indexCount) = try assetHeader(data, magic: meshMagic, file: file)
        let promised = UInt64(assetHeaderSize) + UInt64(vertexCount) * 24 + UInt64(indexCount) * 4
        try requireLength(data.count, promised: promised, content: "\(vertexCount) vertices and \(indexCount) indices",
                          file: file)
        guard vertexCount <= maxMeshVertices, indexCount <= maxMeshIndices else {
            throw ProjectStoreError.corrupt(file: file, reason: "mesh exceeds maximum supported geometry limits")
        }
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], indices: [UInt32] = []
        data.withUnsafeBytes { raw in
            func word(_ offset: Int) -> UInt32 {
                UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            func vectors(from start: Int) -> [SIMD3<Float>] {
                (0..<Int(vertexCount)).map { vertex in
                    let offset = start + vertex * 12
                    return SIMD3(Float(bitPattern: word(offset)), Float(bitPattern: word(offset + 4)),
                                 Float(bitPattern: word(offset + 8)))
                }
            }
            let normalsStart = assetHeaderSize + Int(vertexCount) * 12
            let indicesStart = normalsStart + Int(vertexCount) * 12
            positions = vectors(from: assetHeaderSize)
            normals = vectors(from: normalsStart)
            indices = (0..<Int(indexCount)).map { word(indicesStart + $0 * 4) }
        }
        if let defect = meshDefect(positions: positions, indices: indices) {
            throw ProjectStoreError.corrupt(file: file, reason: defect)
        }
        return TriangleMesh(positions: positions, normals: normals, indices: indices)
    }

    /// `HDB1`: `"HDB1"`, little-endian `UInt32` width and height, then `width × height` luminance bytes
    /// and `width × height` alpha bytes.
    public static func encodeBitmap(_ bitmap: DesignBitmap) -> Data {
        var data = Data(capacity: assetHeaderSize + bitmap.luminance.count + bitmap.alpha.count)
        data.append(contentsOf: bitmapMagic)
        for value in [UInt32(clamping: bitmap.width), UInt32(clamping: bitmap.height)] {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: bitmap.luminance)
        data.append(contentsOf: bitmap.alpha)
        return data
    }

    /// Reads `HDB1` data back. Throws `.corrupt(file:reason:)` unless the magic matches, both sides are
    /// between 1 and 16 384 pixels and the length is exactly what the header promises.
    public static func decodeBitmap(_ data: Data, file: String = "bitmap") throws -> DesignBitmap {
        let header = try assetHeader(data, magic: bitmapMagic, file: file)
        let width = Int(header.0), height = Int(header.1)
        if let defect = bitmapSizeDefect(width: width, height: height) {
            throw ProjectStoreError.corrupt(file: file, reason: defect)
        }
        let pixels = width * height
        try requireLength(data.count, promised: UInt64(assetHeaderSize + 2 * pixels),
                          content: "a \(width) × \(height) image", file: file)
        return data.withUnsafeBytes { raw in
            DesignBitmap(width: width, height: height,
                         luminance: Array(raw[assetHeaderSize..<(assetHeaderSize + pixels)]),
                         alpha: Array(raw[(assetHeaderSize + pixels)...]))
        }
    }

    /// Why a mesh cannot be stored or was stored wrongly; nil when it is sound.
    static func meshDefect(positions: [SIMD3<Float>], indices: [UInt32]) -> String? {
        guard positions.count <= UInt32.max, indices.count <= UInt32.max else {
            return "it has more vertices or indices than a project can hold"
        }
        guard indices.count % 3 == 0 else {
            return "an index count of \(indices.count) is not a whole number of triangles"
        }
        if let i = indices.firstIndex(where: { $0 >= positions.count }) {
            return "index \(i) points at vertex \(indices[i]), beyond the vertex count of \(positions.count)"
        }
        if let v = positions.firstIndex(where: { !($0.x.isFinite && $0.y.isFinite && $0.z.isFinite) }) {
            return "vertex \(v) has a position that is not a finite number"
        }
        return nil
    }

    /// HDM1 preserves arbitrary normal bits, but model layers need finite normals for rendering.
    fileprivate static func normalDefect(_ mesh: TriangleMesh) -> String? {
        if let v = mesh.normals.firstIndex(where: { !($0.x.isFinite && $0.y.isFinite && $0.z.isFinite) }) {
            return "vertex \(v) has a normal that is not a finite number"
        }
        return nil
    }

    /// Why a bitmap cannot be stored; nil when it is sound.
    static func bitmapDefect(_ bitmap: DesignBitmap) -> String? {
        if let defect = bitmapSizeDefect(width: bitmap.width, height: bitmap.height) { return defect }
        let pixels = bitmap.width * bitmap.height
        guard bitmap.luminance.count == pixels, bitmap.alpha.count == pixels else {
            return "its pixel data does not match its \(bitmap.width) × \(bitmap.height) size"
        }
        return nil
    }

    private static func bitmapSizeDefect(width: Int, height: Int) -> String? {
        guard width > 0, height > 0, width <= maxBitmapDimension, height <= maxBitmapDimension else {
            return "an image size of \(width) × \(height) pixels is not valid (1 to \(maxBitmapDimension) per side)"
        }
        return nil
    }

    /// The normals to store: the mesh's own when it has one per vertex, else recomputed.
    private static func storedNormals(_ mesh: TriangleMesh) -> [SIMD3<Float>] {
        if mesh.normals.count == mesh.positions.count { return mesh.normals }
        // `recalculateNormals` subscripts positions unchecked; an index it would trap on gets flat
        // normals here (such a mesh is refused by `save` anyway).
        guard mesh.indices.allSatisfy({ $0 < mesh.positions.count }) else {
            return [SIMD3<Float>](repeating: SIMD3(0, 0, 1), count: mesh.positions.count)
        }
        var repaired = mesh
        repaired.recalculateNormals()
        return repaired.normals
    }

    /// Checks the magic and returns the two `UInt32` fields that follow it.
    private static func assetHeader(_ data: Data, magic: [UInt8], file: String) throws -> (UInt32, UInt32) {
        let expected = String(decoding: magic, as: UTF8.self)
        guard data.count >= assetHeaderSize else {
            throw ProjectStoreError.corrupt(
                file: file, reason: "it is \(data.count) bytes long, too short for its “\(expected)” header")
        }
        return try data.withUnsafeBytes { raw in
            let found = raw.prefix(magic.count)
            guard found.elementsEqual(magic) else {
                // Name what is there only when it reads as a tag: another asset's magic, say.
                let tag = String(decoding: found, as: UTF8.self)
                let isTag = found.allSatisfy { $0 < 0x80 } && tag.allSatisfy { $0.isLetter || $0.isNumber }
                let start = isTag ? "it starts with “\(tag)”, not" : "it does not start with"
                throw ProjectStoreError.corrupt(file: file, reason: "\(start) “\(expected)”")
            }
            return (UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self)),
                    UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
        }
    }

    /// The length must be exactly what the header promises, checked before anything is allocated.
    private static func requireLength(_ actual: Int, promised: UInt64, content: String, file: String) throws {
        guard UInt64(actual) != promised else { return }
        let fault = UInt64(actual) < promised ? "truncated" : "too long"
        throw ProjectStoreError.corrupt(
            file: file, reason: "it is \(fault): \(actual) bytes, but its header promises \(promised) for \(content)")
    }
}

// MARK: - Launch, archive, recents

extension ProjectStore {
    /// `lastDocumentPath` when it still names a `.holodisc` package on disk, else the autosave when it
    /// exists, else nil (start from the starter project).
    public func launchDocumentURL(lastDocumentPath: String?) -> URL? {
        if let path = lastDocumentPath, !path.isEmpty {
            let url = Self.packageURL(path)
            if Self.isProjectPackage(url), Self.isDirectory(path) { return url }
        }
        return FileManager.default.fileExists(atPath: autosaveURL.path) ? autosaveURL : nil
    }

    /// Move the autosave package into `Archive/<yyyyMMdd-HHmmss>-<slug>.holodisc` (local time, the slug
    /// from the project title, `-2`, `-3`… when the name is taken); nil when there is no autosave.
    /// The package is only renamed, never read in full, so a damaged autosave is archived too.
    /// Throws `.writeFailed` when it cannot be moved.
    @discardableResult
    public func archiveAutosave(now: Date = Date()) throws -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: autosaveURL.path) else { return nil }
        let title = (try? Self.read(Self.projectFileName, in: autosaveURL))
            .flatMap { try? JSONDecoder().decode(TitleOnly.self, from: $0) }?.title ?? ""
        let stem = "\(Self.archiveStamp(now))-\(Self.slug(title))"
        do {
            try fm.createDirectory(at: archiveDirectory, withIntermediateDirectories: true)
            var destination = archiveDirectory.appending(path: "\(stem).\(Self.fileExtension)")
            var copy = 2
            while fm.fileExists(atPath: destination.path) {
                destination = archiveDirectory.appending(path: "\(stem)-\(copy).\(Self.fileExtension)")
                copy += 1
            }
            try fm.moveItem(at: autosaveURL, to: destination)
            return destination
        } catch {
            throw ProjectStoreError.writeFailed(
                "The unnamed project couldn’t be moved to the archive. \(error.localizedDescription)")
        }
    }

    /// True for the untouched starter disc (ignores layer IDs and `discSpan`): not worth archiving.
    public static func isUntouchedStarter(_ project: DiscProject) -> Bool {
        let starter = DiscProject.starter()
        guard project.layers.count == starter.layers.count else { return false }
        var candidate = project
        candidate.discSpan = starter.discSpan
        for i in candidate.layers.indices { candidate.layers[i].id = starter.layers[i].id }
        return candidate == starter
    }

    /// Recently opened projects, newest first: at most `maxRecentProjects` packages that still exist,
    /// each once, never the autosave. A missing or unreadable list reads as empty.
    public func recentProjects() -> [URL] {
        CanonicalFileLockRegistry.withLock(for: recentProjectsURL) {
            recentProjectsUnlocked()
        }
    }

    private func recentProjectsUnlocked() -> [URL] {
        guard let data = try? Data(contentsOf: recentProjectsURL),
              let entries = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return [] }
        return recents(from: entries.compactMap { $0 as? String }.filter { $0.hasPrefix("/") }.map(Self.packageURL))
    }

    /// Puts `url` at the front of the recent projects and returns the new list. Never throws: the list
    /// is returned even when it cannot be written.
    @discardableResult
    public func noteRecent(_ url: URL) -> [URL] {
        CanonicalFileLockRegistry.withLock(for: recentProjectsURL) {
            storeRecents(recents(from: [url] + recentProjectsUnlocked()))
        }
    }

    /// Takes `url` off the recent projects and returns the new list.
    @discardableResult
    public func removeRecent(_ url: URL) -> [URL] {
        let path = Self.standardizedPath(url)
        return CanonicalFileLockRegistry.withLock(for: recentProjectsURL) {
            storeRecents(recentProjectsUnlocked().filter { Self.standardizedPath($0) != path })
        }
    }

    public func clearRecentProjects() {
        CanonicalFileLockRegistry.withLock(for: recentProjectsURL) {
            _ = storeRecents([])
        }
    }

    /// The listable ones among `candidates`, in order: existing packages, each standardised path once,
    /// without the autosave, capped at `maxRecentProjects`.
    private func recents(from candidates: [URL]) -> [URL] {
        var seen: Set<String> = [Self.standardizedPath(autosaveURL)]
        var listed: [URL] = []
        for url in candidates where url.isFileURL && Self.isProjectPackage(url)
            && listed.count < Self.maxRecentProjects {
            let path = Self.standardizedPath(url)
            if Self.isDirectory(path), seen.insert(path).inserted { listed.append(Self.packageURL(path)) }
        }
        return listed
    }

    private func storeRecents(_ urls: [URL]) -> [URL] {
        try? FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        let data = try? JSONSerialization.data(withJSONObject: urls.map(\.path),
                                               options: [.prettyPrinted, .withoutEscapingSlashes])
        try? data?.write(to: recentProjectsURL, options: .atomic)
        return urls
    }

    /// `yyyyMMdd-HHmmss` in `timeZone`.
    static func archiveStamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    /// File-name form of a title: lowercase ASCII letters and digits, every other run of characters
    /// one `-`, none at either end, at most 40 characters; `untitled` when nothing is left.
    static func slug(_ title: String) -> String {
        var slug = ""
        for scalar in title.unicodeScalars {
            switch scalar {
            case "a"..."z", "0"..."9": slug.unicodeScalars.append(scalar)
            case "A"..."Z": slug.unicodeScalars.append(Unicode.Scalar(UInt8(scalar.value) + 32))
            default: if !slug.isEmpty, !slug.hasSuffix("-") { slug.append("-") }
            }
        }
        slug = String(slug.prefix(40))
        while slug.hasSuffix("-") { slug.removeLast() }
        return slug.isEmpty ? "untitled" : slug
    }

    /// One spelling per package location, used to tell whether two URLs name the same package.
    /// `standardizedFileURL` folds `/private/var` into `/var` only for paths that exist, so the folder
    /// is standardised and the name appended: the result is the same before and after the package is
    /// first written, as long as its folder exists.
    static func standardizedPath(_ url: URL) -> String {
        let standardized = url.standardizedFileURL
        return standardized.deletingLastPathComponent().standardizedFileURL
            .appending(path: standardized.lastPathComponent).path
    }

    /// Packages are addressed like files, without a trailing slash, whether or not they exist yet.
    private static func packageURL(_ path: String) -> URL {
        URL(fileURLWithPath: path, isDirectory: false)
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private struct TitleOnly: Decodable {
        var title: String
    }
}

// MARK: - Write coordinator

/// Serialises package writes and never lets an older snapshot replace a newer one.
///
/// Give every snapshot of the session a higher `revision` than the one before, whichever document it
/// belongs to: a counter that restarts (per document, or on New Project) would make later saves look
/// stale and be skipped.
public final class ProjectWriteCoordinator: @unchecked Sendable {
    // @unchecked: `newestRevision` is only read and written while `lock` is held.
    private let lock = NSLock()
    private var newestRevision: [String: UInt64] = [:]

    public init() {}

    /// Writes `project` to `url` unless a snapshot with a higher `revision` was already written there.
    /// Blocks while another write is in flight. Returns false when skipped as stale. A write that
    /// throws (see `ProjectStore.save`) does not count as written.
    @discardableResult
    public func write(_ project: DiscProject, to url: URL, revision: UInt64, savedAt: Date = Date()) throws -> Bool {
        try lock.withLock {
            if let newest = newestRevision[ProjectStore.standardizedPath(url)], revision < newest { return false }
            try ProjectStore.save(project, to: url, savedAt: savedAt)
            // Taken again: the first save may have created the folder that settles the path's spelling.
            newestRevision[ProjectStore.standardizedPath(url)] = revision
            return true
        }
    }
}

// MARK: - Saved assets

/// A generated or imported 3-D model file kept in the Meshy cache.
public struct SavedMeshAsset: Sendable, Hashable, Identifiable {
    /// Absolute path.
    public var id: String
    /// File name without extension.
    public var name: String
    public var url: URL
    public var fileSize: Int64
    public var modifiedAt: Date

    public init(id: String, name: String, url: URL, fileSize: Int64, modifiedAt: Date) {
        self.id = id
        self.name = name
        self.url = url
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
    }
}

/// Finds assets generated earlier, so a model or depth hologram can be put back on a disc without
/// generating it again.
public struct SavedAssetStore: Sendable {
    public static let meshExtensions: Set<String> = ["obj", "usdz", "ply", "stl"]

    public var meshDirectory: URL
    public var depthDirectory: URL

    public init(meshDirectory: URL = MeshyClient.cacheDirectory,
                depthDirectory: URL = DepthCacheStore.defaultDirectory) {
        self.meshDirectory = meshDirectory
        self.depthDirectory = depthDirectory
    }

    /// Model files directly inside `meshDirectory` (`.obj`, `.usdz`, `.ply`, `.stl` in any case),
    /// newest first, then by name. Hidden files and sub-folders are skipped; a missing folder is empty.
    public func meshAssets() -> [SavedMeshAsset] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(
            at: meshDirectory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        let assets = files.compactMap { url -> SavedMeshAsset? in
            guard Self.meshExtensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
            return SavedMeshAsset(id: url.path, name: url.deletingPathExtension().lastPathComponent, url: url,
                                  fileSize: Int64(values.fileSize ?? 0),
                                  modifiedAt: values.contentModificationDate ?? .distantPast)
        }
        return assets.sorted { a, b in
            a.modifiedAt != b.modifiedAt ? a.modifiedAt > b.modifiedAt : (a.name, a.id) < (b.name, b.id)
        }
    }

    /// Saved Depth Pro 2 generations in `depthDirectory`, newest first.
    public func depthAssets() -> [SavedDepthAsset] {
        DepthCacheStore(directory: depthDirectory).entries()
    }
}

// MARK: - Saved project listing (fast metadata-only scan for Home menu)

/// Lightweight summary of a `.holodisc` project package read strictly from `project.json`
/// without decoding mesh or bitmap assets.
public struct SavedProjectSummary: Sendable, Hashable, Identifiable {
    public var id: String
    public var url: URL
    public var title: String
    public var fileName: String
    public var savedAt: Date
    public var layerCount: Int
    public var renderStyle: HologramRenderStyle
    public var isAutosave: Bool

    public init(id: String, url: URL, title: String, fileName: String,
                savedAt: Date, layerCount: Int, renderStyle: HologramRenderStyle, isAutosave: Bool) {
        self.id = id
        self.url = url
        self.title = title
        self.fileName = fileName
        self.savedAt = savedAt
        self.layerCount = layerCount
        self.renderStyle = renderStyle
        self.isAutosave = isAutosave
    }
}

private struct ProjectHeaderPeek: Decodable {
    var title: String?
    var savedAt: Date?
    var renderStyle: HologramRenderStyle?
    var layers: [EmptyLayerStub]?

    struct EmptyLayerStub: Decodable {}
}

extension ProjectStore {
    /// Lists all discoverable `.holodisc` packages from Open Recent, `Projects/`, and `Projects/Archive/`,
    /// deduplicated by standardized path and sorted newest first. Reads only `project.json`.
    public func savedProjects() -> [SavedProjectSummary] {
        var seen: Set<String> = []
        var candidates: [URL] = []

        func collect(_ url: URL) {
            guard Self.isProjectPackage(url) else { return }
            let std = Self.standardizedPath(url)
            guard !seen.contains(std), FileManager.default.fileExists(atPath: url.path) else { return }
            seen.insert(std)
            candidates.append(url)
        }

        for url in recentProjects() { collect(url) }
        for dir in [projectsDirectory, archiveDirectory] {
            let items = (try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            for url in items { collect(url) }
        }

        let autosaveStd = Self.standardizedPath(autosaveURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let summaries: [SavedProjectSummary] = candidates.compactMap { url in
            guard let data = try? Self.read(Self.projectFileName, in: url),
                  let peek = try? decoder.decode(ProjectHeaderPeek.self, from: data) else { return nil }
            let jsonURL = url.appending(path: Self.projectFileName)
            let fileMod = (try? jsonURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            let fileName = url.deletingPathExtension().lastPathComponent
            let rawTitle = (peek.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let std = Self.standardizedPath(url)
            let isAutosave = (std == autosaveStd)
            let displayTitle = rawTitle.isEmpty ? (isAutosave ? "Untitled Disc" : fileName) : rawTitle
            return SavedProjectSummary(
                id: std,
                url: url,
                title: displayTitle,
                fileName: fileName,
                savedAt: peek.savedAt ?? fileMod,
                layerCount: peek.layers?.count ?? 0,
                renderStyle: peek.renderStyle ?? DiscProject().renderStyle,
                isAutosave: isAutosave
            )
        }

        return summaries.sorted { a, b in
            a.savedAt != b.savedAt ? a.savedAt > b.savedAt : a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
        }
    }
}

// MARK: - project.json

/// `project.json`: the whole project except mesh and raster data, which it references under `assets/`.
private struct ProjectFile: Codable {
    var schemaVersion: Int
    var savedAt: Date?
    var title: String
    var views: Int
    var lightElevationDeg: Double
    var lightAzimuthDeg: Double
    var mediaPosition: MediaPosition
    var discSpan: String
    var renderStyle: HologramRenderStyle
    var mediaPreset: BluRayMediaPreset
    var spiralShearTrimDeg: Double
    var trimUnusedOuterMargin: Bool
    var stereoViewPreset: StereoViewPreset?
    var stereoProjectionMode: StereoProjectionMode
    var tileGrid: TileGridConfig?
    var layers: [LayerRecord]
    var animation: AnimationRecord?
    var media: [MediaRecord]

    init(_ project: DiscProject, savedAt: Date, assets: inout AssetStager) throws {
        schemaVersion = ProjectStore.schemaVersion
        self.savedAt = savedAt
        title = project.title
        views = project.views
        lightElevationDeg = project.lightElevationDeg
        lightAzimuthDeg = project.lightAzimuthDeg
        mediaPosition = project.mediaPosition
        discSpan = project.discSpan.storageKey
        renderStyle = project.renderStyle
        mediaPreset = project.mediaPreset
        spiralShearTrimDeg = project.spiralShearTrimDeg
        trimUnusedOuterMargin = project.trimUnusedOuterMargin
        stereoViewPreset = project.stereoViewPreset
        stereoProjectionMode = project.stereoProjectionMode
        tileGrid = (project.tileGrid?.enabled == true) ? project.tileGrid?.normalized : nil
        layers = try project.layers.map { try LayerRecord($0, assets: &assets) }
        animation = try AnimationRecord(project.animation, assets: &assets)
        media = project.mediaFiles.map(MediaRecord.init)
    }

    /// Tolerant where that cannot hurt: only `schemaVersion`, `title` and `layers` are required. Any
    /// other missing key, or an option name this version does not know, takes the `DiscProject` default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion <= ProjectStore.schemaVersion else {
            throw ProjectStoreError.unsupportedSchema(schemaVersion)
        }
        guard schemaVersion >= 1 else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: c, debugDescription: "Not a schema.")
        }
        let defaults = DiscProject()
        savedAt = (try? c.decode(String.self, forKey: .savedAt)).flatMap { try? Date.ISO8601FormatStyle().parse($0) }
        title = try c.decode(String.self, forKey: .title)
        views = try c.decodeIfPresent(Int.self, forKey: .views) ?? defaults.views
        lightElevationDeg = try c.decodeIfPresent(Double.self, forKey: .lightElevationDeg) ?? defaults.lightElevationDeg
        lightAzimuthDeg = try c.decodeIfPresent(Double.self, forKey: .lightAzimuthDeg) ?? defaults.lightAzimuthDeg
        mediaPosition = try c.named(.mediaPosition, default: defaults.mediaPosition)
        discSpan = try c.decodeIfPresent(String.self, forKey: .discSpan) ?? defaults.discSpan.storageKey
        renderStyle = (try c.decodeIfPresent(String.self, forKey: .renderStyle))
            .flatMap(HologramRenderStyle.decodeTolerant) ?? defaults.renderStyle
        mediaPreset = try c.named(.mediaPreset, default: defaults.mediaPreset)
        spiralShearTrimDeg = try c.decodeIfPresent(Double.self, forKey: .spiralShearTrimDeg) ?? defaults.spiralShearTrimDeg
        trimUnusedOuterMargin = try c.decodeIfPresent(Bool.self, forKey: .trimUnusedOuterMargin) ?? defaults.trimUnusedOuterMargin
        if let rawPreset = try c.decodeIfPresent(String.self, forKey: .stereoViewPreset) {
            // Desktop 2.2.0 used the illuminant name as its portable stereo preset.
            stereoViewPreset = rawPreset == "narrowband532" ? .narrowband8 : StereoViewPreset(rawValue: rawPreset)
        } else {
            stereoViewPreset = defaults.stereoViewPreset
        }
        stereoProjectionMode = (try? c.decodeIfPresent(StereoProjectionMode.self, forKey: .stereoProjectionMode))
            ?? defaults.stereoProjectionMode
        tileGrid = try? c.decodeIfPresent(TileGridConfig.self, forKey: .tileGrid)
        layers = try c.decode([LayerRecord].self, forKey: .layers)
        animation = try c.decodeIfPresent(AnimationRecord.self, forKey: .animation)
        media = try c.decodeIfPresent([MediaRecord].self, forKey: .media) ?? []
    }

    func project(assets: inout AssetLoader) throws -> DiscProject {
        var built: [DiscLayer] = []
        for (index, record) in layers.enumerated() {
            built.append(try record.layer(number: index + 1, assets: &assets))
        }
        let validatedMedia = try media.map { try $0.validatedMediaFile() }
        var result = DiscProject(title: title, layers: built, mediaFiles: validatedMedia,
                           mediaPosition: mediaPosition, views: views, lightElevationDeg: lightElevationDeg,
                           lightAzimuthDeg: lightAzimuthDeg,
                           discSpan: DiscSpan(storageKey: discSpan) ?? DiscProject().discSpan,
                           animation: try animation?.animation(assets: &assets) ?? DiscAnimation(),
                           renderStyle: renderStyle, mediaPreset: mediaPreset,
                           spiralShearTrimDeg: spiralShearTrimDeg,
                           trimUnusedOuterMargin: trimUnusedOuterMargin,
                           stereoViewPreset: stereoViewPreset,
                           stereoProjectionMode: stereoProjectionMode,
                           tileGrid: tileGrid)
        // Desktop can omit the animation record entirely. Preserve an explicit light
        // selection, including white, when importing or reopening a native project.
        if result.renderStyle == .stereoParallax3D, result.animation.mode == .static3D,
           result.stereoViewPreset == .narrowband8, animation?.illuminant == nil {
            result.animation.illuminant = StereoViewPreset.narrowband8.recommendedIlluminant
        }
        result.normalizeGroups()
        return result
    }
}

/// Keep IDs from older Desktop and MCP projects stable across repeated imports.
private func projectLayerID(_ storedID: String) -> UUID {
    if let id = UUID(uuidString: storedID) { return id }

    let namespacedID = Data("HoloDisc legacy layer ID:\(storedID)".utf8)
    var bytes = Array(SHA256.hash(data: namespacedID).prefix(16))
    bytes[6] = (bytes[6] & 0x0F) | 0x80 // Version 8, application-defined UUID.
    bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC UUID variant.
    return NSUUID(uuidBytes: bytes) as UUID
}

private struct LayerRecord: Codable {
    var id: UUID
    var name: String
    var kind: String
    var radiusMm: Double
    var angleDeg: Double
    var scale: Double
    var rotationDeg: Double
    var yaw3DDeg: Double
    var pitch3DDeg: Double
    var roll3DDeg: Double
    var depthScale: Double
    var zOffsetMm: Double
    var curveAroundDisc: Bool
    var curveStrength: Double
    var isVisible: Bool
    var carrierPeriodUm: Double
    var spectralTint: LayerSpectralTint?
    var stereoViewMask: UInt8?
    var repeatCount: Int
    var symmetryMode: SymmetryMode
    var symmetrySpacing: Double?
    var groupId: UUID?
    var groupRepeatCount: Int?
    var groupSpacing: Double?
    var fillMode: LayerFillMode
    var coverZoom: Double
    var coverOffsetXMm: Double?
    var coverOffsetYMm: Double?
    /// `model3D`: reference to an `HDM1` file.
    var mesh: String?
    /// `design2D`: reference to an `HDB1` file, with its `relief`.
    var bitmap: String?
    var relief: ReliefSettings?
    /// `curvedText3D`.
    var text: CurvedTextSpec?

    init(_ layer: DiscLayer, assets: inout AssetStager) throws {
        id = layer.id
        name = layer.name
        kind = layer.kind.rawValue
        radiusMm = layer.radiusMm
        angleDeg = layer.angleDeg
        scale = layer.scale
        rotationDeg = layer.rotationDeg
        yaw3DDeg = layer.yaw3DDeg
        pitch3DDeg = layer.pitch3DDeg
        roll3DDeg = layer.roll3DDeg
        depthScale = layer.depthScale
        zOffsetMm = layer.zOffsetMm
        curveAroundDisc = layer.curveAroundDisc
        curveStrength = layer.curveStrength
        isVisible = layer.isVisible
        carrierPeriodUm = layer.carrierPeriodUm
        spectralTint = layer.spectralTint == .neutral ? nil : layer.spectralTint
        stereoViewMask = layer.stereoViewMask == 0xFF ? nil : layer.stereoViewMask
        repeatCount = layer.repeatCount
        groupId = layer.group?.id
        groupRepeatCount = layer.group?.repeatCount
        groupSpacing = layer.group?.spacing
        symmetryMode = layer.symmetryMode
        symmetrySpacing = abs(layer.symmetrySpacing - 1.0) < 1e-6 ? nil : layer.symmetrySpacing
        fillMode = layer.fillMode
        coverZoom = layer.coverZoom
        coverOffsetXMm = abs(layer.coverOffsetXMm) < 1e-6 ? nil : layer.coverOffsetXMm
        coverOffsetYMm = abs(layer.coverOffsetYMm) < 1e-6 ? nil : layer.coverOffsetYMm
        let owner = "Layer “\(layer.name)”"
        switch layer.content {
        case .model3D(var mesh):
            try ProjectStore.requireStorable(ProjectStore.meshDefect(positions: mesh.positions, indices: mesh.indices),
                                             in: owner)
            if mesh.normals.count != mesh.positions.count { mesh.recalculateNormals() }
            try ProjectStore.requireStorable(ProjectStore.normalDefect(mesh), in: owner)
            self.mesh = try assets.add(ProjectStore.encodeMesh(mesh), as: "mesh-\(layer.id.uuidString)")
        case .design2D(let bitmap, let settings):
            try ProjectStore.requireStorable(ProjectStore.bitmapDefect(bitmap), in: owner)
            self.bitmap = try assets.add(ProjectStore.encodeBitmap(bitmap), as: "bitmap-\(layer.id.uuidString)")
            relief = settings
        case .curvedText3D(let spec):
            text = spec
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let storedID = try c.decode(String.self, forKey: .id)
        guard !storedID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "Layer ID is empty.")
        }
        id = projectLayerID(storedID)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(String.self, forKey: .kind)
        radiusMm = try c.decode(Double.self, forKey: .radiusMm)
        angleDeg = try c.decode(Double.self, forKey: .angleDeg)
        scale = try c.decode(Double.self, forKey: .scale)
        rotationDeg = try c.decode(Double.self, forKey: .rotationDeg)
        yaw3DDeg = try c.decodeIfPresent(Double.self, forKey: .yaw3DDeg) ?? 0
        pitch3DDeg = try c.decodeIfPresent(Double.self, forKey: .pitch3DDeg) ?? 0
        roll3DDeg = try c.decodeIfPresent(Double.self, forKey: .roll3DDeg) ?? 0
        depthScale = try c.decode(Double.self, forKey: .depthScale)
        zOffsetMm = try c.decodeIfPresent(Double.self, forKey: .zOffsetMm) ?? 0
        curveAroundDisc = try c.decode(Bool.self, forKey: .curveAroundDisc)
        curveStrength = try c.decode(Double.self, forKey: .curveStrength)
        isVisible = try c.decode(Bool.self, forKey: .isVisible)
        carrierPeriodUm = try c.decode(Double.self, forKey: .carrierPeriodUm)
        spectralTint = try c.decodeIfPresent(LayerSpectralTint.self, forKey: .spectralTint)
        stereoViewMask = try c.decodeIfPresent(UInt8.self, forKey: .stereoViewMask)
        repeatCount = try c.decode(Int.self, forKey: .repeatCount)
        symmetryMode = try c.decode(SymmetryMode.self, forKey: .symmetryMode)
        symmetrySpacing = try c.decodeIfPresent(Double.self, forKey: .symmetrySpacing)
        groupId = try c.decodeIfPresent(UUID.self, forKey: .groupId)
        groupRepeatCount = try c.decodeIfPresent(Int.self, forKey: .groupRepeatCount)
        groupSpacing = try c.decodeIfPresent(Double.self, forKey: .groupSpacing)
        fillMode = try c.named(.fillMode, default: .ring)
        coverZoom = try c.decodeIfPresent(Double.self, forKey: .coverZoom) ?? 1.0
        coverOffsetXMm = try c.decodeIfPresent(Double.self, forKey: .coverOffsetXMm)
        coverOffsetYMm = try c.decodeIfPresent(Double.self, forKey: .coverOffsetYMm)
        mesh = try c.decodeIfPresent(String.self, forKey: .mesh)
        bitmap = try c.decodeIfPresent(String.self, forKey: .bitmap)
        relief = try c.decodeIfPresent(ReliefSettings.self, forKey: .relief)
        text = try c.decodeIfPresent(CurvedTextSpec.self, forKey: .text)
    }

    func layer(number: Int, assets: inout AssetLoader) throws -> DiscLayer {
        func corrupt(_ problem: String) -> ProjectStoreError {
            .corrupt(file: ProjectStore.projectFileName, reason: "layer \(number) (“\(name)”) \(problem)")
        }
        let content: LayerContent
        switch LayerKind(rawValue: kind) {
        case .model3D:
            guard let mesh else { throw corrupt("has no “mesh”") }
            content = .model3D(try assets.mesh(mesh))
        case .design2D:
            guard let bitmap, let relief else { throw corrupt("needs both “bitmap” and “relief”") }
            content = .design2D(try assets.bitmap(bitmap), relief)
        case .curvedText3D:
            guard let text else { throw corrupt("has no “text”") }
            content = .curvedText3D(text)
        case nil:
            throw corrupt("has the unknown kind “\(kind)”")
        }
        var layer = DiscLayer(id: id, name: name, content: content, radiusMm: radiusMm, angleDeg: angleDeg,
                              scale: scale, rotationDeg: rotationDeg, yaw3DDeg: yaw3DDeg, pitch3DDeg: pitch3DDeg,
                              roll3DDeg: roll3DDeg, depthScale: depthScale, zOffsetMm: zOffsetMm,
                              curveAroundDisc: curveAroundDisc, curveStrength: curveStrength, isVisible: isVisible,
                              carrierPeriodUm: carrierPeriodUm, spectralTint: spectralTint ?? .neutral,
                              stereoViewMask: stereoViewMask ?? 0xFF,
                              repeatCount: repeatCount, symmetryMode: symmetryMode,
                              symmetrySpacing: symmetrySpacing ?? 1.0,
                              fillMode: fillMode, coverZoom: coverZoom,
                              coverOffsetXMm: coverOffsetXMm ?? 0.0,
                              coverOffsetYMm: coverOffsetYMm ?? 0.0)
        if DiscLayer.repeatRange.contains(repeatCount),
           layer.repeatCount != repeatCount || layer.symmetryMode != symmetryMode {
            // The initialiser normalises pairs a layer can still be in (a mirror with a copy count, a
            // radial array of one). Restore what was saved — the count first, because its observer
            // clamps by the mode and can change it; the mode itself has none. A count no layer can
            // have (a hand-edited file) keeps the initialiser's answer.
            layer.symmetryMode = .none
            layer.repeatCount = repeatCount
            layer.symmetryMode = symmetryMode
        }
        if let groupId, layer.canGroup {
            layer.group = LayerGroup(id: groupId, repeatCount: groupRepeatCount ?? 1, spacing: groupSpacing ?? 1)
        }
        return layer
    }
}

private struct AnimationRecord: Codable {
    var mode: DiscAnimationMode
    var preset: MotionPreset?
    var frameCount: Int
    var illuminant: Illuminant?
    var flipbook: FlipbookRecord?

    enum CodingKeys: String, CodingKey {
        case mode, preset, frameCount, illuminant, flipbook
    }

    init(_ animation: DiscAnimation, assets: inout AssetStager) throws {
        mode = animation.mode
        preset = animation.preset
        frameCount = animation.frameCount
        illuminant = animation.illuminant
        flipbook = try animation.flipbook.map { try FlipbookRecord($0, assets: &assets) }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = DiscAnimation()
        mode = try c.named(.mode, default: defaults.mode)
        // `null` is a deliberate "no preset"; only a missing key means "not recorded".
        if !c.contains(.preset) {
            preset = defaults.preset
        } else if let name = try c.decodeIfPresent(String.self, forKey: .preset) {
            preset = MotionPreset(rawValue: name) ?? defaults.preset
        } else {
            preset = nil
        }
        frameCount = try c.decodeIfPresent(Int.self, forKey: .frameCount) ?? defaults.frameCount
        illuminant = try c.decodeIfPresent(String.self, forKey: .illuminant).flatMap(Illuminant.init(rawValue:))
        flipbook = try c.decodeIfPresent(FlipbookRecord.self, forKey: .flipbook)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mode, forKey: .mode)
        try c.encode(preset, forKey: .preset)
        try c.encode(frameCount, forKey: .frameCount)
        try c.encodeIfPresent(illuminant, forKey: .illuminant)
        try c.encodeIfPresent(flipbook, forKey: .flipbook)
    }

    func animation(assets: inout AssetLoader) throws -> DiscAnimation {
        var animation = DiscAnimation()
        animation.mode = mode
        animation.preset = preset
        animation.frameCount = frameCount
        if let illuminant { animation.illuminant = illuminant }
        animation.flipbook = try flipbook?.flipbook(assets: &assets)
        return animation
    }
}

private struct FlipbookRecord: Codable {
    var name: String
    var layerID: UUID
    /// References to one `HDB1` file per frame, in playback order.
    var frames: [String]

    init(_ flipbook: Flipbook, assets: inout AssetStager) throws {
        name = flipbook.name
        layerID = flipbook.layerID
        frames = try flipbook.frames.enumerated().map { index, frame in
            try ProjectStore.requireStorable(ProjectStore.bitmapDefect(frame), in: "Animation frame \(index + 1)")
            return try assets.add(ProjectStore.encodeBitmap(frame), as: "flipbook-\(index)")
        }
    }

    func flipbook(assets: inout AssetLoader) throws -> Flipbook {
        var bitmaps: [DesignBitmap] = []
        for reference in frames { bitmaps.append(try assets.bitmap(reference)) }
        return Flipbook(name: name, frames: bitmaps, layerID: layerID)
    }
}

/// A media file stays where it is on disk; only its location, disc path and size are stored.
private struct MediaRecord: Codable {
    var id: UUID
    var url: URL
    var discPath: String
    var sizeBytes: Int64

    init(_ file: MediaFile) {
        id = file.id
        url = file.url
        discPath = file.discPath
        sizeBytes = file.sizeBytes
    }

    func validatedMediaFile() throws -> MediaFile {
        guard url.isFileURL else {
            throw ProjectStoreError.corrupt(file: ProjectStore.projectFileName, reason: "media entry must use a local file URL")
        }
        guard !MediaPathGuard.isSensitiveURL(url) else {
            throw ProjectStoreError.corrupt(file: ProjectStore.projectFileName, reason: "media entry references a restricted credential or system path")
        }
        return MediaFile(id: id, url: url, discPath: discPath, sizeBytes: sizeBytes)
    }
}

private extension KeyedDecodingContainer {
    /// An option by its name. A missing key, or a name this version does not know, gives `fallback`.
    func named<T: RawRepresentable>(_ key: Key, default fallback: T) throws -> T where T.RawValue == String {
        try decodeIfPresent(String.self, forKey: key).flatMap(T.init(rawValue:)) ?? fallback
    }
}

private extension DiscSpan {
    /// Stable `project.json` name: the enum has no raw value and its labels are user-facing text.
    var storageKey: String {
        switch self {
        case .lab: "lab"
        case .band: "band"
        case .track: "track"
        case .autoFit: "autoFit"
        case .quickRing: "quickRing"
        case .halfDisc: "halfDisc"
        case .full: "full"
        }
    }

    init?(storageKey: String) {
        guard let span = Self.allCases.first(where: { $0.storageKey == storageKey }) else { return nil }
        self = span
    }
}

// MARK: - Asset files

/// Fills the `assets/` folder of a package being staged.
private struct AssetStager {
    /// `assets/` of the package being written.
    let directory: URL
    /// `assets/` of the package being replaced, if there is one.
    let previous: URL
    private(set) var summary = ProjectStore.SaveSummary()
    private var names: Set<String> = []

    init(directory: URL, previous: URL) {
        self.directory = directory
        self.previous = previous
    }

    /// Stages one encoded asset as `<stem>.bin` and returns its `project.json` reference. A file the
    /// previous package already holds byte for byte is cloned (on APFS the copy shares its blocks)
    /// instead of written again.
    mutating func add(_ data: Data, as stem: String) throws -> String {
        var name = "\(stem).bin"
        var copy = 2
        // Two layers that share an ID still get a file each.
        while !names.insert(name).inserted {
            name = "\(stem)-\(copy).bin"
            copy += 1
        }
        let destination = directory.appending(path: name)
        if Self.clone(previous.appending(path: name), to: destination, ifItHolds: data) {
            summary.reusedAssets += 1
        } else {
            try data.write(to: destination)
            summary.writtenAssets += 1
        }
        try ProjectStore.sync(destination)
        return "\(ProjectStore.assetsFolder)/\(name)"
    }

    /// Copies `file` to `copy` and keeps the copy when it holds exactly `data`. It is the copy that is
    /// compared, not `file`: the package `file` is in can be replaced by another save at any moment.
    private static func clone(_ file: URL, to copy: URL, ifItHolds data: Data) -> Bool {
        let fm = FileManager.default
        if isRegularFile(file, ofSize: data.count), (try? fm.copyItem(at: file, to: copy)) != nil,
           isRegularFile(copy, ofSize: data.count),
           let stored = try? Data(contentsOf: copy, options: .mappedIfSafe), stored == data {
            return true
        }
        // Whatever a failed or mismatched copy left behind must not be in the way of writing the file.
        try? fm.removeItem(at: copy)
        return false
    }

    /// True for a plain file (a link is not followed) of exactly `size` bytes.
    private static func isRegularFile(_ file: URL, ofSize size: Int) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path) else { return false }
        return attributes[.type] as? FileAttributeType == .typeRegular
            && (attributes[.size] as? NSNumber)?.intValue == size
    }
}

/// Reads the asset files `project.json` references, each file once.
private struct AssetLoader {
    let package: URL
    private var meshes: [String: TriangleMesh] = [:]
    private var bitmaps: [String: DesignBitmap] = [:]

    init(package: URL) {
        self.package = package
    }

    mutating func mesh(_ reference: String) throws -> TriangleMesh {
        if let loaded = meshes[reference] { return loaded }
        let mesh = try ProjectStore.decodeMesh(data(reference), file: reference)
        if let defect = ProjectStore.normalDefect(mesh) {
            throw ProjectStoreError.corrupt(file: reference, reason: defect)
        }
        meshes[reference] = mesh
        return mesh
    }

    mutating func bitmap(_ reference: String) throws -> DesignBitmap {
        if let loaded = bitmaps[reference] { return loaded }
        let bitmap = try ProjectStore.decodeBitmap(data(reference), file: reference)
        bitmaps[reference] = bitmap
        return bitmap
    }

    private func data(_ reference: String) throws -> Data {
        guard ProjectStore.isPlainAssetReference(reference) else {
            throw ProjectStoreError.corrupt(
                file: ProjectStore.projectFileName,
                reason: "“\(reference)” is not a file inside “\(ProjectStore.assetsFolder)/”")
        }
        return try ProjectStore.read(reference, in: package)
    }
}
