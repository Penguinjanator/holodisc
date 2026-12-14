import CHoloDiscFast
import Darwin
import Foundation

/// Streaming ISO-9660 + Joliet writer for hybrid BD-R hologram discs.
///
/// LBA n maps to PSN 0x00100000 + n on an unformatted single-layer BD-R
/// written without defect management. Layout:
///
///     LBA 0–15   system area      → hologram pattern sectors
///     LBA 16     primary volume descriptor (ISO-9660)
///     LBA 17     supplementary volume descriptor (Joliet UCS-2 level 3)
///     LBA 18     volume descriptor set terminator
///     LBA 19…    L/M path tables (primary, then Joliet)
///     …          primary directory extents, then Joliet directory extents
///     cluster-aligned data start:
///       inner media: real files → hologram clusters to the end
///       outer media: hologram clusters → real files at the end
///       no media:    HOLO0000.BIN… pattern files over the hologram
///
/// Real media sectors are written verbatim; every other sector is a
/// scrambler-inverted 1-7PP carrier so the burner's hardware scrambler
/// reproduces the designed grating on disc.
public enum HybridISOLayout {
    public static let pvdLBA = 16
    public static let jolietLBA = 17
    public static let terminatorLBA = 18
    public static let firstPathTableLBA = 19
    public static let minimumDataStartLBA = 32
    /// Largest single extent: 4 GiB − 2 KiB (sector aligned).
    public static let maxExtentBytes: Int64 = 0xFFFF_F800
    /// Synthetic pattern files stay below the 32-bit size field.
    public static let maxHoloFileSectors = 65_535 * BD.sectorsPerCluster

    /// Metadata clusters for the project's tree (assumes ≤ 6 HOLO files when
    /// there is no media).
    public static func estimatedMetadataClusters(_ project: DiscProject) -> Int {
        let tree = DirectoryTree(media: project.mediaFiles.map { ($0.discPath, $0.sizeBytes) },
                                 holoFiles: project.mediaFiles.isEmpty ? 6 : 0)
        let end = tree.metadataEndLBA(startingAt: firstPathTableLBA)
        return max(minimumDataStartLBA, roundUp(end, BD.sectorsPerCluster)) / BD.sectorsPerCluster
    }

    static func roundUp(_ v: Int, _ m: Int) -> Int { (v + m - 1) / m * m }
}

// MARK: - Directory tree

final class DirectoryTree {
    final class Dir {
        let name: String
        var isoName = ""
        var jolietName: [UInt8] = []
        weak var parent: Dir?
        var dirs: [Dir] = []
        var files: [File] = []
        /// Path-table directory number in the primary namespace (root = 1).
        var isoNumber = 0
        /// Path-table directory number in the Joliet namespace (root = 1).
        var jolietNumber = 0
        var isoLBA = 0
        var jolietLBA = 0
        var isoSectors = 1
        var jolietSectors = 1
        init(name: String, parent: Dir?) {
            self.name = name
            self.parent = parent
        }
    }

    final class File {
        let name: String
        let sizeBytes: Int64
        let mediaIndex: Int?
        var isoName = ""
        var jolietName: [UInt8] = []
        var lba = 0
        init(name: String, sizeBytes: Int64, mediaIndex: Int?) {
            self.name = name
            self.sizeBytes = sizeBytes
            self.mediaIndex = mediaIndex
        }
        var sectors: Int { max(1, Int((sizeBytes + 2047) / 2048)) }
    }

    /// One child of a directory: a subdirectory, or a file with one record
    /// per extent.
    struct Entry {
        /// Identifier bytes in the namespace: the sort key and record name.
        let key: [UInt8]
        let dir: Dir?
        let file: File?
        let recordLength: Int
        let recordCount: Int
    }

    let root = Dir(name: "", parent: nil)
    /// Directories in primary path-table order (level, parent, ISO name).
    private(set) var bfs: [Dir] = []
    /// Directories in Joliet path-table order (level, parent, UCS-2 name).
    /// The two namespaces sort differently, so each has its own numbering.
    private(set) var jolietBFS: [Dir] = []
    private(set) var mediaFiles: [File] = []
    private(set) var holoFiles: [File] = []

    init(media: [(path: String, size: Int64)], holoFiles holoCount: Int, holoSectors: [Int] = []) {
        for (index, item) in media.enumerated() {
            let parts = item.path.split(separator: "/").map(String.init).filter { !$0.isEmpty }
            guard let fileName = parts.last else { continue }
            var dir = root
            for component in parts.dropLast() {
                if let existing = dir.dirs.first(where: { $0.name == component }) {
                    dir = existing
                } else {
                    let child = Dir(name: component, parent: dir)
                    dir.dirs.append(child)
                    dir = child
                }
            }
            let file = File(name: fileName, sizeBytes: item.size, mediaIndex: index)
            dir.files.append(file)
            mediaFiles.append(file)
        }
        for i in 0..<holoCount {
            let sectors = i < holoSectors.count ? holoSectors[i] : HybridISOLayout.maxHoloFileSectors
            let file = File(name: String(format: "HOLO%04d.BIN", i), sizeBytes: Int64(sectors) * 2048, mediaIndex: nil)
            root.files.append(file)
            holoFiles.append(file)
        }
        assignNames(root)
        bfs = Self.breadthFirst(root, joliet: false)
        jolietBFS = Self.breadthFirst(root, joliet: true)
        for d in bfs {
            d.isoSectors = Self.sectorsFor(recordLengths(d, joliet: false))
            d.jolietSectors = Self.sectorsFor(recordLengths(d, joliet: true))
        }
    }

    static func key(_ d: Dir, joliet: Bool) -> [UInt8] { joliet ? d.jolietName : Array(d.isoName.utf8) }
    static func key(_ f: File, joliet: Bool) -> [UInt8] { joliet ? f.jolietName : Array(f.isoName.utf8) }

    /// Breadth-first walk with children in ascending identifier order, which
    /// is path-table order (ECMA-119 §6.9.1: level, then parent number, then
    /// identifier). Numbers the directories for that namespace.
    private static func breadthFirst(_ root: Dir, joliet: Bool) -> [Dir] {
        var queue = [root]
        var i = 0
        while i < queue.count {
            let d = queue[i]
            if joliet { d.jolietNumber = i + 1 } else { d.isoNumber = i + 1 }
            queue += d.dirs.sorted { key($0, joliet: joliet).lexicographicallyPrecedes(key($1, joliet: joliet)) }
            i += 1
        }
        return queue
    }

    /// Children of `d` in the order their records are written: ascending
    /// identifier bytes of the namespace. Extent sizing and serialisation
    /// both walk this one list — records never straddle a sector, so how many
    /// sectors a directory needs depends on the order of its records.
    func orderedEntries(for d: Dir, joliet: Bool) -> [Entry] {
        var entries: [Entry] = []
        entries.reserveCapacity(d.dirs.count + d.files.count)
        for c in d.dirs {
            let key = Self.key(c, joliet: joliet)
            entries.append(Entry(key: key, dir: c, file: nil, recordLength: Self.recordLength(nameLength: key.count),
                                 recordCount: 1))
        }
        for f in d.files {
            let key = Self.key(f, joliet: joliet)
            entries.append(Entry(key: key, dir: nil, file: f, recordLength: Self.recordLength(nameLength: key.count),
                                 recordCount: Self.extents(of: f.sizeBytes)))
        }
        return entries.sorted { $0.key.lexicographicallyPrecedes($1.key) }
    }

    // MARK: Names

    private func assignNames(_ dir: Dir) {
        var usedISO = Set<String>()
        var usedJoliet = Set<[UInt8]>()
        for d in dir.dirs {
            d.isoName = Self.unique(Self.isoBase(d.name, maxLength: 31), ext: nil, used: &usedISO)
            d.jolietName = Self.uniqueJoliet(d.name, suffix: "", used: &usedJoliet)
            assignNames(d)
        }
        for f in dir.files {
            let (base, ext) = Self.splitExtension(f.name)
            let isoBase = Self.isoBase(base, maxLength: 24)
            let isoExt = Self.isoBase(ext, maxLength: 4)
            f.isoName = Self.unique(isoBase, ext: isoExt, used: &usedISO) + ";1"
            f.jolietName = Self.uniqueJoliet(f.name, suffix: ";1", used: &usedJoliet)
        }
    }

    static func splitExtension(_ name: String) -> (String, String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        return (String(name[..<dot]), String(name[name.index(after: dot)...]))
    }

    static func isoBase(_ s: String, maxLength: Int) -> String {
        let mapped = s.uppercased().unicodeScalars.map { c -> Character in
            (c >= "A" && c <= "Z") || (c >= "0" && c <= "9") || c == "_" ? Character(c) : "_"
        }
        return String(String(mapped).prefix(maxLength))
    }

    static func unique(_ base: String, ext: String?, used: inout Set<String>) -> String {
        func compose(_ b: String) -> String { ext.map { $0.isEmpty ? b + "." : b + "." + $0 } ?? b }
        var b = base.isEmpty ? "_" : base
        var candidate = compose(b)
        var n = 1
        while used.contains(candidate) {
            let suffix = "~\(n)"
            b = String(base.prefix(max(1, (ext == nil ? 31 : 24) - suffix.count))) + suffix
            candidate = compose(b)
            n += 1
        }
        used.insert(candidate)
        return candidate
    }

    static func ucs2(_ s: String) -> [UInt8] {
        var out: [UInt8] = []
        for unit in s.utf16 {
            out.append(UInt8(unit >> 8))
            out.append(UInt8(unit & 0xFF))
        }
        return out
    }

    static func uniqueJoliet(_ name: String, suffix: String, used: inout Set<[UInt8]>) -> [UInt8] {
        // Joliet readers (macOS cd9660, Windows) expect precomposed (NFC) UCS-2;
        // APFS hands back decomposed names that cd9660 silently drops.
        let cleaned = String(name.precomposedStringWithCanonicalMapping.map { "*/:;?\\".contains($0) ? "_" : $0 })
        let limit = 64 - suffix.count
        func clip(_ s: String, _ maxUnits: Int) -> String {
            var units = Array(s.utf16.prefix(max(0, maxUnits)))
            // Never split a surrogate pair.
            if let last = units.last, UTF16.isLeadSurrogate(last) { units.removeLast() }
            return String(decoding: units, as: UTF16.self)
        }
        var candidate = ucs2(clip(cleaned, limit) + suffix)
        var n = 1
        while used.contains(candidate) {
            let (base, ext) = splitExtension(cleaned)
            let tag = "~\(n)"
            // A very long "extension" is clipped too, so the renamed entry
            // still fits the 64-unit Joliet name (and its directory record).
            let shortExt = clip(ext, limit - tag.utf16.count - 2)
            let tail = shortExt.isEmpty ? tag : tag + "." + shortExt
            candidate = ucs2(clip(base, max(1, limit - tail.utf16.count)) + tail + suffix)
            n += 1
        }
        used.insert(candidate)
        return candidate
    }

