import Foundation

/// Supported single-layer optical disc formats.
public enum DiscFormat: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    /// 25 GB single-layer BD-R (ISO/IEC 30190:2021, 0.32 µm pitch, 1-7PP modulation).
    case bdr25
    /// 4.7 GB single-layer DVD-R / DVD+R (ECMA-267 / ISO/IEC 16448, 0.74 µm pitch, EFMPlus modulation).
    case dvdr47
    case cdr700

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .bdr25: "Blu-ray BD-R (25 GB)"
        case .dvdr47: "DVD-R / DVD+R (4.7 GB)"
        case .cdr700: "CD-R / CD-RW · \(CD.effectLabel)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .bdr25: "BD-R 25 GB"
        case .dvdr47: "DVD-R 4.7 GB"
        case .cdr700: "CD-R / CD-RW"
        }
    }

    /// Full medium width, even when the current test ring or smart trim is narrower.
    public var fullCoverageLabel: String {
        let width: Double = switch self {
        case .bdr25: BD.outerRadiusMm - BD.innerRadiusMm
        case .dvdr47: DVD.outerRadiusMm - DVD.innerRadiusMm
        case .cdr700: CD.outerRadiusMm - CD.innerRadiusMm
        }
        return "Full \(Int(width.rounded())) mm"
    }

    public var laserWavelengthNm: Int {
        switch self {
        case .bdr25: 405
        case .dvdr47: 650
        case .cdr700: 780
        }
    }

    public var trackPitchUm: Double {
        switch self {
        case .bdr25: BD.trackPitchUm
        case .dvdr47: DVD.trackPitchUm
        case .cdr700: CD.trackPitchUm
        }
    }

    public var channelBitLengthMm: Double {
        switch self {
        case .bdr25: BD.channelBitLengthMm
        case .dvdr47: DVD.channelBitLengthMm
        case .cdr700: CD.channelBitLengthMm
        }
    }

    public var firstLayer0PSN: Int {
        switch self {
        case .bdr25: BD.firstLayer0PSN
        case .dvdr47: DVD.firstLayer0PSN
        case .cdr700: 0
        }
    }

    /// Number of 64 KiB (32-sector) streaming chunks covering the full single layer.
    /// On BD-R this equals 381,856 RUB clusters; on DVD-R this equals 71,722 paired
    /// 32 KiB ECC blocks (143,444 ECC blocks = 2,295,104 sectors = 4.70 GB).
    public var clustersPerLayer: Int {
        switch self {
        case .bdr25: BD.clustersPerLayer
        case .dvdr47: DVD.clustersPerLayer
        case .cdr700: CD.clustersPerLayer
        }
    }

    public var sectorsPerLayer: Int {
        switch self {
        case .bdr25: BD.sectorsPerLayer
        case .dvdr47: DVD.sectorsPerLayer
        case .cdr700: CD.sectorsPerLayer
        }
    }

    public var clusterTrackLengthMm: Double {
        switch self {
        case .bdr25: BD.clusterTrackLengthMm
        case .dvdr47: DVD.clusterPairTrackLengthMm
        case .cdr700: CD.sectorTrackLengthMm * Double(BD.sectorsPerCluster)
        }
    }

    public var totalTrackLengthMm: Double {
        Double(clustersPerLayer) * clusterTrackLengthMm
    }

    /// 1× write speed in kB/s (`4,495 kB/s` for BD-R; `1,385 kB/s` for DVD-R/DVD+R).
    public var oneXKilobytesPerSecond: Double {
        switch self {
        case .bdr25: 4495.0
        case .dvdr47: Double(DVD.oneXKilobytesPerSecond)
        case .cdr700: 176.4
        }
    }
}

/// ECMA-267 / ISO/IEC 16448 single-layer 4.7 GB DVD-R / DVD+R physical constants
/// and exact 15-bit LFSR data-frame scrambler. Mirrors `apps/holodisc/src/bd/dvd.ts`.
public enum DVD {
    public static let innerRadiusMm = 24.0
    public static let outerRadiusMm = 58.0
    public static let trackPitchUm = 0.740
    public static let channelBitLengthNm = 133.333_333_333_333_34
    public static let channelBitLengthMm = channelBitLengthNm * 1e-6

    public static let bytesPerSector = 2048
    public static let sectorsPerECCBlock = 16
    public static let payloadBytesPerECCBlock = bytesPerSector * sectorsPerECCBlock // 32 KiB
    /// Two 16-sector ECC blocks match the 64 KiB streaming cluster unit used across HoloDisc.
    public static let sectorsPerClusterPair = 32
    public static let sectorsPerLayer = 2_295_104
    public static let eccBlocksPerLayer = sectorsPerLayer / sectorsPerECCBlock // 143,444
    public static let clustersPerLayer = sectorsPerLayer / sectorsPerClusterPair // 71,722
    public static let firstLayer0PSN = 0x03_0000

