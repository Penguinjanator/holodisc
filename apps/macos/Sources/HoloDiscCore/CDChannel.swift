import Foundation

/// ECMA-130 Mode 1 data CD-R/RW. The drive supplies framing, EDC/ECC, CIRC parity,
/// subcode and EFM merge bits. Only systematic symbols from the ISO payload are shaped.
public enum CD {
    public static let innerRadiusMm = 25.0
    public static let outerRadiusMm = 58.0
    public static let trackPitchUm = 1.6
    // An 80-minute lead-out at 79:59:74 allows 359,849 LBAs after the 150-sector pregap.
    public static let sectorsPerLayer = 359_840 // Round down to a whole streaming cluster.
    public static let clustersPerLayer = sectorsPerLayer / BD.sectorsPerCluster
    public static let framesPerSector = 98
    public static let channelBitsPerFrame = 588
    public static let nominalCalibration = Calibration()
    public static let sectorTrackLengthMm = nominalCalibration.sectorTrackLengthMm
    public static let channelBitLengthMm = sectorTrackLengthMm / Double(framesPerSector * channelBitsPerFrame)
    public static let lookaheadFrames = 108
    public static let effectLabel = "2D Reflective Etching"
    public static let effectDescription = "CDs have a nominal 1.6 µm track pitch. HoloDisc uses track reflectance for flat images and line art."

    // Annex D. Between transitions, 0x47 has three 3T runs and 0x39 has one 10T run.
    static let highTransition: UInt8 = 0x47
    static let lowTransition: UInt8 = 0x39

    /// Annex B, x^15 + x + 1. The seed resets after each sector's sync field.
    static let scrambleMask: [UInt8] = {
        var state: UInt16 = 1
        return (0..<2340).map { _ in
            var byte: UInt8 = 0
            for bit in 0..<8 {
                byte |= UInt8(state & 1) << bit
                let feedback = (state ^ (state >> 1)) & 1
                state = (state >> 1) | (feedback << 14)
            }
            return byte
        }
    }()

    private struct Placement: Sendable {
        let frame: Int
        let slot: Int
        let scramble: UInt8
    }

    private static let placements: [[Placement]] = {
        // Annex C Fig. C.4. C2 parity occupies slots 12–15.
        let wordOrder = [0, 4, 8, 1, 5, 9, 2, 6, 10, 3, 7, 11]
        return (0..<6).map { phase in
            (0..<BD.bytesPerSector).map { byte in
                let raw = byte + 16 // sync (12) + header (4)
                let frameByte = raw + 4 * phase // §16 places sector byte 0 at frame byte 4n.
                let f1 = (frameByte % 24) ^ 1
                let pair = wordOrder.firstIndex(of: f1 / 2)!
                let slot = 2 * pair + f1 % 2 + (pair >= 6 ? 4 : 0)
                let firstDelay = pair < 6 ? 2 : 0
                let lastDelay = slot % 2 == 0 ? 1 : 0
                return Placement(frame: frameByte / 24 + firstDelay + 4 * slot + lastDelay,
                                 slot: slot, scramble: scrambleMask[raw - 12])
            }
        }
    }()

    /// Undo Annex C's placement, §16's byte swap and Annex B's XOR for one data sector.
    /// The callback addresses absolute F₂ frames and their byte slots, across sector boundaries.
    static func writePayload(lba: Int, recorderPhase: Int = 0, into output: UnsafeMutableBufferPointer<UInt8>,
                             target: (Int, Int) -> UInt8) {
        precondition(output.count == BD.bytesPerSector)
        let first = lba * framesPerSector
        for (i, p) in placements[recorderPhase].enumerated() {
            output[i] = target(first + p.frame, p.slot) ^ p.scramble
        }
    }

    static func contrast(frame: Int, level: UInt8) -> UInt8 {
        var hash = UInt32(truncatingIfNeeded: frame) &* 0x9E37_79B9
        hash ^= hash >> 16
        hash = hash &* 0x85EB_CA6B
        hash ^= hash >> 13
        return level == 255 || (hash >> 24) < UInt32(level) ? highTransition : lowTransition
    }

    public static func radius(afterClusters clusters: Int) -> Double {
        nominalCalibration.radius(afterClusters: clusters)
    }

