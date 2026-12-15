import Foundation

/// A media preset alone cannot identify a burner, its firmware or its write strategy.
/// Speed is the fixed speed the user requested. It is not a measured transfer rate.
public struct DriveCalibrationKey: Codable, Hashable, Sendable {
    public let vendor: String
    public let product: String
    public let revision: String
    public let mediaID: String
    public let speedX: Int

    public init?(probe: DiscProbe?, isVirtual: Bool, speed: BurnSpeed) {
        guard !isVirtual, speed != .max, let probe, probe.ready, probe.isBDRSRM,
              let media = probe.mediaID, probe.offersFixedSpeed(speed) else { return nil }
        func clean(_ string: String) -> String {
            string.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        }
        vendor = clean(probe.vendor)
        product = clean(probe.product)
        revision = clean(probe.revision)
        mediaID = clean(media)
        speedX = speed.rawValue
        guard [vendor, product, revision, mediaID].allSatisfy({ value in
            !value.isEmpty && value.utf8.count <= 64 && value.utf8.allSatisfy { (32...126).contains($0) }
                && !["UNKNOWN", "N/A", "-"].contains(value)
        }) else { return nil }
    }
}

public struct DriveCalibration: Codable, Equatable, Sendable {
    public let key: DriveCalibrationKey
    public let preset: BluRayMediaPreset
    public let trim: Double
    // Older profiles lack this field and keep the original ±45° limit.
    private let verificationTrim: Int?

    public init?(key: DriveCalibrationKey, project: DiscProject) {
        self.key = key
        preset = project.mediaPreset
        verificationTrim = nil
        trim = project.spiralShearTrimDeg
        guard isValid else { return nil }
    }

    /// Camera fit from the 2× solid-pane reference. A saved profile takes precedence.
    public static func edgeCorrection(_ key: DriveCalibrationKey, project: DiscProject) -> Self? {
        let model = key.product.split(separator: " ").joined(separator: " ")
        guard key.vendor == "HL-DT-ST", ["BD-RE BP71N", "BP71N"].contains(model),
              key.revision == "1.03", key.mediaID == "CMCMAG BA5", key.speedX == 2,
              project.discSpan == .full, project.renderStyle == .stereoParallax3D,
              project.mediaPreset == .cmcmagBA5, project.spiralShearTrimDeg == 0 else { return nil }
        var copy = project
        copy.spiralShearTrimDeg = -10
        return Self(key: key, project: copy)
    }

    public static let groupTrims = [-12, -6, -3, 0, 6]

    public init?(key: DriveCalibrationKey, stock: BluRayMediaPreset, bars: Int, photo: DrivePhoto? = nil) {
        guard stock.discFormat == .bdr25, (1...5).contains(bars) else { return nil }
        self.key = key
        preset = stock
        verificationTrim = nil
        trim = Double(photo?.fittedTrimDegrees ?? Self.groupTrims[bars - 1])
    }

    public init?(key: DriveCalibrationKey, stock: BluRayMediaPreset, trial: DrivePhoto.Trial) {
        guard BluRayMediaPreset.matching(mediaID: key.mediaID) == stock else { return nil }
        self.init(key: key, stock: stock, verificationTrim: trial.degrees)
    }

    fileprivate init?(key: DriveCalibrationKey, stock: BluRayMediaPreset, verificationTrim: Int) {
        self.key = key
        preset = stock
        self.verificationTrim = verificationTrim
        trim = Double(verificationTrim)
        guard isValid else { return nil }
    }

    private var isValid: Bool {
        guard preset.discFormat == .bdr25 else { return false }
        if let verificationTrim {
            return (-60...60).contains(verificationTrim) && trim == Double(verificationTrim)
        }
        return (-45...45).contains(trim)
    }

    // A drive reports a media ID, not a stamper. Neither a different batch
    // nor a generic saved profile may override manually measured geometry.
    private func matchesStock(_ stock: BluRayMediaPreset) -> Bool {
        if preset == stock { return true }
        return !preset.isCustom && !stock.isCustom &&
            preset != .verbatIMeBX6A031 && stock != .verbatIMeBX6A031
    }

