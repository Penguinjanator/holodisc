import CSCSIBurner
import Foundation
import HoloDiscLiveActivityModel
import os

// MARK: - Drives

public enum DriveKind: String, Sendable, Codable {
    case cd = "CD", dvd = "DVD", bd = "BD"
}

public struct OpticalDrive: Sendable, Hashable, Identifiable {
    /// IORegistry entry ID for hardware. Virtual drive IDs are local to the app.
    public var id: UInt64
    public var vendor: String
    public var product: String
    public var revision: String
    public var bsdName: String?
    public var interconnect: String
    public var kind: DriveKind
    public var isVirtual: Bool

    public var displayName: String {
        guard isVirtual else { return [vendor, product].filter { !$0.isEmpty }.joined(separator: " ") }
        switch kind {
        case .cd: return "Virtual CD-RW Burner"
        case .dvd: return "Virtual DVD-R Burner"
        case .bd: return "Virtual Dry-Run Burner"
        }
    }

    public var detail: String {
        if isVirtual {
            switch kind {
            case .cd: return "Simulated CD-RW · no hardware"
            case .dvd: return "Simulated DVD-R · no hardware"
            case .bd: return "Simulated BD-R SRM · no hardware"
            }
        }
        var parts = [kind.rawValue, interconnect, revision].filter { !$0.isEmpty }
        parts.append(bsdName.map { "/dev/\($0)" } ?? "tray empty")
        return parts.joined(separator: " · ")
    }

    public static let virtualDVDDryRun = OpticalDrive(id: 2, vendor: "HoloDisc", product: "DVD-R",
                                                      revision: "1.0", bsdName: nil, interconnect: "Simulated", kind: .dvd, isVirtual: true)

    public static let virtualCDDryRun = OpticalDrive(id: 1, vendor: "HoloDisc", product: "CD-RW",
                                                     revision: "1.0", bsdName: nil, interconnect: "Simulated", kind: .cd, isVirtual: true)

    public static let virtualDryRun = OpticalDrive(id: 0, vendor: "HoloDisc", product: "Virtual BD-R", revision: "1.0",
                                                   bsdName: nil, interconnect: "Simulated", kind: .bd, isVirtual: true)

    public static func virtualDrive(for format: DiscFormat) -> OpticalDrive {
        switch format {
        case .bdr25: .virtualDryRun
        case .dvdr47: .virtualDVDDryRun
        case .cdr700: .virtualCDDryRun
        }
    }

    /// Headless callers have no picker. Only infer the target when there is
    /// exactly one physical writer. Never fall back from an explicit ID.
    static func physicalWriter(in drives: [OpticalDrive], requestedID: String? = nil) -> OpticalDrive? {
        let matches = drives.filter { drive in
            !drive.isVirtual && (requestedID == nil || requestedID == String(drive.id))
        }
        return matches.count == 1 ? matches.first : nil
    }

    /// Only the initial scan may select hardware automatically. A hot-plug
    /// must never replace a dry run or redirect a write to another drive.
    public static func selection(in drives: [OpticalDrive], previous: OpticalDrive?, format: DiscFormat) -> OpticalDrive {
        let simulation = virtualDrive(for: format)
        guard let previous else { return drives.first { !$0.isVirtual } ?? simulation }
        guard !previous.isVirtual else { return simulation }
        return drives.first {
            !$0.isVirtual && $0.id == previous.id && $0.vendor == previous.vendor
                && $0.product == previous.product && $0.revision == previous.revision
        } ?? simulation
    }
}

public enum BurnSpeed: Int, Sendable, CaseIterable, Identifiable {
    case x2 = 2
    case x4 = 4
    case x6 = 6
    case max = 12

    public var id: Int { rawValue }

    /// Firmware can report 8992 kB/s for 2× and similar rounding at faster speeds.
    func matches(_ rate: UInt32) -> Bool {
        abs(Int(rate) - Int(kilobytesPerSecond)) <= Int(kilobytesPerSecond) / 50
    }

    public var label: String {
        switch self {
        case .x2: "2×"
        case .x4: "4×"
        case .x6: "6×"
        case .max: "Max"
        }
    }

    /// 1× BD = 36 Mbit/s = 4495 kB/s. `.max` falls back to 12× (53,940 kB/s)
    /// when the drive does not report a write-speed descriptor.
    public var kilobytesPerSecond: UInt32 { UInt32(4495 * rawValue) }

    /// Effective target write speed (kB/s) for a probed drive.
    /// Uses 1× = 1,385 kB/s for DVD-R/DVD+R and 1× = 4,495 kB/s for BD-R.
    public func resolvedKilobytesPerSecond(probe: DiscProbe?) -> UInt32 {
        if self == .max, let reported = probe?.maxWriteSpeedKBs, reported > 0 {
            return reported
        }
        if probe?.isCD == true {
            return UInt32((DiscFormat.cdr700.oneXKilobytesPerSecond * Double(rawValue)).rounded())
        }
        if probe?.isDVDR == true {
            let dvdX: UInt32 = switch self {
            case .x2: 2
            case .x4: 4
            case .x6: 6
            case .max: 8
            }
            return DVD.oneXKilobytesPerSecond * dvdX
        }
        return kilobytesPerSecond
    }
}

// MARK: - Transport

public enum TransferDirection: Int32, Sendable {
    case none = 0, write = 1, read = 2
}

public struct SCSIResult: Sendable, Hashable {
    public var ioReturn: Int32
    public var status: UInt8
    public var sense: SenseCode?
    public var transferred: UInt64
    public var ok: Bool { ioReturn == 0 && status == 0 }

    public static let good = SCSIResult(ioReturn: 0, status: 0, sense: nil, transferred: 0)
    public static func check(_ key: UInt8, _ asc: UInt8, _ ascq: UInt8) -> SCSIResult {
        SCSIResult(ioReturn: 0, status: 2, sense: SenseCode(key: key, asc: asc, ascq: ascq), transferred: 0)
    }
}

/// Executes CDBs against a drive. Implementations are confined to the burn task.
public protocol MMCTransport: AnyObject {
    func execute(_ cdb: [UInt8], direction: TransferDirection, buffer: UnsafeMutableRawBufferPointer?,
                 timeoutMs: UInt32) -> SCSIResult
    func close()
}

public enum BurnError: Error, LocalizedError, Equatable {
    case openFailed(Int32)
    case notReady(String)
    case wrongProfile(String)
    case notBlank
    case noMedium
    case spareAreasFormatted
    case trackNotAtZero(UInt32)
    /// Track 1 has no valid next writable address, or it is not LBA 0.
    case notWritableFromStart(nwaValid: Bool, nextWritableAddress: UInt32)
    /// Free capacity is not that of a 25 GB single-layer BD-R.
    case notSingleLayer(freeBlocks: UInt32)
    case insufficientSpace(needed: Int, free: Int)
    case emptySource
    case sourceTooLarge(clusters: Int, limit: Int)
    case sourceUnreadable(String)
    case command(String, String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .openFailed(let code):
            String(format: "Could not open the drive for exclusive access (IOReturn 0x%08X). Eject mounted media and quit other burning apps.", UInt32(bitPattern: code))
        case .notReady(let s): "Drive not ready: \(s)"
        case .wrongProfile(let p): "Insert a blank BD-R (SRM), DVD-R / DVD+R, or CD-R / CD-RW. Found: \(p)."
        case .notBlank: "The disc is not blank."
        case .noMedium: "Medium not present"
        case .spareAreasFormatted: "The BD-R is formatted with spare areas; defect management would tear the hologram."
        case .trackNotAtZero(let lba): "Track 1 starts at LBA \(lba), not 0."
        case .notWritableFromStart(let valid, let nwa):
            valid ? "The disc is not writable from the start (next writable address is LBA \(nwa), not 0)."
                  : "The drive reports no valid next writable address for track 1."
        case .notSingleLayer(let free):
            free == 0 ? "The disc reports no free capacity."
                      : "Insert a single-layer 25 GB BD-R or 4.7 GB DVD-R / DVD+R (this disc reports \(free) free sectors; the spiral map is single-layer only)."
        case .insufficientSpace(let n, let f): "Image needs \(n) sectors but the disc has \(f) free."
        case .emptySource: "The disc image is empty — there is nothing to burn."
        case .sourceTooLarge(let c, let limit): "The disc image needs \(c) clusters but a 25 GB single layer holds \(limit)."
        case .sourceUnreadable(let detail): "Cannot read the disc image: \(detail)"
        case .command(let name, let sense): "\(name) failed — \(sense)"
        case .cancelled: "Burn cancelled."
        }
    }
}

final class IOKitTransport: MMCTransport {
    private var drive: OpaquePointer?

    init(entryID: UInt64) throws {
        var error: Int32 = 0
        guard let handle = hd_open_drive(entryID, &error) else { throw BurnError.openFailed(error) }
        drive = handle
    }

    deinit { close() }

    func execute(_ cdb: [UInt8], direction: TransferDirection, buffer: UnsafeMutableRawBufferPointer?,
                 timeoutMs: UInt32) -> SCSIResult {
        guard let drive else { return SCSIResult(ioReturn: -1, status: 0xFF, sense: nil, transferred: 0) }
        let r = cdb.withUnsafeBufferPointer { c in
            hd_exec_cdb(drive, c.baseAddress, UInt8(c.count), buffer?.baseAddress, UInt64(buffer?.count ?? 0),
                        direction.rawValue, timeoutMs)
        }
        let sense = r.scsi_status == 2 ? SenseCode(key: r.sense_key, asc: r.asc, ascq: r.ascq) : nil
        return SCSIResult(ioReturn: r.io_return, status: r.scsi_status, sense: sense, transferred: r.transferred)
    }

    func close() {
        if let drive { hd_close_drive(drive) }
        drive = nil
    }
}

/// Simulated blank optical drive for previews and tests.
public final class VirtualBurnerTransport: MMCTransport {
    /// Write CDBs kept in `log`; a full-disc dry run issues ~380 000 of them.
    public static let loggedWriteLimit = 1024
    /// Every non-write CDB, plus the first `loggedWriteLimit` write CDBs.
    public private(set) var log: [[UInt8]] = []
    /// All WRITE(10)/WRITE(12) CDBs received, including those not logged.
    public private(set) var writeCommandCount = 0
    public private(set) var bytesWritten: Int64 = 0
    public private(set) var nextWritable: UInt32 = 0
    public private(set) var finalized = false
    public private(set) var ejected = false
    public var supportsWrite12Streaming: Bool
    public var simulatedMBs: Double?
    /// Top BD-R write speed reported via GET PERFORMANCE Type 0x03 (nil = unsupported).
    public var maxWriteSpeedKBs: UInt32?
    /// Optional BD-R Media ID returned via READ DISC STRUCTURE (e.g. `"CMCMAG BA5"`).
    public var mediaID: String?
    public let profile: UInt16
    private let capacity: UInt32
    private var requestedKBs: UInt32 = 0
    private var sampleLBAs: [UInt32] = []
    private var samples: [UInt32: [UInt8]] = [:]

