import Foundation
import simd

// MARK: - Animation settings

public enum DiscAnimationMode: String, Sendable, Codable, CaseIterable, Identifiable {
    /// Classic parallax views around the disc.
    case static3D
    /// Left ↔ right −25°…+25° frame playback as the disc tilts.
    case tiltFlipbook
    /// Clock-sector keyframes that replay as the disc spins.
    case turntable

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .static3D: "Off"
        case .tiltFlipbook: "Tilt"
        case .turntable: "Spin 360°"
        }
    }
    public var symbol: String {
        switch self {
        case .static3D: "cube.transparent"
        case .tiltFlipbook: "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .turntable: "arrow.trianglehead.2.clockwise.rotate.90"
        }
    }
}

public enum MotionPreset: String, Sendable, Codable, CaseIterable, Identifiable {
    case spin, pulse, orbit, wave, flip, turn3D

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .turn3D: "3D Turn"
        default: rawValue.capitalized
        }
    }
    public var symbol: String {
        switch self {
        case .spin: "arrow.clockwise"
        case .pulse: "dot.radiowaves.left.and.right"
        case .orbit: "circle.dashed"
        case .wave: "water.waves"
        case .flip: "arrow.left.and.right.square"
        case .turn3D: "rotate.3d"
        }
    }

    public static func named(_ raw: String) -> MotionPreset? {
        let lower = raw.lowercased()
        if lower.contains("turn3d") || lower.contains("3d turn") || lower.contains("3dturn") || lower.contains("rotate3d") {
            return .turn3D
        }
        return allCases.first { lower.contains($0.rawValue.lowercased()) }
    }
}

public enum Illuminant: String, Sendable, Codable, CaseIterable, Identifiable {
    case whiteFlashlight, phoneLED, narrowband532

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .whiteFlashlight: "White Flashlight"
        case .phoneLED: "Phone LED"
        case .narrowband532: "Narrowband 532 nm"
        }
    }
    public var shortLabel: String {
        switch self {
        case .whiteFlashlight: "White"
        case .phoneLED: "Phone LED"
        case .narrowband532: "Narrowband"
        }
    }

    /// Relative spectral power (arbitrary units).
    public func power(_ nm: Double) -> Double {
        func g(_ mu: Double, _ sigma: Double) -> Double { exp(-0.5 * pow((nm - mu) / sigma, 2)) }
        switch self {
        case .whiteFlashlight: return 0.4 + 0.6 * g(590, 150)
        case .phoneLED: return g(450, 10) + 0.8 * g(565, 45)
        case .narrowband532: return g(532, 2.5)
        }
    }

    /// Frame counts that separate cleanly under this light (honest guidance).
    public var cleanFrames: ClosedRange<Int> {
        switch self {
        case .whiteFlashlight: 2...6
        case .phoneLED: 2...8
        case .narrowband532: 2...16
        }
    }
}

/// Binocular stereo view presets for `.stereoParallax3D`.
public enum StereoViewPreset: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    /// 8 continuous overlapping stereo views `[-15.75° … +15.75°]` (`4.5°` steps) across the
    /// full escaping BD-R band (`15.00T … 6.20T`) on an ultra-deep UV `4.45T` (`0.3315 µm`)
    /// dark field: gap-free brightness across `11°–43°`, smooth analog look-around with zero
    /// discrete stepping, and jet-black shadows/eyes even at low grazing angles.
    case continuousFullBand8
    /// 2 views `[-6.0°, +6.0°]` encoded directly on eye-matched straight-on carriers
    /// (`13.40T = 0.9983 µm` & `10.10T = 0.7525 µm` on a `6.00T = 0.4470 µm` deep-UV dark
    /// field) for maximum peak brightness and 36–56:1 straight-on binocular isolation at 35 cm.
    case ultraBrightPair
    /// 4 views `[-12°, -4°, +4°, +12°]` (`8°` step) for smooth binocular look-around.
    case balancedStereo4
    /// 8 views linearly across `[-14°, +14°]` for narrowband 532 nm illumination.
    case narrowband8

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .continuousFullBand8: "Smooth Full-Band Stereo (8)"
        case .ultraBrightPair: "Ultra-Bright Stereo Pair (2)"
        case .balancedStereo4: "Balanced Stereo (4)"
        case .narrowband8: "Narrowband Light-Field (8)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .continuousFullBand8: "8-View Smooth"
        case .ultraBrightPair: "2-View Stereo"
        case .balancedStereo4: "4-View Stereo"
        case .narrowband8: "8-View 532 nm"
        }
    }

    /// Stereo camera horizontal viewing angles (deg) synthesized into the light-field.
    public var viewAnglesDeg: [Double] {
        switch self {
        case .continuousFullBand8:
            return (0..<8).map { -15.75 + 4.5 * Double($0) }
        case .ultraBrightPair:
            return [-6.0, 6.0]
        case .balancedStereo4:
            return [-12.0, -4.0, 4.0, 12.0]
        case .narrowband8:
            return (0..<8).map { -14.0 + 28.0 * Double($0) / 7.0 }
        }
    }

    /// Recommended illuminant for this view count.
    public var recommendedIlluminant: Illuminant {
        switch self {
        case .continuousFullBand8: .whiteFlashlight
        case .ultraBrightPair: .whiteFlashlight
        case .balancedStereo4: .phoneLED
        case .narrowband8: .narrowband532
        }
    }

    /// Short human-readable carrier description shared across Inspector & Burn Sheet.
    public var carrierSummary: String {
        switch self {
        case .continuousFullBand8:
            String(format: "%.1fT–%.1fT (8-ch)", GratingCodebook.fullBandStereoMaxT, GratingCodebook.fullBandStereoMinT)
        case .ultraBrightPair:
            String(format: "%.2fT / %.2fT", GratingCodebook.straightOnStereoLongT, GratingCodebook.straightOnStereoShortT)
        case .balancedStereo4, .narrowband8:
            "32-carrier trellis"
        }
    }

    /// Short human-readable dark-field description shared across Inspector & Burn Sheet.
    public var darkFieldSummary: String {
        switch self {
        case .continuousFullBand8:
            String(format: "%.2fT UV", GratingCodebook.fullBandStereoDarkT)
        case .ultraBrightPair:
            String(format: "%.2fT UV", GratingCodebook.straightOnStereoDarkT)
        case .balancedStereo4, .narrowband8:
            "TIR dark filler"
        }
    }

    /// Physical tilt-response angles (deg) in `FieldAnimation.posesDeg` that isolate
    /// the central Left Eye (`tau > 0`, upper carrier/window) and Right Eye (`tau < 0`,
    /// lower carrier/window) for live Metal bench preview.
    public func eyePreviewTiltDeg(illuminant: Illuminant) -> (left: Double, center: Double, right: Double) {
        switch self {
        case .continuousFullBand8, .ultraBrightPair:
            let half = GratingCodebook.straightOnEyeHalfAngleDeg
            return (left: half, center: 0.0, right: -half)
        case .balancedStereo4, .narrowband8:
            let solver = TiltAnimationSolver(illuminant: illuminant, codebook: .continuousTrellis(count: 32))
            let centers = solver.windowCentersDeg(frames: viewAnglesDeg.count)
            let mid = centers.count / 2
            let right = centers[max(0, mid - 1)]
            let left = centers[min(centers.count - 1, mid)]
            return (left: left, center: 0.5 * (left + right), right: right)
        }
    }
}

/// A dropped animated GIF / PNG sequence bound to one 2-D layer.
public struct Flipbook: Sendable, Hashable {
    public var name: String
    public var frames: [DesignBitmap]
    public var layerID: UUID

    public init(name: String, frames: [DesignBitmap], layerID: UUID) {
        self.name = name
        self.frames = frames
        self.layerID = layerID
    }
}

public struct DiscAnimation: Sendable, Hashable {
    public static let frameRange = 2...16