    // MARK: Records

    static func recordLength(nameLength: Int) -> Int { 33 + nameLength + (nameLength % 2 == 0 ? 1 : 0) }

    static func extents(of size: Int64) -> Int {
        max(1, Int((size + HybridISOLayout.maxExtentBytes - 1) / HybridISOLayout.maxExtentBytes))
    }

    /// Record lengths of `d`'s extent in written order: ".", "..", then
    /// `orderedEntries`.
    func recordLengths(_ d: Dir, joliet: Bool) -> [Int] {
        var lengths = [34, 34]
        for e in orderedEntries(for: d, joliet: joliet) {
            lengths += Array(repeating: e.recordLength, count: e.recordCount)
        }
        return lengths
    }

    /// Greedy placement of records in sequence; a record that does not fit
    /// in the rest of a sector starts the next one. Returns each record's
    /// byte offset in the extent and the sectors used.
    static func pack(_ lengths: [Int]) -> (offsets: [Int], sectors: Int) {
        var offsets: [Int] = []
        offsets.reserveCapacity(lengths.count)
        var sector = 0, used = 0
        for len in lengths {
            if used + len > 2048 {
                sector += 1
                used = 0
            }
            offsets.append(sector * 2048 + used)
            used += len
        }
        return (offsets, sector + 1)
    }

    static func sectorsFor(_ lengths: [Int]) -> Int { pack(lengths).sectors }

    func pathTableBytes(joliet: Bool) -> Int {
        bfs.reduce(0) { total, d in
            let n = d === root ? 1 : (joliet ? d.jolietName.count : d.isoName.utf8.count)
            return total + 8 + n + (n % 2)
        }
    }

    func pathTableSectors(joliet: Bool) -> Int { max(1, (pathTableBytes(joliet: joliet) + 2047) / 2048) }

    /// Lay out path tables + directory extents from `start`; returns the end LBA.
    @discardableResult
    func assignMetadata(startingAt start: Int) -> (end: Int, isoL: Int, isoM: Int, jolL: Int, jolM: Int) {
        var lba = start
        let pp = pathTableSectors(joliet: false), jp = pathTableSectors(joliet: true)
        let isoL = lba; lba += pp
        let isoM = lba; lba += pp
        let jolL = lba; lba += jp
        let jolM = lba; lba += jp
        for d in bfs {
            d.isoLBA = lba
            lba += d.isoSectors
        }
        for d in jolietBFS {
            d.jolietLBA = lba
            lba += d.jolietSectors
        }
        return (lba, isoL, isoM, jolL, jolM)
    }

    func metadataEndLBA(startingAt start: Int) -> Int { assignMetadata(startingAt: start).end }
}

// MARK: - Plan

public struct HybridISOPlan: Sendable {
    public struct FileEntry: Sendable, Hashable {
        public var discPath: String
        public var lba: Int
        public var sizeBytes: Int64
        public var mediaIndex: Int?
        public var isSyntheticHologram: Bool { mediaIndex == nil }
    }

    public var volumeId: String
    public var totalClusters: Int
    public var totalSectors: Int { totalClusters * BD.sectorsPerCluster }
    public var totalBytes: Int64 { Int64(totalSectors) * 2048 }
    public var metadataEndLBA: Int
    public var dataStartLBA: Int
    public var mediaStartLBA: Int?
    public var mediaEndLBA: Int?
    public var files: [FileEntry]
    public var radialMap: DiscRadialMap
    /// True when the encoder uses 1:1 physical coordinates (`rDesign == rPhys`).
    public var usesDirectPhysicalRadius: Bool = false
    public var discFormat: DiscFormat = .bdr25
    public var psnStart: Int { discFormat.firstLayer0PSN }
    public var psnEnd: Int { discFormat.firstLayer0PSN + totalSectors - 1 }
}

public enum HybridISOError: Error, LocalizedError, Equatable {
    case discTooSmall(needed: Int, available: Int)
    case exceedsLayer(clusters: Int)
    case mediaShort(String)
    case invalidMediaFile(String)

    public var errorDescription: String? {
        switch self {
        case .discTooSmall(let n, let a): "The disc span holds \(a) clusters but metadata + media need \(n)."
        case .exceedsLayer(let c): "\(c) clusters exceed the single-layer disc capacity."
        case .mediaShort(let name): "“\(name)” changed size while streaming."
        case .invalidMediaFile(let reason): "Invalid media file: \(reason)."
        }
    }
}

/// One 64 KiB cluster (32 logical sectors) of the image.
public struct ISOCluster: Sendable, Hashable {
    public var index: Int
    public var bytes: Data
}

public struct HybridISOWriter: Sendable {
    public var calibrationKey: DriveCalibrationKey?
    /// Physical selection before rendering, independent of calibration or speed.
    /// This is transient drive state and never goes into the ISO or project.
    public var selectedDisc: DiscProbe.Selection?
    public let plan: HybridISOPlan
    public let project: DiscProject
    public let field: HologramField
    public let createdAt: Date
    let cdCalibration: CD.Calibration
    /// Pre-built metadata sectors keyed by LBA.
    let metadata: [Int: [UInt8]]

    public init(project: DiscProject, field: HologramField, createdAt: Date = Date(),
                cdCalibration: CD.Calibration = CD.nominalCalibration) throws {
        for media in project.mediaFiles {
            guard media.url.isFileURL else {
                throw HybridISOError.invalidMediaFile("“\(media.discPath)” must be a local file URL")
            }
            guard media.sizeBytes >= 0 else {
                throw HybridISOError.invalidMediaFile("“\(media.discPath)” has a negative byte size")
            }
            if MediaPathGuard.isSensitiveURL(media.url) {
                throw HybridISOError.invalidMediaFile("“\(media.discPath)” points to a restricted credential or system file")
            }
        }
        self.project = project
        self.field = field
        self.createdAt = createdAt
        self.cdCalibration = cdCalibration
        let trimsOuterMargin = project.trimUnusedOuterMargin && project.discSpan == .full
        let activeOuter = trimsOuterMargin ? field.activeOuterRadiusMm() : nil
        let total = project.discClusters(activeOuterRadiusMm: activeOuter, cdCalibration: cdCalibration)
        guard total <= project.discFormat.clustersPerLayer else { throw HybridISOError.exceedsLayer(clusters: total) }
        let totalSectors = total * BD.sectorsPerCluster
        let hasMedia = !project.mediaFiles.isEmpty

        // Iterate: the number of HOLO files depends on where data starts.
        var holoSectors: [Int] = []
        var tree = DirectoryTree(media: [], holoFiles: 0)
        var layout = tree.assignMetadata(startingAt: HybridISOLayout.firstPathTableLBA)
        var dataStart = 0
        for _ in 0..<3 {
            tree = DirectoryTree(media: project.mediaFiles.map { ($0.discPath, $0.sizeBytes) },
                                 holoFiles: hasMedia ? 0 : max(holoSectors.count, 1), holoSectors: holoSectors)
            layout = tree.assignMetadata(startingAt: HybridISOLayout.firstPathTableLBA)
            dataStart = max(HybridISOLayout.minimumDataStartLBA, HybridISOLayout.roundUp(layout.end, BD.sectorsPerCluster))
            if hasMedia { break }
            var remaining = totalSectors - dataStart
            var next: [Int] = []
            while remaining > 0 {
                let s = min(HybridISOLayout.maxHoloFileSectors, remaining)
                next.append(s)
                remaining -= s
            }
            if next == holoSectors { break }
            holoSectors = next
        }
        let metadataClusters = dataStart / BD.sectorsPerCluster
        let mediaSectors = tree.mediaFiles.reduce(0) { $0 + $1.sectors }
        let mediaClusters = (mediaSectors + BD.sectorsPerCluster - 1) / BD.sectorsPerCluster
        let needed = metadataClusters + mediaClusters + (hasMedia ? 0 : 1)
        guard needed <= total else { throw HybridISOError.discTooSmall(needed: needed, available: total) }

        var mediaStart: Int?
        if hasMedia {
            mediaStart = project.mediaPosition == .inner ? dataStart : totalSectors - mediaClusters * BD.sectorsPerCluster
            var lba = mediaStart!
            for f in tree.mediaFiles {
                f.lba = lba
                lba += f.sectors
            }
        } else {
            var lba = dataStart
            for f in tree.holoFiles {
                f.lba = lba
                lba += f.sectors
            }
        }
        metadata = Self.buildMetadata(tree: tree, layout: layout, totalSectors: totalSectors,
                                      volumeId: Self.volumeIdentifier(project.title), title: project.title,
                                      date: createdAt)
        var entries: [HybridISOPlan.FileEntry] = []
        for f in tree.mediaFiles {
            entries.append(.init(discPath: project.mediaFiles[f.mediaIndex!].discPath, lba: f.lba,
                                 sizeBytes: f.sizeBytes, mediaIndex: f.mediaIndex))
        }
        for f in tree.holoFiles {
            entries.append(.init(discPath: f.name, lba: f.lba, sizeBytes: f.sizeBytes, mediaIndex: nil))
        }
        let map = project.radialMap(metadataClusters: metadataClusters, activeOuterRadiusMm: activeOuter,
                                    cdCalibration: cdCalibration)
        plan = HybridISOPlan(
            volumeId: Self.volumeIdentifier(project.title), totalClusters: total, metadataEndLBA: layout.end,
            dataStartLBA: dataStart, mediaStartLBA: mediaStart, mediaEndLBA: mediaStart.map { $0 + mediaSectors },
            files: entries,
            radialMap: map, usesDirectPhysicalRadius: map.usesDirectPhysicalRadius,
            discFormat: project.discFormat
        )
    }

    static func volumeIdentifier(_ title: String) -> String {
        let id = DirectoryTree.isoBase(title, maxLength: 32)
        return id.isEmpty ? "HOLODISC" : id
    }

    /// Metadata sector at `lba` (nil when the sector is data or pattern).
    public func metadataSector(_ lba: Int) -> [UInt8]? { metadata[lba] }

    // MARK: Metadata serialisation

    private static func both32(_ b: inout [UInt8], _ o: Int, _ v: UInt32) {
        b[o] = UInt8(v & 0xFF); b[o + 1] = UInt8(v >> 8 & 0xFF); b[o + 2] = UInt8(v >> 16 & 0xFF); b[o + 3] = UInt8(v >> 24)
        b[o + 4] = UInt8(v >> 24); b[o + 5] = UInt8(v >> 16 & 0xFF); b[o + 6] = UInt8(v >> 8 & 0xFF); b[o + 7] = UInt8(v & 0xFF)
    }