    public init(supportsWrite12Streaming: Bool = true, simulatedMBs: Double? = nil,
                maxWriteSpeedKBs: UInt32? = 53_940, mediaID: String? = nil,
                profile: UInt16 = 0x0041) {
        self.supportsWrite12Streaming = supportsWrite12Streaming
        self.simulatedMBs = simulatedMBs
        self.maxWriteSpeedKBs = maxWriteSpeedKBs
        self.mediaID = mediaID
        self.profile = profile
        if MMCCDB.isCDProfile(profile) {
            self.capacity = UInt32(CD.sectorsPerLayer)
        } else {
            self.capacity = (profile == 0x0011 || profile == 0x001B)
                ? UInt32(DVD.sectorsPerLayer)
                : UInt32(BD.sectorsPerLayer)
        }
    }

    public func execute(_ cdb: [UInt8], direction: TransferDirection, buffer: UnsafeMutableRawBufferPointer?,
                        timeoutMs: UInt32) -> SCSIResult {
        let op = cdb.first.flatMap(MMCCDB.Opcode.init(rawValue:))
        if op == .write12 || op == .write10 {
            writeCommandCount += 1
            if writeCommandCount <= Self.loggedWriteLimit { log.append(cdb) }
        } else {
            log.append(cdb)
        }
        guard let op else { return .check(0x5, 0x20, 0) }
        func fill(_ bytes: [UInt8]) -> SCSIResult {
            guard let buffer else { return .good }
            let n = min(bytes.count, buffer.count)
            for i in 0..<buffer.count { buffer[i] = i < n ? bytes[i] : 0 }
            return SCSIResult(ioReturn: 0, status: 0, sense: nil, transferred: UInt64(n))
        }
        switch op {
        case .setStreaming:
            guard let buffer, buffer.count == 28 else { return .check(0x5, 0x26, 0) }
            let descriptor = Array(buffer)
            requestedKBs = MMCCDB.be32(descriptor, 20)
            let last = MMCCDB.be32(descriptor, 8)
            sampleLBAs = [0, last / 2 + last % 2, last]
            return .good
        case .read10:
            guard finalized, cdb.count == 10, let bytes = samples[MMCCDB.be32(cdb, 2)] else {
                return .check(0x5, 0x21, 0)
            }
            return fill(bytes)
        case .testUnitReady, .sendOpcInformation, .synchronizeCache, .requestSense:
            return .good
        case .inquiry:
            var b = [UInt8](repeating: 0x20, count: 36)
            b[0] = 0x05; b[1] = 0x80; b[2] = 0x05; b[3] = 0x32; b[4] = 31
            for (i, c) in "HOLODISC".utf8.enumerated() { b[8 + i] = c }
            let product = MMCCDB.isCDProfile(profile) ? "Virtual CD-RW"
                : (profile == 0x0011 || profile == 0x001B ? "Virtual DVD-R" : "Virtual BD-R")
            for (i, c) in product.utf8.enumerated() { b[16 + i] = c }
            for (i, c) in "1.0 ".utf8.enumerated() { b[32 + i] = c }
            return fill(b)
        case .getConfiguration:
            // Feature header (current profile BD-R SRM) for any query; the
            // Real-Time Streaming descriptor follows when it is asked for.
            // A drive without WRITE(12) streaming reports it non-current
            // with SW = 0.
            guard MMCCDB.be16(cdb, 2) == MMCCDB.realTimeStreamingFeature else {
                var b = [UInt8](repeating: 0, count: 8)
                b[3] = 4
                MMCCDB.put16(&b, 6, profile)
                return fill(b)
            }
            var b = [UInt8](repeating: 0, count: 16)
            b[3] = 12
            MMCCDB.put16(&b, 6, profile)
            MMCCDB.put16(&b, 8, MMCCDB.realTimeStreamingFeature)
            b[10] = supportsWrite12Streaming ? 0x01 : 0x00
            b[11] = 4
            b[12] = supportsWrite12Streaming ? 0x01 : 0x00
            return fill(b)
        case .readDiscInformation:
            var b = [UInt8](repeating: 0, count: 34)
            b[1] = 32
            b[2] = finalized ? 0x0E : (nextWritable == 0 ? 0x00 : 0x01)
            b[3] = 1; b[4] = 1
            return fill(b)
        case .readTOC:
            guard MMCCDB.isCDProfile(profile) else { return .check(0x5, 0x24, 0) }
            var b = [UInt8](repeating: 0, count: 32)
            b[1] = 30
            b[6] = profile == MMCCDB.cdRWProfile ? 0xC0 : 0x80
            b[12] = 79; b[13] = 59; b[14] = 74
            return fill(b)
        case .modeSense10:
            var b = [UInt8](repeating: 0, count: 60)
            b[1] = 58; b[8] = 0x05; b[9] = 50
            return fill(b)
        case .modeSelect10:
            guard let buffer, buffer.count >= 18, buffer[10] & 0x0F == 1,
                  buffer[11] == 4, buffer[12] == 8 else { return .check(0x5, 0x26, 0) }
            return SCSIResult(ioReturn: 0, status: 0, sense: nil, transferred: UInt64(buffer.count))
        case .readFormatCapacities:
            var b = [UInt8](repeating: 0, count: 12)
            b[3] = 8
            MMCCDB.put32(&b, 4, capacity)
            b[8] = 0x01
            return fill(b)
        case .readTrackInformation:
            var b = [UInt8](repeating: 0, count: 48)
            b[1] = 46; b[2] = 1; b[3] = 1
            b[6] = nextWritable == 0 ? 0x40 : 0x00
            b[7] = finalized ? 0x00 : 0x01
            MMCCDB.put32(&b, 8, 0)
            MMCCDB.put32(&b, 12, nextWritable)
            MMCCDB.put32(&b, 16, capacity - nextWritable)
            MMCCDB.put32(&b, 24, capacity)
            return fill(b)
        case .readDiscStructure:
            guard let mediaID, !mediaID.isEmpty, cdb.count >= 8, cdb[1] == 0x01, cdb[7] == 0x00 else {
                return .check(0x5, 0x20, 0x00)
            }
            let parts = mediaID.split(separator: " ", maxSplits: 1).map(String.init)
            let mfr = parts.first ?? ""
            let type = parts.count > 1 ? parts[1] : ""
            var b = [UInt8](repeating: 0, count: 116)
            MMCCDB.put16(&b, 0, 114)
            b[4] = 0x44; b[5] = 0x49 // "DI"
            b[12] = 0x42; b[13] = 0x44; b[14] = 0x52 // "BDR"
            for (i, ch) in mfr.utf8.prefix(6).enumerated() { b[104 + i] = ch }
            for (i, ch) in type.utf8.prefix(3).enumerated() { b[110 + i] = ch }
            return fill(b)
        case .getPerformance:
            if cdb == MMCCDB.nominalWritePerformance, let maxWriteSpeedKBs {
                var response = [UInt8](repeating: 0, count: 24)
                response[3] = 20
                response[4] = 2
                MMCCDB.put32(&response, 12, min(requestedKBs, maxWriteSpeedKBs))
                MMCCDB.put32(&response, 16, capacity - 1)
                MMCCDB.put32(&response, 20, min(requestedKBs, maxWriteSpeedKBs))
                return fill(response)
            }
            guard let maxSpeed = maxWriteSpeedKBs, cdb.count >= 11, cdb[10] == 0x03 else {
                return .check(0x5, 0x20, 0x00)
            }
            let requestedMax = Int(MMCCDB.be16(cdb, 8))
            var speeds: [UInt32] = [maxSpeed]
            for s: UInt32 in [26_970, 17_980, 8_990] where s < maxSpeed {
                speeds.append(s)
            }
            let count = min(requestedMax, speeds.count)
            var b = [UInt8](repeating: 0, count: 8 + count * 16)
            MMCCDB.put32(&b, 0, UInt32(4 + count * 16))
            for i in 0..<count {
                let off = 8 + i * 16
                MMCCDB.put32(&b, off + 4, capacity - 1)
                MMCCDB.put32(&b, off + 8, speeds[i])
                MMCCDB.put32(&b, off + 12, speeds[i])
            }
            return fill(b)
        case .write12, .write10:
            if op == .write12 && !supportsWrite12Streaming { return .check(0x5, 0x24, 0x00) }
            let lba = MMCCDB.be32(cdb, 2)
            let blocks = op == .write12 ? MMCCDB.be32(cdb, 6) : UInt32(MMCCDB.be16(cdb, 7))
            guard blocks > 0, lba == nextWritable, direction == .write,
                  (buffer?.count ?? 0) >= Int(blocks) * 2048 else {
                return .check(0x5, 0x21, 0x02)
            }
            if let buffer {
                for sample in sampleLBAs where sample >= lba && sample - lba < blocks {
                    let offset = Int(sample - lba) * 2048
                    samples[sample] = Array(buffer[offset..<(offset + 2048)])
                }
            }
            nextWritable += blocks
            bytesWritten += Int64(blocks) * 2048
            if let mbs = simulatedMBs, mbs > 0 {
                Thread.sleep(forTimeInterval: Double(blocks) * 2048 / (mbs * 1_000_000))
            }
            return SCSIResult(ioReturn: 0, status: 0, sense: nil, transferred: UInt64(blocks) * 2048)
        case .closeTrackSession:
            let fn = cdb[2] & 0x07
            if fn == MMCCDB.CloseFunction.finalize.rawValue
                || ((profile == 0x0011 || profile == 0x001B || MMCCDB.isCDProfile(profile)) && fn == MMCCDB.CloseFunction.closeSession.rawValue) {
                finalized = true
            }
            return .good
        case .setCDSpeed, .preventAllowMediumRemoval:
            return .good
        case .startStopUnit:
            if cdb.count > 4 && (cdb[4] & 0x03) == 0x02 { ejected = true }
            return .good
        }
    }

    public func close() {}
}

// MARK: - Probe & progress

public struct DiscProbe: Sendable, Hashable {
    /// Stable facts which can be compared after a long render. Speed
    /// descriptors can change between probes. They do not identify a disc.
    public struct Selection: Sendable, Hashable, Codable {
        let vendor: String
        let product: String
        let revision: String
        let profile: UInt16
        let mediaID: String?
        let freeBlocks: UInt32
        let bdPolarity: MMCCDB.BDPolarity?
    }

    public var selection: Selection {
        Selection(vendor: vendor, product: product, revision: revision, profile: profile,
                  mediaID: mediaID, freeBlocks: freeBlocks, bdPolarity: bdPolarity)
    }

    public var revision: String = ""
    public var writeSpeedsKBs: [UInt32] = []

    /// Do not infer intermediate strategies from the drive maximum.
    public func offersFixedSpeed(_ speed: BurnSpeed) -> Bool {
        guard speed != .max else { return false }
        if !isBDRSRM { return speed.rawValue <= (maxWriteSpeedX ?? Int.max) }
        if writeSpeedsKBs.isEmpty { return speed == .x2 }
        return writeSpeedsKBs.contains { speed.matches($0) }
    }