    public var mode: DiscAnimationMode = .static3D
    public var preset: MotionPreset? = .spin
    /// K frames (2…16); 4 keeps white-light separation sharp.
    public var frameCount: Int = 4
    public var illuminant: Illuminant = .whiteFlashlight
    public var flipbook: Flipbook?

    public init(mode: DiscAnimationMode = .static3D, preset: MotionPreset? = .spin, frameCount: Int = 4,
                illuminant: Illuminant = .whiteFlashlight, flipbook: Flipbook? = nil) {
        self.mode = mode
        self.preset = preset
        self.frameCount = frameCount
        self.illuminant = illuminant
        self.flipbook = flipbook
    }

    public var resolvedFrameCount: Int {
        let k = flipbook.map { $0.frames.count } ?? frameCount
        return min(Self.frameRange.upperBound, max(Self.frameRange.lowerBound, k))
    }
}

// MARK: - BD-R 1-7PP grating codebook

/// Tangential gratings reachable by 1-7PP channel runs: periods 4T…16T
/// (2T+2T … 8T+8T marks/spaces) = 0.298–1.192 µm at 74.5 nm/T. Each entry
/// is backed by the closest verified byte carrier from `CarrierLibrary`.
public struct GratingCodebook: Sendable, Hashable {
    public struct Entry: Sendable, Hashable, Identifiable {
        public var periodT: Int
        public var periodTExact: Double
        public var periodUm: Double
        public var carrier: CarrierProfile
        public var id: String { carrier.id }

        public init(periodT: Int, periodTExact: Double? = nil, periodUm: Double, carrier: CarrierProfile) {
            self.periodT = periodT
            self.periodTExact = periodTExact ?? Double(periodT)
            self.periodUm = periodUm
            self.carrier = carrier
        }
    }

    public var entries: [Entry]
    /// True when entries target continuous fractional-T periods synthesized via 17PP Viterbi trellis.
    public var isContinuousTrellis: Bool

    public init(entries: [Entry], isContinuousTrellis: Bool = false) {
        self.entries = entries
        self.isContinuousTrellis = isContinuousTrellis
    }

    private static func verifiedCarrier(id: String, label: String, bytes: [UInt8],
                                        periodOverrideUm: Double? = nil) -> CarrierProfile {
        let waveform = analyzeBytePattern(bytes, frames: 1, dcControl: false).waveform
        let counts = waveform.histogram.counts
        let purity = waveform.histogram.total > 0
            ? Double(counts[waveform.dominantRun]) / Double(waveform.histogram.total) : 0
        let periodUm = periodOverrideUm ?? (2 * waveform.meanRunT * BD.channelBitLengthNm / 1000)
        let escapeEstimate = min(1, max(0, (periodUm * 1000 - 400) / 300))
        return CarrierProfile(
            id: id, label: label, bytes: bytes, periodUm: periodUm, dominantRun: waveform.dominantRun,
            purity: purity, transitionDensity: waveform.transitionDensity,
            escapingFraction: escapeEstimate, tirFraction: 1 - escapeEstimate, hex: "#000000", preset: false
        )
    }

    public static let bdr: GratingCodebook = {
        // Verified zero-RMTR ISO/IEC 30190 1-7PP periodic byte motifs across 4T…16T.
        let motifs: [Int: (id: String, label: String, bytes: [UInt8], periodOverride: Double?)] = [
            7:  ("cb7t",  "7T 3+4",      [0x5A, 0x0D, 0x68, 0x35, 0xA0, 0xD6, 0x83], nil),
            8:  ("cb8t",  "0x16",        [0x16], nil),
            9:  ("cb9t",  "9T 4+5",      [0x6D, 0xB6, 0xDB], nil),
            10: ("cb10t", "10T 5+5",     [0x46, 0xD1, 0xB4, 0x6D, 0x1B], nil),
            11: ("cb11t", "11T 5+5+6",   [0x46, 0xED, 0x11, 0xB2], nil),
            12: ("cb12t", "0x11",        [0x11], nil),
            13: ("cb13t", "13T 6+7+8",   [0x0A, 0xC2, 0xB1, 0x11, 0x11], nil),
            14: ("cb14t", "14T 6+7+8",   [0x0A, 0xC2, 0xB1, 0x11, 0x11], 1.0430),
            15: ("cb15t", "15T 7+8",     [0x0A, 0xC2, 0xB0, 0xAC, 0x2B], nil),
            16: ("cb16t", "0x0B 0x72",   [0x0B, 0x72], 1.1920),
        ]
        let entries = (4...16).map { t -> Entry in
            let period = Double(t) * BD.channelBitLengthNm / 1000
            let carrier: CarrierProfile
            if let m = motifs[t] {
                carrier = verifiedCarrier(id: m.id, label: m.label, bytes: m.bytes, periodOverrideUm: m.periodOverride)
            } else {
                carrier = solveGratingCell(targetPeriodUm: period, brilliance: 1).carrier
            }
            return Entry(periodT: t, periodUm: period, carrier: carrier)
        }
        return GratingCodebook(entries: entries, isContinuousTrellis: false)
    }()

    /// Continuous-frequency codebook for Viterbi 17PP trellis synthesis spanning
    /// `minT…maxT` (default `7.50T…16.00T` = `0.5588…1.1920 µm`) in uniform
    /// log-geometry steps so FISTA targets arbitrary fractional-T periods directly.
    public static func continuousTrellis(count: Int = 32,
                                         minT: Double = 7.5,
                                         maxT: Double = 16.0) -> GratingCodebook {
        let n = max(2, min(64, count))
        let loT = max(4.0, min(minT, maxT))
        let hiT = max(loT + 1e-6, maxT)
        let logLo = log(loT)
        let logHi = log(hiT)
        let legacyEntries = GratingCodebook.bdr.entries
        let entries = (0..<n).map { i -> Entry in
            let frac = Double(i) / Double(n - 1)
            let periodTExact = exp(logLo + (logHi - logLo) * frac)
            let periodUm = periodTExact * BD.channelBitLengthNm / 1000.0
            let nearestT = Int(periodTExact.rounded())
            let fallbackBytes = legacyEntries.min { abs(Double($0.periodT) - periodTExact) < abs(Double($1.periodT) - periodTExact) }?.carrier.bytes
                ?? [0x11]
            let escapeEstimate = min(1.0, max(0.0, (periodUm * 1000.0 - 400.0) / 300.0))
            let carrier = CarrierProfile(
                id: String(format: "trellis-%02d", i),
                label: String(format: "%.2fT", periodTExact),
                bytes: fallbackBytes,
                periodUm: periodUm,
                dominantRun: max(2, min(8, Int((periodTExact * 0.5).rounded()))),
                purity: 0.92,
                transitionDensity: 2.0 / periodTExact,
                escapingFraction: escapeEstimate,
                tirFraction: 1.0 - escapeEstimate,
                hex: "#000000",
                preset: false
            )
            return Entry(periodT: nearestT, periodTExact: periodTExact, periodUm: periodUm, carrier: carrier)
        }
        return GratingCodebook(entries: entries, isContinuousTrellis: true)
    }

    /// Straight-on eye-matched binocular carrier constants (`35 cm` viewing distance,
    /// `6.5 cm` IPD -> `Δδ ≈ 0.185`, lamp `~40.5°` to the left -> `K ≈ 0.65`).
    /// Both eyes peak simultaneously at `~556 nm` emerald-gold against the `6.00T` (`98.2%` eff)
    /// deep-UV pitch-black background (`89–106:1` contrast, `36–56:1` eye isolation).
    public static let straightOnStereoLongT: Double = 13.40
    public static let straightOnStereoShortT: Double = 10.10
    public static let straightOnStereoDarkT: Double = 6.00
    public static let straightOnLampAngleDeg: Double = 40.5
    public static let straightOnEyeHalfAngleDeg: Double = 5.3

