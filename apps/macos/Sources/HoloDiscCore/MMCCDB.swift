import Foundation

/// Pure-Swift MMC-5 command descriptor block builders and response parsers.
public enum MMCCDB {
    public static let cdRProfile: UInt16 = 0x0009
    public static let cdRWProfile: UInt16 = 0x000A

    public static func isCDProfile(_ profile: UInt16) -> Bool {
        profile == cdRProfile || profile == cdRWProfile
    }

    public enum Opcode: UInt8, Sendable {
        case testUnitReady = 0x00
        case requestSense = 0x03
        case inquiry = 0x12
        case startStopUnit = 0x1B
        case preventAllowMediumRemoval = 0x1E
        case readFormatCapacities = 0x23
        case read10 = 0x28
        case write10 = 0x2A
        case synchronizeCache = 0x35
        case readTOC = 0x43
        case getConfiguration = 0x46
        case readDiscInformation = 0x51
        case readTrackInformation = 0x52
        case sendOpcInformation = 0x54
        case modeSelect10 = 0x55
        case modeSense10 = 0x5A
        case closeTrackSession = 0x5B
        case write12 = 0xAA
        case getPerformance = 0xAC
        case readDiscStructure = 0xAD
        case setStreaming = 0xB6
        case setCDSpeed = 0xBB
    }

    /// CLOSE TRACK/SESSION close functions used for BD-R SRM.
    public enum CloseFunction: UInt8, Sendable {
        case closeTrack = 0x01
        case closeSession = 0x02
        /// Close session and finalize the disc.
        case finalize = 0x06
    }

    @inline(__always)
    static func put16(_ b: inout [UInt8], _ o: Int, _ v: UInt16) {
        b[o] = UInt8(v >> 8)
        b[o + 1] = UInt8(v & 0xFF)
    }

    @inline(__always)
    static func put32(_ b: inout [UInt8], _ o: Int, _ v: UInt32) {
        b[o] = UInt8(v >> 24)
        b[o + 1] = UInt8(v >> 16 & 0xFF)
        b[o + 2] = UInt8(v >> 8 & 0xFF)
        b[o + 3] = UInt8(v & 0xFF)
    }

    public static func testUnitReady() -> [UInt8] { [UInt8](repeating: 0, count: 6) }

    public static func requestSense(allocation: UInt8 = 18) -> [UInt8] {
        [Opcode.requestSense.rawValue, 0, 0, 0, allocation, 0]
    }

    public static func inquiry(allocation: UInt8 = 96) -> [UInt8] {
        [Opcode.inquiry.rawValue, 0, 0, 0, allocation, 0]
    }

    /// GET CONFIGURATION; RT = 0x02 returns only `startingFeature`.
    public static func getConfiguration(requestType: UInt8 = 0x02, startingFeature: UInt16 = 0,
                                        allocation: UInt16 = 8) -> [UInt8] {
        var c = [UInt8](repeating: 0, count: 10)
        c[0] = Opcode.getConfiguration.rawValue
        c[1] = requestType & 0x03
        put16(&c, 2, startingFeature)
        put16(&c, 7, allocation)
        return c
    }

    /// READ TOC/PMA/ATIP format 4. Binary MSF lead-out starts at byte 12.
    public static func readATIP(allocation: UInt16 = 32) -> [UInt8] {
        var c: [UInt8] = [Opcode.readTOC.rawValue, 0x02, 4, 0, 0, 0, 0, 0, 0, 0]
        put16(&c, 7, allocation)
        return c
    }

    public static func parseATIP(_ response: [UInt8]) -> (profile: UInt16, sectors: UInt32)? {
        guard response.count >= 16, be16(response, 0) >= 14, response[6] & 0x80 != 0,
              response[12] <= 79, response[13] < 60, response[14] < 75 else { return nil }
        let frames = (UInt32(response[12]) * 60 + UInt32(response[13])) * 75 + UInt32(response[14])
        guard frames > 150 else { return nil }
        return (response[6] & 0x40 != 0 ? cdRWProfile : cdRProfile, frames - 150)
    }

    public static func setCDSpeed(writeKBs: UInt32) -> [UInt8] {
        var c = [UInt8](repeating: 0, count: 12)
        c[0] = Opcode.setCDSpeed.rawValue
        put16(&c, 2, UInt16.max)
        put16(&c, 4, UInt16(clamping: writeKBs))
        return c
    }

