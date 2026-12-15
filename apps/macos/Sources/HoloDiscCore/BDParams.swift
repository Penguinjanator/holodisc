import Foundation

/// ISO/IEC 30190:2021 single-layer 25 GB BD-R physical constants.
///
/// Mirrors `apps/holodisc/src/bd/params.ts` so the macOS studio, the web
/// studio and the CLI place every sector at the same radius.
/// Distances: mm for disc radii/arc lengths, µm for pitches/periods, nm for
/// the channel bit length.
public enum BD {
    public static let innerRadiusMm = 24.0
    public static let outerRadiusMm = 58.0
    public static let rMinMm = innerRadiusMm
    public static let rMaxMm = outerRadiusMm
    /// Inner-to-outer data-band radius ratio (`24 / 58 ≈ 0.4138`, ~41% central hole diameter).
    public static let annularInnerRatio = innerRadiusMm / outerRadiusMm
    public static let rimMm = 60.0
    public static let hubHoleRadiusMm = 7.5
    public static let clampRingOuterMm = 16.5

    public static let trackPitchUm = 0.320
    public static let channelBitLengthNm = 74.5

    public static let bytesPerSector = 2048
    public static let dataFrameBytes = 2052
    public static let sectorsPerCluster = 32
    public static let payloadBytesPerCluster = 65_536

    public static let sectorsPerLayer = 12_219_392
    public static let clustersPerLayer = sectorsPerLayer / sectorsPerCluster
    public static let firstLayer0PSN = 0x0010_0000

    public static let recordingFramesPerRUB = 496
    public static let frameSyncChannelBits = 30
    public static let frameDataChannelBits = 1902
    public static let channelBitsPerFrame = 1932
    public static let runInChannelBits = 2760
    public static let runOutChannelBits = 1104
    public static let guard3ChannelBits = 540
    public static let channelBitsPerRUB = 962_136

    public static let framePayloadBits = 1240
    public static let dcControlBitsPerFrame = 28
    public static let dcFirstBlockBits = 25
    public static let dcBlockBits = 45

    public static let polycarbonateN = 1.60
    public static let coverLayerUm = 100.0
    public static let laserNm = 405.0

    public static let dvdTrackPitchUm = 0.74
    public static let dvdMinPeriodUm = 0.798

    public static let trackPitchMm = trackPitchUm / 1000
    public static let spiralBMm = trackPitchMm / (2 * Double.pi)
    public static let channelBitLengthMm = channelBitLengthNm * 1e-6
    public static let clusterTrackLengthMm = Double(channelBitsPerRUB) * channelBitLengthMm
    public static let sectorTrackLengthMm = clusterTrackLengthMm / Double(sectorsPerCluster)

    public static let geometry = BluRayTrackGeometry()
}

/// Wrap a value into [-period/2, period/2).
@inlinable
public func wrapCentered(_ value: Double, _ period: Double) -> Double {
    let half = period / 2
    var wrapped = (value + half).truncatingRemainder(dividingBy: period)
    if wrapped < 0 { wrapped += period }
    return wrapped - half
}

public struct TrackLocation: Sendable, Equatable {
    public var psn: Int
    public var sectorOffset: Int
    public var clusterIndex: Int
    public var arcMm: Double
    public var radiusMm: Double
    public var spiralAngleRad: Double
    public var thetaRad: Double
    public var circumferenceMm: Double
    public var revolution: Int
    public var interTrackSlipNm: Double
}

public struct NearestCluster: Sendable, Equatable {
    public var clusterIndex: Int
    public var sectorOffset: Int
    public var psn: Int
    public var trackRadiusMm: Double
    public var revolution: Int
    public var radialErrorUm: Double
}

/// Archimedean spiral r(θ) = r0 + bθ with exact arc length
/// F(r) = [r√(r²+b²) + b² asinh(r/b)] / (2b), inverted with Halley's method
/// (cubic convergence).
public struct BluRayTrackGeometry: Sendable {
    public let r0: Double
    public let b: Double
    public let pitchMm: Double
    public let clusterLengthMm: Double
    public let sectorLengthMm: Double
    private let f0: Double

    public init(innerRadiusMm: Double = BD.innerRadiusMm,
                trackPitchUm: Double = BD.trackPitchUm,
                channelBitLengthNm: Double = BD.channelBitLengthNm) {
        r0 = innerRadiusMm
        pitchMm = trackPitchUm / 1000
        b = pitchMm / (2 * .pi)
        let bitMm = channelBitLengthNm * 1e-6
        clusterLengthMm = Double(BD.channelBitsPerRUB) * bitMm
        sectorLengthMm = clusterLengthMm / Double(BD.sectorsPerCluster)
        f0 = Self.primitive(innerRadiusMm, b: pitchMm / (2 * .pi))
    }