    private static func both16(_ b: inout [UInt8], _ o: Int, _ v: UInt16) {
        b[o] = UInt8(v & 0xFF); b[o + 1] = UInt8(v >> 8); b[o + 2] = UInt8(v >> 8); b[o + 3] = UInt8(v & 0xFF)
    }

    private static func le32(_ b: inout [UInt8], _ o: Int, _ v: UInt32) {
        for k in 0..<4 { b[o + k] = UInt8(v >> (8 * UInt32(k)) & 0xFF) }
    }

    private static func be32(_ b: inout [UInt8], _ o: Int, _ v: UInt32) {
        for k in 0..<4 { b[o + k] = UInt8(v >> (8 * UInt32(3 - k)) & 0xFF) }
    }

    private static func text(_ b: inout [UInt8], _ o: Int, _ len: Int, _ s: String) {
        let bytes = Array(s.utf8)
        for i in 0..<len { b[o + i] = i < bytes.count ? bytes[i] & 0x7F : 0x20 }
    }

    private static func ucs2Text(_ b: inout [UInt8], _ o: Int, _ len: Int, _ s: String) {
        let u = DirectoryTree.ucs2(s)
        for i in stride(from: 0, to: len - 1, by: 2) {
            if i + 1 < u.count {
                b[o + i] = u[i]
                b[o + i + 1] = u[i + 1]
            } else {
                b[o + i] = 0x00
                b[o + i + 1] = 0x20
            }
        }
    }

    private static func decDate(_ b: inout [UInt8], _ o: Int, _ d: Date?) {
        guard let d else {
            text(&b, o, 16, "0000000000000000")
            b[o + 16] = 0
            return
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
        text(&b, o, 16, String(format: "%04d%02d%02d%02d%02d%02d00", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!))
        b[o + 16] = 0
    }

    private static func dirDate(_ d: Date) -> [UInt8] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
        return [UInt8(c.year! - 1900), UInt8(c.month!), UInt8(c.day!), UInt8(c.hour!), UInt8(c.minute!), UInt8(c.second!), 0]
    }

    static func dirRecord(name: [UInt8], lba: Int, size: UInt32, flags: UInt8, date: [UInt8]) -> [UInt8] {
        let len = DirectoryTree.recordLength(nameLength: name.count)
        var r = [UInt8](repeating: 0, count: len)
        r[0] = UInt8(len)
        both32(&r, 2, UInt32(lba))
        both32(&r, 10, size)
        for i in 0..<7 { r[18 + i] = date[i] }
        r[25] = flags
        both16(&r, 28, 1)
        r[32] = UInt8(name.count)
        for (i, c) in name.enumerated() { r[33 + i] = c }
        return r
    }

    private static func fileRecords(_ f: DirectoryTree.File, name: [UInt8], date: [UInt8]) -> [[UInt8]] {
        let clampedSize = max(Int64(0), f.sizeBytes)
        let extents = DirectoryTree.extents(of: clampedSize)
        var out: [[UInt8]] = []
        var remaining = clampedSize
        var lba = f.lba
        for e in 0..<extents {
            let size = e == extents - 1 ? remaining : HybridISOLayout.maxExtentBytes
            out.append(dirRecord(name: name, lba: lba, size: UInt32(clamping: max(0, size)), flags: e == extents - 1 ? 0 : 0x80, date: date))
            remaining -= size
            lba += Int(size / 2048)
        }
        return out
    }

    private static func directoryExtent(_ d: DirectoryTree.Dir, in tree: DirectoryTree, joliet: Bool,
                                        date: [UInt8]) -> [UInt8] {
        let selfLBA = joliet ? d.jolietLBA : d.isoLBA
        let selfSectors = joliet ? d.jolietSectors : d.isoSectors
        let parent = d.parent ?? d
        var records = [
            dirRecord(name: [0], lba: selfLBA, size: UInt32(selfSectors * 2048), flags: 2, date: date),
            dirRecord(name: [1], lba: joliet ? parent.jolietLBA : parent.isoLBA,
                      size: UInt32((joliet ? parent.jolietSectors : parent.isoSectors) * 2048), flags: 2, date: date),
        ]
        // The same ordered list the extent was sized from.
        for e in tree.orderedEntries(for: d, joliet: joliet) {
            if let c = e.dir {
                records.append(dirRecord(name: e.key, lba: joliet ? c.jolietLBA : c.isoLBA,
                                         size: UInt32((joliet ? c.jolietSectors : c.isoSectors) * 2048), flags: 2,
                                         date: date))
            } else if let f = e.file {
                records += fileRecords(f, name: e.key, date: date)
            }
        }
        let packed = DirectoryTree.pack(records.map(\.count))
        precondition(packed.sectors == selfSectors,
                     "directory extent needs \(packed.sectors) sectors but \(selfSectors) were allocated")
        var out = [UInt8](repeating: 0, count: selfSectors * 2048)
        for (r, offset) in zip(records, packed.offsets) {
            out.replaceSubrange(offset..<offset + r.count, with: r)
        }
        return out
    }

    private static func pathTable(_ tree: DirectoryTree, joliet: Bool, littleEndian: Bool) -> [UInt8] {
        var out: [UInt8] = []
        // Each namespace has its own record order and directory numbers.
        for d in joliet ? tree.jolietBFS : tree.bfs {
            let name: [UInt8] = d === tree.root ? [0] : DirectoryTree.key(d, joliet: joliet)
            var rec = [UInt8](repeating: 0, count: 8 + name.count + name.count % 2)
            rec[0] = UInt8(name.count)
            let lba = UInt32(joliet ? d.jolietLBA : d.isoLBA)
            let parent = UInt16(clamping: d.parent.map { joliet ? $0.jolietNumber : $0.isoNumber } ?? 1)
            if littleEndian {
                le32(&rec, 2, lba)
                rec[6] = UInt8(parent & 0xFF); rec[7] = UInt8(parent >> 8)
            } else {
                be32(&rec, 2, lba)
                rec[6] = UInt8(parent >> 8); rec[7] = UInt8(parent & 0xFF)
            }
            for (i, c) in name.enumerated() { rec[8 + i] = c }
            out += rec
        }
        return out
    }

    private static func volumeDescriptor(joliet: Bool, tree: DirectoryTree, pathL: Int, pathM: Int, pathBytes: Int,
                                         totalSectors: Int, volumeId: String, title: String, date: Date) -> [UInt8] {
        var s = [UInt8](repeating: 0, count: 2048)
        s[0] = joliet ? 2 : 1
        text(&s, 1, 5, "CD001")
        s[6] = 1
        if joliet {
            ucs2Text(&s, 8, 32, "MACOS")
            ucs2Text(&s, 40, 32, String(title.prefix(16)))
            // Joliet UCS-2 level 3 escape sequence.
            s[88] = 0x25; s[89] = 0x2F; s[90] = 0x45
        } else {
            text(&s, 8, 32, "MACOS")
            text(&s, 40, 32, volumeId)
        }
        both32(&s, 80, UInt32(totalSectors))
        both16(&s, 120, 1)
        both16(&s, 124, 1)
        both16(&s, 128, 2048)
        both32(&s, 132, UInt32(pathBytes))
        le32(&s, 140, UInt32(pathL))
        be32(&s, 148, UInt32(pathM))
        let root = tree.root
        let rootRecord = dirRecord(name: [0], lba: joliet ? root.jolietLBA : root.isoLBA,
                                   size: UInt32((joliet ? root.jolietSectors : root.isoSectors) * 2048), flags: 2,
                                   date: dirDate(date))
        for (i, c) in rootRecord.enumerated() { s[156 + i] = c }
        let fields: [(Int, String)] = [(190, "HOLODISC"), (318, "HOLODISC"), (446, "HOLODISC MACOS STUDIO"),
                                       (574, "HOLODISC 0.2 ISO/IEC 30190 HYBRID SCRAMBLER-INVERTED")]
        for (o, v) in fields {
            if joliet { ucs2Text(&s, o, 128, v) } else { text(&s, o, 128, v) }
        }
        for o in [702, 739, 776] {
            if joliet { ucs2Text(&s, o, 37, "") } else { text(&s, o, 37, "") }
        }
        decDate(&s, 813, date)
        decDate(&s, 830, date)
        decDate(&s, 847, nil)
        decDate(&s, 864, nil)
        s[881] = 1
        return s
    }

    private static func buildMetadata(tree: DirectoryTree,
                                      layout: (end: Int, isoL: Int, isoM: Int, jolL: Int, jolM: Int),
                                      totalSectors: Int, volumeId: String, title: String, date: Date) -> [Int: [UInt8]] {
        var sectors: [Int: [UInt8]] = [:]
        let dd = dirDate(date)
        sectors[HybridISOLayout.pvdLBA] = volumeDescriptor(
            joliet: false, tree: tree, pathL: layout.isoL, pathM: layout.isoM, pathBytes: tree.pathTableBytes(joliet: false),
            totalSectors: totalSectors, volumeId: volumeId, title: title, date: date)
        sectors[HybridISOLayout.jolietLBA] = volumeDescriptor(
            joliet: true, tree: tree, pathL: layout.jolL, pathM: layout.jolM, pathBytes: tree.pathTableBytes(joliet: true),
            totalSectors: totalSectors, volumeId: volumeId, title: title, date: date)
        var term = [UInt8](repeating: 0, count: 2048)
        term[0] = 255
        text(&term, 1, 5, "CD001")
        term[6] = 1
        sectors[HybridISOLayout.terminatorLBA] = term
        func place(_ bytes: [UInt8], at lba: Int, sectorsCount: Int) {
            for k in 0..<sectorsCount {
                var sector = [UInt8](repeating: 0, count: 2048)
                let lo = k * 2048
                if lo < bytes.count {
                    let hi = min(bytes.count, lo + 2048)
                    sector.replaceSubrange(0..<(hi - lo), with: bytes[lo..<hi])
                }
                sectors[lba + k] = sector
            }
        }
        let pp = tree.pathTableSectors(joliet: false), jp = tree.pathTableSectors(joliet: true)
        place(pathTable(tree, joliet: false, littleEndian: true), at: layout.isoL, sectorsCount: pp)
        place(pathTable(tree, joliet: false, littleEndian: false), at: layout.isoM, sectorsCount: pp)
        place(pathTable(tree, joliet: true, littleEndian: true), at: layout.jolL, sectorsCount: jp)
        place(pathTable(tree, joliet: true, littleEndian: false), at: layout.jolM, sectorsCount: jp)
        for d in tree.bfs {
            place(directoryExtent(d, in: tree, joliet: false, date: dd), at: d.isoLBA, sectorsCount: d.isoSectors)
            place(directoryExtent(d, in: tree, joliet: true, date: dd), at: d.jolietLBA, sectorsCount: d.jolietSectors)
        }
        return sectors
    }