    public static func modeSenseWriteParameters(allocation: UInt16 = 64) -> [UInt8] {
        var c: [UInt8] = [Opcode.modeSense10.rawValue, 0x08, 0x05, 0, 0, 0, 0, 0, 0, 0]
        put16(&c, 7, allocation)
        return c
    }

    public static func modeSelectWriteParameters(length: UInt16) -> [UInt8] {
        var c: [UInt8] = [Opcode.modeSelect10.rawValue, 0x10, 0, 0, 0, 0, 0, 0, 0, 0]
        put16(&c, 7, length)
        return c
    }

    /// Prepare Write Parameters mode page 05h for a closed, single-session Mode 1 TAO CD.
    public static func cdMode1Parameters(_ response: [UInt8]) -> [UInt8]? {
        let start = 8 + Int(be16(response, 6))
        guard start + 2 <= response.count, response[start] & 0x7F == 0x05 else { return nil }
        let end = start + Int(response[start + 1]) + 2
        guard end >= start + 10, end <= response.count, end <= 2 + Int(be16(response, 0)) else { return nil }
        var parameters = [UInt8](repeating: 0, count: 8)
        parameters += response[start..<end]
        parameters[8] = 0x05
        parameters[10] = (parameters[10] & 0x40) | 0x01 // Preserve BUFE and select TAO.
        parameters[11] = 0x04 // Data track, close session and disc.
        parameters[12] = 0x08 // Mode 1, 2048-byte host blocks.
        parameters[16] = 0x00 // CD-ROM session format.
        return parameters
    }

    public static func readDiscInformation(allocation: UInt16 = 34) -> [UInt8] {
        var c = [UInt8](repeating: 0, count: 10)
        c[0] = Opcode.readDiscInformation.rawValue
        put16(&c, 7, allocation)
        return c
    }

    /// READ TRACK INFORMATION by logical track number (address type 01b).
    public static func readTrackInformation(track: UInt32 = 1, allocation: UInt16 = 48) -> [UInt8] {
        var c = [UInt8](repeating: 0, count: 10)
        c[0] = Opcode.readTrackInformation.rawValue
        c[1] = 0x01
        put32(&c, 2, track)
        put16(&c, 7, allocation)
        return c
    }

    public static func readFormatCapacities(allocation: UInt16 = 252) -> [UInt8] {
        var c = [UInt8](repeating: 0, count: 10)
        c[0] = Opcode.readFormatCapacities.rawValue
        put16(&c, 7, allocation)
        return c
    }

    /// READ DISC STRUCTURE (0xAD), Media Type 0x01 (BD), Format 0x00 (General Disc Information / DI).
    /// Returns a 4-byte header followed by 112-byte DI units carrying the manufacturer & media-type IDs.
    public static func readBDDiscInformation(allocation: UInt16 = 256) -> [UInt8] {
        var c = [UInt8](repeating: 0, count: 12)
        c[0] = Opcode.readDiscStructure.rawValue
        c[1] = 0x01 // Blu-ray Disc media type
        c[7] = 0x00 // Format 00h: Disc Information (DI)
        put16(&c, 8, allocation)
        return c
    }

    /// GET PERFORMANCE (0xAC), Type 0x03 (Write Speed descriptors).
    /// Response is an 8-byte header followed by up to `maxDescriptors` 16-byte descriptors.
    public static func getPerformanceWriteSpeeds(maxDescriptors: UInt16 = 16) -> [UInt8] {
        var c = [UInt8](repeating: 0, count: 12)
        c[0] = Opcode.getPerformance.rawValue
        c[1] = 0x00
        put16(&c, 8, maxDescriptors)
        c[10] = 0x03
        return c
    }

    /// Nominal write performance across all zones, after the drive finishes OPC.
    static let nominalWritePerformance: [UInt8] = [0xAC, 0x14, 0, 0, 0, 0, 0, 0, 0, 64, 0, 0]

    static func nominalWriteRates(_ data: [UInt8]) -> (start: UInt32, end: UInt32)? {
        guard data.count >= 24, data[4] & 3 == 2 else { return nil }
        let length = Int(be32(data, 0)) + 4
        guard length >= 24, length <= data.count, (length - 8) % 16 == 0 else { return nil }
        let start = be32(data, 12), end = be32(data, length - 4)
        guard start > 0, end > 0, start != .max, end != .max else { return nil }
        return (start, end)
    }