    @inline(__always)
    private static func primitive(_ r: Double, b: Double) -> Double {
        (r * (r * r + b * b).squareRoot() + b * b * asinh(r / b)) / (2 * b)
    }

    /// Arc length (mm) from the data-zone start to radius r.
    public func arcLengthAtRadius(_ radiusMm: Double) -> Double {
        Self.primitive(radiusMm, b: b) - f0
    }

    /// Solve r for a given arc length with Halley iteration.
    public func radiusAtArc(_ arcMm: Double) -> (radiusMm: Double, iterations: Int) {
        var r = (r0 * r0 + (arcMm * pitchMm) / .pi).squareRoot()
        var iterations = 0
        while iterations < 8 {
            let f = Self.primitive(r, b: b) - f0 - arcMm
            let root = (r * r + b * b).squareRoot()
            let d1 = root / b
            let d2 = r / (b * root)
            let step = (2 * f * d1) / (2 * d1 * d1 - f * d2)
            r -= step
            iterations += 1
            if abs(step) < 1e-13 { break }
        }
        return (r, iterations)
    }

    public func locateArc(_ arcMm: Double, tangentialPeriodNm: Double = 6 * BD.channelBitLengthNm) -> TrackLocation {
        let radius = radiusAtArc(arcMm).radiusMm
        let spiral = (radius - r0) / b
        let twoPi = 2 * Double.pi
        var theta = spiral.truncatingRemainder(dividingBy: twoPi)
        if theta < 0 { theta += twoPi }
        let nextArc = arcLengthAtRadius(radius + pitchMm)
        let revolutionLengthNm = (nextArc - arcMm) * 1e6
        let sectorOffset = Int((arcMm / sectorLengthMm).rounded(.down))
        return TrackLocation(
            psn: BD.firstLayer0PSN + sectorOffset,
            sectorOffset: sectorOffset,
            clusterIndex: sectorOffset / BD.sectorsPerCluster,
            arcMm: arcMm,
            radiusMm: radius,
            spiralAngleRad: spiral,
            thetaRad: theta,
            circumferenceMm: twoPi * radius,
            revolution: Int((spiral / twoPi).rounded(.down)),
            interTrackSlipNm: wrapCentered(revolutionLengthNm, tangentialPeriodNm)
        )
    }

    public func locateSector(_ sectorOffset: Int) -> TrackLocation {
        locateArc(Double(sectorOffset) * sectorLengthMm)
    }

    public func locatePsn(_ psn: Int) -> TrackLocation {
        locateSector(psn - BD.firstLayer0PSN)
    }

    public func locateCluster(_ clusterIndex: Int) -> TrackLocation {
        locateSector(clusterIndex * BD.sectorsPerCluster)
    }

    /// Reverse lookup of an arbitrary disc point onto the nearest spiral turn.
    public func nearestCluster(radiusMm: Double, thetaRad: Double) -> NearestCluster {
        let twoPi = 2 * Double.pi
        var theta = thetaRad.truncatingRemainder(dividingBy: twoPi)
        if theta < 0 { theta += twoPi }
        let turns = max(0, Int(((radiusMm - r0) / pitchMm - theta / twoPi).rounded()))
        let trackRadius = r0 + pitchMm * (Double(turns) + theta / twoPi)
        let arc = arcLengthAtRadius(trackRadius)
        let sectorOffset = max(0, Int((arc / sectorLengthMm).rounded(.down)))
        return NearestCluster(
            clusterIndex: sectorOffset / BD.sectorsPerCluster,
            sectorOffset: sectorOffset,
            psn: BD.firstLayer0PSN + sectorOffset,
            trackRadiusMm: trackRadius,
            revolution: turns,
            radialErrorUm: (radiusMm - trackRadius) * 1000
        )
    }

    /// Radius reached after writing `clusters` clusters from the data-zone start.
    public func radiusAfterClusters(_ clusters: Int) -> Double {
        radiusAtArc(Double(clusters) * clusterLengthMm).radiusMm
    }

    /// Clusters required to fill the band from r0 to `radiusMm`.
    public func clustersToRadius(_ radiusMm: Double) -> Int {
        Int((arcLengthAtRadius(radiusMm) / clusterLengthMm).rounded(.up))
    }
}