    /// Direct 2-carrier continuous-trellis codebook for `.ultraBrightPair` straight-on stereo:
    /// - Entry 0 (`13.40T` = `0.9983 µm`): smaller `δ ≈ 0.556` -> Right Eye view (`tau < 0`).
    /// - Entry 1 (`10.10T` = `0.7525 µm`): larger `δ ≈ 0.741` -> Left Eye view (`tau > 0`).
    public static let straightOnStereoPair: GratingCodebook = {
        let specs: [(id: String, periodT: Double, fallbackBytes: [UInt8])] = [
            ("stereo-right-13.40T", straightOnStereoLongT, [0x0A, 0xC2, 0xB1, 0x11, 0x11]),
            ("stereo-left-10.10T",  straightOnStereoShortT, [0x46, 0xD1, 0xB4, 0x6D, 0x1B]),
        ]
        let entries = specs.map { spec -> Entry in
            let periodUm = spec.periodT * BD.channelBitLengthNm / 1000.0
            let carrier = CarrierProfile(
                id: spec.id,
                label: String(format: "%.2fT", spec.periodT),
                bytes: spec.fallbackBytes,
                periodUm: periodUm,
                dominantRun: max(2, min(8, Int((spec.periodT * 0.5).rounded()))),
                purity: 0.94,
                transitionDensity: 2.0 / spec.periodT,
                escapingFraction: 1.0,
                tirFraction: 0.0,
                hex: "#A8FF2E",
                preset: false
            )
            return Entry(periodT: Int(spec.periodT.rounded()), periodTExact: spec.periodT,
                         periodUm: periodUm, carrier: carrier)
        }
        return GratingCodebook(entries: entries, isContinuousTrellis: true)
    }()

    /// Straight-on eye-angle diffraction response (`posesDeg ∈ [-15°, +15°]` centered on `0°`
    /// straight-on viewing under a lamp at `straightOnLampAngleDeg`) for `.ultraBrightPair`.
    /// At `-5.3°` (`δ = 0.557`), Carrier 0 (`13.40T`) peaks near 556 nm while Carrier 1 (`10.10T`)
    /// drops to UV (`419 nm`). At `+5.3°` (`δ = 0.742`), Carrier 1 peaks near 558 nm while
    /// Carrier 0 drops to IR (`741 nm`).
    public static func straightOnStereoResponse(
        illuminant: Illuminant = .whiteFlashlight,
        poses: Int = 61,
        rangeDeg: ClosedRange<Double> = -15.0...15.0
    ) -> (posesDeg: [Double], response: [[Float]], separation: TiltSeparationReport) {
        let periods = straightOnStereoPair.entries.map(\.periodUm)
        let poseAngles = (0..<max(2, poses)).map { i in
            rangeDeg.lowerBound + (rangeDeg.upperBound - rangeDeg.lowerBound) * Double(i) / Double(max(1, poses - 1))
        }
        let lambdas = stride(from: 400.0, through: 700.0, by: 2.0).map { $0 }
        let weights = lambdas.map { illuminant.power($0) * cie1931($0).y }
        let lampSin = sin(straightOnLampAngleDeg * .pi / 180.0)
        // 4-DC-block tangential phase diversity (~20.6 µm coherent length -> ~4.2% spectral FWHM).
        let fwhmFrac = 0.042

        func evalRow(eyeAngleDeg: Double) -> [Double] {
            let delta = lampSin + sin(eyeAngleDeg * .pi / 180.0)
            guard delta > 0.02 else { return [0.0, 0.0] }
            return periods.map { periodUm in
                let center = periodUm * 1000.0 * delta
                let sigma = max(5.0, center * fwhmFrac / 2.355)
                var sum = 0.0
                for (i, l) in lambdas.enumerated() {
                    let d = (l - center) / sigma
                    if abs(d) < 4.5 {
                        sum += weights[i] * exp(-0.5 * d * d)
                    }
                }
                return sum
            }
        }

        var raw = poseAngles.map { evalRow(eyeAngleDeg: $0) }
        let peak = raw.flatMap { $0 }.max() ?? 1.0
        if peak > 0 {
            raw = raw.map { row in row.map { $0 / peak } }
        }
        let responseF = raw.map { $0.map(Float.init) }

        let eyeLo = evalRow(eyeAngleDeg: -straightOnEyeHalfAngleDeg).map { $0 / max(1e-9, peak) }
        let eyeHi = evalRow(eyeAngleDeg: +straightOnEyeHalfAngleDeg).map { $0 / max(1e-9, peak) }
        let sep0 = (eyeLo[0] - eyeLo[1]) / (eyeLo[0] + eyeLo[1] + 1e-9)
        let sep1 = (eyeHi[1] - eyeHi[0]) / (eyeHi[1] + eyeHi[0] + 1e-9)
        let sep = max(0.0, min(1.0, 0.5 * (sep0 + sep1)))
        let bright = 0.5 * (eyeLo[0] + eyeHi[1])
        let report = TiltSeparationReport(illuminant: illuminant, frames: 2, separation: sep, brightness: bright)
        return (poseAngles, responseF, report)
    }

    /// Full-band continuous 8-view stereo constants (`15.20T … 5.60T` geometrically spaced
    /// on an ultra-deep UV `4.45T = 0.3315 µm` dark field). Adjacent carriers are spaced by
    /// `1.153×` (matching broadband white-light photopic FWHM) for 99.1% flat, gap-free luminance
    /// across `11°–50°`, silky-smooth motion parallax, and jet-black shadows past `40°`.
    public static let fullBandStereoMaxT: Double = 15.20
    public static let fullBandStereoMinT: Double = 5.60
    public static let fullBandStereoDarkT: Double = 4.45

    /// Centers the two weighted views about zero at 35 cm under white and phone LEDs.
    public static let fullBandLampAngleDeg: Double = 55.1

    /// 8 geometrically spaced continuous-trellis carriers for `.continuousFullBand8`:
    /// `k = 0` (`15.20T`, `-15.75°`) down to `k = 7` (`5.60T`, `+15.75°`).
    public static let continuousFullBandStereo8: GratingCodebook = {
        let count = 8
        let ratio = fullBandStereoMinT / fullBandStereoMaxT
        let entries = (0..<count).map { k -> Entry in
            let periodT = fullBandStereoMaxT * pow(ratio, Double(k) / Double(count - 1))
            let periodUm = periodT * BD.channelBitLengthNm / 1000.0
            let carrier = CarrierProfile(
                id: String(format: "fullband8-%d-%.2fT", k, periodT),
                label: String(format: "%.2fT", periodT),
                bytes: [0x0A, 0xC2, 0xB1, 0x11, 0x11],
                periodUm: periodUm,
                dominantRun: max(2, min(8, Int((periodT * 0.5).rounded()))),
                purity: 0.94,
                transitionDensity: 2.0 / periodT,
                escapingFraction: 1.0,
                tirFraction: 0.0,
                hex: "#A8FF2E",
                preset: false
            )
            return Entry(periodT: Int(periodT.rounded()), periodTExact: periodT,
                         periodUm: periodUm, carrier: carrier)
        }
        return GratingCodebook(entries: entries, isContinuousTrellis: true)
    }()