    static func readSector(_ lba: UInt32) -> [UInt8] {
        var c: [UInt8] = [Opcode.read10.rawValue, 0, 0, 0, 0, 0, 0, 0, 1, 0]
        put32(&c, 2, lba)
        return c
    }

    /// SET STREAMING with a 28-byte performance descriptor (type 0).
    public static func setStreaming(parameterLength: UInt16 = 28) -> [UInt8] {
        var c = [UInt8](repeating: 0, count: 12)
        c[0] = Opcode.setStreaming.rawValue
        c[8] = 0x00
        put16(&c, 9, parameterLength)
        return c
    }

    /// Performance descriptor: write speed in kB/s over [startLBA, endLBA].
    public static func performanceDescriptor(startLBA: UInt32, endLBA: UInt32, readKBs: UInt32, writeKBs: UInt32,
                                             restoreDefaults: Bool = false) -> [UInt8] {
        var d = [UInt8](repeating: 0, count: 28)
        // WRC = 00 (default rotation control), RDD as requested. Exact = 0:
        // the drive settles on the nearest speed it supports instead of
        // rejecting the request with 5/26, which would refuse the burn.
        d[0] = restoreDefaults ? 0x04 : 0x00
        put32(&d, 4, startLBA)
        put32(&d, 8, endLBA)
        put32(&d, 12, readKBs)
        put32(&d, 16, 1000)
        put32(&d, 20, writeKBs)
        put32(&d, 24, 1000)
        return d
    }

    /// PREVENT ALLOW MEDIUM REMOVAL (0x1E); `prevent: false` unlocks the tray.
    public static func preventAllowMediumRemoval(prevent: Bool = false) -> [UInt8] {
        [Opcode.preventAllowMediumRemoval.rawValue, 0, 0, 0, prevent ? 1 : 0, 0]
    }

    /// START STOP UNIT (0x1B). LoEj=1, Start=0 ejects; LoEj=1, Start=1 loads.
    public static func startStopUnit(eject: Bool = true, load: Bool = false, immediate: Bool = false) -> [UInt8] {
        let loEjStart: UInt8 = eject ? 0x02 : (load ? 0x03 : 0x00)
        return [Opcode.startStopUnit.rawValue, immediate ? 0x01 : 0x00, 0, 0, loEjStart, 0]
    }

    /// SEND OPC INFORMATION with DoOPC = 1 (drive performs power calibration).
    public static func sendOpcInformation(doOpc: Bool = true) -> [UInt8] {
        var c = [UInt8](repeating: 0, count: 10)
        c[0] = Opcode.sendOpcInformation.rawValue
        c[1] = doOpc ? 0x01 : 0x00
        return c
    }

    /// WRITE(12) with the Streaming bit (byte 10, 0x80) for BD-R SRM–POW.
    public static func write12(lba: UInt32, blocks: UInt32, streaming: Bool = true) -> [UInt8] {
        var c = [UInt8](repeating: 0, count: 12)
        c[0] = Opcode.write12.rawValue
        put32(&c, 2, lba)
        put32(&c, 6, blocks)
        c[10] = streaming ? 0x80 : 0x00
        return c
    }

    public static func write10(lba: UInt32, blocks: UInt16) -> [UInt8] {
        var c = [UInt8](repeating: 0, count: 10)
        c[0] = Opcode.write10.rawValue
        put32(&c, 2, lba)
        put16(&c, 7, blocks)
        return c
    }

    public static func synchronizeCache(immediate: Bool = false) -> [UInt8] {
        var c = [UInt8](repeating: 0, count: 10)
        c[0] = Opcode.synchronizeCache.rawValue
        c[1] = immediate ? 0x02 : 0x00
        return c
    }

    public static func closeTrackSession(_ function: CloseFunction, track: UInt16 = 1, immediate: Bool = false) -> [UInt8] {
        var c = [UInt8](repeating: 0, count: 10)
        c[0] = Opcode.closeTrackSession.rawValue
        c[1] = immediate ? 0x01 : 0x00
        c[2] = function.rawValue & 0x07
        put16(&c, 4, track)
        return c
    }