// MARK: - Real-disc media presets

/// Measured data-zone radii of real single-layer BD-R stock (r0 = first
/// user-data PSN, r1 = end of layer 0).
public struct BluRayMediaPreset: RawRepresentable, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    public let rawValue: String
    public let label: String
    public let innerRadiusMm: Double
    public let outerRadiusMm: Double
    public let discFormat: DiscFormat
    public var id: String { rawValue }
    public var isDVD: Bool { discFormat == .dvdr47 }
    public var isCustom: Bool { rawValue.contains(",") }
    public var options: [Self] { isCustom ? Self.allCases + [self] : Self.allCases }

    private init(_ id: String, _ label: String, _ inner: Double, _ outer: Double, _ format: DiscFormat = .bdr25) {
        rawValue = id
        self.label = label
        innerRadiusMm = inner
        outerRadiusMm = outer
        discFormat = format
    }

    public static let verbatimHTL = Self("verbatimHTL", "Verbatim HTL", 23.987042157339335, 57.987960341783236)
    public static let cmcmagBA5 = Self("cmcmagBA5", "CMC Mag BA5", 23.986982, 57.987900)
    public static let standard = Self("standard", "Standard BD-R", 24, 58)
    public static let verbatimMKM = Self("verbatimMKM", "Verbatim MKM", 23.962489434873689, 57.932193309676293)
    // Reported for this batch only. The VERBAT IMe media ID alone cannot identify it.
    public static let verbatIMeBX6A031 = Self("verbatIMeBX6A031", "Verbatim IMe · MK-BX6A031 S-0824", 23.985465, 57.972866)
    public static let ritekHTL = Self("ritekHTL", "Ritek HTL", 23.988051132988176, 58.02240348485193)
    public static let dvdR47 = Self("dvdR47", "DVD-R / DVD+R (4.7 GB)", DVD.innerRadiusMm, DVD.outerRadiusMm, .dvdr47)
    public static let cdR700 = Self("cdR700", DiscFormat.cdr700.label, CD.innerRadiusMm, CD.outerRadiusMm, .cdr700)
    public static let allCases: [Self] = [.verbatimHTL, .cmcmagBA5, .standard, .verbatimMKM, .verbatIMeBX6A031, .ritekHTL, .dvdR47, .cdR700]

    /// The portable project and CLI both use the same single string.
    public init?(rawValue: String) {
        if let named = Self.allCases.first(where: { $0.rawValue == rawValue }) {
            self = named
            return
        }
        guard rawValue.utf8.count <= 25 else { return nil }
        let pair = rawValue.split(separator: ",", omittingEmptySubsequences: false)
        func radius(_ token: Substring) -> Double? {
            let parts = token.split(separator: ".", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count), parts[0].count == 2,
                  parts.count == 1 || (1...9).contains(parts[1].count),
                  parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
            return Double(token)
        }
        guard pair.count == 2, let r0 = radius(pair[0]), let r1 = radius(pair[1]),
              (23.9...24.1).contains(r0), (57.9...58.1).contains(r1) else { return nil }
        self.init(rawValue, "Custom BD-R · \(pair[0])–\(pair[1]) mm", r0, r1)
    }

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        guard let preset = Self(rawValue: try value.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "Invalid media stock or BD-R radii")
        }
        self = preset
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(rawValue)
    }

    public static func batchHint(mediaID: String) -> String? {
        guard normalizedMediaID(mediaID) == "VERBAT IME" else { return nil }
        return "No verified preset by media ID alone. Check the hub. Only choose Verbatim IMe in Media Stock if the full code is MK-BX6A031 S-0824."
    }

    /// Maps an optical BD-R Media ID string (from MMC READ DISC STRUCTURE / `drutil status`,
    /// e.g. `"CMCMAG BA5"`, `"VERBAT IMf"`, `"RITEK BR3"`) to its calibrated spiral stock preset.
    public static func matching(mediaID: String) -> BluRayMediaPreset? {
        switch normalizedMediaID(mediaID) {
        case "CMCMAG BA5": return .cmcmagBA5
        case "MKM 003": return .verbatimMKM
        case "VERBAT IMF": return .verbatimHTL
        case "RITEK BR3": return .ritekHTL
        default: return nil
        }
    }

    private static func normalizedMediaID(_ mediaID: String) -> String {
        var parts = mediaID.uppercased().split { $0.isWhitespace || "-_/".contains($0) }.map(String.init)
        if parts.starts(with: ["CMC", "MAG"]) { parts.replaceSubrange(0..<2, with: ["CMCMAG"]) }
        if parts.count == 3, parts[2].allSatisfy({ $0.isASCII && $0.isNumber }) { parts.removeLast() }
        return parts.joined(separator: " ")
    }
}