    public func applying(to project: DiscProject) -> DiscProject {
        guard project.discFormat == .bdr25, isValid, matchesStock(project.mediaPreset) else { return project }
        var copy = project
        copy.mediaPreset = preset
        copy.spiralShearTrimDeg = trim
        return copy
    }

    // Only the explicit visible-result confirmation writes a record. Retain at most
    // 128 recent combinations. Unknown versions and malformed records never match.
    private static func records(in data: Data) -> [Self] {
        guard data.count <= 131_072,
              let entries = try? JSONDecoder().decode([Self].self, from: data),
              entries.count <= 128 else { return [] }
        return entries.filter { $0.isValid }
    }

    public static func lookup(_ key: DriveCalibrationKey?, in data: Data) -> Self? {
        guard let key else { return nil }
        return records(in: data).last { $0.key == key }
    }

    public static func lookup(_ key: DriveCalibrationKey?, in data: Data, for stock: BluRayMediaPreset) -> Self? {
        guard let profile = lookup(key, in: data), profile.matchesStock(stock) else { return nil }
        return profile
    }

    public func updating(_ data: Data, confirmedVisible: Bool) -> Data {
        var entries = Self.records(in: data).filter { $0.key != key }
        if confirmedVisible && isValid { entries.append(self) }
        return (try? JSONEncoder().encode(Array(entries.suffix(128)))) ?? data
    }
}

/// A fixed-size offline optical image. Check the descriptor before confirmation, again
/// before opening the drive, and on the same handle that streams the data.
public struct DriveTestImage: Sendable {
    public enum Kind: String, Sendable {
        case calibration = "HD_DRIVE_TEST"
        case registration = "HD_FP_CAL"
        case parallax = "HD_FP_EXPERIMENT"
        #if HOLODISC_NIGHTLY
        case reference = "HD_REF_LINES"
        case radial = "HD_FP_RADIAL"

        public var viewingInstruction: String? {
            switch self {
            case .reference: "Open Reference Lines.html in the Nightly tools. Import a straight-on photo cropped to the outer rim."
            case .radial: "Center a 532 nm point light 530 mm above the disc."
            case .parallax: "Place a 532 nm point light 530 mm above the disc, 60 mm to the right of center."
            case .calibration, .registration: nil
            }
        }
        #endif

        var clusters: Int {
            switch self {
            case .calibration: 131_072
            case .registration: 8_192
            case .parallax: BD.clustersPerLayer
            #if HOLODISC_NIGHTLY
            case .radial, .reference: BD.clustersPerLayer
            #endif
            }
        }
    }
    public let kind: Kind
    public var clusters: Int { kind.clusters }
    public let url: URL
    public let key: DriveCalibrationKey
    public let driveID: UInt64
    public let stock: BluRayMediaPreset
    public let verificationTrim: Int?

    public init(url: URL, key: DriveCalibrationKey, driveID: UInt64, fullParallax: Bool = false) throws {
        self.url = url
        self.key = key
        self.driveID = driveID
        let descriptor = try Self.readDescriptor(url)
        let isFullParallax = descriptor.kind == .parallax || descriptor.kind == .registration
        #if HOLODISC_NIGHTLY
        guard fullParallax == (isFullParallax || descriptor.kind == .radial) else { throw Self.invalidImage }
        #else
        guard fullParallax == isFullParallax else { throw Self.invalidImage }
        #endif
        if fullParallax && key.mediaID != "CMCMAG BA5" {
            throw BurnError.notReady("Full parallax needs a CMCMAG BA5 disc.")
        }
        kind = descriptor.kind
        stock = descriptor.stock
        verificationTrim = descriptor.verificationTrim
    }

    public func validate() throws {
        guard try Self.readDescriptor(url) == (kind, stock, verificationTrim) else { throw Self.invalidImage }
    }