    public static func clusters(toRadius radius: Double) -> Int {
        nominalCalibration.clusters(toRadius: radius)
    }

    public struct Calibration: Sendable {
        private let b: Double
        public let sectorTrackLengthMm: Double
        public let recorderPhase: Int

        public init(trackPitchUm: Double = CD.trackPitchUm, sectorTrackLengthMm: Double? = nil,
                    recorderPhase: Int = 0) {
            let b = trackPitchUm / 1000 / (2 * Double.pi)
            precondition(b.isFinite && b > 0, "CD track pitch must be finite and positive")
            // Without a measured sector length, fit the data band at the calibrated pitch.
            let length = sectorTrackLengthMm ?? (outerRadiusMm * outerRadiusMm - innerRadiusMm * innerRadiusMm)
                / (2 * b * Double(sectorsPerLayer))
            precondition(length.isFinite && length > 0, "CD sector track length must be finite and positive")
            precondition((0...5).contains(recorderPhase), "CD recorder phase must be in 0...5")
            self.b = b
            self.sectorTrackLengthMm = length
            self.recorderPhase = recorderPhase
        }

        func radius(afterClusters clusters: Int) -> Double {
            point(arc: Double(clusters * BD.sectorsPerCluster) * sectorTrackLengthMm).radius
        }

        func clusters(toRadius radius: Double) -> Int {
            let arc = (radius * radius - innerRadiusMm * innerRadiusMm) / (2 * b)
            return max(0, Int(ceil(arc / (Double(BD.sectorsPerCluster) * sectorTrackLengthMm))))
        }

        private func point(arc: Double) -> (radius: Double, theta: Double) {
            // The arc approximation changes the calculated radius by less than a nanometer.
            let radius = sqrt(innerRadiusMm * innerRadiusMm + 2 * b * arc)
            return (radius, -2 * arc / (radius + innerRadiusMm))
        }

        func position(frame: Int, shear: Double) -> (radius: Double, theta: Double) {
            let arc = (Double(frame) + 0.5) * (sectorTrackLengthMm / Double(framesPerSector))
            let (radius, theta) = point(arc: arc)
            return (radius, theta - (radius - 40) / 40 * shear)
        }
    }
}

/// Renders the project field to a deterministic sequence of data symbols over the CD spiral.
/// The lookahead crosses sectors and clusters because CIRC delays exceed a sector's 98 frames.
struct CDEtchingPlan: Sendable {
    let field: HologramField
    let shear: Double
    let covered: ClosedRange<Double>
    let directPhysical: Bool
    let calibration: CD.Calibration

    init(writer: HybridISOWriter) {
        field = writer.field
        let trim = writer.project.spiralShearTrimDeg
        shear = trim.isFinite ? tan(min(60, max(-60, trim)) * .pi / 180) : 0
        calibration = writer.cdCalibration
        covered = writer.plan.radialMap.coveredRadiusMm
        directPhysical = writer.plan.usesDirectPhysicalRadius
    }

    func render(cluster: Int, mask: UInt32, into output: UnsafeMutablePointer<UInt8>) {
        guard mask != 0 else { return }
        let lba = cluster * BD.sectorsPerCluster
        let first = lba * CD.framesPerSector
        let count = BD.sectorsPerCluster * CD.framesPerSector + CD.lookaheadFrames
        let target = (first..<(first + count)).map { frame in
            let (r, theta) = calibration.position(frame: frame, shear: shear)
            let fraction = (r - covered.lowerBound) / (covered.upperBound - covered.lowerBound)
            let radius = directPhysical ? r : field.rMinMm + fraction * (field.rMaxMm - field.rMinMm)
            let brightness = field.sample(radiusMm: radius, thetaRad: theta).brightness
            let quantized = brightness.isFinite ? UInt8((min(1, max(0, brightness)) * 255).rounded()) : 0
            return CD.contrast(frame: frame, level: quantized)
        }
        for sector in 0..<BD.sectorsPerCluster where mask & (1 << UInt32(sector)) != 0 {
            let payload = UnsafeMutableBufferPointer(start: output.advanced(by: sector * BD.bytesPerSector),
                                                     count: BD.bytesPerSector)
            CD.writePayload(lba: lba + sector, recorderPhase: calibration.recorderPhase, into: payload) { frame, _ in
                target[frame - first]
            }
        }
    }
}