// MARK: - Exact clockwise spiral (§9.8) & Per-Spindle Calibration

/// Solved physical spiral parameters for a media preset plus per-spindle shear trim.
public struct SpiralCalibration: Sendable, Hashable {
    public var preset: BluRayMediaPreset
    /// Observed clockwise lean of outer shapes toward the rim (degrees; +20° = CW `/`, -20° = CCW `\`).
    public var shearTrimDeg: Double
    public var r0Mm: Double
    public var r1Mm: Double
    /// Compensating adjustment to `r1` relative to the nominal preset (µm; negative tightens the spiral).
    public var deltaR1Um: Double
    public var bMmPerRad: Double
    public var trackPitchUm: Double
}

/// Persists per-media-preset spiral straightness calibration across projects and launches.
public enum SpiralCalibrationStore {
    private static func key(for preset: BluRayMediaPreset) -> String {
        "org.holodisc.spiralShearTrimDeg.\(preset.rawValue)"
    }

    public static func shearTrimDeg(for preset: BluRayMediaPreset, defaults: UserDefaults = .standard) -> Double {
        let primary = key(for: preset)
        let v = defaults.double(forKey: primary)
        return v.isFinite ? min(60, max(-60, v)) : 0
    }

    public static func setShearTrimDeg(_ deg: Double, for preset: BluRayMediaPreset, defaults: UserDefaults = .standard) {
        let clamped = deg.isFinite ? min(60, max(-60, deg)) : 0
        defaults.set(clamped, forKey: key(for: preset))
    }
}

/// Archimedean data spiral fitted to a media preset: the spiral constant b
/// is solved so layer 0 (all clusters) exactly spans r0…r1. Angles are on
/// the data side (+Y at 12 o'clock, +X at 3 o'clock, counter-clockwise
/// positive); the disc spins so the track runs clockwise (θ decreases).
public struct BluRaySpiralGeometry: Sendable {
    public let r0: Double
    public let r1: Double
    public let b: Double
    public let trackLengthMm: Double
    public let channelBitLengthMm: Double
    public let innerPrimitive: Double
    public let shearTrimDeg: Double

    /// Reference calibration band `r ∈ [35, 45] mm` (center 40 mm, Δr = 10 mm).
    public static let calibrationInnerRadiusMm = 35.0
    public static let calibrationOuterRadiusMm = 45.0
    public static let calibrationRefRadiusMm = 40.0

    @inline(__always)
    static func primitive(_ r: Double, b: Double) -> Double {
        (r * (r * r + b * b).squareRoot() + b * b * asinh(r / b)) / (2 * b)
    }

    static func solveB(r0: Double, r1: Double, trackLengthMm: Double) -> Double {
        var lo = 1e-15, hi = 1e-1
        for _ in 0..<80 {
            let mid = 0.5 * (lo + hi)
            let arc = Self.primitive(r1, b: mid) - Self.primitive(r0, b: mid)
            // Arc length falls as b (pitch) grows.
            if arc > trackLengthMm { lo = mid } else { hi = mid }
        }
        return 0.5 * (lo + hi)
    }

