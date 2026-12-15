import Foundation

/// Mac writers stream the master directly to the burner. Only the private
/// copies of queued attachments require space on the temporary volume.
public enum BurnPreflight {
    public static func issue(_ project: DiscProject, drive: OpticalDrive, probe: DiscProbe? = nil) -> String? {
        guard !drive.isVirtual else { return nil }
        guard drive.id != 0, project.discFormat != .bdr25 || drive.kind == .bd,
              project.discFormat != .dvdr47 || drive.kind != .cd else {
            return "Choose a writer that supports \(project.discFormat.shortLabel)."
        }
        guard project.layers.contains(where: \.isVisible) else { return "Show at least one layer before burning." }
        guard project.minimumClusters <= project.discClusters else { return "The files exceed the selected coverage." }
        if let probe {
            if let reason = probe.notReadyReason { return reason }
            if probe.detectedDiscFormat != project.discFormat { return "Insert a matching blank disc." }
            let trims = project.trimUnusedOuterMargin && project.discSpan == .full
            let needed = (trims ? project.minimumClusters : project.discClusters) * BD.sectorsPerCluster
            if needed > Int(probe.freeBlocks) { return "The image exceeds the disc’s free space." }
        }
        return nil
    }

    static func checkStorage(sizes: [Int64], available: Int64) throws {
        var remaining = available
        for size in sizes {
            guard size >= 0, size <= remaining else {
                throw BurnError.notReady("Free space on this Mac to copy the queued files.")
            }
            remaining -= size
        }
    }
}

/// A queue item is a value snapshot. Its private media directory must outlive
/// the writer, including the last asynchronously produced batch.
public struct PrintQueueItem: Identifiable, Sendable {
    public let id = UUID()
    public let original: DiscProject
    public let document: Int
    public let drive: OpticalDrive
    public let speed: BurnSpeed
    public let eject: Bool
    private let calibrationData: Data?
    private let requiredBlocks: Int
    private let sources: [Source]
    private var files: Files?
    public var title: String { original.title.isEmpty ? "Untitled Disc" : original.title }
    public var format: DiscFormat { original.discFormat }
    public var prepared: Bool { sources.isEmpty || files != nil }

    public init(project: DiscProject, document: Int, drive: OpticalDrive, speed: BurnSpeed,
                eject: Bool, calibrationData: Data?) throws {
        if let issue = BurnPreflight.issue(project, drive: drive) { throw BurnError.notReady(issue) }
        original = project
        self.document = document
        self.drive = drive.isVirtual ? .virtualDrive(for: project.discFormat) : drive
        self.speed = speed
        self.eject = eject
        self.calibrationData = calibrationData
        // Capture every source at Add, before a background worker can
        // begin copying the first of several attachments.
        sources = try project.mediaFiles.map(Source.init)
        let clusters = project.discClusters
        guard project.minimumClusters <= clusters else {
            throw HybridISOError.discTooSmall(needed: project.minimumClusters, available: clusters)
        }
        // A trimmed master may occupy less than the full span. Its exact
        // size is checked by BurnSession after composing the field.
        let trims = project.trimUnusedOuterMargin && project.discSpan == .full
        requiredBlocks = (trims ? project.minimumClusters : clusters) * BD.sectorsPerCluster
    }

    private struct Source: Equatable, Sendable {
        let url: URL
        let size: Int64
        let modified: Date
        let volume: UInt64
        let inode: UInt64

        init(_ file: MediaFile) throws {
            guard file.url.isFileURL, !MediaPathGuard.isSensitiveURL(file.url) else {
                throw HybridISOError.invalidMediaFile(file.discPath)
            }
            url = file.url.resolvingSymlinksInPath()
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let bytes = attributes[.size] as? NSNumber, bytes.int64Value == file.sizeBytes,
                  let device = attributes[.systemNumber] as? NSNumber,
                  let date = attributes[.modificationDate] as? Date,
                  let number = attributes[.systemFileNumber] as? NSNumber else {
                throw HybridISOError.invalidMediaFile(file.discPath)
            }
            size = bytes.int64Value
            volume = device.uint64Value
            modified = date
            inode = number.uint64Value
        }
    }

    private final class Files: Sendable {
        let directory: URL
        init(directory: URL) throws {
            self.directory = directory
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }
        func url(_ index: Int) -> URL { directory.appendingPathComponent(String(index)) }
        deinit { try? FileManager.default.removeItem(at: directory) }
    }