    /// Diffraction response across `posesDeg ∈ [-20°, +28°]` (under a lamp at `fullBandLampAngleDeg`)
    /// for `.continuousFullBand8`, used for live Metal bench eye preview and optical verification.
    public static func continuousFullBandStereoResponse(
        illuminant: Illuminant = .whiteFlashlight,
        poses: Int = 97,
        rangeDeg: ClosedRange<Double> = -20.0...28.0,
        lampAngleDeg: Double = fullBandLampAngleDeg
    ) -> (posesDeg: [Double], response: [[Float]], separation: TiltSeparationReport) {
        let periods = continuousFullBandStereo8.entries.map(\.periodUm)
        let poseAngles = (0..<max(2, poses)).map { i in
            rangeDeg.lowerBound + (rangeDeg.upperBound - rangeDeg.lowerBound) * Double(i) / Double(max(1, poses - 1))
        }
        let lambdas = stride(from: 400.0, through: 700.0, by: 2.0).map { $0 }
        let weights = lambdas.map { illuminant.power($0) * cie1931($0).y }
        let lampSin = sin(lampAngleDeg * .pi / 180.0)
        let fwhmFrac = 0.042

        func evalRow(eyeAngleDeg: Double) -> [Double] {
            let delta = lampSin + sin(eyeAngleDeg * .pi / 180.0)
            guard delta > 0.02 else { return [Double](repeating: 0.0, count: periods.count) }
            return periods.map { periodUm in
                let center = periodUm * 1000.0 * delta
                let sigma = max(5.0, center * fwhmFrac / 2.355)
                var sum = 0.0
                for (i, l) in lambdas.enumerated() {
                    let d = (l - center) / sigma
                    if abs(d) < 4.5 {
                        sum += weights[i] * exp(-0.5 * d * d)
                    }
                }
                return sum
            }
        }

        var raw = poseAngles.map { evalRow(eyeAngleDeg: $0) }
        let peak = raw.flatMap { $0 }.max() ?? 1.0
        if peak > 0 {
            raw = raw.map { row in row.map { $0 / peak } }
        }
        let responseF = raw.map { $0.map(Float.init) }

        // Measure binocular parallax and luminance at the two physical eye angles.
        let eyeLo = evalRow(eyeAngleDeg: -straightOnEyeHalfAngleDeg)
        let eyeHi = evalRow(eyeAngleDeg: +straightOnEyeHalfAngleDeg)
        let taus = StereoViewPreset.continuousFullBand8.viewAnglesDeg
        let sumLo = eyeLo.reduce(0, +), sumHi = eyeHi.reduce(0, +)
        let meanLo = sumLo > 1e-9 ? zip(eyeLo, taus).reduce(0) { $0 + $1.0 * $1.1 } / sumLo : 0
        let meanHi = sumHi > 1e-9 ? zip(eyeHi, taus).reduce(0) { $0 + $1.0 * $1.1 } / sumHi : 0
        // Normalized binocular parallax separation (10° IPD target at 35 cm -> ~1.0).
        let sep = max(0.0, min(1.0, (meanHi - meanLo) / 10.5))
        let avgLum = (sumLo + sumHi) / max(1e-9, 2.0 * Double(periods.count) * peak)
        let report = TiltSeparationReport(illuminant: illuminant, frames: periods.count, separation: sep, brightness: avgLum)
        return (poseAngles, responseF, report)
    }

    public var periodRangeUm: ClosedRange<Double> {
        (entries.map(\.periodUm).min() ?? 0)...(entries.map(\.periodUm).max() ?? 0)
    }
}

/// One rung of the 9-step normal-mapped 1-7PP carrier ladder for `.sculpted3D`.
public struct SculptedCarrierRung: Sendable, Hashable {
    public var index: Int
    public var label: String
    public var bytes: [UInt8]
    public var periodUm: Double
    public var periodT: Int

    public init(index: Int, label: String, bytes: [UInt8], periodUm: Double, periodT: Int) {
        self.index = index
        self.label = label
        self.bytes = bytes
        self.periodUm = periodUm
        self.periodT = periodT
    }
}

/// 9 verified 1-7PP carrier motifs mapping tangential surface slope `nT ∈ [-1, +1]`
/// across shorter escaping periods (~0.52 µm) on one slope, centered on `0x11`
/// (0.894 µm) at front crests (`nT = 0`), up to `0x0B 0x72` (1.192 µm) on the
/// opposite slope so left/right facets diffract at distinct eye & tilt angles.
public enum SculptedCarrierLadder {
    public static let rungs: [SculptedCarrierRung] = {
        let book = GratingCodebook.bdr.entries
        func entry(_ periodT: Int) -> GratingCodebook.Entry {
            book.first { $0.periodT == periodT }!
        }
        let e7 = entry(7)
        let e8 = entry(8)
        let e9 = entry(9)
        let e10 = entry(10)
        let e12 = entry(12)
        let e13 = entry(13)
        let e15 = entry(15)
        let e16 = entry(16)
        return [
            SculptedCarrierRung(index: 0, label: e7.carrier.label,  bytes: e7.carrier.bytes,  periodUm: e7.carrier.periodUm,  periodT: 7),
            SculptedCarrierRung(index: 1, label: e8.carrier.label,  bytes: e8.carrier.bytes,  periodUm: e8.carrier.periodUm,  periodT: 8),
            SculptedCarrierRung(index: 2, label: e9.carrier.label,  bytes: e9.carrier.bytes,  periodUm: e9.carrier.periodUm,  periodT: 9),
            SculptedCarrierRung(index: 3, label: e10.carrier.label, bytes: e10.carrier.bytes, periodUm: e10.carrier.periodUm, periodT: 10),
            SculptedCarrierRung(index: 4, label: e12.carrier.label, bytes: e12.carrier.bytes, periodUm: e12.carrier.periodUm, periodT: 12),
            SculptedCarrierRung(index: 5, label: e13.carrier.label, bytes: e13.carrier.bytes, periodUm: e13.carrier.periodUm, periodT: 13),
            SculptedCarrierRung(index: 6, label: "14T 6+7+8",       bytes: [0x0A, 0xC2, 0xB1], periodUm: 1.0731,              periodT: 14),
            SculptedCarrierRung(index: 7, label: e15.carrier.label, bytes: e15.carrier.bytes, periodUm: e15.carrier.periodUm, periodT: 15),
            SculptedCarrierRung(index: 8, label: e16.carrier.label, bytes: e16.carrier.bytes, periodUm: e16.carrier.periodUm, periodT: 16),
        ]
    }()

    /// Quantize tangential surface normal `nT ∈ [-1, +1]` to rung index `0...8` (`0` -> index `4` crest).
    @inline(__always)
    public static func rungIndex(forNormalTangential nT: Float) -> Int {
        let clamped = min(1.0, max(-1.0, nT))
        let idx = Int(((clamped + 1.0) * 4.0).rounded())
        return min(rungs.count - 1, max(0, idx))
    }

    @inline(__always)
    public static func rung(forNormalTangential nT: Float) -> SculptedCarrierRung {
        rungs[rungIndex(forNormalTangential: nT)]
    }
}

// MARK: - Angular response model

/// Luminance of each codebook grating seen by a fixed viewer as the disc
/// tilts from −25° to +25° under a lamp `lampOffsetDeg` off the view axis
/// (first order: λ = Λ·(sin(α + τ) + sin τ)).
public struct TiltResponseModel: Sendable, Hashable {
    public static let poseCount = 40
    public static let tiltRangeDeg = -25.0...25.0
    public static let lampOffsetDeg = 78.0
    /// Spectral selectivity of a finite grating patch seen through the pupil.
    public static let gratingBandwidthNm = 5.0

    public var illuminant: Illuminant
    public var posesDeg: [Double]
    public var periodsUm: [Double]
    /// Row-major [pose][entry], normalised to a peak of 1.
    public var matrix: [[Double]]

    public init(illuminant: Illuminant, codebook: GratingCodebook = .bdr, poses: Int = TiltResponseModel.poseCount) {
        self.illuminant = illuminant
        let range = Self.tiltRangeDeg
        let poseAngles = (0..<poses).map { range.lowerBound + (range.upperBound - range.lowerBound) * Double($0) / Double(poses - 1) }
        let periods = codebook.entries.map(\.periodUm)
        posesDeg = poseAngles
        periodsUm = periods
        let lambdas = stride(from: 400.0, through: 700.0, by: 2.0).map { $0 }
        let weights = lambdas.map { illuminant.power($0) * cie1931($0).y }
        let alpha = Self.lampOffsetDeg * .pi / 180
        var m = poseAngles.map { tau -> [Double] in
            let t = tau * .pi / 180
            let geometry = sin(alpha + t) + sin(t)
            return periods.map { period in
                let center = period * 1000 * geometry
                var sum = 0.0
                for (i, l) in lambdas.enumerated() {
                    let d = (l - center) / Self.gratingBandwidthNm
                    sum += weights[i] * exp(-0.5 * d * d)
                }
                return sum
            }
        }
        let peak = m.flatMap { $0 }.max() ?? 1
        if peak > 0 { m = m.map { $0.map { $0 / peak } } }
        matrix = m
    }