    // MARK: Streaming

    /// Synchronous pull-based cluster generator (constant memory: one 64 KiB
    /// cluster, one keystream and one open media handle at a time).
    public func makeClusterStream() -> ClusterStream { ClusterStream(writer: self) }

    /// Async pull-based stream (natural back-pressure).
    public func clusters() -> AsyncThrowingStream<ISOCluster, Error> {
        let box = ClusterStreamBox(makeClusterStream())
        return AsyncThrowingStream(unfolding: { try box.next() })
    }

    /// Stream the image to `url` using multi-core ARM NEON batch generation
    /// and large contiguous `write(2)` syscalls. `progress(clustersWritten, total)`.
    public func write(to url: URL, progress: ((Int, Int) -> Void)? = nil) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        let fd = handle.fileDescriptor
        let stream = makeClusterStream()
        while let batch = try stream.nextBatch(maxClusters: ParallelClusterPipeline.defaultBatchClusters) {
            try batch.writeAll(toFileDescriptor: fd)
            progress?(batch.startCluster + batch.clusterCount, plan.totalClusters)
        }
    }
}

final class ClusterStreamBox: @unchecked Sendable {
    private let lock = NSLock()
    private let stream: ClusterStream
    init(_ stream: ClusterStream) { self.stream = stream }
    func next() throws -> ISOCluster? {
        lock.lock()
        defer { lock.unlock() }
        return try stream.next()
    }
}

// MARK: - Pooled Batch Buffers & Flattened Layouts

/// Reusable 64-byte-aligned batch buffer pool to eliminate per-cluster
/// `vm_allocate` / page-fault churn while keeping memory strictly bounded.
final class BatchBufferPool: @unchecked Sendable {
    private let lock = NSLock()
    private var freeList: [UnsafeMutableRawPointer] = []
    let bufferBytes: Int
    let maxPooled: Int

    init(bufferBytes: Int, maxPooled: Int) {
        self.bufferBytes = max(BD.payloadBytesPerCluster, bufferBytes)
        self.maxPooled = max(1, maxPooled)
    }

    func acquire() -> UnsafeMutableRawPointer {
        lock.lock()
        let recycled = freeList.popLast()
        lock.unlock()
        return recycled ?? UnsafeMutableRawPointer.allocate(byteCount: bufferBytes, alignment: 64)
    }

    func release(_ ptr: UnsafeMutableRawPointer) {
        lock.lock()
        if freeList.count < maxPooled {
            freeList.append(ptr)
            lock.unlock()
        } else {
            lock.unlock()
            ptr.deallocate()
        }
    }

    deinit {
        for ptr in freeList { ptr.deallocate() }
    }
}

/// Ref-counted owner of a pooled batch buffer. Any zero-copy `Data` slice or
/// `ISOClusterBatch` retains this object; when the last reference drops, the
/// underlying 64-byte-aligned slab returns to `pool` (or frees if unpooled).
final class BatchStorage: @unchecked Sendable {
    let base: UnsafeMutableRawPointer
    let byteCount: Int
    private let pool: BatchBufferPool

    init(pool: BatchBufferPool, byteCount: Int) {
        self.pool = pool
        self.byteCount = byteCount
        self.base = pool.acquire()
    }

    deinit {
        pool.release(base)
    }
}

/// A contiguous batch of 1…N generated 64 KiB clusters backed by a pooled
/// 64-byte-aligned buffer for zero-copy `write(2)` and batched SCSI burns.
public struct ISOClusterBatch: @unchecked Sendable {
    public let startCluster: Int
    public let clusterCount: Int
    public var byteCount: Int { clusterCount * BD.payloadBytesPerCluster }
    let storage: BatchStorage
    let byteOffset: Int

    public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try body(UnsafeRawBufferPointer(start: storage.base.advanced(by: byteOffset), count: byteCount))
    }

    func withUnsafeMutableBytes<R>(_ body: (UnsafeMutableRawBufferPointer) throws -> R) rethrows -> R {
        try body(UnsafeMutableRawBufferPointer(start: storage.base.advanced(by: byteOffset), count: byteCount))
    }

    /// Zero-copy `Data` view (always with `startIndex == 0`).
    public var data: Data {
        let owner = storage
        return Data(bytesNoCopy: owner.base.advanced(by: byteOffset), count: byteCount,
                    deallocator: .custom { _, _ in withExtendedLifetime(owner) {} })
    }

    /// Write all bytes to a POSIX file descriptor, handling partial writes and `EINTR`.
    func writeAll(toFileDescriptor fd: Int32) throws {
        var written = 0
        let total = byteCount
        let ptr = storage.base.advanced(by: byteOffset)
        while written < total {
            let n = Darwin.write(fd, ptr.advanced(by: written), total - written)
            if n > 0 {
                written += n
            } else if n == -1 && errno == EINTR {
                continue
            } else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
    }
}

/// Process-wide flattened `BluRayPayloadLayout` tables for the C NEON kernel.
final class FlattenedPayloadLayout: @unchecked Sendable {
    static let shared = FlattenedPayloadLayout()

    let frameStart: UnsafeMutablePointer<Int32>
    let frameBaseArcMm: UnsafeMutablePointer<Double>
    let frameFirstBit: UnsafeMutablePointer<Double>
    let frameLastBit: UnsafeMutablePointer<Double>
    let payloadOffsets: UnsafeMutablePointer<UInt16>
    let bitInFrame: UnsafeMutablePointer<Double>

    private init() {
        let frameCount = BluRayPayloadLayout.recordingFrames
        frameStart = .allocate(capacity: frameCount + 1)
        frameBaseArcMm = .allocate(capacity: frameCount)
        frameFirstBit = .allocate(capacity: frameCount)
        frameLastBit = .allocate(capacity: frameCount)
        payloadOffsets = .allocate(capacity: BD.payloadBytesPerCluster)
        bitInFrame = .allocate(capacity: BD.payloadBytesPerCluster)

        let frames = BluRayPayloadLayout.framePayloads
        let baseBits = BluRayPayloadLayout.frameBaseChannelBits
        var cursor = 0
        for f in 0..<frameCount {
            frameStart[f] = Int32(cursor)
            frameBaseArcMm[f] = baseBits[f] * BD.channelBitLengthMm
            let entries = frames[f]
            frameFirstBit[f] = entries.first?.bitInFrame ?? 0
            frameLastBit[f] = entries.last?.bitInFrame ?? 0
            for e in entries {
                payloadOffsets[cursor] = UInt16(e.payloadIndex)
                bitInFrame[cursor] = e.bitInFrame
                cursor += 1
            }
        }
        frameStart[frameCount] = Int32(cursor)
    }

    deinit {
        frameStart.deallocate()
        frameBaseArcMm.deallocate()
        frameFirstBit.deallocate()
        frameLastBit.deallocate()
        payloadOffsets.deallocate()
        bitInFrame.deallocate()
    }
}

/// Precomputed per-field cell LUT and C `hd_cluster_plan_t` descriptor.
/// Built once at `ClusterStream` / `ParallelClusterPipeline` init and shared
/// read-only across all worker threads.
final class PreparedFieldLUT: @unchecked Sendable {
    private let layout = FlattenedPayloadLayout.shared
    private let cellCount: Int
    private let radialBins: Int

    private let cellKind: UnsafeMutablePointer<UInt8>
    private let cellByte: UnsafeMutablePointer<UInt8>
    private let cellStep: UnsafeMutablePointer<UInt32>
    private let cellCarrierOffset: UnsafeMutablePointer<UInt32>?
    private let cellCarrierLen: UnsafeMutablePointer<UInt16>?
    private let carrierPool: UnsafeMutablePointer<UInt8>?
    private let rowUniformByte: UnsafeMutablePointer<Int16>

    private let animPatternIndex: UnsafeMutablePointer<UInt16>?
    private let animPatternWeights: UnsafeMutablePointer<Float>?
    private let animCarrierOffsets: UnsafeMutablePointer<UInt32>?
    private let animCarrierLens: UnsafeMutablePointer<UInt16>?
    private let animCarrierPool: UnsafeMutablePointer<UInt8>?
    private let animCarrierPeriodsUm: UnsafeMutablePointer<Double>?

    let cPlan: hd_cluster_plan_t

    init(writer: HybridISOWriter, spiral: BluRaySpiralGeometry, covered: ClosedRange<Double>,
         directPhysical: Bool) {
        let field = writer.field
        let radialBins = max(1, field.radialBins)
        let angularBins = max(1, field.angularBins)
        let totalCells = radialBins * angularBins
        self.radialBins = radialBins
        self.cellCount = totalCells

        let filler = RealDiscCarriers.darkBytes[0]
        let crisp = writer.project.renderStyle == .crispHologram
        let sculpted = writer.project.renderStyle == .sculpted3D
            && field.normalTangential.count == totalCells
            && field.animation == nil

        func patternBytes(_ bytes: [UInt8], periodUm: Double) -> [UInt8] {
            if crisp { return RealDiscCarriers.carrierBytes(forTargetPeriodUm: periodUm) }
            return bytes.isEmpty ? RealDiscCarriers.bright6T : bytes
        }
        let carriers: [[UInt8]] = sculpted
            ? SculptedCarrierLadder.rungs.map(\.bytes)
            : field.cells.map { patternBytes($0.carrier.bytes, periodUm: $0.carrier.periodUm) }
        let hasMultiByteCarrier = carriers.contains { $0.count > 1 }

        cellKind = .allocate(capacity: totalCells)
        cellByte = .allocate(capacity: totalCells)
        cellStep = .allocate(capacity: totalCells)
        rowUniformByte = .allocate(capacity: radialBins)

        if hasMultiByteCarrier && field.animation == nil {
            cellCarrierOffset = .allocate(capacity: totalCells)
            cellCarrierLen = .allocate(capacity: totalCells)
            var poolBytes: [UInt8] = []
            var carrierOffsets = [UInt32](repeating: 0, count: carriers.count)
            var carrierLens = [UInt16](repeating: 0, count: carriers.count)
            for (ci, pat) in carriers.enumerated() {
                carrierOffsets[ci] = UInt32(poolBytes.count)
                carrierLens[ci] = UInt16(pat.count)
                poolBytes.append(contentsOf: pat)
            }
            let pool = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, poolBytes.count))
            for i in poolBytes.indices { pool[i] = poolBytes[i] }
            carrierPool = pool