    public var vendor: String
    public var product: String
    public var profile: UInt16
    public var profileName: String
    public var isBDRSRM: Bool
    public var isBlank: Bool
    public var zeroSpareAreas: Bool
    public var trackStartLBA: UInt32
    /// NWA_V of track 1: the drive vouches for `nextWritableAddress`.
    public var nwaValid: Bool
    public var nextWritableAddress: UInt32
    public var freeBlocks: UInt32
    /// Feature 0107h is current with Stream Writing: WRITE(12) streaming works.
    public var supportsStreamingWrite: Bool
    /// Top BD-R write speed reported by MMC GET PERFORMANCE (Type 0x03), in kB/s.
    public var maxWriteSpeedKBs: UInt32? = nil
    /// Optical BD-R Media ID from READ DISC STRUCTURE DI unit (e.g. `"CMCMAG BA5"`).
    public var mediaID: String? = nil
    public var bdPolarity: MMCCDB.BDPolarity? = nil
    var polarityBlock: String? {
        isBDRSRM && bdPolarity == .lth
            ? "LTH BD-R is not supported. Use a single-layer 25 GB HTL BD-R."
            : nil
    }
    /// True when the inserted disc is a writable single-layer DVD-R Sequential (`0x0011`) or DVD+R (`0x001B`).
    public var isDVDR: Bool { profile == 0x0011 || profile == 0x001B }
    public var isCD: Bool { MMCCDB.isCDProfile(profile) }
    public var isSupportedWritableProfile: Bool { isBDRSRM || isDVDR || isCD }
    public var detectedDiscFormat: DiscFormat? {
        if isBDRSRM { return .bdr25 }
        if isDVDR { return .dvdr47 }
        if isCD { return .cdr700 }
        return nil
    }
    /// Calibrated spiral stock preset matching `mediaID` (or `.dvdR47` for blank DVD-R/DVD+R).
    public var detectedMediaPreset: BluRayMediaPreset? {
        if isDVDR { return .dvdR47 }
        if isCD { return .cdR700 }
        return mediaID.flatMap(BluRayMediaPreset.matching(mediaID:))
    }
    /// Writing sectors does not establish optical contrast. Keep this advisory
    /// separate from MMC readiness and never substitute an unmeasured stock.
    public var opticalWarning: String? {
        guard isBDRSRM else { return nil }
        guard let detected = detectedMediaPreset else {
            return BluRayMediaPreset.batchHint(mediaID: mediaID ?? "") ?? "No verified preset for this media ID. Check contrast with calibration rings before a full burn."
        }
        if detected == .cmcmagBA5 && product.uppercased().contains("BDR-UD03") {
            return "A BDR-UD03 with CMC BA5 produced no visible image in a reported burn. Check contrast with calibration rings first."
        }
        return nil
    }

    /// Top write speed expressed as a media multiple (`1× = 4495 kB/s` BD-R, `1385 kB/s` DVD-R).
    public var maxWriteSpeedX: Int? {
        let base = detectedDiscFormat?.oneXKilobytesPerSecond ?? 4495.0
        return maxWriteSpeedKBs.map { max(1, Int((Double($0) / base).rounded())) }
    }

    /// Single-layer capacity guard: 25 GB BD-R (`<= 13M` sectors) or 4.7 GB DVD-R/DVD+R (`<= 2.4M` sectors).
    public var isSingleLayerCapacity: Bool {
        if isCD { return freeBlocks > 0 && freeBlocks <= 360_000 }
        if isDVDR { return freeBlocks > 0 && freeBlocks <= 2_400_000 }
        return freeBlocks > 0 && freeBlocks <= 13_000_000
    }

    public var ready: Bool {
        polarityBlock == nil && isSupportedWritableProfile && isBlank && (isDVDR || isCD || zeroSpareAreas) && trackStartLBA == 0
            && nwaValid && nextWritableAddress == 0 && isSingleLayerCapacity
    }

    /// Why the disc cannot be burned, nil when `ready`.
    public var notReadyReason: String? {
        if let polarityBlock { return polarityBlock }
        if !isSupportedWritableProfile { return "insert a blank BD-R, DVD-R, DVD+R, CD-R or CD-RW (found \(profileName))" }
        if !isBlank { return "disc is not blank" }
        if isBDRSRM && !zeroSpareAreas { return "disc is formatted with spare areas" }
        if trackStartLBA != 0 { return "track 1 does not start at LBA 0" }
        if !nwaValid || nextWritableAddress != 0 { return "disc is not writable from LBA 0" }
        if !isSingleLayerCapacity {
            if isCD { return "not a standard CD-R or CD-RW" }
            return isDVDR ? "not a 4.7 GB single-layer DVD-R / DVD+R" : "not a 25 GB single-layer BD-R"
        }
        return nil
    }
}

public enum BurnStage: Sendable, Hashable {
    case probing, calibrating, settingSpeed, writing, synchronizing, closingTrack, finalizing, completed, cancelled
    case failed(String)

    public var label: String {
        switch self {
        case .probing: "Probing disc"
        case .calibrating: "Power calibration (OPC)"
        case .settingSpeed: "Set streaming speed"
        case .writing: "Writing RUB clusters"
        case .synchronizing: "Synchronize cache"
        case .closingTrack: "Close track"
        case .finalizing: "Finalize disc"
        case .completed: "Completed"
        case .cancelled: "Cancelled"
        case .failed(let m): "Failed: \(m)"
        }
    }

    public var isTerminal: Bool {
        switch self {
        case .completed, .cancelled, .failed: true
        default: false
        }
    }
}

public struct BurnProgress: Sendable, Hashable {
    public var stage: BurnStage
    public var clustersWritten: Int
    public var totalClusters: Int
    /// Average since the first cluster, MB/s.
    public var throughputMBs: Double
    public var radiusMm: Double
    public var usedWrite10Fallback: Bool = false
    public var nominalStartKBs: UInt32?
    public var nominalEndKBs: UInt32?
    public var verifiedSectorCount = 0
    /// Capture the writing drive here. The selected drive can be re-probed
    /// after a failure or ejected before the user copies this report.
    public internal(set) var writingProbe: DiscProbe?
    public internal(set) var failedDuring: BurnStage?
    public internal(set) var driveError: String?

    /// Never copy a .failed message verbatim. Source errors can contain
    /// personal file names. Only the burn session's MMC errors are shared.
    public func compatibilityReport(version: String, speed: BurnSpeed) -> String {
        let probe = writingProbe
        var lines = [
            "HoloDisc \(version) · macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Drive: \(probe?.vendor ?? "unknown") \(probe?.product ?? "") · Firmware: \(probe.flatMap { $0.revision.isEmpty ? nil : $0.revision } ?? "unknown")",
            "Disc: \(probe?.profileName ?? "unknown") · Media ID: \(probe?.mediaID ?? "not reported")",
            "Requested: \(speed.label) · Clusters: \(clustersWritten)/\(totalClusters)"
        ]
        if let probe, probe.isBDRSRM {
            lines.append("BD-R polarity: \(probe.bdPolarity?.rawValue ?? "unknown")")
        }
        if let probe {
            lines.append("Free blocks before burn: \(probe.freeBlocks)")
            if let maximum = probe.maxWriteSpeedKBs { lines.append("Maximum speed: \(maximum) kB/s") }
        }
        if usedWrite10Fallback { lines.append("Write command: WRITE(10)") }
        if let start = nominalStartKBs, let end = nominalEndKBs {
            lines.append("Drive speed (start/end): \(start)/\(end) kB/s")
        }
        if case .failed = stage {
            lines.append("Failed during: \(failedDuring?.label ?? "Preparation")")
            lines.append("Error: \(driveError ?? "No drive error reported")")
        } else if stage == .completed {
            lines.append("Completed · Verified sectors: \(verifiedSectorCount)")
        }
        return lines.joined(separator: "\n")
    }

    /// Seconds since the first cluster went to the drive.
    public var elapsedSeconds: Double = 0
    /// Smoothed speed over the last few seconds, MB/s.
    public var recentThroughputMBs: Double = 0
    /// Seconds of writing left. Nil while the estimate warms up and while the
    /// drive synchronizes, closes and finalizes; 0 once the burn completed.
    public var estimatedRemainingSeconds: Double? = nil
    public var fraction: Double { totalClusters > 0 ? Double(clustersWritten) / Double(totalClusters) : 0 }
}

/// Only diagnostic fields are persisted. No document, artwork, path, drive
/// serial number, or raw error from an attachment is retained.
public struct BurnHistory: Sendable {
    public enum Feedback: String, Codable, Sendable, CaseIterable {
        case clear = "Clear", noneVisible = "No image", rings = "Rings only", curved = "Curved", ghosting = "Ghosting"

        public func guidance(for format: DiscFormat?) -> String {
            switch self {
            case .clear: return "Use the same drive, stock and speed for your next disc."
            case .rings:
                return "Tilt the shiny side under one small white LED. If you still see rings, keep the disc and add a short video as you tilt it."
            case .noneVisible:
                return "Use one white LED and tilt slowly. Check the disc type and drive report before burning again."
            case .curved:
                return format == .bdr25
                    ? "Run Drive Calibration with the same stock and speed. Check that the selected batch matches the disc."
                    : "Check the selected format. The five-ring calibration only works with BD-R."
            case .ghosting:
                return format == .cdr700
                    ? "Use a single small light. CDs work best with flat line art."
                    : "Use one small light and reduce the depth of the design before trying again."
            }
        }
    }

    public struct Entry: Identifiable, Codable, Sendable {
        public let id: UUID
        public let date: Date
        public let format: DiscFormat?
        public let summary: String
        public let details: String
        public fileprivate(set) var feedback: Feedback?

        public var report: String {
            details + "\nVisual result: " + (feedback?.rawValue ?? "Not checked")
        }
    }

    public static let limit = 50
    public private(set) var entries: [Entry]
    public init(data: Data? = nil) {
        if let data, data.count <= 256 * 1024, let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = Array(saved.prefix(Self.limit))
        } else {
            entries = []
        }
    }

    public var data: Data? { try? JSONEncoder().encode(entries) }

    @discardableResult
    public mutating func record(_ progress: BurnProgress, source: BurnSource, drive: OpticalDrive,
                                speed: BurnSpeed, version: String) -> UUID? {
        guard !drive.isVirtual, progress.stage.isTerminal else { return nil }
        let status: String
        switch progress.stage {
        case .completed: status = "Completed"
        case .cancelled: status = "Cancelled"
        default: status = "Failed"
        }
        let probe = progress.writingProbe
        var format = probe?.detectedDiscFormat
        var details = progress.compatibilityReport(version: version, speed: speed)
        if probe == nil { details += "\nSelected writer: \(drive.displayName) · Firmware: \(drive.revision)" }
        if !drive.interconnect.isEmpty { details += "\nConnection: \(drive.interconnect)" }
        switch source {
        case .writer(let writer):
            let project = writer.project
            format = format ?? project.discFormat
            details += "\nStock: \(project.mediaPreset.rawValue) · Trim: \(project.spiralShearTrimDeg)°"
            details += "\nDesign: \(project.renderStyle.rawValue) · \(writer.field.views) views"
            details += String(format: " · %.2f mm coverage", writer.plan.radialMap.coveredWidthMm)
            details += "\nLight: \(project.lightAzimuthDeg)° azimuth, \(project.lightElevationDeg)° elevation"
        case .driveTest(let image):
            format = format ?? .bdr25
            details += "\nTest: \(image.kind.rawValue) · Stock: \(image.stock.rawValue)"
            if let trim = image.verificationTrim { details += " · Verification trim: \(trim)°" }
        case .isoFile: details += "\nSource: ISO"
        }
        details += String(format: "\nElapsed: %.0f s · Average: %.2f MB/s", progress.elapsedSeconds, progress.throughputMBs)
        if progress.stage == .cancelled { details += "\nCancelled" }
        let entry = Entry(id: UUID(), date: Date(), format: format,
                          summary: "\(status) · \(probe?.profileName ?? format?.shortLabel ?? drive.kind.rawValue) · \(speed.label)",
                          details: details)
        entries.insert(entry, at: 0)
        if entries.count > Self.limit { entries.removeLast() }
        return entry.id
    }

    public mutating func rate(_ id: UUID, _ feedback: Feedback?) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].feedback = feedback
    }
}