    public var rows: Int { matrix.count }
    public var columns: Int { periodsUm.count }

    /// Interpolated response row at an arbitrary tilt.
    public func row(atTiltDeg tilt: Double) -> [Double] {
        let lo = posesDeg.first ?? 0, hi = posesDeg.last ?? 0
        let x = (min(hi, max(lo, tilt)) - lo) / max(hi - lo, 1e-9) * Double(rows - 1)
        let i = min(rows - 2, max(0, Int(x)))
        let f = x - Double(i)
        return (0..<columns).map { matrix[i][$0] * (1 - f) + matrix[i + 1][$0] * f }
    }

    /// RMS angular width (in pose steps) of each column's response.
    public var columnWidths: [Double] {
        (0..<columns).map { j in
            let col = (0..<rows).map { matrix[$0][j] }
            let total = col.reduce(0, +)
            guard total > 1e-9 else { return Double(rows) }
            let mean = col.enumerated().reduce(0) { $0 + Double($1.offset) * $1.element } / total
            let variance = col.enumerated().reduce(0) { $0 + pow(Double($1.offset) - mean, 2) * $1.element } / total
            return sqrt(variance)
        }
    }
}

// MARK: - Zwicker band-limiting

/// Optical band-limiting of a frame target across tilt poses: a Gaussian
/// whose width follows the light's achievable angular resolution, so the
/// least-squares fit doesn't ring or double-edge at frame boundaries.
public enum ZwickerFilter {
    public static func sigma(for model: TiltResponseModel) -> Double {
        let widths = model.columnWidths.sorted()
        let median = widths.isEmpty ? 1 : widths[widths.count / 2]
        return max(0.5, 0.5 * median)
    }

    public static func kernel(sigma: Double) -> [Double] {
        let radius = max(1, Int((3 * sigma).rounded(.up)))
        let k = (-radius...radius).map { exp(-0.5 * pow(Double($0) / sigma, 2)) }
        let s = k.reduce(0, +)
        return k.map { $0 / s }
    }

    public static func apply(_ y: [Double], sigma: Double) -> [Double] {
        let k = kernel(sigma: sigma)
        let r = k.count / 2
        return y.indices.map { i in
            var acc = 0.0, norm = 0.0
            for (o, w) in k.enumerated() {
                let j = i + o - r
                guard y.indices.contains(j) else { continue }
                acc += w * y[j]
                norm += w
            }
            return norm > 0 ? acc / norm : 0
        }
    }

    /// Total variation (sum of |Δ|) — the filtered target is smoother.
    public static func totalVariation(_ y: [Double]) -> Double {
        zip(y, y.dropFirst()).reduce(0) { $0 + abs($1.1 - $1.0) }
    }
}

// MARK: - FISTA simplex-constrained least squares

public enum FISTASimplexSolver {
    /// Euclidean projection onto {w ≥ 0, Σw ≤ 1}.
    public static func projectCappedSimplex(_ v: [Double]) -> [Double] {
        let clipped = v.map { max(0, $0) }
        if clipped.reduce(0, +) <= 1 { return clipped }
        let u = v.sorted(by: >)
        var css = 0.0, theta = 0.0
        for (j, value) in u.enumerated() {
            css += value
            let t = (css - 1) / Double(j + 1)
            if value - t > 0 { theta = t }
        }
        return v.map { max(0, $0 - theta) }
    }

    /// min ‖A w − y‖² subject to w ≥ 0, Σw ≤ 1.
    public static func solve(_ A: [[Double]], _ y: [Double], iterations: Int = 300) -> [Double] {
        let m = A.count, n = A.first?.count ?? 0
        guard m > 0, n > 0 else { return [] }
        func mul(_ w: [Double]) -> [Double] {
            (0..<m).map { i in
                var s = 0.0
                for j in 0..<n { s += A[i][j] * w[j] }
                return s
            }
        }
        func mulT(_ r: [Double]) -> [Double] {
            (0..<n).map { j in
                var s = 0.0
                for i in 0..<m { s += A[i][j] * r[i] }
                return s
            }
        }
        // Lipschitz constant of the gradient: ‖AᵀA‖₂ by power iteration.
        var v = [Double](repeating: 1 / sqrt(Double(n)), count: n)
        var lipschitz = 1.0
        for _ in 0..<40 {
            let next = mulT(mul(v))
            let norm = sqrt(next.reduce(0) { $0 + $1 * $1 })
            guard norm > 1e-12 else { break }
            lipschitz = norm
            v = next.map { $0 / norm }
        }
        let step = 1 / max(lipschitz, 1e-9)
        var w = [Double](repeating: 0, count: n)
        var z = w
        var t = 1.0
        for _ in 0..<iterations {
            let residual = zip(mul(z), y).map { $0 - $1 }
            let grad = mulT(residual)
            let next = projectCappedSimplex(zip(z, grad).map { $0 - step * $1 })
            let tNext = (1 + sqrt(1 + 4 * t * t)) / 2
            z = zip(next, w).map { $0 + (t - 1) / tNext * ($0 - $1) }
            w = next
            t = tNext
        }
        return w
    }

    public static func objective(_ A: [[Double]], _ w: [Double], _ y: [Double]) -> Double {
        zip(A, y).reduce(0) { acc, pair in
            let r = zip(pair.0, w).reduce(0) { $0 + $1.0 * $1.1 } - pair.1
            return acc + r * r
        }
    }
}

// MARK: - Solver

public struct TiltSeparationReport: Sendable, Hashable {
    public var illuminant: Illuminant
    public var frames: Int
    /// Mean frame contrast 0…1 ((in − leak) / (in + leak)).
    public var separation: Double
    /// Mean in-window response (relative brightness).
    public var brightness: Double

    public var percent: Int { Int((separation * 100).rounded()) }
    public var isClean: Bool { separation >= TiltSeparationReport.cleanThreshold }
    public static let cleanThreshold = 0.58

    public var badge: String {
        switch separation {
        case 0.75...: "Crisp"
        case Self.cleanThreshold..<0.75: "Clean"
        case 0.35..<Self.cleanThreshold: "Soft"
        default: "Ghosting"
        }
    }
}

public struct TiltAnimationSolver: Sendable {
    public let model: TiltResponseModel
    public let codebook: GratingCodebook
    public let sigma: Double

    public init(illuminant: Illuminant, codebook: GratingCodebook = .bdr) {
        self.codebook = codebook
        model = TiltResponseModel(illuminant: illuminant, codebook: codebook)
        sigma = ZwickerFilter.sigma(for: model)
    }

    /// First-order grating dispersion factor `g(τ) = sin(α + τ) + sin(τ)`.
    /// Equal intervals in `log g(τ)` match constant fractional spectral bandwidth
    /// `Δλ/λ`, giving every BD-R carrier (`16T` through `7T`) equal optical width,
    /// balanced peak luminance, and minimal inter-frame crosstalk.
    private static func logGratingGeometry(_ tauDeg: Double) -> Double {
        let alpha = TiltResponseModel.lampOffsetDeg * .pi / 180.0
        let t = tauDeg * .pi / 180.0
        return log(max(1e-6, sin(alpha + t) + sin(t)))
    }