            Self.populateStaticLUT(
                field: field, radialBins: radialBins, angularBins: angularBins,
                crisp: crisp, sculpted: sculpted, filler: filler, carriers: carriers,
                carrierOffsets: carrierOffsets, carrierLens: carrierLens,
                cellKind: cellKind, cellByte: cellByte, cellStep: cellStep,
                cellCarrierOffset: cellCarrierOffset, cellCarrierLen: cellCarrierLen,
                rowUniformByte: rowUniformByte
            )
        } else {
            cellCarrierOffset = nil
            cellCarrierLen = nil
            carrierPool = nil
            if field.animation == nil {
                Self.populateStaticLUT(
                    field: field, radialBins: radialBins, angularBins: angularBins,
                    crisp: crisp, sculpted: false, filler: filler, carriers: carriers,
                    carrierOffsets: [], carrierLens: [],
                    cellKind: cellKind, cellByte: cellByte, cellStep: cellStep,
                    cellCarrierOffset: nil, cellCarrierLen: nil,
                    rowUniformByte: rowUniformByte
                )
            }
        }

        // Optional tilt-animation tables.
        var hasAnim: Int32 = 0
        var animCarrierCount: Int32 = 0
        var animPatternCount: Int32 = 0

        if let animation = field.animation {
            hasAnim = 1
            let animCarriers = animation.carriers.map { $0.bytes.isEmpty ? RealDiscCarriers.bright6T : $0.bytes }
            let ac = animCarriers.count
            let pc = animation.patternWeights.count
            animCarrierCount = Int32(ac)
            animPatternCount = Int32(pc)

            let patIdx = UnsafeMutablePointer<UInt16>.allocate(capacity: totalCells)
            let patWeights = UnsafeMutablePointer<Float>.allocate(capacity: max(1, pc * ac))
            let cOffsets = UnsafeMutablePointer<UInt32>.allocate(capacity: max(1, ac))
            let cLens = UnsafeMutablePointer<UInt16>.allocate(capacity: max(1, ac))
            let cPeriods = UnsafeMutablePointer<Double>.allocate(capacity: max(1, ac))
            var poolBytes: [UInt8] = []
            for j in 0..<ac {
                cOffsets[j] = UInt32(poolBytes.count)
                cLens[j] = UInt16(animCarriers[j].count)
                cPeriods[j] = animation.carriers[j].periodUm
                poolBytes.append(contentsOf: animCarriers[j])
            }
            let cPool = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, poolBytes.count))
            for i in poolBytes.indices { cPool[i] = poolBytes[i] }

            var patternActive = [Bool](repeating: false, count: pc)
            for p in 0..<pc {
                let row = animation.patternWeights[p]
                var active = false
                for j in 0..<ac {
                    let w = j < row.count ? row[j] : 0
                    patWeights[p * ac + j] = w
                    if w > 0 { active = true }
                }
                patternActive[p] = active
            }

            let mediaCount = field.mediaMask.count
            let idxCount = animation.patternIndex.count
            for ri in 0..<radialBins {
                let rowBase = ri * angularBins
                var allDark = true
                for ai in 0..<angularBins {
                    let cell = rowBase + ai
                    let masked = cell < mediaCount && field.mediaMask[cell] != 0
                    let pid = cell < idxCount ? animation.patternIndex[cell] : 0
                    patIdx[cell] = pid
                    cellByte[cell] = filler
                    cellStep[cell] = 0
                    if !masked && pid > 0 && Int(pid) < pc && patternActive[Int(pid)] {
                        cellKind[cell] = UInt8(HD_CELL_ANIM)
                        allDark = false
                    } else {
                        cellKind[cell] = UInt8(HD_CELL_DARK)
                    }
                }
                rowUniformByte[ri] = allDark ? Int16(filler) : -1
            }

            animPatternIndex = patIdx
            animPatternWeights = patWeights
            animCarrierOffsets = cOffsets
            animCarrierLens = cLens
            animCarrierPool = cPool
            animCarrierPeriodsUm = cPeriods
        } else {
            animPatternIndex = nil
            animPatternWeights = nil
            animCarrierOffsets = nil
            animCarrierLens = nil
            animCarrierPool = nil
            animCarrierPeriodsUm = nil
        }

        let rScale: Double
        let rOffset: Double
        if directPhysical {
            rScale = 1.0
            rOffset = 0.0
        } else {
            let span = max(covered.upperBound - covered.lowerBound, 1e-9)
            rScale = (BD.outerRadiusMm - BD.innerRadiusMm) / span
            rOffset = BD.innerRadiusMm - covered.lowerBound * rScale
        }

        let isStereoLightField = writer.project.renderStyle == .stereoParallax3D
            && writer.project.animation.mode == .static3D
        let isBDR = writer.project.discFormat == .bdr25
        let useViterbiTrellis: Int32 = (isBDR && (isStereoLightField
            || (field.animation?.usesContinuousTrellis == true))) ? 1 : 0
        let stereoCosineWarp: Int32
        let stereoSectorCount: Int32
        let stereoSectorCenterRad: Double
        if field.animation?.disableStereoCosineWarp == true {
            stereoCosineWarp = 0
            stereoSectorCount = 1
            stereoSectorCenterRad = Double.pi / 2.0
        } else {
            switch writer.project.stereoProjectionMode {
            case .uprightTopArc:
                stereoCosineWarp = 1
                stereoSectorCount = 1
                stereoSectorCenterRad = Double.pi / 2.0
            case .sectorUpright(let count):
                stereoCosineWarp = 1
                stereoSectorCount = Int32(max(1, count))
                stereoSectorCenterRad = Double.pi / 2.0
            case .tangential:
                stereoCosineWarp = 0
                stereoSectorCount = 1
                stereoSectorCenterRad = Double.pi / 2.0
            }
        }

        cPlan = hd_cluster_plan_t(
            frame_start: UnsafePointer(layout.frameStart),
            frame_base_arc_mm: UnsafePointer(layout.frameBaseArcMm),
            frame_first_bit: UnsafePointer(layout.frameFirstBit),
            frame_last_bit: UnsafePointer(layout.frameLastBit),
            payload_offsets: UnsafePointer(layout.payloadOffsets),
            bit_in_frame: UnsafePointer(layout.bitInFrame),
            radial_bins: Int32(radialBins),
            angular_bins: Int32(angularBins),
            cell_kind: UnsafePointer(cellKind),
            cell_byte: UnsafePointer(cellByte),
            cell_step: UnsafePointer(cellStep),
            cell_carrier_offset: cellCarrierOffset.map { UnsafePointer($0) },
            cell_carrier_len: cellCarrierLen.map { UnsafePointer($0) },
            carrier_pool: carrierPool.map { UnsafePointer($0) },
            row_uniform_byte: UnsafePointer(rowUniformByte),
            has_animation: hasAnim,
            anim_carrier_count: animCarrierCount,
            anim_pattern_count: animPatternCount,
            anim_pattern_index: animPatternIndex.map { UnsafePointer($0) },
            anim_pattern_weights: animPatternWeights.map { UnsafePointer($0) },
            anim_carrier_offsets: animCarrierOffsets.map { UnsafePointer($0) },
            anim_carrier_lens: animCarrierLens.map { UnsafePointer($0) },
            anim_carrier_pool: animCarrierPool.map { UnsafePointer($0) },
            spiral_r0: spiral.r0,
            spiral_r1: spiral.r1,
            spiral_b: spiral.b,
            spiral_inner_primitive: spiral.innerPrimitive,
            covered_lo: covered.lowerBound,
            covered_hi: covered.upperBound,
            r_min: field.rMinMm,
            r_max: field.rMaxMm,
            r_design_scale: rScale,
            r_design_offset: rOffset,
            filler: filler,
            use_viterbi_trellis: useViterbiTrellis,
            anim_carrier_periods_um: animCarrierPeriodsUm.map { UnsafePointer($0) },
            stereo_cosine_warp: stereoCosineWarp,
            stereo_sector_count: stereoSectorCount,
            stereo_sector_center_rad: stereoSectorCenterRad,
            trellis_dark_period_um: (field.animation?.trellisDarkPeriodUm ?? 0) > 0.25
                ? (field.animation?.trellisDarkPeriodUm ?? 0)
                : GratingCodebook.straightOnStereoDarkT * BD.channelBitLengthNm / 1000.0,
            trellis_block_group: 4,
            stereo_max_base_period_um: stereoCosineWarp != 0
                ? ((field.animation?.noAliasCosineWarp == true)
                    ? -1.0
                    : (field.animation?.carriers.map(\.periodUm).max() ?? 0.0))
                : 0.0
        )
    }

    private static func populateStaticLUT(
        field: HologramField,
        radialBins: Int,
        angularBins: Int,
        crisp: Bool,
        sculpted: Bool,
        filler: UInt8,
        carriers: [[UInt8]],
        carrierOffsets: [UInt32],
        carrierLens: [UInt16],
        cellKind: UnsafeMutablePointer<UInt8>,
        cellByte: UnsafeMutablePointer<UInt8>,
        cellStep: UnsafeMutablePointer<UInt32>,
        cellCarrierOffset: UnsafeMutablePointer<UInt32>?,
        cellCarrierLen: UnsafeMutablePointer<UInt16>?,
        rowUniformByte: UnsafeMutablePointer<Int16>
    ) {
        let carrierCount = carriers.count
        let layerLimit = field.cells.count
        let singleBytes = carriers.map { $0.first ?? filler }
        let singleFlags = carriers.map { $0.count == 1 }
        let bCount = field.brightness.count
        let lCount = field.layerIndex.count
        let mCount = field.mediaMask.count
        let nCount = field.normalTangential.count

        field.brightness.withUnsafeBufferPointer { bBuf in
            field.layerIndex.withUnsafeBufferPointer { lBuf in
                field.mediaMask.withUnsafeBufferPointer { mBuf in
                    field.normalTangential.withUnsafeBufferPointer { nBuf in
                        for ri in 0..<radialBins {
                            let rowBase = ri * angularBins
                            var allUniform = true
                            var uniformByte: Int16 = -2
                            for ai in 0..<angularBins {
                                let cell = rowBase + ai
                                let masked = cell < mCount && mBuf[cell] != 0
                                if masked || cell >= bCount || cell >= lCount {
                                    cellKind[cell] = UInt8(HD_CELL_DARK)
                                    cellByte[cell] = filler
                                    cellStep[cell] = 0
                                    let eff = Int16(filler)
                                    if uniformByte == -2 { uniformByte = eff }
                                    else if uniformByte != eff { allUniform = false }
                                    continue
                                }
                                let layer = Int(lBuf[cell])
                                let b = Double(bBuf[cell])
                                let invalidLayer = sculpted ? (layer >= layerLimit) : (layer >= carrierCount)
                                if invalidLayer || (crisp && b < 0.08) || (!crisp && b <= 0.0) {
                                    cellKind[cell] = UInt8(HD_CELL_DARK)
                                    cellByte[cell] = filler
                                    cellStep[cell] = 0
                                    let eff = Int16(filler)
                                    if uniformByte == -2 { uniformByte = eff }
                                    else if uniformByte != eff { allUniform = false }
                                    continue
                                }

                                let carrierIdx: Int
                                if sculpted {
                                    let nT = cell < nCount ? nBuf[cell] : 0
                                    carrierIdx = min(carrierCount - 1, max(0, SculptedCarrierLadder.rungIndex(forNormalTangential: nT)))
                                } else {
                                    carrierIdx = layer
                                }

                                let isSingle = singleFlags[carrierIdx]
                                let isConst = (crisp && b >= 0.45) || (!crisp && b >= 1.0)
                                if isConst {
                                    if isSingle {
                                        let cb = singleBytes[carrierIdx]
                                        cellKind[cell] = UInt8(HD_CELL_CONST_BYTE)
                                        cellByte[cell] = cb
                                        cellStep[cell] = 0
                                        let eff = Int16(cb)
                                        if uniformByte == -2 { uniformByte = eff }
                                        else if uniformByte != eff { allUniform = false }
                                    } else {
                                        cellKind[cell] = UInt8(HD_CELL_CONST_MULTI)
                                        cellByte[cell] = filler
                                        cellStep[cell] = 0
                                        cellCarrierOffset?[cell] = carrierOffsets[carrierIdx]
                                        cellCarrierLen?[cell] = carrierLens[carrierIdx]
                                        allUniform = false
                                    }
                                    continue
                                }

                                let scaled = (max(0.0, min(1.0, b)) * 4_294_967_296.0).rounded()
                                if scaled <= 0.0 {
                                    cellKind[cell] = UInt8(HD_CELL_DARK)
                                    cellByte[cell] = filler
                                    cellStep[cell] = 0
                                    let eff = Int16(filler)
                                    if uniformByte == -2 { uniformByte = eff }
                                    else if uniformByte != eff { allUniform = false }
                                } else if scaled >= 4_294_967_296.0 {
                                    if isSingle {
                                        let cb = singleBytes[carrierIdx]
                                        cellKind[cell] = UInt8(HD_CELL_CONST_BYTE)
                                        cellByte[cell] = cb
                                        cellStep[cell] = 0
                                        let eff = Int16(cb)
                                        if uniformByte == -2 { uniformByte = eff }
                                        else if uniformByte != eff { allUniform = false }
                                    } else {
                                        cellKind[cell] = UInt8(HD_CELL_CONST_MULTI)
                                        cellByte[cell] = filler
                                        cellStep[cell] = 0
                                        cellCarrierOffset?[cell] = carrierOffsets[carrierIdx]
                                        cellCarrierLen?[cell] = carrierLens[carrierIdx]
                                        allUniform = false
                                    }
                                } else {
                                    cellStep[cell] = UInt32(scaled)
                                    allUniform = false
                                    if isSingle {
                                        cellKind[cell] = UInt8(HD_CELL_DITHER_SINGLE)
                                        cellByte[cell] = singleBytes[carrierIdx]
                                    } else {
                                        cellKind[cell] = UInt8(HD_CELL_DITHER_MULTI)
                                        cellByte[cell] = filler
                                        cellCarrierOffset?[cell] = carrierOffsets[carrierIdx]
                                        cellCarrierLen?[cell] = carrierLens[carrierIdx]
                                    }
                                }
                            }
                            rowUniformByte[ri] = (allUniform && uniformByte >= 0) ? uniformByte : -1
                        }
                    }
                }
            }
        }
    }

    deinit {
        cellKind.deallocate()
        cellByte.deallocate()
        cellStep.deallocate()
        cellCarrierOffset?.deallocate()
        cellCarrierLen?.deallocate()
        carrierPool?.deallocate()
        rowUniformByte.deallocate()
        animPatternIndex?.deallocate()
        animPatternWeights?.deallocate()
        animCarrierOffsets?.deallocate()
        animCarrierLens?.deallocate()
        animCarrierPool?.deallocate()
        animCarrierPeriodsUm?.deallocate()
    }
}