    private var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("HoloDisc-Print-" + id.uuidString)
    }

    /// SwiftUI can retain rows past applicationWillTerminate.
    public func discardFilesAtTermination() {
        if !sources.isEmpty { try? FileManager.default.removeItem(at: directory) }
    }

    /// Run off the main actor. Reject changes between Add and completion of
    /// the copy, even when the file size stayed the same.
    public func preparingFiles() throws -> Self {
        try preparingFiles(copy: FileManager.default.copyItem(at:to:))
    }

    func preparingFiles(copy: (URL, URL) throws -> Void) throws -> Self {
        guard !prepared else { return self }
        try Task.checkCancellation()
        let volume = try FileManager.default.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        if let bytes = volume.volumeAvailableCapacity {
            try BurnPreflight.checkStorage(sizes: sources.map(\.size), available: Int64(bytes))
        }
        let storage = try Files(directory: directory)
        for (index, source) in sources.enumerated() {
            try Task.checkCancellation()
            let file = original.mediaFiles[index]
            guard try Source(file) == source else { throw HybridISOError.invalidMediaFile(file.discPath) }
            let target = storage.url(index)
            try copy(source.url, target)
            let copied = try FileManager.default.attributesOfItem(atPath: target.path)
            guard try Source(file) == source, copied[.type] as? FileAttributeType == .typeRegular,
                  (copied[.size] as? NSNumber)?.int64Value == source.size else {
                throw HybridISOError.invalidMediaFile(file.discPath)
            }
        }
        var copy = self
        copy.files = storage
        return copy
    }

    public func project(for probe: DiscProbe) -> DiscProject {
        precondition(prepared)
        var snapshot = original
        if let files {
            for index in snapshot.mediaFiles.indices {
                snapshot.mediaFiles[index].url = files.url(index)
            }
        }
        if let calibrationData, let key = DriveCalibrationKey(probe: probe, isVirtual: drive.isVirtual, speed: speed),
           let profile = DriveCalibration.lookup(key, in: calibrationData, for: snapshot.mediaPreset)
                ?? DriveCalibration.edgeCorrection(key, project: snapshot) {
            return profile.applying(to: snapshot)
        }
        return snapshot
    }

    /// BSD media nodes come and go on insertion. Bind to the hardware
    /// registry entry and fingerprint, never to the first available writer.
    public func matches(_ selected: OpticalDrive) -> Bool {
        if drive.isVirtual { return selected == drive }
        return !selected.isVirtual && drive.id == selected.id && drive.kind == selected.kind
            && drive.vendor == selected.vendor && drive.product == selected.product && drive.revision == selected.revision
    }

    public func compatible(_ probe: DiscProbe) -> Bool {
        guard probe.ready, probe.detectedDiscFormat == format, Int(probe.freeBlocks) >= requiredBlocks else {
            return false
        }
        if drive.isVirtual { return true }
        func clean(_ field: String) -> String {
            field.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").uppercased()
        }
        let fingerprint = [drive.vendor, drive.product, drive.revision].map(clean)
        return drive.id != 0 && fingerprint == [probe.vendor, probe.product, probe.revision].map(clean)
            && fingerprint.allSatisfy { !["", "UNKNOWN", "-", "N/A", "NONE"].contains($0) && !$0.contains("VIRTUAL") }
    }

    /// Manual printing stays available after an explicit review of unfamiliar stock.
    public func automaticPauseReason(_ probe: DiscProbe, currentCalibration: Data? = nil) -> String? {
        guard !drive.isVirtual, format == .bdr25 else { return nil }
        guard probe.bdPolarity == .htl else { return "Check the package for HTL." }
        guard let stock = probe.detectedMediaPreset else { return "Disc stock is unknown." }
        guard stock == original.mediaPreset else { return "Disc stock differs from the design." }
        // A queue item owns its settings. Only changes to the exact drive,
        // firmware, MID and requested speed can invalidate its authorization.
        if let calibrationData,
           let key = DriveCalibrationKey(probe: probe, isVirtual: false, speed: speed) {
            let captured = DriveCalibration.lookup(key, in: calibrationData)
            if let currentCalibration, DriveCalibration.lookup(key, in: currentCalibration) != captured {
                return "Calibration changed. Re-add the design to use the new settings."
            }
            if let captured, captured.preset != stock {
                return "The saved calibration uses different stock."
            }
        }
        return nil
    }

    public func accepts(_ probe: DiscProbe) -> Bool {
        prepared && compatible(probe) && (drive.isVirtual || speed == .max || probe.offersFixedSpeed(speed))
    }
}