/// Live time-remaining estimate for a stream of 64 KiB clusters (a burn or
/// an ISO export).
///
/// The rate is measured over a short sliding window and then smoothed, so the
/// estimate follows a real speed change (a zoned 4× burn, a busy disk) within
/// a few seconds without flickering on every sample.
public struct BurnETATracker: Sendable {
    /// Seconds of history the recent rate is measured over.
    public static let windowSeconds: Double = 6
    /// Time constant of the smoothing applied on top of the window rate.
    public static let smoothingSeconds: Double = 2
    /// No estimate before this much time *and* this many clusters: the first
    /// clusters only fill the drive's buffer and would promise a wild rate.
    public static let warmUpSeconds: Double = 1.5
    public static let warmUpClusters = 8
    /// Initial drive-buffer burst window discarded once warm-up is met, so the
    /// first EWMA seed reflects real generation + optical write speed.
    static let burstIgnoreSeconds: Double = 0.75
    /// A rate needs at least this much time between its two samples.
    static let minimumSpanSeconds: Double = 0.25
    /// Stored samples are at least this far apart (bounds memory at any call rate).
    static let sampleSpacingSeconds: Double = 0.05

    /// Monotonic time the first cluster was sent (same clock as `update(at:…)`).
    public let startTime: TimeInterval
    private var samples: [(time: TimeInterval, clusters: Int)]
    /// Smoothed clusters per second; nil until a first rate could be measured.
    private var smoothedRate: Double?
    private var lastRateUpdate: TimeInterval
    private var warmUpAnchorTime: TimeInterval
    private var warmUpAnchorClusters = 0

    public init(startTime: TimeInterval) {
        self.startTime = startTime
        samples = [(startTime, 0)]
        lastRateUpdate = startTime
        warmUpAnchorTime = startTime
    }

    /// Record the progress reached at `now` and return the live figures.
    ///
    /// `estimatedRemainingSeconds` is nil until `warmUpSeconds` have passed
    /// and `warmUpClusters` are written (and whenever no forward progress is
    /// measurable), and exactly 0 once `clustersWritten >= totalClusters`.
    public mutating func update(at now: TimeInterval, clustersWritten: Int, totalClusters: Int)
        -> (elapsedSeconds: Double, recentThroughputMBs: Double, estimatedRemainingSeconds: Double?) {
        let elapsed = max(0, now - startTime)
        let written = max(0, clustersWritten)
        if let last = samples.last, written < last.clusters || now < last.time {
            // The count or the clock went backwards: measure afresh from here.
            samples = [(now, written)]
            smoothedRate = nil
            lastRateUpdate = now
            warmUpAnchorTime = now
            warmUpAnchorClusters = written
        }
        let warmedUp = now - warmUpAnchorTime >= Self.warmUpSeconds
            && written - warmUpAnchorClusters >= Self.warmUpClusters

        // Once warm-up is met, drop samples from the initial drive-buffer burst
        // whenever enough post-burst span remains to measure the real rate.
        if warmedUp {
            let burstEnd = warmUpAnchorTime + Self.burstIgnoreSeconds
            if let postBurst = samples.firstIndex(where: { $0.time >= burstEnd }),
               postBurst > 0, now - samples[postBurst].time >= Self.minimumSpanSeconds {
                samples.removeFirst(postBurst)
            }
        }
        // Keep one sample at or before the window start as the rate's anchor.
        let windowStart = now - Self.windowSeconds
        var stale = 0
        while stale + 1 < samples.count, samples[stale + 1].time <= windowStart { stale += 1 }
        if stale > 0 { samples.removeFirst(stale) }

        if warmedUp || smoothedRate != nil,
           let anchor = samples.first, now - anchor.time >= Self.minimumSpanSeconds {
            let rate = Double(written - anchor.clusters) / (now - anchor.time)
            if rate == 0, now - anchor.time >= Self.windowSeconds {
                // Nothing moved for a whole window: stalled, not merely slow.
                smoothedRate = 0
            } else if let previous = smoothedRate {
                let blend = 1 - exp(-max(0, now - lastRateUpdate) / Self.smoothingSeconds)
                smoothedRate = previous + blend * (rate - previous)
            } else {
                smoothedRate = rate
            }
            lastRateUpdate = now
        }
        if let last = samples.last, now - last.time >= Self.sampleSpacingSeconds { samples.append((now, written)) }

        let rate = smoothedRate ?? 0
        let remaining: Double?
        if written >= totalClusters {
            remaining = 0
        } else if warmedUp, rate > 0, rate.isFinite {
            let candidate = Double(totalClusters - written) / rate
            remaining = candidate.isFinite ? candidate : nil
        } else {
            remaining = nil
        }
        let throughput = rate * Double(BD.payloadBytesPerCluster) / 1_000_000
        return (elapsed, throughput.isFinite ? throughput : 0, remaining)
    }

    /// "< 1 s left", "~38 s left", "~4 min 12 s left", "~1 h 15 min left".
    public static func formatRemaining(_ seconds: Double) -> String {
        BurnTimeFormatting.formatRemaining(seconds)
    }

    /// Clock-style elapsed time: "0:42", "12:07", "1:05:12".
    public static func formatElapsed(_ seconds: Double) -> String {
        BurnTimeFormatting.formatElapsed(seconds)
    }
}

/// What to burn: a live hybrid writer or an existing ISO image.
public enum BurnSource: Sendable {
    case writer(HybridISOWriter)
    case isoFile(URL)
    case driveTest(DriveTestImage)

    /// 64 KiB clusters the source will produce (a partial final cluster of
    /// an ISO file is zero-padded).
    func clusterCount() throws -> Int {
        switch self {
        case .driveTest(let image):
            try image.validate()
            return image.clusters
        case .writer(let w):
            return w.plan.totalClusters
        case .isoFile(let url):
            let name = url.lastPathComponent
            let path = url.resolvingSymlinksInPath().path
            let attributes: [FileAttributeKey: Any]
            do {
                attributes = try FileManager.default.attributesOfItem(atPath: path)
            } catch {
                throw BurnError.sourceUnreadable("\(name): \(error.localizedDescription)")
            }
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = (attributes[.size] as? NSNumber)?.int64Value, size >= 0 else {
                throw BurnError.sourceUnreadable("\(name) is not a regular file")
            }
            guard FileManager.default.isReadableFile(atPath: path) else {
                throw BurnError.sourceUnreadable("\(name) is not readable")
            }
            let cluster = Int64(BD.payloadBytesPerCluster)
            return Int(size / cluster + (size % cluster == 0 ? 0 : 1))
        }
    }

    /// The cluster count, after checking the source can fill a disc: not
    /// empty, within one 25 GB layer, and (for a live writer) every media
    /// file still present at its planned size. Runs before the drive is
    /// opened, so a bad source never costs a write-once disc.
    @discardableResult
    func validatedClusterCount() throws -> Int {
        let clusters = try clusterCount()
        guard clusters >= 1 else { throw BurnError.emptySource }
        guard clusters <= BD.clustersPerLayer else {
            throw BurnError.sourceTooLarge(clusters: clusters, limit: BD.clustersPerLayer)
        }
        if case .writer(let writer) = self {
            for media in writer.project.mediaFiles {
                let name = media.url.lastPathComponent
                let path = media.url.resolvingSymlinksInPath().path
                guard let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value,
                      FileManager.default.isReadableFile(atPath: path) else {
                    throw BurnError.sourceUnreadable("\(name) is missing or not readable")
                }
                guard size >= media.sizeBytes else {
                    throw BurnError.sourceUnreadable("\(name) shrank from \(media.sizeBytes) to \(size) bytes")
                }
            }
        }
        return clusters
    }

    /// A preview can be stale. Use the actual composed master, including
    /// media masks and animated cells, before opening a physical writer.
    func checkPhysicalArtwork() throws {
        if case .writer(let writer) = self,
           writer.plan.radialMap.hologramClusters == 0 || writer.field.activeOuterRadiusMm() == nil {
            throw BurnError.notReady("No visible artwork fits the burn. Check the layers, coverage and attached files.")
        }
    }

    /// Cluster count for display; 0 when the source cannot be measured.
    var totalClusters: Int { (try? clusterCount()) ?? 0 }
}

// MARK: - Burner