// MARK: - Parallel Batch Producer & Bounded Async Prefetch Queue

/// Multi-core ARM NEON batch producer with a bounded producer-consumer ring
/// buffer (`maxInFlightBatches = 4`). Generates batches of up to 64 clusters
/// (4 MiB) across all CPU cores using work-stealing `DispatchQueue.concurrentPerform`
/// and overlays metadata/media sectors deterministically.
final class ParallelClusterPipeline: @unchecked Sendable {
    static let defaultBatchClusters = 64
    static let maxInFlightBatches = 4

    struct MediaExtent: Sendable {
        let start: Int
        let sectors: Int
        let index: Int
        let size: Int64
    }

    private let writer: HybridISOWriter
    private let lut: PreparedFieldLUT?
    private let cdPlan: CDEtchingPlan?
    private let media: [MediaExtent]
    private let metadataMaxLBA: Int
    private let mediaMinLBA: Int
    private let mediaMaxLBA: Int
    private let totalClusters: Int
    let batchClusters: Int
    private let workerCount: Int
    private let scratchBuffers: UnsafeMutablePointer<UInt8>
    private let bufferPool: BatchBufferPool
    private let producerQueue: DispatchQueue

    private let condition = NSCondition()
    private var queue: [ISOClusterBatch] = []
    private var started = false
    private var finished = false
    private var cancelled = false
    private var failure: Error?

    init(writer: HybridISOWriter, batchClusters: Int = ParallelClusterPipeline.defaultBatchClusters) {
        self.writer = writer
        self.totalClusters = writer.plan.totalClusters
        let resolvedBatch = min(max(1, batchClusters), max(1, writer.plan.totalClusters))
        self.batchClusters = resolvedBatch

        let sortedMedia: [MediaExtent] = writer.plan.files.compactMap { f in
            f.mediaIndex.map {
                MediaExtent(start: f.lba, sectors: max(1, Int((f.sizeBytes + 2047) / 2048)),
                            index: $0, size: f.sizeBytes)
            }
        }.sorted { $0.start < $1.start }
        self.media = sortedMedia
        self.metadataMaxLBA = writer.metadata.keys.max() ?? -1
        self.mediaMinLBA = sortedMedia.first?.start ?? Int.max
        self.mediaMaxLBA = sortedMedia.last.map { $0.start + $0.sectors - 1 } ?? -1

        if writer.project.discFormat == .cdr700 {
            self.cdPlan = CDEtchingPlan(writer: writer)
            self.lut = nil
        } else {
            self.cdPlan = nil
            let spiral = BluRaySpiralGeometry(preset: writer.project.mediaPreset,
                                              shearTrimDeg: writer.project.spiralShearTrimDeg)
            let endBit = Double(writer.plan.totalClusters) * Double(BD.channelBitsPerRUB)
            let covered = spiral.r0...max(spiral.r0 + 1e-9, spiral.point(atChannelBit: endBit).radiusMm)
            self.lut = PreparedFieldLUT(writer: writer, spiral: spiral, covered: covered,
                                        directPhysical: writer.plan.usesDirectPhysicalRadius)
        }

        let cpus = max(1, ProcessInfo.processInfo.activeProcessorCount)
        self.workerCount = min(resolvedBatch, cpus)
        self.scratchBuffers = UnsafeMutablePointer<UInt8>.allocate(capacity: workerCount * BD.payloadBytesPerCluster)
        self.bufferPool = BatchBufferPool(bufferBytes: resolvedBatch * BD.payloadBytesPerCluster,
                                          maxPooled: Self.maxInFlightBatches + 2)
        self.producerQueue = DispatchQueue(label: "org.holodisc.cluster-pipeline", qos: .userInitiated)
    }

    deinit {
        scratchBuffers.deallocate()
    }

    func cancel() {
        condition.lock()
        cancelled = true
        queue.removeAll()
        condition.broadcast()
        condition.unlock()
    }

    func nextBatch() throws -> ISOClusterBatch? {
        condition.lock()
        if !started && !cancelled {
            started = true
            startProducerLocked()
        }
        while queue.isEmpty && !finished && failure == nil && !cancelled {
            condition.wait()
        }
        if !queue.isEmpty {
            let batch = queue.removeFirst()
            condition.signal()
            condition.unlock()
            return batch
        }
        let err = failure
        condition.unlock()
        if let err { throw err }
        return nil
    }

    private func startProducerLocked() {
        if totalClusters == 0 {
            finished = true
            condition.broadcast()
            return
        }
        producerQueue.async { [self] in
            self.runProducer()
        }
    }