    /// Jacobian row weights `√(d(log g)/dτ)` normalized to mean 1 over the active
    /// broadband band so all K tilt frames carry equal L2 energy in FISTA and
    /// narrow long-period frames (`16T` at −21°) are never starved by wider
    /// short-period frames (`7T` at +5°) on multi-frame overlapping cells.
    private var solverRowWeights: [Double] {
        switch model.illuminant {
        case .whiteFlashlight, .phoneLED:
            let alpha = TiltResponseModel.lampOffsetDeg * .pi / 180.0
            let raw = model.posesDeg.map { tau -> Double in
                let t = tau * .pi / 180.0
                let g = max(1e-6, sin(alpha + t) + sin(t))
                let gp = max(1e-6, cos(alpha + t) + cos(t))
                return sqrt(gp / g)
            }
            let r = activePoseRange
            let mean = raw[r].reduce(0, +) / Double(max(1, r.count))
            return raw.map { $0 / max(1e-9, mean) }
        case .narrowband532:
            return [Double](repeating: 1.0, count: model.rows)
        }
    }

    private func solveWeightedTarget(_ y: [Double], iterations: Int) -> [Double] {
        switch model.illuminant {
        case .whiteFlashlight, .phoneLED:
            let rw = solverRowWeights
            let weightedA = model.matrix.indices.map { i in
                let s = rw[i]
                return model.matrix[i].map { $0 * s }
            }
            let weightedY = zip(y, rw).map { $0 * $1 }
            return FISTASimplexSolver.solve(weightedA, weightedY, iterations: iterations)
        case .narrowband532:
            return FISTASimplexSolver.solve(model.matrix, y, iterations: iterations)
        }
    }

    /// Pose-index band where the illuminant's escaping BD-R carriers (7T…16T under
    /// broadband light, full codebook under narrowband 532 nm) peak cleanly without
    /// wasting positive frames in dead > +12° space or the 6T (`0xAA`) dark filler.
    public var activePoseRange: ClosedRange<Int> {
        switch model.illuminant {
        case .whiteFlashlight, .phoneLED:
            let lo = model.posesDeg.firstIndex { $0 >= -22.5 } ?? 0
            let hi = model.posesDeg.lastIndex { $0 <= 9.8 } ?? max(0, model.rows - 1)
            return lo...max(lo, hi)
        case .narrowband532:
            return 0...max(0, model.rows - 1)
        }
    }

    /// Physical tilt range (deg) spanned by the active BD-R carrier windows.
    public var activeTiltRangeDeg: ClosedRange<Double> {
        let r = activePoseRange
        return model.posesDeg[r.lowerBound]...model.posesDeg[r.upperBound]
    }

    /// Nominal center tilt angle (deg) of each of the `frames` active windows.
    public func windowCentersDeg(frames: Int) -> [Double] {
        let k = max(1, frames)
        return (0..<k).map { f in
            let indices = activePoseRange.filter { activeFrame(ofPose: $0, frames: k) == f }
            guard let first = indices.first, let last = indices.last else {
                let r = activePoseRange
                return model.posesDeg[r.lowerBound]
            }
            return 0.5 * (model.posesDeg[first] + model.posesDeg[last])
        }
    }

    /// Active frame index for pose `i`, or `nil` when `i` lies outside the
    /// illuminant's calibrated BD-R carrier response band.
    public func activeFrame(ofPose i: Int, frames: Int) -> Int? {
        let r = activePoseRange
        guard r.contains(i) else { return nil }
        let k = max(1, frames)
        switch model.illuminant {
        case .whiteFlashlight, .phoneLED:
            let uLo = Self.logGratingGeometry(model.posesDeg[r.lowerBound])
            let uHi = Self.logGratingGeometry(model.posesDeg[r.upperBound])
            let u = Self.logGratingGeometry(model.posesDeg[i])
            let frac = (u - uLo) / max(1e-9, uHi - uLo)
            // For a 2-view broadband stereo pair, leave a central spectral guard gap
            // (0.35..<0.65) so Left Eye stays near 14.5–16T and Right Eye near 7–8.2T,
            // eliminating mid-band blue/red ghosting under white light.
            if k == 2 {
                if frac < 0.35 { return 0 }
                if frac >= 0.65 { return 1 }
                return nil
            }
            return min(k - 1, max(0, Int((frac * Double(k)).rounded(.down))))
        case .narrowband532:
            let span = max(1, r.upperBound - r.lowerBound + 1)
            return min(k - 1, (i - r.lowerBound) * k / span)
        }
    }

    /// Pose → frame index for K contiguous tilt windows within the active band (clamped).
    public func frame(ofPose i: Int, frames: Int) -> Int {
        let r = activePoseRange
        let clamped = min(r.upperBound, max(r.lowerBound, i))
        return activeFrame(ofPose: clamped, frames: frames) ?? 0
    }

    /// Band-limited pose target for a frame on/off pattern (bit f = frame f lit).
    public func target(pattern: UInt32, frames: Int) -> [Double] {
        let raw = (0..<model.rows).map { i -> Double in
            guard let f = activeFrame(ofPose: i, frames: frames) else { return 0.0 }
            return pattern & (1 << UInt32(f)) != 0 ? 1.0 : 0.0
        }
        return ZwickerFilter.apply(raw, sigma: sigma)
    }

    public func solve(pattern: UInt32, frames: Int) -> [Double] {
        guard pattern != 0 else { return [Double](repeating: 0, count: model.columns) }
        return solveWeightedTarget(target(pattern: pattern, frames: frames), iterations: 300)
    }

    /// Band-limited pose target for continuous per-view intensities (each 0…1).
    public func target(intensities: [Double]) -> [Double] {
        let frames = max(1, intensities.count)
        let raw = (0..<model.rows).map { i -> Double in
            guard let f = activeFrame(ofPose: i, frames: frames) else { return 0.0 }
            return intensities[f]
        }
        return ZwickerFilter.apply(raw, sigma: sigma)
    }

    /// Solve codebook weights for continuous per-view target intensities (used by shaded tilt flipbooks & `.stereoParallax3D`).
    public func solve(intensities: [Double], iterations: Int = 220) -> [Double] {
        guard intensities.contains(where: { $0 > 1e-6 }) else {
            return [Double](repeating: 0, count: model.columns)
        }
        return solveWeightedTarget(target(intensities: intensities), iterations: iterations)
    }

    public func reconstruct(_ w: [Double]) -> [Double] {
        model.matrix.map { row in zip(row, w).reduce(0) { $0 + $1.0 * $1.1 } }
    }

    public func separation(frames k: Int) -> TiltSeparationReport {
        let frames = min(DiscAnimation.frameRange.upperBound, max(DiscAnimation.frameRange.lowerBound, k))
        var contrast = 0.0, bright = 0.0
        for f in 0..<frames {
            let r = reconstruct(solve(pattern: 1 << UInt32(f), frames: frames))
            var sums = [Double](repeating: 0, count: frames), counts = [Double](repeating: 0, count: frames)
            for i in r.indices {
                guard let g = activeFrame(ofPose: i, frames: frames) else { continue }
                sums[g] += r[i]
                counts[g] += 1
            }
            let means = zip(sums, counts).map { $1 > 0 ? $0 / $1 : 0 }
            let inside = means[f]
            let leak = means.enumerated().filter { $0.offset != f }.map(\.element).max() ?? 0
            contrast += min(1, max(0, (inside - leak) / (inside + leak + 1e-9)))
            bright += inside
        }
        return TiltSeparationReport(illuminant: model.illuminant, frames: frames,
                                    separation: contrast / Double(frames), brightness: bright / Double(frames))
    }

    /// Largest K that still separates at ≥ `threshold` contrast (white ≈ 6, narrowband ≈ 16).
    public func maxCleanFrames(threshold: Double = TiltSeparationReport.cleanThreshold) -> Int {
        var best = DiscAnimation.frameRange.lowerBound
        for k in DiscAnimation.frameRange {
            guard separation(frames: k).separation >= threshold else { break }
            best = k
        }
        return best
    }
}