/// Pure, session-local FIFO. A countdown authorizes just one head and one
/// observed disc. A probe error is never evidence that a disc was removed.
public struct PrintQueue: Sendable {
    public static let limit = 20
    public private(set) var items: [PrintQueueItem] = []
    public private(set) var active: PrintQueueItem?
    public var canAppend: Bool { items.count + (active == nil ? 0 : 1) < Self.limit }
    public private(set) var automatic = false
    public private(set) var seconds: Int?
    public private(set) var countdownID: UUID?
    private var elapsedGrace = false
    private var approved: DiscProbe.Selection?
    private var blocked: [UInt64: DiscProbe.Selection] = [:]

    public init() {}

    public mutating func append(_ item: PrintQueueItem) {
        guard canAppend, active?.id != item.id, !items.contains(where: { $0.id == item.id }) else { return }
        items.append(item)
    }

    public mutating func prepared(_ item: PrintQueueItem) {
        guard item.prepared, let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index] = item
    }

    public mutating func remove(_ id: UUID) {
        if items.first?.id == id { resetCountdown() }
        items.removeAll { $0.id == id }
        if items.first?.drive.isVirtual != false { setAutomatic(false) }
    }

    public mutating func setAutomatic(_ enabled: Bool) {
        automatic = enabled && items.first?.drive.isVirtual == false
        resetCountdown()
    }

    public mutating func resetCountdown() {
        seconds = nil
        countdownID = nil
        elapsedGrace = false
        approved = nil
    }

    public mutating func cancel() {
        if let approved, let head = items.first { blocked[head.drive.id] = approved }
        setAutomatic(false)
    }

    public mutating func used(_ drive: OpticalDrive, probe: DiscProbe?) {
        resetCountdown()
        if !drive.isVirtual, let probe { blocked[drive.id] = probe.selection }
    }

    public mutating func ejected(_ drive: OpticalDrive) {
        if items.first?.matches(drive) == true { resetCountdown() }
        blocked[drive.id] = nil
    }

    public func waitingForReplacement(_ drive: OpticalDrive, probe: DiscProbe) -> Bool {
        guard let used = blocked[drive.id], used.profile == probe.profile else { return false }
        // READ DISC STRUCTURE is optional. Losing or regaining that field
        // does not prove a new disc was inserted.
        guard let previous = used.mediaID, let current = probe.mediaID else { return true }
        return previous == current
    }

    public mutating func observe(_ drive: OpticalDrive, probe: DiscProbe, allowCountdown: Bool = true,
                                 currentCalibration: Data? = nil) {
        // A successful READ DISC INFORMATION can show the written disc even
        // when the next poll misses the empty tray. Media IDs identify stock.
        if active == nil, !drive.isVirtual, !probe.isBlank, let used = blocked[drive.id],
           used.vendor == probe.vendor, used.product == probe.product, used.revision == probe.revision {
            blocked[drive.id] = nil
        }
        guard allowCountdown else { return }
        guard active == nil, automatic, let head = items.first, head.matches(drive), head.accepts(probe),
              head.automaticPauseReason(probe, currentCalibration: currentCalibration) == nil,
              !waitingForReplacement(drive, probe: probe) else {
            resetCountdown()
            return
        }
        if approved != probe.selection {
            approved = probe.selection
            countdownID = UUID()
            seconds = 10
            elapsedGrace = false
        }
    }

    /// The caller sleeps one full second per tick. Time spent asleep or
    /// blocked on the main actor cannot skip any part of the grace period.
    public mutating func tick(_ id: UUID, elapsed: Duration) -> Bool {
        guard countdownID == id, let seconds else { return false }
        guard elapsed >= .seconds(1), elapsed < .seconds(2) else {
            resetCountdown()
            return false
        }
        if seconds == 1 {
            elapsedGrace = true
            return true
        }
        self.seconds = seconds - 1
        return false
    }

    /// Reserve a slot and retain the staged files through mastering, writes
    /// and finalization. Pending jobs remain editable during the burn.
    public mutating func reserve(_ id: UUID, drive: OpticalDrive, probe: DiscProbe, auto: Bool,
                                 currentCalibration: Data? = nil) -> PrintQueueItem? {
        guard active == nil, let head = items.first, head.id == id, head.matches(drive), head.accepts(probe),
              auto ? (automatic && elapsedGrace && approved == probe.selection
                      && head.automaticPauseReason(probe, currentCalibration: currentCalibration) == nil)
                   : seconds == nil else { return nil }
        used(drive, probe: probe)
        active = head
        remove(id)
        return head
    }

    public mutating func finish(completed: Bool) {
        guard let active else { return }
        self.active = nil
        if !completed {
            items.insert(active, at: 0)
            setAutomatic(false)
        }
    }
}