/// Zero-spare-area sequential BD-R SRM burner over IOKit MMC-5 (or the
/// built-in virtual dry-run drive).
///
/// The actor is the single owner of the drives: every probe, burn and eject
/// is one link of a serial chain, so two operations never hold a drive's
/// exclusive SCSI interface at the same time. A burn or eject first cancels
/// any probe still running and then waits its turn behind it.
public actor OpticalBurner {
    /// Dedicated serial GCD queue for blocking SCSI/IOKit/sleep operations so
    /// Swift Concurrency's cooperative thread pool is never starved during probes or burns.
    private let ioQueue = DispatchQueue(label: "org.holodisc.optical-burner", qos: .userInitiated)
    /// Completion of the most recently queued drive operation.
    private var tail: Task<Void, Never>?
    private var probeTasks: [UUID: Task<DiscProbe, Error>] = [:]
    private var burnTasks: [UUID: Task<(log: [[UInt8]], bytes: Int64)?, Error>] = [:]
    public private(set) var lastDryRunLog: [[UInt8]] = []
    public private(set) var lastDryRunBytes: Int64 = 0

    public init() {}

    /// Attached optical drives (USB/SATA, also with empty trays) plus the
    /// virtual dry-run burner.
    public nonisolated static func availableDrives(includeVirtual: Bool = true) -> [OpticalDrive] {
        var buffer = [hd_drive_info](repeating: hd_drive_info(), count: 16)
        let count = Int(hd_enumerate_drives(&buffer, Int32(buffer.count)))
        var drives: [OpticalDrive] = []
        for i in 0..<min(count, buffer.count) {
            var info = buffer[i]
            func string<T>(_ tuple: inout T) -> String {
                withUnsafeBytes(of: &tuple) { raw in
                    String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
                }
            }
            let bsd = string(&info.bsd_name)
            drives.append(OpticalDrive(
                id: info.entry_id, vendor: string(&info.vendor), product: string(&info.product),
                revision: string(&info.revision), bsdName: bsd.isEmpty ? nil : bsd, interconnect: string(&info.interconnect),
                kind: info.kind == 2 ? .bd : (info.kind == 1 ? .dvd : .cd), isVirtual: false))
        }
        if includeVirtual { drives += [.virtualCDDryRun, .virtualDVDDryRun, .virtualDryRun] }
        return drives
    }

    static func makeTransport(_ drive: OpticalDrive, simulatedMBs: Double?) throws -> MMCTransport {
        if drive.isVirtual {
            switch drive.kind {
            case .cd:
                return VirtualBurnerTransport(simulatedMBs: simulatedMBs, maxWriteSpeedKBs: 4_234, profile: MMCCDB.cdRWProfile)
            case .dvd:
                return VirtualBurnerTransport(supportsWrite12Streaming: false, simulatedMBs: simulatedMBs,
                                              maxWriteSpeedKBs: 11_080, profile: 0x0011)
            case .bd:
                return VirtualBurnerTransport(simulatedMBs: simulatedMBs)
            }
        }
        return try IOKitTransport(entryID: drive.id)
    }

    /// Thread-safe cancellation flag bridged from Swift Task cancellation into
    /// blocking `ioQueue` work (since GCD threads do not carry Task context).
    public final class Cancellation: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: false)
        public init() {}
        public var isCancelled: Bool { state.withLock { $0 } }
        public func cancel() { state.withLock { $0 = true } }
    }

    /// Queue `work` behind every drive operation issued so far, running the
    /// blocking SCSI / IOKit / sleep work on `ioQueue` rather than Swift's
    /// cooperative thread pool. A cancelled link still waits its turn so
    /// exclusive drive access holds.
    private func enqueue<T: Sendable>(flag: Cancellation = .init(),
                                     _ work: @escaping @Sendable (_ isCancelled: @escaping @Sendable () -> Bool) throws -> T) -> Task<T, Error> {
        let previous = tail
        let queue = ioQueue
        let task = Task<T, Error>(priority: .userInitiated) {
            await previous?.value
            try Task.checkCancellation()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    queue.async {
                        if flag.isCancelled {
                            continuation.resume(throwing: BurnError.cancelled)
                            return
                        }
                        do {
                            continuation.resume(returning: try work { flag.isCancelled })
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                }
            } onCancel: {
                flag.cancel()
            }
        }
        tail = Task(priority: .userInitiated) { _ = await task.result }
        return task
    }

    private func cancelProbes() {
        for task in probeTasks.values { task.cancel() }
    }

    /// Probes queued or running (a probe leaves once it returns or throws).
    var pendingProbeCount: Int { probeTasks.count }

    /// Non-destructive disc probe (INQUIRY, profile, streaming feature,
    /// blank, spare areas, track 1). Throws `CancellationError` when a burn
    /// or eject takes the drive, or the calling task is cancelled.
    public func probe(_ drive: OpticalDrive) async throws -> DiscProbe {
        let id = UUID()
        let task: Task<DiscProbe, Error> = enqueue { isCancelled in
            if isCancelled() { throw BurnError.cancelled }
            let transport = try Self.makeTransport(drive, simulatedMBs: nil)
            defer { transport.close() }
            do {
                return try BurnSession(transport: transport, isCancelled: isCancelled).probe(cancellable: true)
            } catch BurnError.cancelled {
                throw CancellationError()
            }
        }
        probeTasks[id] = task
        defer { probeTasks[id] = nil }
        do {
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        } catch BurnError.cancelled {
            throw CancellationError()
        }
    }

    /// Burn `source` onto the drive. The stream finishes after a terminal
    /// stage, which carries the last written cluster count and radius. The
    /// source is validated before the drive is opened. A burn requested
    /// while another is running waits for it; it never interrupts it.
    public func burn(_ source: BurnSource, drive: OpticalDrive, speed: BurnSpeed = .x2,
                     simulatedMBs: Double? = nil, cancellation: Cancellation = .init()) -> AsyncStream<BurnProgress> {
        cancelProbes()
        let (stream, continuation) = AsyncStream<BurnProgress>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let id = UUID()
        let ioTask: Task<(log: [[UInt8]], bytes: Int64)?, Error> = enqueue(flag: cancellation) { isCancelled in
            var last: BurnProgress?
            var dryRun: (log: [[UInt8]], bytes: Int64)?
            do {
                if isCancelled() { throw BurnError.cancelled }
                try source.validatedClusterCount()
                if !drive.isVirtual { try source.checkPhysicalArtwork() }
                if case .driveTest(let image) = source, drive.isVirtual || image.driveID != drive.id {
                    throw BurnError.notReady("Drive or media changed. Check the calibration before burning.")
                }
                let transport = try Self.makeTransport(drive, simulatedMBs: simulatedMBs)
                defer {
                    if let v = transport as? VirtualBurnerTransport { dryRun = (v.log, v.bytesWritten) }
                    transport.close()
                }
                try BurnSession(transport: transport, isCancelled: isCancelled).run(source: source, speed: speed) {
                    last = $0
                    continuation.yield($0)
                }
            } catch {
                // The session reports its own failure with the progress it
                // reached; only failures outside it need a terminal event.
                if last?.stage.isTerminal != true {
                    let cancelled = (error as? BurnError) == .cancelled || error is CancellationError
                    continuation.yield(BurnProgress(
                        stage: cancelled ? .cancelled : .failed(error.localizedDescription),
                        clustersWritten: last?.clustersWritten ?? 0, totalClusters: source.totalClusters,
                        throughputMBs: 0, radiusMm: last?.radiusMm ?? BD.innerRadiusMm,
                        usedWrite10Fallback: last?.usedWrite10Fallback ?? false))
                }
            }
            return dryRun
        }
        let lifecycle = Task<Void, Error> { [weak self] in
            do {
                let dryRun = try await ioTask.value
                if let dryRun { await self?.recordDryRun(log: dryRun.log, bytes: dryRun.bytes) }
            } catch {
                // `ioTask` cancelled or failed before `work` started on `ioQueue`.
                let cancelled = (error as? BurnError) == .cancelled || error is CancellationError
                continuation.yield(BurnProgress(
                    stage: cancelled ? .cancelled : .failed(error.localizedDescription),
                    clustersWritten: 0, totalClusters: source.totalClusters,
                    throughputMBs: 0, radiusMm: BD.innerRadiusMm,
                    usedWrite10Fallback: false))
            }
            await self?.burnFinished(id)
            continuation.finish()
        }
        burnTasks[id] = ioTask
        continuation.onTermination = { @Sendable reason in
            if case .cancelled = reason {
                ioTask.cancel()
                lifecycle.cancel()
            }
        }
        return stream
    }

    private func burnFinished(_ id: UUID) {
        burnTasks[id] = nil
    }

    /// Cancel the running burn (and any still queued).
    public func cancel() {
        for task in burnTasks.values { task.cancel() }
    }

    /// Eject the disc / open the tray of exactly `drive`. Waits for a burn
    /// in progress; cancels a probe. See `ejectPhysical` for the fallbacks.
    public func eject(_ drive: OpticalDrive) async throws {
        cancelProbes()
        let task: Task<[[UInt8]]?, Error> = enqueue { _ in
            guard drive.isVirtual else {
                try Self.ejectPhysical(drive)
                return nil
            }
            let transport = VirtualBurnerTransport()
            _ = transport.execute(MMCCDB.preventAllowMediumRemoval(prevent: false), direction: .none, buffer: nil,
                                  timeoutMs: BurnSession.shortTimeout)
            _ = transport.execute(MMCCDB.startStopUnit(eject: true), direction: .none, buffer: nil,
                                  timeoutMs: BurnSession.shortTimeout)
            return transport.log
        }
        if let log = try await task.value { recordDryRun(log: log, bytes: 0) }
    }

    /// Eject one physical drive, addressed by its registry entry:
    /// 1. look the drive up again — the caller's BSD name may be stale (the
    ///    disc it named may be gone, or the node reused by another drive);
    /// 2. `diskutil eject` that drive's current media node (clean unmount);
    /// 3. otherwise MMC unlock + START STOP UNIT on the drive itself;
    /// 4. `drutil tray eject` only when it cannot hit a different drive.
    nonisolated static func ejectPhysical(_ drive: OpticalDrive) throws {
        if let bsd = availableDrives(includeVirtual: false).first(where: { $0.id == drive.id })?.bsdName, !bsd.isEmpty,
           runTool("/usr/sbin/diskutil", ["eject", "/dev/\(bsd)"]) == 0 {
            return
        }
        var detail = "no response"
        do {
            let transport = try IOKitTransport(entryID: drive.id)
            defer { transport.close() }
            _ = transport.execute(MMCCDB.preventAllowMediumRemoval(prevent: false), direction: .none, buffer: nil,
                                  timeoutMs: BurnSession.shortTimeout)
            let r = transport.execute(MMCCDB.startStopUnit(eject: true), direction: .none, buffer: nil,
                                      timeoutMs: BurnSession.shortTimeout)
            if r.ok { return }
            detail = BurnSession.describe(r)
        } catch {
            detail = error.localizedDescription
        }
        if allowsUntargetedEject(of: drive, attached: availableDrives(includeVirtual: false)),
           runTool("/usr/bin/drutil", ["tray", "eject"]) == 0 {
            return
        }
        throw BurnError.command("EJECT", detail)
    }

    /// `drutil tray eject` takes no drive argument and opens whichever drive
    /// it considers first. That is only acceptable when no other drive can
    /// be hit: nothing else attached, or the one attached drive is the target
    /// (same registry entry, or the same model after a re-plug).
    nonisolated static func allowsUntargetedEject(of drive: OpticalDrive, attached: [OpticalDrive]) -> Bool {
        let physical = attached.filter { !$0.isVirtual }
        guard !drive.isVirtual, physical.count <= 1 else { return false }
        guard let only = physical.first else { return true }
        return only.id == drive.id || (only.vendor == drive.vendor && only.product == drive.product)
    }

    /// Run a system tool synchronously; returns its exit status (-1 if it could not start).
    nonisolated static func runTool(_ path: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }

    private func recordDryRun(log: [[UInt8]], bytes: Int64) {
        lastDryRunLog = log
        lastDryRunBytes = bytes
    }

    // MARK: Linux / UTM fallback

    public struct FallbackCommands: Sendable, Hashable {
        public var xorriso: String
        public var cdrskin: String
        public var findDrive: String
        public var checklist: [String]
        public var warnings: [String]
    }

    public nonisolated static func linuxFallbackCommands(isoPath: String, device: String = "/dev/sr0",
                                                          format: DiscFormat = .bdr25) -> FallbackCommands {
        func quote(_ v: String) -> String {
            v.range(of: "^[A-Za-z0-9_./:=@-]+$", options: .regularExpression) != nil
                ? v : "'" + v.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let iso = quote(isoPath), dev = quote(device)
        if format == .cdr700 {
            return FallbackCommands(
                xorriso: "xorriso -as cdrecord -v dev=\(dev) -tao -data -nopad \(iso)",
                cdrskin: "cdrskin -v dev=\(dev) -tao -data -nopad \(iso)",
                findDrive: "xorriso -devices",
                checklist: ["Use a blank CD-R or CD-RW and a single Mode 1 data track."],
                warnings: []
            )
        }
        return FallbackCommands(
            xorriso: "xorriso -as cdrecord -v dev=\(dev) -dao \(iso)",
            cdrskin: "cdrskin -v dev=\(dev) stream_recording=on -dao \(iso)",
            findDrive: "xorriso -devices",
            checklist: [
                "Pass the USB BD burner into an ARM64 Linux VM (UTM / QEMU) and burn \(device)",
                "25 GB single-layer BD-R HTL media, unformatted (no spare areas)",
                "Single-session DAO at 2×–4× with stream_recording=on",
            ],
            warnings: [
                "Do not use Finder burn, hdiutil burn or drutil: they cannot keep defect management off",
                "Do not use LTH media, BD-RE or any formatted spare-area media",
            ]
        )
    }
}