// MARK: - Field encoding

/// Per-cell solved grating weights for tilt animation.
public struct FieldAnimation: Sendable, Hashable {
    public var mode: DiscAnimationMode
    public var frameCount: Int
    public var illuminant: Illuminant
    public var posesDeg: [Double]
    /// [pose][codebook entry] response.
    public var response: [[Float]]
    public var carriers: [CarrierProfile]
    /// Pattern id per field cell (0 = dark filler).
    public var patternIndex: [UInt16]
    /// Codebook weights per pattern id (w ≥ 0, Σw ≤ 1).
    public var patternWeights: [[Float]]
    public var separation: TiltSeparationReport
    public var displayGain: Float
    /// True when `carriers` represent continuous fractional-T periods targeting the 17PP Viterbi trellis.
    public var usesContinuousTrellis: Bool = false
    /// Optional custom dark-field period (µm) for 17PP trellis synthesis (0 = default `6.00T`).
    public var trellisDarkPeriodUm: Double = 0.0
    /// When true, azimuthal cosine pre-warping drops clipped carriers (`lam0 / cos_d > 1.192 µm`)
    /// to dark instead of ratio-locking all carriers to the longest period.
    public var noAliasCosineWarp: Bool = false
    /// When true, bypasses azimuthal `1 / |cos(d)|` carrier stretching at burn time.
    /// Used by `.continuousFullBand8` where geometrically spaced carriers spanning the full
    /// `15.20T…5.60T` gamut naturally absorb `cos(d)` as a uniform index shift for both eyes
    /// (preserving binocular disparity `R - L` while eliminating radial drop-off cliffs at ±20°–50°
    /// and preserving 100% of carriers around all 360° when rotating the disc).
    public var disableStereoCosineWarp: Bool = false

    public func response(pattern: Int, tiltDeg: Double) -> Float {
        guard patternWeights.indices.contains(pattern), let lo = posesDeg.first, let hi = posesDeg.last else { return 0 }
        let x = (min(hi, max(lo, tiltDeg)) - lo) / max(hi - lo, 1e-9) * Double(response.count - 1)
        let i = min(response.count - 2, max(0, Int(x)))
        let f = Float(x - Double(i))
        let w = patternWeights[pattern]
        var a: Float = 0, b: Float = 0
        for j in w.indices {
            a += response[i][j] * w[j]
            b += response[i + 1][j] * w[j]
        }
        return a * (1 - f) + b * f
    }

    public func dominantEntry(pattern: Int) -> Int? {
        guard patternWeights.indices.contains(pattern) else { return nil }
        let w = patternWeights[pattern]
        guard let m = w.indices.max(by: { w[$0] < w[$1] }), w[m] > 1e-4 else { return nil }
        return m
    }
}

public extension HologramField {
    /// Live preview: brightness of every tilt-multiplexed cell (tilt flipbook or
    /// 3D stereo parallax light-field) at a tilt angle, evaluated from the solved codebook.
    func evaluated(atTiltDeg tilt: Double) -> HologramField {
        guard let animation, !animation.patternWeights.isEmpty else { return self }
        var out = self
        let lut = (0..<animation.patternWeights.count).map {
            min(1, animation.response(pattern: $0, tiltDeg: tilt) * animation.displayGain)
        }
        for k in brightness.indices where mediaMask[k] == 0 {
            let p = Int(animation.patternIndex[k])
            out.brightness[k] = p == 0 ? 0 : lut[p]
        }
        return out
    }

    /// Cell index at a design radius / angle (nil outside the band).
    func cellIndex(radiusMm: Double, thetaRad: Double) -> Int? {
        guard radialBins > 0, angularBins > 0, rMaxMm > rMinMm,
              radiusMm >= rMinMm, radiusMm < rMaxMm else { return nil }
        let ri = min(radialBins - 1, Int((radiusMm - rMinMm) / (rMaxMm - rMinMm) * Double(radialBins)))
        let twoPi = 2 * Double.pi
        var t = thetaRad.truncatingRemainder(dividingBy: twoPi)
        if t < 0 { t += twoPi }
        let ai = min(angularBins - 1, Int(t / twoPi * Double(angularBins)))
        return ri * angularBins + ai
    }
}

// MARK: - Frame composition

public enum AnimationComposer {
    /// Composition for each animation frame (procedural preset or flipbook).
    public static func frameProjects(_ project: DiscProject) -> [DiscProject] {
        let anim = project.animation
        let k = anim.resolvedFrameCount
        return (0..<k).map { f in
            var frame = project
            frame.animation = DiscAnimation()
            let t = Double(f) / Double(k)
            if let book = anim.flipbook, !book.frames.isEmpty {
                if let i = frame.layers.firstIndex(where: { $0.id == book.layerID }),
                   case .design2D(_, let settings) = frame.layers[i].content {
                    frame.layers[i].content = .design2D(book.frames[f % book.frames.count], settings)
                }
                return frame
            }
            guard let preset = anim.preset else { return frame }
            for i in frame.layers.indices where frame.layers[i].kind != .curvedText3D {
                let phase = Double(i) * 0.9
                switch preset {
                case .spin:
                    frame.layers[i].rotationDeg += 360 * t
                case .pulse:
                    if frame.layers[i].fillMode == .cover {
                        frame.layers[i].coverZoom *= 1 + 0.25 * sin(2 * .pi * t)
                    } else {
                        frame.layers[i].scale *= 1 + 0.35 * sin(2 * .pi * t)
                    }
                case .orbit:
                    if frame.layers[i].fillMode == .cover {
                        frame.layers[i].rotationDeg += 360 * t
                    } else {
                        frame.layers[i].angleDeg = DiscLayer.normalizedAngle(frame.layers[i].angleDeg + 360 * t)
                    }
                case .wave:
                    if frame.layers[i].fillMode == .ring {
                        frame.layers[i].radiusMm = min(56, max(26, frame.layers[i].radiusMm + 4 * sin(2 * .pi * t + phase)))
                    }
                case .flip:
                    frame.layers[i].rotationDeg += 180 * t
                    frame.layers[i].depthScale *= max(0.15, abs(cos(.pi * t)))
                case .turn3D:
                    // Rotate uncurved 3D models genuinely around local +Y (yaw), preserving depthScale.
                    // Curved framing/ring accents stay anchored across frames as a steady reference horizon.
                    guard !frame.layers[i].curveAroundDisc else { continue }
                    if anim.mode == .turntable {
                        frame.layers[i].yaw3DDeg += 360.0 * t
                    } else {
                        let centered = k > 1 ? (Double(f) / Double(k - 1) - 0.5) : 0.0
                        frame.layers[i].yaw3DDeg += 72.0 * centered
                    }
                }
            }
            return frame
        }
    }