    // MARK: Parsers

    static func be16(_ b: [UInt8], _ o: Int) -> UInt16 {
        o + 1 < b.count ? UInt16(b[o]) << 8 | UInt16(b[o + 1]) : 0
    }

    static func be32(_ b: [UInt8], _ o: Int) -> UInt32 {
        o + 3 < b.count ? UInt32(b[o]) << 24 | UInt32(b[o + 1]) << 16 | UInt32(b[o + 2]) << 8 | UInt32(b[o + 3]) : 0
    }

    /// Current profile from a GET CONFIGURATION feature header.
    public static func currentProfile(_ response: [UInt8]) -> UInt16 { be16(response, 6) }

    /// MMC-5 Real-Time Streaming feature number.
    public static let realTimeStreamingFeature: UInt16 = 0x0107

    /// True when a GET CONFIGURATION response (RT = 02h, starting feature
    /// 0107h, 16-byte allocation) carries a *current* Real-Time Streaming
    /// descriptor with Stream Writing (SW) set — the drive takes WRITE(12)
    /// with the Streaming bit. A drive without the feature answers with the
    /// 8-byte header alone, which is not enough bytes to qualify.
    public static func hasRealTimeStreamingFeature(_ configResponse: [UInt8]) -> Bool {
        guard configResponse.count >= 16, be16(configResponse, 8) == realTimeStreamingFeature else { return false }
        let current = (configResponse[10] & 0x01) != 0
        let streamWriting = (configResponse[12] & 0x01) != 0
        return current && streamWriting
    }

    public static func profileName(_ profile: UInt16) -> String {
        switch profile {
        case 0x0000: "No media"
        case 0x0008: "CD-ROM"
        case 0x0009: "CD-R"
        case 0x000A: "CD-RW"
        case 0x0010: "DVD-ROM"
        case 0x0011: "DVD-R"
        case 0x0012: "DVD-RAM"
        case 0x0013, 0x0014: "DVD-RW"
        case 0x001A: "DVD+RW"
        case 0x001B: "DVD+R"
        case 0x002B: "DVD+R DL"
        case 0x0040: "BD-ROM"
        case 0x0041: "BD-R SRM"
        case 0x0042: "BD-R RRM"
        case 0x0043: "BD-RE"
        default: String(format: "Profile 0x%04X", profile)
        }
    }

    public struct DiscInformation: Sendable, Hashable {
        /// 0 empty, 1 incomplete (appendable), 2 complete, 3 other.
        public var discStatus: UInt8
        public var lastSessionState: UInt8
        public var erasable: Bool
        public var sessions: Int
        public var isBlank: Bool { discStatus == 0 }
    }

    public static func parseDiscInformation(_ b: [UInt8]) -> DiscInformation {
        let status = b.count > 2 ? b[2] : 3
        return DiscInformation(discStatus: status & 0x03, lastSessionState: (status >> 2) & 0x03,
                               erasable: (status & 0x10) != 0, sessions: b.count > 4 ? Int(b[4]) : 0)
    }

    public enum BDPolarity: String, Sendable, Codable {
        case htl = "HTL"
        case lth = "LTH"
    }

    /// The recorded-mark polarity flag is byte 15 of the DI unit, not
    /// the push-pull polarity at byte 14. Never guess from a brand or MID.
    public static func parseBDPolarity(_ b: [UInt8]) -> BDPolarity? {
        // Four-byte READ DISC STRUCTURE header followed by a full DI unit.
        guard b.count >= 116 else { return nil }
        let length = min(b.count, Int(be16(b, 0)) + 2)
        var polarity: BDPolarity?
        for offset in stride(from: 4, through: length - 112, by: 112) {
            guard b[offset] == 0x44, b[offset + 1] == 0x49,
                  b[offset + 8] == 0x42, b[offset + 9] == 0x44, b[offset + 10] == 0x52,
                  b[offset + 12] == 0x12 else { continue } // single-layer recordable
            let current: BDPolarity
            switch b[offset + 15] {
            case 0: current = .htl
            case 1: current = .lth
            default: return nil
            }
            if let polarity, polarity != current { return nil }
            polarity = current
        }
        return polarity
    }