/// One burn/probe conversation with a drive (confined to the burn task).
struct BurnSession {
    let transport: MMCTransport
    /// Cancellation check bridged from Swift Task into `ioQueue` (defaults to `Task.isCancelled` for direct callers/tests).
    var isCancelled: @Sendable () -> Bool = { Task.isCancelled }
    /// Pause between retries and TEST UNIT READY polls.
    var pollInterval: TimeInterval = 0.25
    /// Maximum contiguous clusters packed into a single SCSI WRITE CDB
    /// (4 clusters = 128 sectors = 256 KiB; auto-downgrades to 1 at LBA 0
    /// if the drive/bridge rejects multi-cluster transfers).
    var writeBatchClusters: Int = 4
    static let shortTimeout: UInt32 = 30_000
    static let writeTimeout: UInt32 = 120_000
    static let longTimeout: UInt32 = 3_600_000

    static func describe(_ r: SCSIResult) -> String {
        r.sense?.description ?? String(format: "IOReturn 0x%08X status %d", UInt32(bitPattern: r.ioReturn), r.status)
    }

    /// Monotonic seconds; wall-clock changes must not stretch a deadline.
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Execute `cdb`, re-sending it while the drive answers "becoming
    /// ready" (and once for a leading UNIT ATTENTION). Only for commands
    /// that are safe to send again; returns the last result, good or not.
    private func attempt(_ cdb: [UInt8], direction: TransferDirection, buffer: UnsafeMutableRawBufferPointer?,
                         timeout: UInt32, retries: Int, retryUnitAttention: Bool = true,
                         cancellable: Bool = false) throws -> SCSIResult {
        var attempt = 0
        while true {
            if cancellable, isCancelled() { throw BurnError.cancelled }
            let r = transport.execute(cdb, direction: direction, buffer: buffer, timeoutMs: timeout)
            if r.ok { return r }
            guard attempt < retries, let s = r.sense,
                  s.isBecomingReady || (retryUnitAttention && s.key == 0x6 && attempt == 0) else { return r }
            attempt += 1
            Thread.sleep(forTimeInterval: pollInterval)
        }
    }

    @discardableResult
    func run(_ name: String, _ cdb: [UInt8], direction: TransferDirection = .none, buffer: UnsafeMutableRawBufferPointer? = nil,
             timeout: UInt32 = shortTimeout, retries: Int = 40, cancellable: Bool = false) throws -> SCSIResult {
        let r = try attempt(cdb, direction: direction, buffer: buffer, timeout: timeout, retries: retries,
                            cancellable: cancellable)
        if !r.ok, cdb == MMCCDB.testUnitReady(), r.sense?.asc == 0x3A { throw BurnError.noMedium }
        guard r.ok else { throw BurnError.command(name, Self.describe(r)) }
        return r
    }

    /// Data-in command. Fails unless the drive returned at least
    /// `minimumLength` bytes (default: all of `length`) and returns only the
    /// bytes actually transferred, so a truncated reply is never parsed as
    /// zeros.
    func read(_ name: String, _ cdb: [UInt8], length: Int, minimumLength: Int? = nil,
              cancellable: Bool = false) throws -> [UInt8] {
        let required = min(length, minimumLength ?? length)
        var bytes = [UInt8](repeating: 0, count: length)
        let r = try bytes.withUnsafeMutableBytes { buffer in
            try run(name, cdb, direction: .read, buffer: buffer, cancellable: cancellable)
        }
        guard r.transferred >= UInt64(required) else {
            throw BurnError.command(name, "truncated response (\(r.transferred)/\(required) bytes)")
        }
        return Array(bytes.prefix(Int(min(r.transferred, UInt64(length)))))
    }

    /// An optional query: any failure other than cancellation reads as nil.
    private func readOptional(_ name: String, _ cdb: [UInt8], length: Int, minimumLength: Int,
                              cancellable: Bool) throws -> [UInt8]? {
        do {
            return try read(name, cdb, length: length, minimumLength: minimumLength, cancellable: cancellable)
        } catch BurnError.cancelled {
            throw BurnError.cancelled
        } catch {
            return nil
        }
    }

    func readTrackInformation(track: UInt32 = 1, isCD: Bool = false,
                              cancellable: Bool = false) throws -> MMCCDB.TrackInformation {
        let name = "READ TRACK INFORMATION"
        let minimumLength = isCD ? 28 : 36
        let response = try read(name, MMCCDB.readTrackInformation(track: track), length: 48,
                                minimumLength: minimumLength, cancellable: cancellable)
        let declaredLength = Int(MMCCDB.be16(response, 0)) + 2
        guard declaredLength <= response.count else {
            throw BurnError.command(name, "truncated response (\(response.count)/\(declaredLength) bytes)")
        }
        guard declaredLength >= minimumLength else {
            throw BurnError.command(name, "invalid declared length (\(declaredLength) bytes)")
        }
        return MMCCDB.parseTrackInformation(Array(response.prefix(declaredLength)))
    }

    func probe(cancellable: Bool = false) throws -> DiscProbe {
        try run("TEST UNIT READY", MMCCDB.testUnitReady(), retries: 80, cancellable: cancellable)
        let inquiry = MMCCDB.parseInquiry(try read("INQUIRY", MMCCDB.inquiry(), length: 96, minimumLength: 36,
                                                   cancellable: cancellable))
        let currentProfile = MMCCDB.currentProfile(try read("GET CONFIGURATION", MMCCDB.getConfiguration(), length: 8,
                                                            minimumLength: 8, cancellable: cancellable))
        let atip = if MMCCDB.isCDProfile(currentProfile) || currentProfile == 0 || currentProfile == 0x0008 {
            try readOptional("READ ATIP", MMCCDB.readATIP(), length: 32, minimumLength: 16,
                             cancellable: cancellable).flatMap(MMCCDB.parseATIP)
        } else {
            nil as (profile: UInt16, sectors: UInt32)?
        }
        let profile = (currentProfile == 0 || currentProfile == 0x0008) ? (atip?.profile ?? currentProfile) : currentProfile
        // A drive without Real-Time Streaming answers with the 8-byte header
        // alone (or rejects the query): that means WRITE(10), not a failure.
        let streaming = try readOptional(
            "GET CONFIGURATION",
            MMCCDB.getConfiguration(requestType: 0x02, startingFeature: MMCCDB.realTimeStreamingFeature, allocation: 16),
            length: 16, minimumLength: 16, cancellable: cancellable).map(MMCCDB.hasRealTimeStreamingFeature) ?? false
        let disc = MMCCDB.parseDiscInformation(try read("READ DISC INFORMATION", MMCCDB.readDiscInformation(), length: 34,
                                                        minimumLength: 34, cancellable: cancellable))
        let format = MMCCDB.parseFormatCapacities(
            try readOptional("READ FORMAT CAPACITIES", MMCCDB.readFormatCapacities(), length: 252, minimumLength: 12,
                             cancellable: cancellable) ?? [])
        let isCD = MMCCDB.isCDProfile(profile)
        let track: MMCCDB.TrackInformation
        if isCD, disc.isBlank {
            do {
                track = try readTrackInformation(track: 0xFF, isCD: true, cancellable: cancellable)
            } catch BurnError.cancelled {
                throw BurnError.cancelled
            } catch {
                track = try readTrackInformation(isCD: true, cancellable: cancellable)
            }
        } else {
            track = try readTrackInformation(isCD: isCD, cancellable: cancellable)
        }
        // Optional write-speed capability query (MMC GET PERFORMANCE Type 0x03).
        let speedResponse = try readOptional(
            "GET PERFORMANCE",
            MMCCDB.getPerformanceWriteSpeeds(maxDescriptors: 16),
            length: 8 + 16 * 16, minimumLength: 8, cancellable: cancellable
        ) ?? []
        // Optional BD-R Media ID query (MMC READ DISC STRUCTURE 0xAD, Media Type 01h, Format 00h).
        let discStructure: [UInt8]? = (profile == 0x0041 || profile == 0x0042 || profile == 0x0043)
            ? try readOptional(
                "READ DISC STRUCTURE",
                MMCCDB.readBDDiscInformation(),
                length: 256, minimumLength: 116, cancellable: cancellable
            )
            : nil
        var result = DiscProbe(
            vendor: inquiry.vendor, product: inquiry.product, profile: profile, profileName: MMCCDB.profileName(profile),
            isBDRSRM: profile == 0x0041, isBlank: disc.isBlank, zeroSpareAreas: format?.isUnformatted ?? false,
            trackStartLBA: track.trackStartLBA, nwaValid: track.nwaValid, nextWritableAddress: track.nextWritableAddress,
            freeBlocks: track.freeBlocks > 0 ? track.freeBlocks : (atip?.sectors ?? 0),
            supportsStreamingWrite: !MMCCDB.isCDProfile(profile) && streaming, maxWriteSpeedKBs: MMCCDB.maxWriteSpeedKBs(speedResponse),
            mediaID: discStructure.flatMap(MMCCDB.parseBDDiscMediaID),
            bdPolarity: discStructure.flatMap(MMCCDB.parseBDPolarity))
        result.revision = inquiry.revision
        result.writeSpeedsKBs = MMCCDB.parseWriteSpeedDescriptors(speedResponse)
            .map(\.writeSpeedKBs).filter { $0 > 0 && $0 != .max }
        return result
    }

    /// Send `cdb` exactly once, then wait for the drive to report ready.
    ///
    /// For commands that change the disc or the drive's write state
    /// (SYNCHRONIZE CACHE, CLOSE TRACK, FINALIZE, SEND OPC, SET STREAMING):
    /// if the drive answers "becoming ready" it has taken the operation and
    /// is still working on it, so the command is never issued a second time
    /// — TEST UNIT READY is polled instead, every `pollInterval` under a
    /// monotonic deadline. The only re-send is for a UNIT ATTENTION on the
    /// first try, which is reported *instead of* executing the command.
    ///
    /// Returns false, without polling, when the command failed with a sense
    /// code `skipIf` accepts as "not applicable to this drive/disc".
    @discardableResult
    func runOnceAndPollReady(_ name: String, _ cdb: [UInt8], direction: TransferDirection = .none,
                             buffer: UnsafeMutableRawBufferPointer? = nil, timeout: UInt32,
                             pollDeadlineSeconds: TimeInterval = 1200,
                             skipIf: ((SenseCode) -> Bool)? = nil) throws -> Bool {
        var r = transport.execute(cdb, direction: direction, buffer: buffer, timeoutMs: timeout)
        if !r.ok, r.sense?.key == 0x6 {
            r = transport.execute(cdb, direction: direction, buffer: buffer, timeoutMs: timeout)
        }
        if !r.ok {
            guard let sense = r.sense else { throw BurnError.command(name, Self.describe(r)) }
            if let skipIf, skipIf(sense) { return false }
            guard sense.isBecomingReady else { throw BurnError.command(name, Self.describe(r)) }
        }
        try pollReady(name, deadlineSeconds: pollDeadlineSeconds)
        return true
    }