    /// Solve the compensating `r1` adjustment for an observed clockwise lean `shearTrimDeg`
    /// measured across the reference band `r ∈ [35, 45] mm` (`rRef = 40 mm`, `Δr = 10 mm`).
    ///
    /// Positive `shearTrimDeg` (+20° = outer shapes leaning clockwise `/`) corresponds to
    /// `Δθ_obs = -(Δr / rRef) * tan(S)` and tightens `r1` (`Δr1 < 0`, e.g. `~-0.036 µm` at `+20°`)
    /// so encoded radial lines print straight on that spindle's physical stamper.
    public static func solvedCalibration(preset: BluRayMediaPreset, shearTrimDeg: Double) -> SpiralCalibration {
        let clampedShear = shearTrimDeg.isFinite ? min(60.0, max(-60.0, shearTrimDeg)) : 0.0
        let r0 = preset.innerRadiusMm
        let r1Nom = preset.outerRadiusMm
        let fmt = preset.discFormat
        let trackLengthMm = fmt.totalTrackLengthMm
        let bNom = solveB(r0: r0, r1: r1Nom, trackLengthMm: trackLengthMm)

        guard abs(clampedShear) >= 1e-12 else {
            return SpiralCalibration(
                preset: preset, shearTrimDeg: 0, r0Mm: r0, r1Mm: r1Nom, deltaR1Um: 0,
                bMmPerRad: bNom, trackPitchUm: bNom * 2 * .pi * 1000
            )
        }

        let innerPrimNom = primitive(r0, b: bNom)
        let arcLo = primitive(calibrationInnerRadiusMm, b: bNom) - innerPrimNom
        let arcHi = primitive(calibrationOuterRadiusMm, b: bNom) - innerPrimNom
        let bitLo = arcLo / fmt.channelBitLengthMm
        let bitHi = arcHi / fmt.channelBitLengthMm
        let nomGeom = BluRaySpiralGeometry(r0: r0, r1: r1Nom, format: fmt)
        let dThetaNom = nomGeom.point(atChannelBit: bitHi).thetaRad - nomGeom.point(atChannelBit: bitLo).thetaRad

        let deltaR = calibrationOuterRadiusMm - calibrationInnerRadiusMm
        let targetDriftRad = -(deltaR / calibrationRefRadiusMm) * tan(clampedShear * .pi / 180.0)

        func drift(forDeltaR1Mm dR1: Double) -> Double {
            let g = BluRaySpiralGeometry(r0: r0, r1: r1Nom + dR1, format: fmt)
            let dTheta = g.point(atChannelBit: bitHi).thetaRad - g.point(atChannelBit: bitLo).thetaRad
            return dTheta - dThetaNom
        }

        // drift(dR1) is strictly increasing in dR1 (tighter r1 -> negative CW drift).
        // Bracket generously (±2.0 µm covers far beyond ±60°) and refine with bisection + secant.
        var lo = -0.002
        var hi = 0.002
        while drift(forDeltaR1Mm: lo) > targetDriftRad { lo *= 2.0 }
        while drift(forDeltaR1Mm: hi) < targetDriftRad { hi *= 2.0 }

        var bestDeltaMm = 0.0
        for _ in 0..<28 {
            let mid = 0.5 * (lo + hi)
            let val = drift(forDeltaR1Mm: mid)
            bestDeltaMm = mid
            if abs(val - targetDriftRad) < 1e-12 { break }
            if val < targetDriftRad { lo = mid } else { hi = mid }
        }

        let r1Adj = r1Nom + bestDeltaMm
        let bAdj = solveB(r0: r0, r1: r1Adj, trackLengthMm: trackLengthMm)
        return SpiralCalibration(
            preset: preset,
            shearTrimDeg: clampedShear,
            r0Mm: r0,
            r1Mm: r1Adj,
            deltaR1Um: bestDeltaMm * 1000.0,
            bMmPerRad: bAdj,
            trackPitchUm: bAdj * 2 * .pi * 1000.0
        )
    }

    private init(r0: Double, r1: Double, b: Double, shearTrimDeg: Double, format: DiscFormat = .bdr25) {
        self.r0 = r0
        self.r1 = r1
        self.b = b
        self.trackLengthMm = format.totalTrackLengthMm
        self.channelBitLengthMm = format.channelBitLengthMm
        self.innerPrimitive = Self.primitive(r0, b: b)
        self.shearTrimDeg = shearTrimDeg
    }

    public init(r0: Double, r1: Double, shearTrimDeg: Double = 0, format: DiscFormat = .bdr25) {
        let trackLen = format.totalTrackLengthMm
        let solvedB = Self.solveB(r0: r0, r1: r1, trackLengthMm: trackLen)
        self.init(r0: r0, r1: r1, b: solvedB, shearTrimDeg: shearTrimDeg, format: format)
    }

    public init(preset: BluRayMediaPreset = .verbatimHTL, shearTrimDeg: Double = 0) {
        let fmt = preset.discFormat
        if abs(shearTrimDeg) < 1e-12 {
            self.init(r0: preset.innerRadiusMm, r1: preset.outerRadiusMm, shearTrimDeg: 0, format: fmt)
        } else {
            let cal = Self.solvedCalibration(preset: preset, shearTrimDeg: shearTrimDeg)
            self.init(r0: cal.r0Mm, r1: cal.r1Mm, b: cal.bMmPerRad, shearTrimDeg: cal.shearTrimDeg, format: fmt)
        }
    }

    /// Track pitch implied by the solved spiral (µm).
    public var trackPitchUm: Double { b * 2 * .pi * 1000 }