    /// Parses the BD-R/BD-RE manufacturer + media-type ID (e.g. `"CMCMAG BA5"`, `"VERBAT IMf"`)
    /// from a READ DISC STRUCTURE (0xAD, Media Type 01h, Format 00h) response.
    public static func parseBDDiscMediaID(_ b: [UInt8]) -> String? {
        guard b.count >= 116 else { return nil }
        func cleanASCII(_ slice: ArraySlice<UInt8>) -> String {
            let filtered = slice.prefix { $0 != 0 }.filter { $0 >= 0x20 && $0 <= 0x7E }
            return String(bytes: filtered, encoding: .ascii)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        var offset = 4
        while offset + 112 <= b.count {
            if b[offset] == 0x44, b[offset + 1] == 0x49, // "DI"
               b[offset + 8] == 0x42, b[offset + 9] == 0x44 { // "BD*"
                let mfr = cleanASCII(b[(offset + 100)..<(offset + 106)])
                let type = cleanASCII(b[(offset + 106)..<(offset + 109)])
                if !mfr.isEmpty {
                    return type.isEmpty ? mfr : "\(mfr) \(type)"
                }
            }
            offset += 112
        }
        return nil
    }

    public struct TrackInformation: Sendable, Hashable {
        public var trackNumber: Int
        public var trackStartLBA: UInt32
        /// NWA_V (byte 7 bit 0): the drive vouches for `nextWritableAddress`.
        public var nwaValid: Bool
        /// Next Writable Address (bytes 12–15); meaningless unless `nwaValid`.
        public var nextWritableAddress: UInt32
        public var freeBlocks: UInt32
        public var trackSize: UInt32
        public var isBlank: Bool

        /// Next writable LBA, nil while the drive reports no valid NWA.
        public var nextWritableLBA: UInt32? { nwaValid ? nextWritableAddress : nil }
    }

    public static func parseTrackInformation(_ response: [UInt8]) -> TrackInformation {
        TrackInformation(
            trackNumber: response.count > 2 ? Int(response[2]) : 0,
            trackStartLBA: be32(response, 8),
            // The flag only counts when the address bytes it vouches for are
            // there: a response cut before byte 16 must not read as "NWA 0".
            nwaValid: response.count >= 16 && (response[7] & 0x01) != 0,
            nextWritableAddress: be32(response, 12),
            freeBlocks: be32(response, 16),
            trackSize: be32(response, 24),
            isBlank: response.count > 6 && (response[6] & 0x40) != 0
        )
    }

    public struct FormatCapacity: Sendable, Hashable {
        public var blocks: UInt32
        /// 1 unformatted, 2 formatted, 3 no media.
        public var descriptorType: UInt8
        public var isUnformatted: Bool { descriptorType == 1 }
    }

    /// Current/maximum capacity descriptor of READ FORMAT CAPACITIES.
    public static func parseFormatCapacities(_ b: [UInt8]) -> FormatCapacity? {
        guard b.count >= 12 else { return nil }
        return FormatCapacity(blocks: be32(b, 4), descriptorType: b[8] & 0x03)
    }

    /// One 16-byte Write Speed Descriptor from GET PERFORMANCE (Type 0x03).
    public struct WriteSpeedDescriptor: Sendable, Hashable {
        public var endLBA: UInt32
        public var readSpeedKBs: UInt32
        public var writeSpeedKBs: UInt32
        /// Write Rotation Control (0 = default/CLV, 1 = pure CAV).
        public var rotationControl: UInt8

        public init(endLBA: UInt32, readSpeedKBs: UInt32, writeSpeedKBs: UInt32, rotationControl: UInt8 = 0) {
            self.endLBA = endLBA
            self.readSpeedKBs = readSpeedKBs
            self.writeSpeedKBs = writeSpeedKBs
            self.rotationControl = rotationControl
        }
    }

    /// Parse Write Speed Descriptors from a GET PERFORMANCE (Type 0x03) reply.
    public static func parseWriteSpeedDescriptors(_ response: [UInt8]) -> [WriteSpeedDescriptor] {
        guard response.count >= 8 else { return [] }
        let declared = Int(be32(response, 0)) + 4
        let limit = min(response.count, declared)
        var out: [WriteSpeedDescriptor] = []
        var offset = 8
        while offset + 16 <= limit {
            out.append(WriteSpeedDescriptor(
                endLBA: be32(response, offset + 4),
                readSpeedKBs: be32(response, offset + 8),
                writeSpeedKBs: be32(response, offset + 12),
                rotationControl: (response[offset] >> 3) & 0x03
            ))
            offset += 16
        }
        return out
    }

    /// Highest positive write speed (kB/s) reported by GET PERFORMANCE Type 0x03.
    public static func maxWriteSpeedKBs(_ response: [UInt8]) -> UInt32? {
        parseWriteSpeedDescriptors(response).map(\.writeSpeedKBs).filter { $0 > 0 }.max()
    }

    public struct Inquiry: Sendable, Hashable {
        public var peripheralType: UInt8
        public var vendor: String
        public var product: String
        public var revision: String
    }

    public static func parseInquiry(_ b: [UInt8]) -> Inquiry {
        func str(_ r: Range<Int>) -> String {
            guard b.count >= r.upperBound else { return "" }
            return String(decoding: b[r], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
        return Inquiry(peripheralType: b.first.map { $0 & 0x1F } ?? 0x1F, vendor: str(8..<16), product: str(16..<32),
                       revision: str(32..<36))
    }
}

/// SCSI sense decoding.
public struct SenseCode: Sendable, Hashable, CustomStringConvertible {
    public var key: UInt8
    public var asc: UInt8
    public var ascq: UInt8

    public init(key: UInt8, asc: UInt8, ascq: UInt8) {
        self.key = key
        self.asc = asc
        self.ascq = ascq
    }

    public var keyName: String {
        switch key {
        case 0x0: "NO SENSE"
        case 0x1: "RECOVERED ERROR"
        case 0x2: "NOT READY"
        case 0x3: "MEDIUM ERROR"
        case 0x4: "HARDWARE ERROR"
        case 0x5: "ILLEGAL REQUEST"
        case 0x6: "UNIT ATTENTION"
        case 0x7: "DATA PROTECT"
        case 0x8: "BLANK CHECK"
        case 0xB: "ABORTED COMMAND"
        case 0xE: "MISCOMPARE"
        default: String(format: "KEY 0x%X", key)
        }
    }

    public var message: String {
        switch (asc, ascq) {
        case (0x00, 0x00): "No additional sense information"
        case (0x04, 0x01): "Logical unit is in process of becoming ready"
        case (0x04, 0x04): "Format in progress"
        case (0x04, 0x07): "Operation in progress"
        case (0x04, 0x08): "Long write in progress"
        case (0x0C, 0x00): "Write error"
        case (0x0C, 0x07): "Write error — recovery needed"
        case (0x11, _): "Unrecovered read error"
        case (0x20, 0x00): "Invalid command operation code"
        case (0x21, 0x00): "Logical block address out of range"
        case (0x21, 0x02): "Invalid address for write"
        case (0x24, 0x00): "Invalid field in CDB"
        case (0x26, 0x00): "Invalid field in parameter list"
        case (0x28, 0x00): "Medium may have changed"
        case (0x29, _): "Power on, reset or bus device reset occurred"
        case (0x2C, 0x00): "Command sequence error"
        case (0x30, 0x00): "Incompatible medium installed"
        case (0x30, 0x05): "Cannot write — incompatible format"
        case (0x3A, _): "Medium not present"
        case (0x64, 0x00): "Illegal mode for this track"
        case (0x72, 0x03): "Session fixation error — incomplete track in session"
        case (0x73, 0x03): "Power calibration area error"
        case (0x73, 0x05): "Program memory area update failure"
        case (0x73, _): "CD control error"
        default: String(format: "ASC 0x%02X / ASCQ 0x%02X", asc, ascq)
        }
    }

    /// Transient states worth polling TEST UNIT READY for.
    public var isBecomingReady: Bool { key == 0x2 && asc == 0x04 && [0x01, 0x04, 0x07, 0x08].contains(ascq) }

    /// ILLEGAL REQUEST with INVALID COMMAND OPERATION CODE (20h) or INVALID
    /// FIELD IN CDB (24h): the drive does not implement this command or CDB
    /// option. The only failure an optional command may be skipped for.
    public var isUnsupportedCommand: Bool { key == 0x5 && (asc == 0x20 || asc == 0x24) }

    public var description: String { "\(keyName): \(message)" }
}