    /// Poll TEST UNIT READY until good. "Becoming ready" (and a few unit
    /// attentions) keep the poll going; anything else, or the deadline, fails.
    func pollReady(_ name: String, deadlineSeconds: TimeInterval) throws {
        let started = Self.now
        var unitAttentions = 0
        while true {
            let r = transport.execute(MMCCDB.testUnitReady(), direction: .none, buffer: nil, timeoutMs: Self.shortTimeout)
            if r.ok { return }
            if let s = r.sense, s.key == 0x6, unitAttentions < 3 {
                unitAttentions += 1
            } else if r.sense?.isBecomingReady != true {
                throw BurnError.command(name, "drive did not become ready — \(Self.describe(r))")
            }
            guard Self.now - started < deadlineSeconds else {
                throw BurnError.command(name, "drive still busy after \(Int(deadlineSeconds)) s — \(Self.describe(r))")
            }
            Thread.sleep(forTimeInterval: pollInterval)
        }
    }

    /// Burn `source`. Every outcome ends with one terminal `emit`; a failed
    /// or cancelled burn reports the clusters and radius actually reached,
    /// then rethrows.
    func run(source: BurnSource, speed: BurnSpeed, emit: (BurnProgress) -> Void) throws {
        var progress = BurnProgress(stage: .probing, clustersWritten: 0, totalClusters: source.totalClusters,
                                    throughputMBs: 0, radiusMm: BD.innerRadiusMm)
        do {
            try burn(source: source, speed: speed, progress: &progress, emit: emit)
        } catch {
            progress.failedDuring = progress.stage
            if let burnError = error as? BurnError, case .command = burnError {
                progress.driveError = burnError.errorDescription
            }
            progress.stage = (error as? BurnError) == .cancelled ? .cancelled : .failed(error.localizedDescription)
            progress.estimatedRemainingSeconds = nil
            emit(progress)
            throw error
        }
    }

    private func burn(source: BurnSource, speed: BurnSpeed, progress: inout BurnProgress,
                      emit: (BurnProgress) -> Void) throws {
        // Nothing reaches the drive until the source is known to be burnable.
        let total = try source.validatedClusterCount()
        let sectors = total * BD.sectorsPerCluster
        progress.totalClusters = total
        emit(progress)

        let probe = try probe(cancellable: true)
        progress.writingProbe = probe
        if let reason = probe.polarityBlock { throw BurnError.notReady(reason) }
        func radius(_ count: Int) -> Double {
            switch probe.detectedDiscFormat {
            case .cdr700: CD.radius(afterClusters: count)
            case .dvdr47: DVD.geometry.radiusAfterClusters(count)
            default: BD.geometry.radiusAfterClusters(count)
            }
        }
        progress.radiusMm = radius(0)
        // Include partial fallback batches even if no live event was due.
        defer { progress.radiusMm = radius(progress.clustersWritten) }
        // The user can exchange media while the burn master is being prepared.
        let expected: DriveCalibrationKey?
        switch source {
        case .writer(let writer): expected = writer.calibrationKey
        case .driveTest(let image): expected = image.key
        case .isoFile: expected = nil
        }
        if let expected,
           expected != DriveCalibrationKey(probe: probe, isVirtual: false, speed: speed) {
            throw BurnError.notReady("Drive or media changed. Check the calibration before burning.")
        }
        guard probe.isSupportedWritableProfile else { throw BurnError.wrongProfile(probe.profileName) }
        guard probe.isBlank else { throw BurnError.notBlank }
        if case .writer(let writer) = source {
            guard writer.plan.discFormat == probe.detectedDiscFormat else {
                throw BurnError.notReady("This project needs \(writer.plan.discFormat.shortLabel). The drive contains \(probe.profileName).")
            }
            if let approved = writer.selectedDisc, approved != probe.selection {
                throw BurnError.notReady("The drive or disc changed. Check both before burning.")
            }
        }
        guard probe.isDVDR || probe.isCD || probe.zeroSpareAreas else { throw BurnError.spareAreasFormatted }
        guard probe.trackStartLBA == 0 else { throw BurnError.trackNotAtZero(probe.trackStartLBA) }
        guard probe.nwaValid, probe.nextWritableAddress == 0 else {
            throw BurnError.notWritableFromStart(nwaValid: probe.nwaValid, nextWritableAddress: probe.nextWritableAddress)
        }
        guard probe.isSingleLayerCapacity else { throw BurnError.notSingleLayer(freeBlocks: probe.freeBlocks) }
        guard Int(probe.freeBlocks) >= sectors else {
            throw BurnError.insufficientSpace(needed: sectors, free: Int(probe.freeBlocks))
        }
        if isCancelled() { throw BurnError.cancelled }

        if probe.isCD {
            let response = try read("MODE SENSE(10)", MMCCDB.modeSenseWriteParameters(), length: 64,
                                    minimumLength: 18, cancellable: true)
            guard var parameters = MMCCDB.cdMode1Parameters(response) else {
                throw BurnError.command("MODE SENSE(10)", "missing CD Write Parameters page")
            }
            let select = MMCCDB.modeSelectWriteParameters(length: UInt16(parameters.count))
            let transferred = try parameters.withUnsafeMutableBytes { buffer in
                try run("MODE SELECT(10)", select, direction: .write, buffer: buffer, cancellable: true).transferred
            }
            guard transferred == UInt64(parameters.count) else {
                throw BurnError.command("MODE SELECT(10)", "short write transfer (\(transferred)/\(parameters.count) bytes)")
            }
        }

        // Optional commands may only be skipped when the drive says it does
        // not implement them. Any other failure stops here, disc untouched.
        progress.stage = .settingSpeed
        emit(progress)
        if isCancelled() { throw BurnError.cancelled }
        let targetKBs = speed.resolvedKilobytesPerSecond(probe: probe)
        let fast = probe.isBDRSRM && (speed == .x4 || speed == .x6)
        if fast && !probe.offersFixedSpeed(speed) {
            throw BurnError.notReady("The drive does not offer this speed for the loaded disc.")
        }
        if probe.isCD {
            try runOnceAndPollReady("SET CD SPEED", MMCCDB.setCDSpeed(writeKBs: targetKBs),
                                    timeout: Self.shortTimeout, pollDeadlineSeconds: 60,
                                    skipIf: { $0.isUnsupportedCommand })
        } else {
            var descriptor = MMCCDB.performanceDescriptor(startLBA: 0, endLBA: UInt32(sectors - 1),
                                                          readKBs: targetKBs, writeKBs: targetKBs)
            let accepted = try descriptor.withUnsafeMutableBytes { buffer in
                try runOnceAndPollReady("SET STREAMING", MMCCDB.setStreaming(), direction: .write, buffer: buffer,
                                            timeout: Self.shortTimeout, pollDeadlineSeconds: 60,
                                            skipIf: { $0.isUnsupportedCommand })
            }
            if fast && !accepted { throw BurnError.notReady("The drive rejected the requested speed.") }
        }

        if isCancelled() { throw BurnError.cancelled }

        progress.stage = .calibrating
        emit(progress)
        if isCancelled() { throw BurnError.cancelled }
        try runOnceAndPollReady("SEND OPC INFORMATION", MMCCDB.sendOpcInformation(), timeout: 120_000,
                                pollDeadlineSeconds: 120, skipIf: { $0.isUnsupportedCommand })

        if fast {
            // Zoned strategies can start at 2×. The outer rate must match the request.
            let reply = try read("GET PERFORMANCE", MMCCDB.nominalWritePerformance,
                                 length: 8 + 64 * 16, minimumLength: 24, cancellable: true)
            guard let rates = MMCCDB.nominalWriteRates(reply), speed.matches(rates.end),
                  rates.start <= rates.end || speed.matches(rates.start) else {
                throw BurnError.notReady("The drive did not confirm the requested speed. Choose a lower speed.")
            }
            progress.nominalStartKBs = rates.start
            progress.nominalEndKBs = rates.end
        }
        let sampleLBAs: [UInt32] = fast || expected != nil ? [0, UInt32(sectors / 2), UInt32(sectors - 1)] : []
        var samples: [UInt32: [UInt8]] = [:]

        if isCancelled() { throw BurnError.cancelled }
        progress.stage = .writing
        // WRITE(12) streaming only on drives that advertise feature 0107h.
        var useWrite10 = probe.isCD || !probe.supportsStreamingWrite
        var batchSize = max(1, writeBatchClusters)
        progress.usedWrite10Fallback = useWrite10
        emit(progress)
        let started = Self.now
        var eta = BurnETATracker(startTime: started)
        var lastEmit = -TimeInterval.infinity
        var lba: UInt32 = 0
        // A cancellation can land during encoding, a busy retry or a
        // single-cluster fallback. Flush accepted data once in all cases.
        // A fully written disc proceeds through normal finalization.
        defer {
            if isCancelled(), progress.clustersWritten > 0, progress.clustersWritten < total {
                _ = try? runOnceAndPollReady("SYNCHRONIZE CACHE", MMCCDB.synchronizeCache(),
                                            timeout: Self.longTimeout, pollDeadlineSeconds: 120)
            }
        }
        try forEachClusterBatch(source, limit: total, maxBatchClusters: { batchSize }) { raw, batchCount in
            if isCancelled() { throw BurnError.cancelled }
            let expectedBytes = batchCount * BD.payloadBytesPerCluster
            guard raw.count == expectedBytes else {
                throw BurnError.command("WRITE", "source produced a \(raw.count)-byte batch (expected \(expectedBytes))")
            }
            for sample in sampleLBAs where sample >= lba && Int(sample - lba) < expectedBytes / 2048 {
                let offset = Int(sample - lba) * 2048
                samples[sample] = Array(raw[offset..<(offset + 2048)])
            }
            try writeClusterBatch(raw, batchCount: batchCount, lba: &lba, isCD: probe.isCD, useWrite10: &useWrite10,
                                  writeBatchClusters: &batchSize, progress: &progress)
            progress.usedWrite10Fallback = useWrite10
            let now = Self.now
            if now - lastEmit > 0.08 || progress.clustersWritten == total {
                lastEmit = now
                let elapsed = max(now - started, 1e-6)
                progress.throughputMBs = Double(progress.clustersWritten) * Double(BD.payloadBytesPerCluster)
                    / elapsed / 1_000_000
                let live = eta.update(at: now, clustersWritten: progress.clustersWritten, totalClusters: total)
                progress.elapsedSeconds = live.elapsedSeconds
                progress.recentThroughputMBs = live.recentThroughputMBs
                progress.estimatedRemainingSeconds = live.estimatedRemainingSeconds
                progress.radiusMm = radius(progress.clustersWritten)
                emit(progress)
            }
        }
        // A source that stopped short must not be closed into a finished disc.
        guard progress.clustersWritten == total else {
            throw BurnError.command("WRITE", "source ended early (\(progress.clustersWritten)/\(total) clusters)")
        }

        // All data is on its way to the disc: from here the burn runs to the
        // end (no cancellation), and each command is sent exactly once.
        // How long the drive takes to land its cache and close the disc is not
        // predictable from the write rate: no estimate until it is done.
        func enter(_ stage: BurnStage) {
            progress.stage = stage
            progress.elapsedSeconds = Self.now - started
            progress.estimatedRemainingSeconds = stage == .completed ? 0 : nil
            emit(progress)
        }
        enter(.synchronizing)
        try runOnceAndPollReady("SYNCHRONIZE CACHE", MMCCDB.synchronizeCache(), timeout: Self.longTimeout)
        enter(.closingTrack)
        // A drive that already closed the track rejects this as an illegal
        // request; FINALIZE closes any open track itself, and the disc
        // status check below is the verdict either way.
        try runOnceAndPollReady("CLOSE TRACK", MMCCDB.closeTrackSession(.closeTrack, track: 1), timeout: Self.longTimeout,
                                skipIf: { !probe.isCD && $0.key == 0x5 })
        enter(.finalizing)
        if probe.isCD {
            try runOnceAndPollReady("CLOSE SESSION", MMCCDB.closeTrackSession(.closeSession, track: 0), timeout: Self.longTimeout)
        } else if probe.isDVDR {
            // MMC-5 DVD-R Sequential (0x0011) closes border/finalizes via closeSession (0x02);
            // DVD+R (0x001B) closes session (0x02) then optionally finalizes (0x06).
            try runOnceAndPollReady("CLOSE SESSION", MMCCDB.closeTrackSession(.closeSession, track: 0),
                                    timeout: Self.longTimeout)
            if probe.profile == 0x001B {
                _ = try runOnceAndPollReady("FINALIZE", MMCCDB.closeTrackSession(.finalize, track: 0),
                                            timeout: Self.longTimeout, skipIf: { $0.key == 0x5 })
            }
        } else {
            try runOnceAndPollReady("FINALIZE", MMCCDB.closeTrackSession(.finalize, track: 0), timeout: Self.longTimeout)
        }
        let disc = MMCCDB.parseDiscInformation(try read("READ DISC INFORMATION", MMCCDB.readDiscInformation(), length: 34,
                                                        minimumLength: 34))
        guard disc.discStatus == 2 else {
            throw BurnError.command("FINALIZE", "disc did not finalize (status \(disc.discStatus))")
        }
        for sample in sampleLBAs {
            let bytes = try read("READ(10)", MMCCDB.readSector(sample), length: 2048)
            guard let expectedBytes = samples[sample], bytes == expectedBytes else {
                throw BurnError.command("READ(10)", "Sector verification failed at LBA \(sample).")
            }
            progress.verifiedSectorCount += 1
        }
        enter(.completed)
    }