    private static func readDescriptor(_ url: URL) throws -> (kind: Kind, stock: BluRayMediaPreset, verificationTrim: Int?) {
        guard url.isFileURL, try BurnSource.isoFile(url).validatedClusterCount() > 0 else {
            throw Self.invalidImage
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try readDescriptor(file)
    }

    private static let invalidImage = BurnError.sourceUnreadable("Choose a matching HoloDisc optical ISO.")

    func validate(_ file: FileHandle) throws {
        guard try Self.readDescriptor(file) == (kind, stock, verificationTrim) else { throw Self.invalidImage }
    }

    private static func readDescriptor(_ file: FileHandle) throws -> (kind: Kind, stock: BluRayMediaPreset, verificationTrim: Int?) {
        let bytes = try file.seekToEnd()
        try file.seek(toOffset: 16 * 2048)
        guard let pvd = try file.read(upToCount: 2048), pvd.count == 2048 else { throw Self.invalidImage }
        func identifier(_ offset: Int) -> String {
            var end = offset + 32
            while end > offset && pvd[end - 1] == 32 { end -= 1 }
            return String(decoding: pvd[offset..<end], as: UTF8.self)
        }
        guard pvd[0] == 1, pvd[1..<6].elementsEqual("CD001".utf8), pvd[6] == 1,
              let kind = Kind(rawValue: identifier(40)),
              bytes == UInt64(kind.clusters * BD.payloadBytesPerCluster),
              MMCCDB.be32(Array(pvd[80..<84].reversed()), 0) == UInt32(kind.clusters * BD.sectorsPerCluster),
              MMCCDB.be32(Array(pvd[84..<88]), 0) == UInt32(kind.clusters * BD.sectorsPerCluster),
              pvd[128..<132].elementsEqual([0, 8, 8, 0]) else { throw Self.invalidImage }
        try file.seek(toOffset: 0)
        let systemID = identifier(8)
        #if HOLODISC_NIGHTLY
        if kind == .reference {
            guard systemID == "HD_REF_BA5_V1" else { throw Self.invalidImage }
            return (kind, .cmcmagBA5, nil)
        }
        if kind == .radial {
            guard systemID == "HD_BA5_532NM_R0_Z530" else { throw Self.invalidImage }
            return (kind, .cmcmagBA5, nil)
        }
        #endif
        if kind != .calibration {
            guard systemID == "MACOS" else { throw Self.invalidImage }
            return (kind, .cmcmagBA5, nil)
        }
        let stock: BluRayMediaPreset
        if let named = BluRayMediaPreset.allCases.first(where: {
            $0.discFormat == .bdr25 && systemID == "HD_STOCK_" + $0.rawValue.uppercased()
        }) {
            stock = named
        } else if systemID.hasPrefix("HD_STK_"),
                  let custom = BluRayMediaPreset(rawValue: String(systemID.dropFirst(7))), custom.isCustom {
            stock = custom
        } else {
            throw Self.invalidImage
        }
        // The ISO 9660 Application Use field is blank on a standard test.
        let marker = Array(pvd[883..<889])
        if marker.allSatisfy({ $0 == 0 }) || marker.allSatisfy({ $0 == 32 }) {
            return (kind, stock, nil)
        }
        guard marker.prefix(4).elementsEqual([72, 68, 54, 1]),
              marker[4] <= 120, marker[5] == ~marker[4] else { throw Self.invalidImage }
        return (kind, stock, Int(marker[4]) - 60)
    }

    /// Ejection clears the live probe. A result always belongs to the confirmed image.
    public func result(after stage: BurnStage, bars: Int, photo: DrivePhoto? = nil) -> DriveCalibration? {
        guard kind == .calibration, stage == .completed else { return nil }
        guard verificationTrim == nil || photo == nil else { return nil }
        if bars == 6, let verificationTrim {
            return DriveCalibration(key: key, stock: stock, verificationTrim: verificationTrim)
        }
        return DriveCalibration(key: key, stock: stock, bars: bars, photo: photo)
    }

    public var map: DiscRadialMap {
        let start = BD.innerRadiusMm
        let image = BD.geometry.radiusAfterClusters(1)
        let end = BD.geometry.radiusAfterClusters(clusters)
        return DiscRadialMap(totalClusters: clusters, metadataClusters: 1, mediaClusters: 0,
            hologramClusters: clusters - 1, metadataRange: 0..<1, mediaRange: 1..<1, hologramRange: 1..<clusters,
            coveredRadiusMm: start...end, metadataRadiusMm: start...image,
            mediaRadiusMm: nil, hologramRadiusMm: image...end)
    }
}