    /// Physical radius / clockwise data-side angle of a channel bit counted
    /// from the start of the data zone.
    public func point(atChannelBit channelBit: Double) -> (radiusMm: Double, thetaRad: Double) {
        let arcMm = channelBit * channelBitLengthMm
        var r = (r0 * r0 + 2 * b * arcMm).squareRoot()
        for _ in 0..<3 {
            let f = Self.primitive(r, b: b) - innerPrimitive - arcMm
            let d = (r * r + b * b).squareRoot() / b
            r -= f / d
        }
        r = min(r1, max(r0, r))
        return (r, -(r - r0) / b)
    }
}

// MARK: - LDC interleaving (payload → recording frame)

/// Exact ISO/IEC 30190 placement of the 65,536 user bytes of a cluster in
/// its 432 data-bearing recording frames: data frames (2052 B incl. EDC)
/// fill the 304 × 216 LDC block column-wise, each column pair is split
/// across two recording frames with a 3-byte-per-row cyclic shift, BIS
/// columns sit after every 38 LDC columns and DC-control bits follow the
/// first 25 and every further 45 data bits.
public enum BluRayPayloadLayout {
    public static let recordingFrames = 432
    public static let ldcColumnsPerFrame = 152

    /// Recording frame / LDC column (0..<152) of a user byte.
    @inline(__always)
    public static func ldcPosition(sector s: Int, byte b: Int) -> (frame: Int, ldcCol: Int) {
        let serial = s * BD.dataFrameBytes + b
        let col = serial / 216
        let row = serial % 216
        let frame = 2 * row + (col & 1)
        let ldcCol = (col / 2 + 152 - (row * 3) % 152) % 152
        return (frame, ldcCol)
    }

    /// Channel-bit offset of the byte's midpoint inside its recording frame
    /// (after the 30-bit frame sync).
    @inline(__always)
    public static func bitInFrame(ldcCol: Int) -> Double {
        let eccCol = ldcCol + ldcCol / 38
        let midpoint = eccCol * 8 + 4
        let dc = midpoint < 25 ? 0 : 1 + (midpoint - 25) / 45
        return Double(midpoint + dc) * 1.5
    }

    /// Channel-bit offset (from the RUB start) of each frame's data field.
    public static let frameBaseChannelBits: [Double] = (0..<recordingFrames).map {
        Double(BD.runInChannelBits) + Double($0) * Double(BD.channelBitsPerFrame) + Double(BD.frameSyncChannelBits)
    }

    /// Recording frame of each payload byte (index s·2048 + b).
    public static let frameOfPayload: [UInt16] = table.frame

    /// Channel-bit offset (from the RUB start) of each payload byte's midpoint.
    public static let channelBitOffsets: [Double] = table.offset

    /// LDC frame / column of each payload byte.
    public static let ldcFrameAndCol: [(frame: Int, ldcCol: Int)] = (0..<BD.payloadBytesPerCluster).map {
        ldcPosition(sector: $0 >> 11, byte: $0 & 2047)
    }

    /// Payload indices per recording frame, ascending along the track.
    public static let framePayloads: [[(payloadIndex: Int, bitInFrame: Double)]] = {
        var frames = [[(payloadIndex: Int, bitInFrame: Double)]](repeating: [], count: recordingFrames)
        for i in 0..<BD.payloadBytesPerCluster {
            let p = ldcPosition(sector: i >> 11, byte: i & 2047)
            frames[p.frame].append((i, bitInFrame(ldcCol: p.ldcCol)))
        }
        for f in frames.indices { frames[f].sort { $0.bitInFrame < $1.bitInFrame } }
        return frames
    }()

    /// All payload indices in physical recording order.
    public static let physicalOrder: [Int] = (0..<BD.payloadBytesPerCluster).sorted {
        channelBitOffsets[$0] < channelBitOffsets[$1]
    }

    private static let table: (frame: [UInt16], offset: [Double]) = {
        var frame = [UInt16](repeating: 0, count: BD.payloadBytesPerCluster)
        var offset = [Double](repeating: 0, count: BD.payloadBytesPerCluster)
        for i in 0..<BD.payloadBytesPerCluster {
            let p = ldcPosition(sector: i >> 11, byte: i & 2047)
            frame[i] = UInt16(p.frame)
            offset[i] = 2760.0 + Double(p.frame) * 1932.0 + 30.0 + bitInFrame(ldcCol: p.ldcCol)
        }
        return (frame, offset)
    }()
}