    /// Write `batchCount` contiguous 64 KiB clusters at `lba`.
    /// On `lba == 0`, if a multi-cluster transfer (> 1 cluster) is rejected or
    /// short-transfers before any block is written (`nwa == 0`), cleanly
    /// downgrades `writeBatchClusters = 1` and replays the batch one cluster
    /// at a time without losing the disc.
    private func writeClusterBatch(_ raw: UnsafeMutableRawBufferPointer, batchCount: Int, lba: inout UInt32,
                                   isCD: Bool, useWrite10: inout Bool, writeBatchClusters: inout Int,
                                   progress: inout BurnProgress) throws {
        if batchCount == 1 {
            try writeSingleCluster(raw, lba: lba, useWrite10: &useWrite10)
            lba += UInt32(BD.sectorsPerCluster)
            progress.clustersWritten += 1
            return
        }
        let blocks = UInt32(batchCount * BD.sectorsPerCluster)
        let expectedBytes = UInt64(batchCount * BD.payloadBytesPerCluster)
        let cmdName = useWrite10 ? "WRITE(10)" : "WRITE(12)"
        let cdb = useWrite10 ? MMCCDB.write10(lba: lba, blocks: UInt16(blocks))
                             : MMCCDB.write12(lba: lba, blocks: blocks)
        let r = try attempt(cdb, direction: .write, buffer: raw, timeout: Self.writeTimeout, retries: 400,
                            retryUnitAttention: false, cancellable: true)
        if r.ok && r.transferred == expectedBytes {
            lba += blocks
            progress.clustersWritten += batchCount
            return
        }
        let isShort = r.ok && r.transferred != expectedBytes
        let canDowngrade = isShort
            || r.ioReturn != 0
            || (r.status != 0 && (r.sense == nil || r.sense!.key == 0x5))
        guard lba == 0, canDowngrade else {
            if isShort {
                throw BurnError.command(cmdName, "short transfer \(r.transferred) / \(expectedBytes) bytes")
            }
            throw BurnError.command(cmdName, Self.describe(r))
        }
        let track = try readTrackInformation(isCD: isCD)
        guard track.nwaValid, track.nextWritableAddress == 0 else {
            let reason = isShort ? "short transfer \(r.transferred) / \(expectedBytes) bytes" : Self.describe(r)
            throw BurnError.command(cmdName, "\(reason); the disc is no longer blank, not retrying single-cluster")
        }
        writeBatchClusters = 1
        for i in 0..<batchCount {
            let slice = UnsafeMutableRawBufferPointer(
                start: raw.baseAddress!.advanced(by: i * BD.payloadBytesPerCluster),
                count: BD.payloadBytesPerCluster
            )
            try writeSingleCluster(slice, lba: lba, useWrite10: &useWrite10)
            lba += UInt32(BD.sectorsPerCluster)
            progress.clustersWritten += 1
        }
    }

    /// Write one 64 KiB cluster at `lba`. Succeeds only when the drive
    /// reports GOOD *and* took all 65 536 bytes.
    private func writeSingleCluster(_ raw: UnsafeMutableRawBufferPointer, lba: UInt32, useWrite10: inout Bool) throws {
        func requireFullTransfer(_ name: String, _ r: SCSIResult) throws {
            guard r.transferred == UInt64(BD.payloadBytesPerCluster) else {
                throw BurnError.command(name, "short transfer \(r.transferred) / \(BD.payloadBytesPerCluster) bytes")
            }
        }
        if !useWrite10 {
            let r = try attempt(MMCCDB.write12(lba: lba, blocks: UInt32(BD.sectorsPerCluster)), direction: .write,
                                buffer: raw, timeout: Self.writeTimeout, retries: 400, retryUnitAttention: false, cancellable: true)
            if r.ok { return try requireFullTransfer("WRITE(12)", r) }
            // Fall back to WRITE(10) only for the very first cluster, only
            // when the drive rejects the command itself, and only if a fresh
            // look at track 1 proves that nothing was written.
            guard lba == 0, r.sense?.isUnsupportedCommand == true else {
                throw BurnError.command("WRITE(12)", Self.describe(r))
            }
            let track = try readTrackInformation()
            guard track.nwaValid, track.nextWritableAddress == 0 else {
                throw BurnError.command("WRITE(12)", "\(Self.describe(r)); the disc is no longer blank, not retrying with WRITE(10)")
            }
            useWrite10 = true
        }
        let r = try attempt(MMCCDB.write10(lba: lba, blocks: UInt16(BD.sectorsPerCluster)), direction: .write,
                            buffer: raw, timeout: Self.writeTimeout, retries: 400, retryUnitAttention: false, cancellable: true)
        guard r.ok else { throw BurnError.command("WRITE(10)", Self.describe(r)) }
        try requireFullTransfer("WRITE(10)", r)
    }

    /// Feed up to `limit` whole clusters of `source` in contiguous batches of up
    /// to `maxBatchClusters()` clusters to `body`.
    private func forEachClusterBatch(_ source: BurnSource, limit: Int, maxBatchClusters: () -> Int,
                                     _ body: (UnsafeMutableRawBufferPointer, Int) throws -> Void) throws {
        switch source {
        case .writer(let writer):
            let stream = writer.makeClusterStream()
            var produced = 0
            while produced < limit {
                let want = min(max(1, maxBatchClusters()), limit - produced)
                guard let batch = try stream.nextBatch(maxClusters: want) else { break }
                try batch.withUnsafeMutableBytes { raw in
                    try body(raw, batch.clusterCount)
                }
                produced += batch.clusterCount
            }
        case .driveTest(let image):
            let handle = try FileHandle(forReadingFrom: image.url)
            defer { try? handle.close() }
            try image.validate(handle)
            try streamISO(handle, limit: limit, maxBatchClusters: maxBatchClusters, body)
        case .isoFile(let url):
            let handle: FileHandle
            do {
                handle = try FileHandle(forReadingFrom: url)
            } catch {
                throw BurnError.sourceUnreadable("\(url.lastPathComponent): \(error.localizedDescription)")
            }
            defer { try? handle.close() }
            try streamISO(handle, limit: limit, maxBatchClusters: maxBatchClusters, body)
        }
    }

    private func streamISO(_ handle: FileHandle, limit: Int, maxBatchClusters: () -> Int,
                           _ body: (UnsafeMutableRawBufferPointer, Int) throws -> Void) throws {
        let clusterSize = BD.payloadBytesPerCluster
        var buffer = [UInt8](repeating: 0, count: max(1, maxBatchClusters()) * clusterSize)
        var produced = 0
        while produced < limit {
            let wantClusters = min(max(1, maxBatchClusters()), limit - produced)
            let wantBytes = wantClusters * clusterSize
            if buffer.count < wantBytes { buffer = [UInt8](repeating: 0, count: wantBytes) }
            var totalRead = 0
            while totalRead < wantBytes {
                guard let more = try handle.read(upToCount: wantBytes - totalRead), !more.isEmpty else { break }
                more.withUnsafeBytes { src in
                    buffer.withUnsafeMutableBytes { dst in
                        dst.baseAddress!.advanced(by: totalRead).copyMemory(from: src.baseAddress!, byteCount: more.count)
                    }
                }
                totalRead += more.count
            }
            if totalRead == 0 { break }
            let gotClusters = (totalRead + clusterSize - 1) / clusterSize
            let paddedBytes = gotClusters * clusterSize
            if totalRead < paddedBytes {
                _ = buffer.withUnsafeMutableBytes { dst in
                    memset(dst.baseAddress!.advanced(by: totalRead), 0, paddedBytes - totalRead)
                }
            }
            try buffer.withUnsafeMutableBytes { full in
                let slice = UnsafeMutableRawBufferPointer(start: full.baseAddress!, count: paddedBytes)
                try body(slice, gotClusters)
            }
            produced += gotClusters
        }
    }
}