    /// 26 sync frames/sector × (32 sync + 91×16 data channel bits) × 16 sectors/ECC block.
    public static let channelBitsPerECCBlock = 619_008
    public static let channelBitsPerClusterPair = channelBitsPerECCBlock * 2
    public static let eccBlockTrackLengthMm = Double(channelBitsPerECCBlock) * channelBitLengthMm
    public static let clusterPairTrackLengthMm = eccBlockTrackLengthMm * 2.0
    public static let oneXKilobytesPerSecond: UInt32 = 1385

    /// Official ECMA-267 §13.3 Table 3 initial 15-bit LFSR preset seeds (indexed by `(psn >> 4) & 0x0F`).
    public static let scramblerPresets: [UInt16] = [
        0x0001, 0x5500, 0x0002, 0x2A00,
        0x0004, 0x5400, 0x0008, 0x2800,
        0x0010, 0x5000, 0x0020, 0x2001,
        0x0040, 0x4002, 0x0080, 0x0005,
    ]

    /// EFMPlus (8-to-16) carrier bytes ordered from long-run dark contrast (9T–11T)
    /// to high-frequency bright tangential diffraction (3T–4T).
    public static let carrierLadder: [UInt8] = [0x00, 0x01, 0x11, 0x33, 0x55, 0xAA]
    public static let darkFillerByte: UInt8 = 0x00

    public static let geometry = DVDTrackGeometry()
}

/// One ECMA-267 15-bit LFSR step: `x^15 + x^11 + 1` (`fb = r14 ^ r10`, shift left).
@inline(__always)
public func dvdScramblerStep(_ state: UInt16) -> UInt16 {
    let s = UInt32(state)
    let fb = ((s >> 14) ^ (s >> 10)) & 1
    return UInt16(((s << 1) | fb) & 0x7FFF)
}

@inline(__always)
public func dvdScramblerPresetIndex(psn: Int) -> Int {
    (psn >> 4) & 0x0F
}

/// Precomputed 16 × 2048-byte ECMA-267 keystreams (32 KiB total, L1-cache resident).
private let cachedDVDKeystreams: [[UInt8]] = (0..<16).map { presetIndex in
    var state = DVD.scramblerPresets[presetIndex]
    var out = [UInt8](repeating: 0, count: DVD.bytesPerSector)
    for i in 0..<DVD.bytesPerSector {
        out[i] = UInt8(truncatingIfNeeded: state)
        for _ in 0..<8 {
            state = dvdScramblerStep(state)
        }
    }
    return out
}

/// Returns the cached 2048-byte ECMA-267 scrambler keystream for a DVD physical sector number.
@inline(__always)
public func dvdSectorKeystream(psn: Int) -> [UInt8] {
    cachedDVDKeystreams[dvdScramblerPresetIndex(psn: psn)]
}

/// Archimedean spiral geometry for a 4.7 GB single-layer DVD-R / DVD+R.
public struct DVDTrackGeometry: Sendable {
    public let r0: Double
    public let b: Double
    public let pitchMm: Double
    public let eccBlockLengthMm: Double
    public let clusterPairLengthMm: Double
    private let f0: Double

    public init(innerRadiusMm: Double = DVD.innerRadiusMm,
                trackPitchUm: Double = DVD.trackPitchUm,
                channelBitLengthNm: Double = DVD.channelBitLengthNm) {
        r0 = innerRadiusMm
        pitchMm = trackPitchUm / 1000.0
        b = pitchMm / (2.0 * .pi)
        let bitMm = channelBitLengthNm * 1e-6
        eccBlockLengthMm = Double(DVD.channelBitsPerECCBlock) * bitMm
        clusterPairLengthMm = eccBlockLengthMm * 2.0
        f0 = Self.primitive(innerRadiusMm, b: pitchMm / (2.0 * .pi))
    }

    @inline(__always)
    private static func primitive(_ r: Double, b: Double) -> Double {
        (r * (r * r + b * b).squareRoot() + b * b * asinh(r / b)) / (2.0 * b)
    }

    public func arcLengthToRadius(_ arcMm: Double) -> Double {
        guard arcMm > 0 else { return r0 }
        let target = f0 + arcMm
        var r = (r0 * r0 + 2.0 * b * arcMm).squareRoot()
        for _ in 0..<6 {
            let hyp = (r * r + b * b).squareRoot()
            let f = Self.primitive(r, b: b) - target
            let fp = hyp / b
            let fpp = r / (b * hyp)
            let step = f / (fp - f * fpp / (2.0 * fp))
            r -= step
            if abs(step) < 1e-12 { break }
        }
        return r
    }

    public func radiusAfterClusters(_ clusterPairs: Int) -> Double {
        arcLengthToRadius(Double(max(0, clusterPairs)) * clusterPairLengthMm)
    }

    public func radiusAfterECCBlocks(_ eccBlocks: Int) -> Double {
        arcLengthToRadius(Double(max(0, eccBlocks)) * eccBlockLengthMm)
    }

    public func clustersToRadius(_ radiusMm: Double) -> Int {
        guard radiusMm > r0 else { return 0 }
        let arcMm = max(0, Self.primitive(radiusMm, b: b) - f0)
        return min(DVD.clustersPerLayer, Int(ceil(arcMm / clusterPairLengthMm)))
    }
}