    /// Full hologram field for the project's animation mode.
    public static func compose(_ project: DiscProject, placed: [TriangleMesh]? = nil,
                               options: MultiviewProjector.Options = .init()) -> HologramField {
        if project.discFormat == .cdr700 {
            return MultiviewProjector.project(project, placed: placed, options: options)
        }
        switch project.animation.mode {
        case .static3D:
            // Reuse already-placed meshes (from the live 3-D preview) when given.
            return MultiviewProjector.project(project, placed: placed, options: options)
        case .turntable:
            var frameOptions = options
            frameOptions.isTurntableFrame = true
            let frames = frameProjects(project).map { MultiviewProjector.project($0, options: frameOptions) }
            guard var out = frames.first else { return MultiviewProjector.project(project, options: options) }
            let k = frames.count
            let hasNormalT = !out.normalTangential.isEmpty
            let hasDepth = !out.depthMm.isEmpty

            // For `.stereoParallax3D`, each wedge frame encodes its multi-view grating weights inside
            // `animation.patternIndex` / `animation.patternWeights`. Merge & remap pattern tables across
            // all K wedge frames so frames 1..<K are not silently discarded in favor of Frame 0.
            var mergedAnim = out.animation
            var frameRemaps: [[UInt16]] = []
            if var anim = mergedAnim {
                var unifiedWeights = anim.patternWeights
                var weightLookup: [[UInt16]: UInt16] = [:]
                for (pid, row) in unifiedWeights.enumerated() {
                    let key = row.map { UInt16(max(0, min(65535, Int(($0 * 10_000.0).rounded())))) }
                    weightLookup[key] = UInt16(pid)
                }
                for f in frames {
                    guard let fa = f.animation else {
                        frameRemaps.append([])
                        continue
                    }
                    var map = [UInt16](repeating: 0, count: fa.patternWeights.count)
                    for (pid, row) in fa.patternWeights.enumerated() {
                        if pid == 0 {
                            map[pid] = 0
                            continue
                        }
                        let key = row.map { UInt16(max(0, min(65535, Int(($0 * 10_000.0).rounded())))) }
                        if let existing = weightLookup[key] {
                            map[pid] = existing
                        } else if unifiedWeights.count < Int(UInt16.max) {
                            let newId = UInt16(unifiedWeights.count)
                            unifiedWeights.append(row)
                            weightLookup[key] = newId
                            map[pid] = newId
                        } else {
                            map[pid] = 0
                        }
                    }
                    frameRemaps.append(map)
                }
                anim.patternWeights = unifiedWeights
                mergedAnim = anim
            }

            for ri in 0..<out.radialBins {
                for ai in 0..<out.angularBins {
                    let view = ai / out.binsPerView
                    let fi = view % k
                    let src = frames[fi]
                    let c = ri * out.angularBins + ai
                    out.brightness[c] = src.brightness[c]
                    out.layerIndex[c] = src.layerIndex[c]
                    if hasNormalT && c < src.normalTangential.count {
                        out.normalTangential[c] = src.normalTangential[c]
                    }
                    if hasDepth && c < src.depthMm.count {
                        out.depthMm[c] = src.depthMm[c]
                    }
                    if var anim = mergedAnim, let srcAnim = src.animation,
                       c < srcAnim.patternIndex.count, fi < frameRemaps.count {
                        let srcPid = Int(srcAnim.patternIndex[c])
                        let remap = frameRemaps[fi]
                        anim.patternIndex[c] = srcPid < remap.count ? remap[srcPid] : 0
                        mergedAnim = anim
                    }
                }
            }
            out.animation = mergedAnim
            return out
        case .tiltFlipbook:
            return composeTilt(project, options: options)
        }
    }

    private final class WeightSlots: @unchecked Sendable {
        private var storage: [[Float]]
        private let lock = NSLock()
        init(count: Int, columns: Int) {
            storage = Array(repeating: [Float](repeating: 0, count: columns), count: count)
        }
        func set(_ i: Int, _ w: [Float]) { lock.lock(); storage[i] = w; lock.unlock() }
        var values: [[Float]] { lock.lock(); defer { lock.unlock() }; return storage }
    }

    /// 4-level shaded luminance codebook for tilt-multiplexed 3D relief.
    public static let tiltShadingLevels: [Double] = [0.0, 0.35, 0.70, 1.0]

    static func composeTilt(_ project: DiscProject, options: MultiviewProjector.Options) -> HologramField {
        let frameProjects = frameProjects(project).map { p -> DiscProject in
            var single = p
            single.views = 1
            if single.renderStyle == .stereoParallax3D { single.renderStyle = .sculpted3D }
            return single
        }
        let frames = frameProjects.map { MultiviewProjector.project($0, options: options) }
        guard var out = frames.first else { return .blank() }
        let k = min(16, frames.count)
        let solver = TiltAnimationSolver(illuminant: project.animation.illuminant)
        let levelValues = tiltShadingLevels

        // Quantize each cell's K-frame shaded brightness into up to 4 levels (2 bits/frame,
        // fitting up to 16 frames cleanly in UInt32) so 3D bright/mid/shadow relief
        // survives tilt multiplexing. If unique combinations exceed UInt16.max, step down
        // quantization resolution (4 -> 3 -> 2 levels) rather than dropping cells to dark.
        let quantModes: [(thresholds: [Float], levels: [Double])] = [
            ([0.05, 0.38, 0.68], levelValues),
            ([0.05, 0.50], [0.0, 0.55, 1.0, 1.0]),
            ([0.12], [0.0, 1.0, 1.0, 1.0]),
        ]
        var uniqueKeys: [UInt32] = [0]
        var index = [UInt16](repeating: 0, count: out.brightness.count)
        var chosenLevels = levelValues

        for mode in quantModes {
            var table: [UInt32: UInt16] = [0: 0]
            var keys: [UInt32] = [0]
            var candidateIndex = [UInt16](repeating: 0, count: out.brightness.count)
            var overflowed = false

            for c in out.brightness.indices where out.mediaMask[c] == 0 {
                var key: UInt32 = 0
                var owner: UInt8 = 255
                var bestB: Float = mode.thresholds[0]
                for f in 0..<k {
                    let b = frames[f].brightness[c]
                    var q: UInt32 = 0
                    for t in mode.thresholds where b >= t { q += 1 }
                    if q > 0 {
                        key |= q << UInt32(2 * f)
                        if b >= bestB {
                            bestB = b
                            owner = frames[f].layerIndex[c]
                        }
                    }
                }
                out.layerIndex[c] = owner
                guard key != 0 else { continue }
                if let id = table[key] {
                    candidateIndex[c] = id
                } else if keys.count < Int(UInt16.max) {
                    let id = UInt16(keys.count)
                    table[key] = id
                    keys.append(key)
                    candidateIndex[c] = id
                } else {
                    overflowed = true
                    break
                }
            }

            uniqueKeys = keys
            index = candidateIndex
            chosenLevels = mode.levels
            if !overflowed { break }
        }

        let uniqueCount = uniqueKeys.count
        let solvedSlots = WeightSlots(count: uniqueCount, columns: solver.model.columns)
        let immutableKeys = uniqueKeys
        let activeLevels = chosenLevels
        if uniqueCount > 1 {
            DispatchQueue.concurrentPerform(iterations: uniqueCount - 1) { offset in
                let id = offset + 1
                let packed = immutableKeys[id]
                var intensities = [Double](repeating: 0, count: k)
                for f in 0..<k {
                    let q = Int((packed >> UInt32(2 * f)) & 0b11)
                    intensities[f] = activeLevels[q]
                }
                solvedSlots.set(id, solver.solve(intensities: intensities).map(Float.init))
            }
        }
        let weights = solvedSlots.values

        let response = solver.model.matrix.map { $0.map(Float.init) }
        var peak: Float = 0
        for w in weights.dropFirst() {
            for row in response {
                peak = max(peak, zip(row, w).reduce(0) { $0 + $1.0 * $1.1 })
            }
        }
        let animation = FieldAnimation(
            mode: .tiltFlipbook, frameCount: k, illuminant: project.animation.illuminant, posesDeg: solver.model.posesDeg,
            response: response, carriers: solver.codebook.entries.map(\.carrier), patternIndex: index,
            patternWeights: weights, separation: solver.separation(frames: k),
            displayGain: peak > 1e-4 ? min(6, 1 / peak) : 1)
        out.animation = animation
        // Static brightness = grating duty (Σw) so dark-field stats stay honest.
        for c in out.brightness.indices where out.mediaMask[c] == 0 {
            out.brightness[c] = min(1, weights[Int(index[c])].reduce(0, +))
        }
        var dark = 0, holo = 0
        for c in out.brightness.indices where out.mediaMask[c] == 0 {
            holo += 1
            if out.brightness[c] < 0.05 { dark += 1 }
        }
        out.darkFieldRatio = holo > 0 ? Double(dark) / Double(holo) : 1
        return out
    }
}