    private func runProducer() {
        var openMediaIndex: Int?
        var openHandle: FileHandle?
        defer { try? openHandle?.close() }

        var nextCluster = 0
        var holoMasks = [UInt32](repeating: 0xFFFF_FFFF, count: batchClusters)
        let strideChunk: Int32 = batchClusters >= 32 ? 2 : 1

        while nextCluster < totalClusters {
            condition.lock()
            while !cancelled && queue.count >= Self.maxInFlightBatches {
                condition.wait()
            }
            let stop = cancelled
            condition.unlock()
            if stop { return }

            let count = min(batchClusters, totalClusters - nextCluster)
            let storage = BatchStorage(pool: bufferPool, byteCount: count * BD.payloadBytesPerCluster)
            let dstBytes = storage.base.assumingMemoryBound(to: UInt8.self)

            var anyNonHolo = false
            for i in 0..<count {
                let c = nextCluster + i
                let mask = holoSectorMask(forCluster: c)
                holoMasks[i] = mask
                if mask != 0xFFFF_FFFF { anyNonHolo = true }
            }

            if let cdPlan {
                for i in 0..<count {
                    cdPlan.render(cluster: nextCluster + i, mask: holoMasks[i],
                                  into: dstBytes.advanced(by: i * BD.payloadBytesPerCluster))
                }
            } else if writer.project.discFormat == .dvdr47 {
                // Native DVD-R / DVD+R (ECMA-267) sequential 32-sector optical encoder using
                // DVD 0.740 µm spiral pitch, 133.33 nm/T channel bits, EFMPlus carrier ladder,
                // and exact 15-bit LFSR keystream (never BD-R LDC interleaving or 17PP trellis).
                let dvdGeom = DVD.geometry
                let endArcMm = Double(writer.plan.totalClusters) * dvdGeom.clusterPairLengthMm
                let rCov0 = DVD.innerRadiusMm
                let rCov1 = max(rCov0 + 1e-9, dvdGeom.arcLengthToRadius(endArcMm))
                let field = writer.field
                let rMin = field.rMinMm
                let rMax = max(rMin + 1e-9, field.rMaxMm)
                let rScale: Double
                let rOffset: Double
                if writer.plan.usesDirectPhysicalRadius {
                    rScale = 1.0
                    rOffset = 0.0
                } else {
                    rScale = (rMax - rMin) / (rCov1 - rCov0)
                    rOffset = rMin - rCov0 * rScale
                }
                let rBins = field.radialBins
                let aBins = field.angularBins
                let rSpan = max(1e-9, rMax - rMin)
                let shearRad = writer.project.spiralShearTrimDeg * Double.pi / 180.0
                let ladder = DVD.carrierLadder
                let darkByte = DVD.darkFillerByte
                let twoPi = 2.0 * Double.pi
                let secArcMm = dvdGeom.clusterPairLengthMm / Double(DVD.sectorsPerClusterPair)
                let chunkBytes = 128 // 16 spatial samples per 2048-byte DVD sector
                let chunksPerSec = DVD.bytesPerSector / chunkBytes
                let chunkArcMm = secArcMm / Double(chunksPerSec)
                let brightness = field.brightness

                for i in 0..<count {
                    let c = nextCluster + i
                    let mask = holoMasks[i]
                    if mask == 0 { continue }
                    let firstLBA = c * DVD.sectorsPerClusterPair
                    let clusterPtr = dstBytes.advanced(by: i * BD.payloadBytesPerCluster)
                    let clusterArc0 = Double(c) * dvdGeom.clusterPairLengthMm
                    for s in 0..<DVD.sectorsPerClusterPair where ((mask >> s) & 1) != 0 {
                        let dvdKey = dvdSectorKeystream(psn: DVD.firstLayer0PSN + firstLBA + s)
                        let secPtr = clusterPtr.advanced(by: s * DVD.bytesPerSector)
                        let secArc0 = clusterArc0 + Double(s) * secArcMm
                        for ch in 0..<chunksPerSec {
                            let arcMm = secArc0 + (Double(ch) + 0.5) * chunkArcMm
                            let rPhys = dvdGeom.arcLengthToRadius(arcMm)
                            let rDesign = rPhys * rScale + rOffset
                            let chosen: UInt8
                            if rDesign < rMin || rDesign > rMax {
                                chosen = darkByte
                            } else {
                                let ri = min(rBins - 1, max(0, Int(((rDesign - rMin) / rSpan) * Double(rBins))))
                                let frac = (rDesign - rMin) / rSpan
                                let rawTheta = (rPhys - dvdGeom.r0) / dvdGeom.b
                                var th = (rawTheta + shearRad * frac).truncatingRemainder(dividingBy: twoPi)
                                if th < 0 { th += twoPi }
                                let ai = min(aBins - 1, max(0, Int((th / twoPi) * Double(aBins))))
                                let b = Double(brightness[ri * aBins + ai])
                                if b < 0.05 {
                                    chosen = darkByte
                                } else {
                                    let idx = min(ladder.count - 1, max(1, Int((b * Double(ladder.count - 1)).rounded())))
                                    chosen = ladder[idx]
                                }
                            }
                            let base = ch * chunkBytes
                            for o in 0..<chunkBytes {
                                secPtr[base + o] = chosen ^ dvdKey[base + o]
                            }
                        }
                    }
                }
            } else if var planCopy = lut?.cPlan {
                // Generate all BD-R hologram sectors in this batch in parallel across CPU cores.
                let batchStart = UInt32(nextCluster)
                let batchCount = Int32(count)
                let firstPSN = UInt32(BD.firstLayer0PSN)
                let workers = min(workerCount, count)
                let scratchBase = scratchBuffers
                var atomicNext = Int32(0)

                struct WorkerDispatch: @unchecked Sendable {
                    let planPtr: UnsafePointer<hd_cluster_plan_t>
                    let maskPtr: UnsafePointer<UInt32>?
                    let nextPtr: UnsafeMutablePointer<Int32>
                    let scratchBase: UnsafeMutablePointer<UInt8>
                    let dstBytes: UnsafeMutablePointer<UInt8>
                    let batchStart: UInt32
                    let batchCount: Int32
                    let firstPSN: UInt32
                    let strideChunk: Int32
                }

                withUnsafePointer(to: &planCopy) { planPtr in
                    holoMasks.withUnsafeBufferPointer { maskBuf in
                        withUnsafeMutablePointer(to: &atomicNext) { nextPtr in
                            let ctx = WorkerDispatch(
                                planPtr: planPtr, maskPtr: maskBuf.baseAddress, nextPtr: nextPtr,
                                scratchBase: scratchBase, dstBytes: dstBytes,
                                batchStart: batchStart, batchCount: batchCount, firstPSN: firstPSN,
                                strideChunk: strideChunk
                            )
                            if workers <= 1 {
                                hd_worker_process_batch(ctx.planPtr, ctx.batchStart, ctx.batchCount, ctx.firstPSN,
                                                        ctx.maskPtr, ctx.nextPtr, ctx.strideChunk,
                                                        ctx.scratchBase, ctx.dstBytes)
                            } else {
                                DispatchQueue.concurrentPerform(iterations: workers) { workerId in
                                    let workerScratch = ctx.scratchBase.advanced(by: workerId * BD.payloadBytesPerCluster)
                                    hd_worker_process_batch(ctx.planPtr, ctx.batchStart, ctx.batchCount, ctx.firstPSN,
                                                            ctx.maskPtr, ctx.nextPtr, ctx.strideChunk,
                                                            workerScratch, ctx.dstBytes)
                                }
                            }
                        }
                    }
                }
            }

            // Deterministically overlay metadata and media sectors on the producer thread.
            if anyNonHolo {
                do {
                    for i in 0..<count where holoMasks[i] != 0xFFFF_FFFF {
                        let c = nextCluster + i
                        let clusterBase = storage.base.advanced(by: i * BD.payloadBytesPerCluster)
                        let raw = UnsafeMutableRawBufferPointer(start: clusterBase, count: BD.payloadBytesPerCluster)
                        try overlayNonHoloSectors(cluster: c, mask: holoMasks[i], into: raw,
                                                  openIndex: &openMediaIndex, handle: &openHandle)
                    }
                } catch {
                    condition.lock()
                    failure = error
                    finished = true
                    condition.broadcast()
                    condition.unlock()
                    return
                }
            }

            let batch = ISOClusterBatch(startCluster: nextCluster, clusterCount: count, storage: storage, byteOffset: 0)
            nextCluster += count

            condition.lock()
            if cancelled {
                condition.unlock()
                return
            }
            queue.append(batch)
            condition.signal()
            condition.unlock()
        }

        condition.lock()
        finished = true
        condition.broadcast()
        condition.unlock()
    }

    @inline(__always)
    private func holoSectorMask(forCluster c: Int) -> UInt32 {
        let firstLBA = c * BD.sectorsPerCluster
        let lastLBA = firstLBA + BD.sectorsPerCluster - 1
        let hitsMeta = firstLBA <= metadataMaxLBA
        let hitsMedia = !media.isEmpty && lastLBA >= mediaMinLBA && firstLBA <= mediaMaxLBA
        if !hitsMeta && !hitsMedia { return 0xFFFF_FFFF }
        var mask: UInt32 = 0
        for s in 0..<BD.sectorsPerCluster {
            let lba = firstLBA + s
            let isMeta = hitsMeta && writer.metadataSector(lba) != nil
            let isMedia = !isMeta && hitsMedia && mediaExtent(containing: lba) != nil
            if !isMeta && !isMedia {
                mask |= (1 << UInt32(s))
            }
        }
        return mask
    }

    private func mediaExtent(containing lba: Int) -> MediaExtent? {
        var lo = 0, hi = media.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let m = media[mid]
            if lba < m.start { hi = mid - 1 }
            else if lba >= m.start + m.sectors { lo = mid + 1 }
            else { return m }
        }
        return nil
    }

    private func overlayNonHoloSectors(cluster c: Int, mask: UInt32, into raw: UnsafeMutableRawBufferPointer,
                                       openIndex: inout Int?, handle: inout FileHandle?) throws {
        let firstLBA = c * BD.sectorsPerCluster
        var s = 0
        while s < BD.sectorsPerCluster {
            if (mask >> UInt32(s)) & 1 != 0 {
                s += 1
                continue
            }
            let lba = firstLBA + s
            let offset = s * BD.bytesPerSector
            if let meta = writer.metadataSector(lba) {
                meta.withUnsafeBytes {
                    raw.baseAddress!.advanced(by: offset).copyMemory(from: $0.baseAddress!, byteCount: BD.bytesPerSector)
                }
                s += 1
                continue
            }
            if let m = mediaExtent(containing: lba) {
                let run = min(BD.sectorsPerCluster - s, m.start + m.sectors - lba)
                try readMedia(m, fromLBA: lba, sectors: run, into: raw, at: offset,
                              openIndex: &openIndex, handle: &handle)
                s += run
                continue
            }
            s += 1
        }
    }

    private func readMedia(_ m: MediaExtent, fromLBA lba: Int, sectors: Int,
                           into raw: UnsafeMutableRawBufferPointer, at offset: Int,
                           openIndex: inout Int?, handle: inout FileHandle?) throws {
        let file = writer.project.mediaFiles[m.index]
        if openIndex != m.index {
            try handle?.close()
            if MediaPathGuard.isSensitiveURL(file.url) {
                throw HybridISOError.invalidMediaFile("“\(file.discPath)” points to a restricted credential or system file")
            }
            let attrs = try FileManager.default.attributesOfItem(atPath: file.url.path)
            if (attrs[.type] as? FileAttributeType) != .typeRegular {
                throw HybridISOError.invalidMediaFile("“\(file.url.lastPathComponent)” is not a regular file")
            }
            handle = try FileHandle(forReadingFrom: file.url)
            openIndex = m.index
        }
        let byteOffset = Int64(lba - m.start) * 2048
        let want = Int(max(0, min(Int64(sectors * 2048), m.size - byteOffset)))
        memset(raw.baseAddress!.advanced(by: offset), 0, sectors * 2048)
        guard want > 0, let handle else { return }
        try handle.seek(toOffset: UInt64(byteOffset))
        let data = try handle.read(upToCount: want) ?? Data()
        guard data.count == want else { throw HybridISOError.mediaShort(file.url.lastPathComponent) }
        data.withUnsafeBytes { raw.baseAddress!.advanced(by: offset).copyMemory(from: $0.baseAddress!, byteCount: want) }
    }
}

/// Generates the image cluster by cluster (or in zero-copy multi-cluster batches).
///
/// Backed by `ParallelClusterPipeline` + ARM NEON `CHoloDiscFast`: every user
/// byte is placed through the exact ISO/IEC 30190 LDC interleave at its
/// clockwise (r, θ) on the fitted spiral, then pre-inverted with the shared
/// §13.4 sector mask so the burner's scrambler reproduces the carrier on
/// disc. Metadata and media sectors are written verbatim.
public final class ClusterStream {
    private let writer: HybridISOWriter
    private let pipeline: ParallelClusterPipeline
    private var currentBatch: ISOClusterBatch?
    private var batchCursor = 0

    init(writer: HybridISOWriter) {
        self.writer = writer
        self.pipeline = ParallelClusterPipeline(writer: writer)
    }

    deinit {
        pipeline.cancel()
    }

    public var totalClusters: Int { writer.plan.totalClusters }

    /// Pull one 64 KiB cluster (zero-copy backed by the prefetched batch slab,
    /// always with `bytes.startIndex == 0` and `bytes.count == 65536`).
    public func next() throws -> ISOCluster? {
        guard let slice = try nextBatch(maxClusters: 1) else { return nil }
        return ISOCluster(index: slice.startCluster, bytes: slice.data)
    }

    public static let defaultBatchClusters = 64

    /// Pull up to `maxClusters` contiguous clusters directly from the prefetched
    /// pipeline with zero copies.
    public func nextBatch(maxClusters: Int = ClusterStream.defaultBatchClusters) throws -> ISOClusterBatch? {
        let want = max(1, maxClusters)
        if currentBatch == nil || batchCursor >= currentBatch!.clusterCount {
            currentBatch = try pipeline.nextBatch()
            batchCursor = 0
        }
        guard let batch = currentBatch else { return nil }
        let take = min(want, batch.clusterCount - batchCursor)
        let slice = ISOClusterBatch(
            startCluster: batch.startCluster + batchCursor,
            clusterCount: take,
            storage: batch.storage,
            byteOffset: batch.byteOffset + batchCursor * BD.payloadBytesPerCluster
        )
        batchCursor += take
        if batchCursor >= batch.clusterCount {
            currentBatch = nil
            batchCursor = 0
        }
        return slice
    }

    /// Pure-Swift single-threaded scalar reference for one cluster, used by
    /// unit tests to verify bit-for-bit & brightness parity against NEON.
    static func scalarReferenceCluster(writer: HybridISOWriter, clusterIndex c: Int) throws -> [UInt8] {
        let field = writer.field
        let spiral = BluRaySpiralGeometry(preset: writer.project.mediaPreset,
                                          shearTrimDeg: writer.project.spiralShearTrimDeg)
        let endBit = Double(writer.plan.totalClusters) * Double(BD.channelBitsPerRUB)
        let covered = spiral.r0...max(spiral.r0 + 1e-9, spiral.point(atChannelBit: endBit).radiusMm)
        let directPhysical = writer.plan.usesDirectPhysicalRadius
        let crisp = writer.project.renderStyle == .crispHologram
        let sculpted = writer.project.renderStyle == .sculpted3D
            && field.normalTangential.count == field.brightness.count
            && field.animation == nil
        let filler = RealDiscCarriers.darkBytes[0]
        let carriers: [[UInt8]] = sculpted
            ? SculptedCarrierLadder.rungs.map(\.bytes)
            : field.cells.map {
                if crisp { return RealDiscCarriers.carrierBytes(forTargetPeriodUm: $0.carrier.periodUm) }
                return $0.carrier.bytes.isEmpty ? RealDiscCarriers.bright6T : $0.carrier.bytes
            }
        let animCarriers: [[UInt8]] = field.animation?.carriers.map {
            $0.bytes.isEmpty ? RealDiscCarriers.bright6T : $0.bytes
        } ?? []
        let media = writer.plan.files.compactMap { f in
            f.mediaIndex.map { (start: f.lba, sectors: max(1, Int((f.sizeBytes + 2047) / 2048)), index: $0, size: f.sizeBytes) }
        }.sorted { $0.start < $1.start }

        func mediaContaining(_ lba: Int) -> (start: Int, sectors: Int, index: Int, size: Int64)? {
            media.first { lba >= $0.start && lba < $0.start + $0.sectors }
        }

        let firstLBA = c * BD.sectorsPerCluster
        var isHolo = [Bool](repeating: true, count: BD.sectorsPerCluster)
        var anyHolo = false
        for s in 0..<BD.sectorsPerCluster {
            let lba = firstLBA + s
            let holo = writer.metadataSector(lba) == nil && mediaContaining(lba) == nil
            isHolo[s] = holo
            anyHolo = anyHolo || holo
        }

        var out = [UInt8](repeating: 0, count: BD.payloadBytesPerCluster)
        if anyHolo && writer.project.discFormat == .cdr700 {
            let mask = isHolo.enumerated().reduce(UInt32(0)) { result, entry in
                entry.element ? result | (1 << UInt32(entry.offset)) : result
            }
            out.withUnsafeMutableBufferPointer {
                CDEtchingPlan(writer: writer).render(cluster: c, mask: mask, into: $0.baseAddress!)
            }
        } else if anyHolo {
            var plain = [UInt8](repeating: filler, count: BD.payloadBytesPerCluster)
            let twoPi = 2 * Double.pi
            let angularBins = field.angularBins
            let radialBins = field.radialBins
            let binsPerRad = Double(angularBins) / twoPi
            let rMin = field.rMinMm, rMax = field.rMaxMm
            let clusterBit = Double(c) * Double(BD.channelBitsPerRUB)
            var error = (Double(c) * 0.6180339887498949).truncatingRemainder(dividingBy: 1.0) - 0.5
            var animErr: [Double] = []
            if let anim = field.animation {
                let ac = anim.carriers.count
                animErr = (0..<ac).map { j in
                    (Double(c * ac + j) * 0.6180339887498949).truncatingRemainder(dividingBy: 1.0) - 0.5
                }
            }
            for frame in 0..<BluRayPayloadLayout.recordingFrames {
                let entries = BluRayPayloadLayout.framePayloads[frame]
                let baseBit = clusterBit + BluRayPayloadLayout.frameBaseChannelBits[frame]
                let (rPhys, theta0Raw) = spiral.point(atChannelBit: baseBit)
                let rDesign = min(rMax - 1e-9, DiscProject.designRadius(physical: rPhys, covered: covered,
                                                                        directPhysical: directPhysical))
                guard covered.contains(rPhys), rDesign >= rMin else { continue }
                let ri = min(radialBins - 1, Int((rDesign - rMin) / (rMax - rMin) * Double(radialBins)))
                let rowBase = ri * angularBins
                var theta0 = theta0Raw.truncatingRemainder(dividingBy: twoPi)
                if theta0 < 0 { theta0 += twoPi }
                let dThetaPerBit = -BD.channelBitLengthMm / max(rPhys, 1.0)
                for (k, e) in entries.enumerated() {
                    let index = e.payloadIndex
                    guard isHolo[index >> 11] else { continue }
                    var theta = theta0 + e.bitInFrame * dThetaPerBit
                    if theta < 0 { theta += twoPi } else if theta >= twoPi { theta -= twoPi }
                    let ai = min(angularBins - 1, max(0, Int(theta * binsPerRad)))
                    let cell = rowBase + ai
                    if field.mediaMask[cell] != 0 {
                        plain[index] = filler
                        continue
                    }
                    if let anim = field.animation {
                        let pat = cell < anim.patternIndex.count ? Int(anim.patternIndex[cell]) : 0
                        guard pat > 0, pat < anim.patternWeights.count else { plain[index] = filler; continue }
                        let w = anim.patternWeights[pat]
                        var pick = -1, best = 0.5
                        for j in w.indices {
                            animErr[j] += Double(w[j])
                            if animErr[j] >= best { best = animErr[j]; pick = j }
                        }
                        if pick >= 0, pick < animCarriers.count {
                            animErr[pick] -= 1
                            let p = animCarriers[pick]
                            plain[index] = p.count == 1 ? p[0] : p[k % p.count]
                        } else {
                            plain[index] = filler
                        }
                        continue
                    }
                    let b = Double(field.brightness[cell])
                    let layer = Int(field.layerIndex[cell])
                    let validLayer = sculpted ? (layer < field.cells.count) : (layer < carriers.count)
                    let useCarrier: Bool
                    if crisp && b >= 0.45 {
                        useCarrier = true
                    } else if crisp && b < 0.08 {
                        useCarrier = false
                    } else if !validLayer || b <= 0 {
                        useCarrier = false
                    } else {
                        error += b
                        useCarrier = error >= 0.5
                        if useCarrier { error -= 1 }
                    }
                    if useCarrier && validLayer {
                        let cIdx = sculpted
                            ? SculptedCarrierLadder.rungIndex(forNormalTangential: field.normalTangential[cell])
                            : layer
                        let p = carriers[cIdx]
                        plain[index] = p.count == 1 ? p[0] : p[k % p.count]
                    } else {
                        plain[index] = filler
                    }
                }
            }
            if writer.project.discFormat == .dvdr47 {
                for s in 0..<BD.sectorsPerCluster where isHolo[s] {
                    let dvdKey = dvdSectorKeystream(psn: DVD.firstLayer0PSN + firstLBA + s)
                    let base = s * BD.bytesPerSector
                    for o in 0..<BD.bytesPerSector {
                        out[base + o] = plain[base + o] ^ dvdKey[o]
                    }
                }
            } else {
                let key = sectorKeystream(psn: BD.firstLayer0PSN + firstLBA)
                for s in 0..<BD.sectorsPerCluster where isHolo[s] {
                    let base = s * BD.bytesPerSector
                    for o in 0..<BD.bytesPerSector {
                        out[base + o] = plain[base + o] ^ key[o]
                    }
                }
            }
        }
        for s in 0..<BD.sectorsPerCluster where !isHolo[s] {
            let lba = firstLBA + s
            let offset = s * BD.bytesPerSector
            if let meta = writer.metadataSector(lba) {
                out.replaceSubrange(offset..<(offset + BD.bytesPerSector), with: meta)
            } else if let m = mediaContaining(lba) {
                let file = writer.project.mediaFiles[m.index]
                let handle = try FileHandle(forReadingFrom: file.url)
                defer { try? handle.close() }
                let byteOffset = Int64(lba - m.start) * 2048
                let want = Int(max(0, min(2048, m.size - byteOffset)))
                if want > 0 {
                    try handle.seek(toOffset: UInt64(byteOffset))
                    let data = try handle.read(upToCount: want) ?? Data()
                    guard data.count == want else { throw HybridISOError.mediaShort(file.url.lastPathComponent) }
                    out.replaceSubrange(offset..<(offset + want), with: data)
                }
            }
        }
        return out
    }
}
