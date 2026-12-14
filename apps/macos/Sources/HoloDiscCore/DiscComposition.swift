import Foundation
import simd

/// Content of one hologram layer.
public enum LayerContent: Sendable, Hashable {
    /// A normalised ([-1, 1]) triangle mesh from ModelIO or a starter model.
    case model3D(TriangleMesh)
    /// Rasterised artwork embossed into a relief.
    case design2D(DesignBitmap, ReliefSettings)
    /// CoreText extruded text.
    case curvedText3D(CurvedTextSpec)
}

public enum LayerKind: String, Sendable, Codable {
    case model3D, design2D, curvedText3D
}

/// How a 2-D design or 3-D model layer fills the hologram band.
public enum LayerFillMode: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    /// Placed at a polar `(radiusMm, angleDeg)` spot with optional symmetry replication.
    case ring
    /// Centered full-disc CSS `object-fit: cover` spanning the 116 mm outer diameter,
    /// clipped cleanly to the `r ∈ [24, 58] mm` hologram annulus.
    case cover

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .ring: "Ring"
        case .cover: "Full Disc"
        }
    }
}

/// Which half of the disc a curved-text layer reads along.
public enum TextArcPlacement: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    case top, bottom
    public var id: String { rawValue }
    public var label: String { self == .top ? "Top Arc" : "Bottom Arc" }
    public var flipForBottomArc: Bool { self == .bottom }
}

/// How a layer is replicated around the disc.
public enum SymmetryMode: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    case none, mirrorX, mirrorY, quad, radial, kaleidoscope
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .none: "Off"
        case .mirrorX: "Left ↔ Right"
        case .mirrorY: "Top ↕ Bottom"
        case .quad: "4-Way Mirror"
        case .radial: "Radial"
        case .kaleidoscope: "Kaleidoscope"
        }
    }
    public var shortLabel: String {
        switch self {
        case .none: "Off"
        case .mirrorX: "L↔R"
        case .mirrorY: "T↕B"
        case .quad: "Quad"
        case .radial: "Radial"
        case .kaleidoscope: "Kaleid"
        }
    }
    public var symbol: String {
        switch self {
        case .none: "circle"
        case .mirrorX: "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .mirrorY: "arrow.up.and.down.righttriangle.up.righttriangle.down"
        case .quad: "square.grid.2x2"
        case .radial: "rays"
        case .kaleidoscope: "snowflake"
        }
    }
    public var usesCount: Bool { self == .radial || self == .kaleidoscope }
    public var countRange: ClosedRange<Int> { self == .kaleidoscope ? 2...8 : 2...12 }
    public var countPresets: [Int] { self == .kaleidoscope ? [2, 3, 4, 6, 8] : [2, 3, 4, 6, 8, 12] }
}

/// One placed copy of a layer under its symmetry mode.
public struct LayerSymmetryInstance: Sendable, Hashable {
    public var angleDeg: Double
    /// Mirror the local mesh across its own X axis (models / designs).
    public var mirrorLocalX: Bool
    /// Toggle curved text between top- and bottom-arc reading.
    public var flipArc: Bool
    public var rotationDeg: Double
    public init(angleDeg: Double, mirrorLocalX: Bool = false, flipArc: Bool = false, rotationDeg: Double = 0) {
        self.angleDeg = angleDeg
        self.mirrorLocalX = mirrorLocalX
        self.flipArc = flipArc
        self.rotationDeg = rotationDeg
    }
}

/// Per-layer diffraction color bias for `.continuousFullBand8` stereo (`15.20T … 5.60T`).
/// Shifts carrier area weights toward longer periods (crimson/gold), shorter periods
/// (emerald/electric blue), or high-saturation complementary prism combs (`prismSolar`,
/// `prismNebula`, `prismSpectrum`) while preserving smooth 3D parallax and `Σ w_k ≤ 1.0`.
public enum LayerSpectralTint: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case neutral
    case crimson
    case warmGold
    case emerald
    case electricBlue
    case prismSolar
    case prismNebula
    case prismSpectrum
    case prismMotion

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .neutral: "Silver (Neutral)"
        case .crimson: "Crimson Red"
        case .warmGold: "Warm Gold"
        case .emerald: "Emerald"
        case .electricBlue: "Electric Blue"
        case .prismSolar: "Prism Solar (Even)"
        case .prismNebula: "Prism Nebula (Odd)"
        case .prismSpectrum: "Prism Triple Comb"
        case .prismMotion: "Prism Motion (Animated)"
        }
    }

    /// 8-carrier area-weight distribution over `GratingCodebook.continuousFullBandStereo8`
    /// (`k = 0`: `15.20T` longest/reddest → `k = 7`: `5.60T` shortest/bluest). Sums to `1.0`.
    public var fullBand8Profile: [Double] {
        switch self {
        case .neutral:       [0.125, 0.125, 0.125, 0.125, 0.125, 0.125, 0.125, 0.125]
        case .crimson:       [0.42,  0.30,  0.16,  0.08,  0.04,  0.00,  0.00,  0.00 ]
        case .warmGold:      [0.22,  0.22,  0.18,  0.16,  0.12,  0.06,  0.02,  0.02 ]
        case .emerald:       [0.06,  0.14,  0.24,  0.24,  0.18,  0.10,  0.04,  0.00 ]
        case .electricBlue:  [0.02,  0.06,  0.14,  0.24,  0.26,  0.18,  0.08,  0.02 ]
        // Complementary Δk = 2 combs (1.33× tooth ratio): ~93% CIE saturation, ≥0.60× min brightness
        // with zero dark dips, +8°/+9° smooth binocular 3D parallax, and exact opposite neon hues
        // (Emerald ↔ Magenta, Gold ↔ Cyan) at every viewing angle.
        case .prismSolar:    [0.30,  0.00,  0.28,  0.00,  0.24,  0.00,  0.18,  0.00 ]
        case .prismNebula:   [0.00,  0.18,  0.00,  0.26,  0.00,  0.30,  0.00,  0.26 ]
        // Δk = 3 laser-pure triple comb (1.534× tooth ratio + 12% glow floor): 99% saturation third hue.
        case .prismSpectrum: [0.35,  0.04,  0.00,  0.31,  0.04,  0.00,  0.22,  0.04 ]
        // Animated view-masked layers: uniform fallback profile; MultiviewProjector boosts active views
        // up to 0.42 area weight (normalized to Σ ≤ 1.0) so each pose blazes in pure spectral rainbow.
        case .prismMotion:   [0.125, 0.125, 0.125, 0.125, 0.125, 0.125, 0.125, 0.125]
        }
    }
}

/// A shared radial transform, stored independently of each member's local symmetry.
public struct LayerGroup: Sendable, Hashable, Identifiable {
    public let id: UUID
    public let repeatCount: Int
    public let spacing: Double

    public init(id: UUID = UUID(), repeatCount: Int = 1, spacing: Double = 1) {
        self.id = id
        self.repeatCount = max(1, min(16, repeatCount))
        self.spacing = spacing.isFinite ? min(1, max(0.15, spacing)) : 1
    }
}

public struct DiscLayer: Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var content: LayerContent
    /// Radial position (mm) of the layer's anchor / arc radius.
    public var radiusMm: Double
    /// Polar angle (deg, CCW from +X; 90° = top of the disc).
    public var angleDeg: Double
    /// Half-size in mm for models / designs (text uses its font size).
    public var scale: Double
    /// In-plane rotation (deg) before placement.
    public var rotationDeg: Double
    /// 3D yaw rotation (deg, around local +Y) applied to `.model3D` before 2D placement.
    public var yaw3DDeg: Double
    /// 3D pitch rotation (deg, around local +X) applied to `.model3D` before 2D placement.
    public var pitch3DDeg: Double
    /// 3D roll rotation (deg, around local +Z) applied to `.model3D` before 2D placement.
    public var roll3DDeg: Double
    /// Height multiplier for the extrusion / model depth.
    public var depthScale: Double
    /// Signed Z offset relative to the disc surface `z = 0` (mm; negative recesses behind the disc
    /// to straddle `z ∈ [-20, +25] mm` and halve white-light blur).
    public var zOffsetMm: Double
    public var curveAroundDisc: Bool
    /// 0 = flat, 1 = fully wrapped on the circle.
    public var curveStrength: Double
    public var isVisible: Bool
    /// Desired tangential carrier period of bright cells (µm).
    public var carrierPeriodUm: Double
    /// Diffraction color bias for `.continuousFullBand8` stereo (`.neutral` = full-spectrum silver).
    public var spectralTint: LayerSpectralTint
    /// 8-bit view mask for `.continuousFullBand8` stereo (`0xFF` = all 8 views; subset masks
    /// enable view-driven rotation/tilt animation such as flapping wings across views `0..<8`).
    public var stereoViewMask: UInt8
    /// Copy count for radial (n copies spaced 360°/n) and kaleidoscope (n folds) symmetry; 1 otherwise.
    public var repeatCount: Int {
        didSet {
            if symmetryMode == .kaleidoscope {
                repeatCount = min(8, max(2, repeatCount))
            } else {
                repeatCount = Self.clampRepeat(repeatCount)
            }
            if repeatCount > 1 && symmetryMode == .none { symmetryMode = .radial }
            if repeatCount == 1 && symmetryMode.usesCount { symmetryMode = .none }
        }
    }
    public var symmetryMode: SymmetryMode
    public var group: LayerGroup?
    public var canGroup: Bool { group == nil && (fillMode == .ring || kind == .curvedText3D) }
    public var radialArrayCount: Int {
        let local = symmetryMode == .radial || symmetryMode == .kaleidoscope ? repeatCount : 1
        return max(local, group?.repeatCount ?? 1)
    }
    /// Angular spacing multiplier for symmetry copies (`1.0` = natural / full-circle spacing;
    /// `< 1.0` pulls copies closer together, `> 1.0` spreads mirror/quad/kaleidoscope pairs further apart).
    public var symmetrySpacing: Double {
        didSet { symmetrySpacing = Self.clampSymmetrySpacing(symmetrySpacing) }
    }
    /// How 2-D designs and 3-D models fill the disc (`.ring` spot/array or full-disc CSS `.cover`).
    public var fillMode: LayerFillMode
    /// Zoom multiplier when `fillMode == .cover` (`1.0` fits the shorter axis to the full 116 mm diameter).
    public var coverZoom: Double {
        didSet { coverZoom = Self.clampCoverZoom(coverZoom) }
    }
    /// Horizontal pan offset in disc millimetres when `fillMode == .cover` (`0` = centered on spindle).
    public var coverOffsetXMm: Double {
        didSet { coverOffsetXMm = Self.clampCoverOffset(coverOffsetXMm) }
    }
    /// Vertical pan offset in disc millimetres when `fillMode == .cover` (`0` = centered on spindle).
    public var coverOffsetYMm: Double {
        didSet { coverOffsetYMm = Self.clampCoverOffset(coverOffsetYMm) }
    }

    public static let repeatRange = 1...12
    public static let symmetrySpacingRange: ClosedRange<Double> = 0.15...1.5
    public static let coverZoomRange = 0.25...2.5
    public static let coverOffsetRange: ClosedRange<Double> = -45.0...45.0
    public static let depthScaleRange: ClosedRange<Double> = 0.05...4.5
    public static let zOffsetRange: ClosedRange<Double> = -35.0...25.0
    static func clampRepeat(_ n: Int) -> Int { min(repeatRange.upperBound, max(repeatRange.lowerBound, n)) }
    public static func clampSymmetrySpacing(_ s: Double) -> Double {
        s.isFinite ? min(symmetrySpacingRange.upperBound, max(symmetrySpacingRange.lowerBound, s)) : 1.0
    }
    public static func clampCoverZoom(_ z: Double) -> Double {
        z.isFinite ? min(coverZoomRange.upperBound, max(coverZoomRange.lowerBound, z)) : 1.0
    }
    public static func clampCoverOffset(_ v: Double) -> Double {
        v.isFinite ? min(coverOffsetRange.upperBound, max(coverOffsetRange.lowerBound, v)) : 0.0
    }

    public init(id: UUID = UUID(), name: String, content: LayerContent, radiusMm: Double = 41, angleDeg: Double = 90,
                scale: Double = 9, rotationDeg: Double = 0, yaw3DDeg: Double = 0, pitch3DDeg: Double = 0,
                roll3DDeg: Double = 0, depthScale: Double = 1, zOffsetMm: Double = 0, curveAroundDisc: Bool = false,
                curveStrength: Double = 1, isVisible: Bool = true, carrierPeriodUm: Double = 1.19,
                spectralTint: LayerSpectralTint = .neutral, stereoViewMask: UInt8 = 0xFF, repeatCount: Int = 1,
                symmetryMode: SymmetryMode? = nil, symmetrySpacing: Double = 1.0,
                fillMode: LayerFillMode = .ring, coverZoom: Double = 1.0,
                coverOffsetXMm: Double = 0.0, coverOffsetYMm: Double = 0.0) {
        let clampedRepeat = Self.clampRepeat(repeatCount)
        let mode = symmetryMode ?? (clampedRepeat > 1 ? .radial : .none)
        self.symmetryMode = mode
        switch mode {
        case .none, .mirrorX, .mirrorY, .quad: self.repeatCount = mode == .none ? clampedRepeat : 1
        case .radial: self.repeatCount = clampedRepeat < 2 ? 6 : clampedRepeat
        case .kaleidoscope: self.repeatCount = clampedRepeat < 2 ? 6 : min(8, clampedRepeat)
        }
        self.symmetrySpacing = Self.clampSymmetrySpacing(symmetrySpacing)
        self.id = id
        self.name = name
        self.content = content
        self.radiusMm = radiusMm
        self.angleDeg = angleDeg
        self.scale = scale
        self.rotationDeg = rotationDeg
        self.yaw3DDeg = yaw3DDeg
        self.pitch3DDeg = pitch3DDeg
        self.roll3DDeg = roll3DDeg
        self.depthScale = depthScale
        self.zOffsetMm = zOffsetMm
        self.curveAroundDisc = curveAroundDisc
        self.curveStrength = curveStrength
        self.isVisible = isVisible
        self.carrierPeriodUm = carrierPeriodUm
        self.spectralTint = spectralTint
        self.stereoViewMask = stereoViewMask
        self.fillMode = fillMode
        self.coverZoom = Self.clampCoverZoom(coverZoom)
        self.coverOffsetXMm = Self.clampCoverOffset(coverOffsetXMm)
        self.coverOffsetYMm = Self.clampCoverOffset(coverOffsetYMm)
    }

    public var kind: LayerKind {
        switch content {
        case .model3D: .model3D
        case .design2D: .design2D
        case .curvedText3D: .curvedText3D
        }
    }

    public var textSpec: CurvedTextSpec? {
        if case .curvedText3D(let spec) = content { return spec }
        return nil
    }

    /// Local mesh before placement (mm for text, unit cube otherwise).
    public func localMesh() -> TriangleMesh {
        switch content {
        case .model3D(let mesh):
            return mesh
        case .design2D(let bitmap, let settings):
            return (try? DesignReliefImporter.reliefMesh(bitmap, settings: settings)) ?? .empty
        case .curvedText3D(let spec):
            return CurvedText3D.makeMesh(spec)
        }
    }

    /// Polar angles (deg) of every placed symmetry copy.
    public var arrayAnglesDeg: [Double] { symmetryInstances.map(\.angleDeg) }

    /// Compact Layers-list badge for the active symmetry mode.
    public var symmetryBadge: String? {
        switch symmetryMode {
        case .none: nil
        case .mirrorX: "L↔R"
        case .mirrorY: "T↕B"
        case .quad: "4×"
        case .radial: "×\(repeatCount)"
        case .kaleidoscope: "K\(repeatCount)"
        }
    }

    /// Arc a curved-text layer reads along (nil for non-text layers).
    public var textArc: TextArcPlacement? {
        textSpec.map { $0.flipForBottomArc ? .bottom : .top }
    }

    /// Switch curved text between top / bottom arc reading, moving it into
    /// the matching half of the disc when it sits in the other one.
    public mutating func setTextArc(_ arc: TextArcPlacement) {
        guard case .curvedText3D(var spec) = content else { return }
        spec.flipForBottomArc = arc.flipForBottomArc
        content = .curvedText3D(spec)
        let a = Self.normalizedAngle(angleDeg)
        let onHorizontal = a < 1e-6 || abs(a - 180) < 1e-6
        switch arc {
        case .bottom:
            if a <= 180 { angleDeg = onHorizontal ? 270 : Self.normalizedAngle(-a) }
        case .top:
            if a < 1e-6 || a >= 180 { angleDeg = onHorizontal ? 90 : Self.normalizedAngle(-a) }
        }
    }

    /// Change symmetry mode, resetting the copy count and (optionally)
    /// nudging the layer off a mirror axis so its reflection is visible.
    public mutating func setSymmetryMode(_ mode: SymmetryMode, nudgeOffAxis: Bool = true) {
        symmetryMode = mode
        switch mode {
        case .none:
            repeatCount = 1
            symmetrySpacing = 1.0
        case .mirrorX, .mirrorY, .quad:
            repeatCount = 1
        case .radial:
            repeatCount = repeatCount < 2 ? 6 : min(12, repeatCount)
            symmetrySpacing = min(1.0, symmetrySpacing)
        case .kaleidoscope:
            repeatCount = repeatCount < 2 ? 6 : min(8, repeatCount)
        }
        // didSet may have demoted the mode while the count was in flux.
        symmetryMode = mode
        guard nudgeOffAxis else { return }
        let a = Self.normalizedAngle(angleDeg)
        func near(_ target: Double) -> Bool { DiscHitTester.angularDistance(a, target) < 2 }
        switch mode {
        case .none, .radial:
            break
        case .mirrorX:
            if near(90) { angleDeg = 60 } else if near(270) { angleDeg = 240 }
        case .mirrorY:
            if near(0) { angleDeg = 30 } else if near(180) { angleDeg = 150 }
        case .quad:
            if [0.0, 90, 180, 270].contains(where: near) { angleDeg = Self.normalizedAngle(a - 45) }
        case .kaleidoscope:
            let half = 180.0 / Double(max(2, repeatCount))
            let rem = a.truncatingRemainder(dividingBy: half)
            if rem < 2 || half - rem < 2 { angleDeg = Self.normalizedAngle(a + half / 2) }
        }
    }

    /// Every placed copy under the current symmetry mode. Copies that land
    /// within 0.5° of an earlier one are dropped so on-axis layers never z-fight.
    public var symmetryInstances: [LayerSymmetryInstance] {
        let a = Self.normalizedAngle(angleDeg)
        let r = rotationDeg
        let n = Self.normalizedAngle
        let s = Self.clampSymmetrySpacing(symmetrySpacing)
        let isDefaultSpacing = abs(s - 1.0) < 1e-6

        /// Shortest signed angular delta from `origin` to `angle` in `(-180, 180]`.
        func signedDelta(_ angle: Double, from origin: Double) -> Double {
            var d = (angle - origin).truncatingRemainder(dividingBy: 360)
            if d > 180 { d -= 360 }
            if d <= -180 { d += 360 }
            return d
        }

        var raw: [LayerSymmetryInstance]
        switch symmetryMode {
        case .none:
            raw = [LayerSymmetryInstance(angleDeg: a, rotationDeg: r)]
        case .mirrorX:
            if isDefaultSpacing {
                raw = [LayerSymmetryInstance(angleDeg: a, rotationDeg: r),
                       LayerSymmetryInstance(angleDeg: n(180 - a), mirrorLocalX: true, rotationDeg: -r)]
            } else {
                let axis = (a <= 180) ? 90.0 : 270.0
                let d = min(89.5, max(-89.5, signedDelta(a, from: axis) * s))
                let a1 = n(axis + d)
                raw = [LayerSymmetryInstance(angleDeg: a1, rotationDeg: r),
                       LayerSymmetryInstance(angleDeg: n(180 - a1), mirrorLocalX: true, rotationDeg: -r)]
            }
        case .mirrorY:
            if isDefaultSpacing {
                raw = [LayerSymmetryInstance(angleDeg: a, rotationDeg: r),
                       LayerSymmetryInstance(angleDeg: n(-a), mirrorLocalX: true, flipArc: true, rotationDeg: -r)]
            } else {
                let axis = (a <= 90 || a >= 270) ? 0.0 : 180.0
                let d = min(89.5, max(-89.5, signedDelta(a, from: axis) * s))
                let a1 = n(axis + d)
                raw = [LayerSymmetryInstance(angleDeg: a1, rotationDeg: r),
                       LayerSymmetryInstance(angleDeg: n(-a1), mirrorLocalX: true, flipArc: true, rotationDeg: -r)]
            }
        case .quad:
            if isDefaultSpacing {
                raw = [LayerSymmetryInstance(angleDeg: a, rotationDeg: r),
                       LayerSymmetryInstance(angleDeg: n(180 - a), mirrorLocalX: true, rotationDeg: -r),
                       LayerSymmetryInstance(angleDeg: n(-a), mirrorLocalX: true, flipArc: true, rotationDeg: -r),
                       LayerSymmetryInstance(angleDeg: n(180 + a), flipArc: true, rotationDeg: r)]
            } else {
                let axis = (a <= 180) ? 90.0 : 270.0
                let d = min(88.5, max(-88.5, signedDelta(a, from: axis) * s))
                let a1 = n(axis + d)
                raw = [LayerSymmetryInstance(angleDeg: a1, rotationDeg: r),
                       LayerSymmetryInstance(angleDeg: n(180 - a1), mirrorLocalX: true, rotationDeg: -r),
                       LayerSymmetryInstance(angleDeg: n(-a1), mirrorLocalX: true, flipArc: true, rotationDeg: -r),
                       LayerSymmetryInstance(angleDeg: n(180 + a1), flipArc: true, rotationDeg: r)]
            }
        case .radial:
            let count = max(1, repeatCount)
            let radialSpacing = min(1.0, s)
            let step = (360.0 / Double(count)) * radialSpacing
            raw = (0..<count).map {
                LayerSymmetryInstance(angleDeg: n(a + Double($0) * step), rotationDeg: r)
            }
        case .kaleidoscope:
            let folds = max(2, min(8, repeatCount))
            let step = 360.0 / Double(folds)
            let half = step * 0.5
            let aEff: Double
            if isDefaultSpacing {
                aEff = a
            } else {
                let foldIndex = floor(a / step)
                let local = a - foldIndex * step
                let wedgeCenter = local <= half ? 0.0 : step
                let delta = local - wedgeCenter
                let scaled = min(half - 0.8, max(-(half - 0.8), delta * s))
                aEff = n(foldIndex * step + wedgeCenter + scaled)
            }
            raw = []
            for k in 0..<folds {
                raw.append(LayerSymmetryInstance(angleDeg: n(aEff + Double(k) * step), rotationDeg: r))
                raw.append(LayerSymmetryInstance(angleDeg: n(Double(k) * step - aEff), mirrorLocalX: true, rotationDeg: -r))
            }
        }
        // Apply the same rigid rotation to every member, including its mirrored copies.
        // Keep local rotation intact. placedSingle already orients the mesh along the ring.
        var out: [LayerSymmetryInstance] = []
        for inst in raw where !out.contains(where: { DiscHitTester.angularDistance($0.angleDeg, inst.angleDeg) < 0.5 }) {
            out.append(inst)
        }
        guard let group, group.repeatCount > 1 else { return out }
        let base = out
        let step = 360.0 / Double(group.repeatCount) * group.spacing
        for index in 1..<group.repeatCount {
            for var inst in base {
                inst.angleDeg = n(inst.angleDeg + Double(index) * step)
                if !out.contains(where: { DiscHitTester.angularDistance($0.angleDeg, inst.angleDeg) < 0.5 }) {
                    out.append(inst)
                }
            }
        }
        return out
    }

    /// Polar angles (deg) of mirror axes through the disc centre for the
    /// active symmetry mode (empty when there is no reflection).
    public var symmetryAxisAnglesDeg: [Double] {
        switch symmetryMode {
        case .none, .radial: return []
        case .mirrorX: return [90]
        case .mirrorY: return [0]
        case .quad: return [0, 90]
        case .kaleidoscope:
            let folds = max(2, min(8, repeatCount))
            return (0..<folds).map { Double($0) * 180.0 / Double(folds) }
        }
    }

    public static func normalizedAngle(_ deg: Double) -> Double {
        let a = deg.truncatingRemainder(dividingBy: 360)
        return a < 0 ? a + 360 : a
    }

    public enum MirrorAxis: String, Sendable, Hashable {
        /// Mirror across the disc's horizontal (3 ↔ 9 o'clock) axis.
        case horizontal
        /// Mirror across the disc's vertical (12 ↔ 6 o'clock) axis.
        case vertical
    }

    /// Mirror across the requested disc axis (default `.horizontal`).
    public func mirrored(axis: MirrorAxis = .horizontal) -> DiscLayer {
        var copy = self
        switch axis {
        case .horizontal:
            copy.angleDeg = Self.normalizedAngle(-angleDeg)
            copy.rotationDeg = -rotationDeg
            if abs(copy.yaw3DDeg) > 1e-12 { copy.yaw3DDeg = -copy.yaw3DDeg }
            if abs(copy.roll3DDeg) > 1e-12 { copy.roll3DDeg = -copy.roll3DDeg }
            if case .curvedText3D(var spec) = content {
                spec.flipForBottomArc.toggle()
                copy.content = .curvedText3D(spec)
            }
        case .vertical:
            copy.angleDeg = Self.normalizedAngle(180 - angleDeg)
            copy.rotationDeg = -rotationDeg
        }
        return copy
    }

    /// Mesh in disc millimetres including every symmetry copy.
    /// Places each distinct `(mirrorLocalX, flipArc, rotationDeg)` template once at
    /// `angleDeg = 0` and expands all copies via rigid Z-rotation (exact for circular arcs).
    public func placedMesh(local: TriangleMesh? = nil) -> TriangleMesh {
        let base = local ?? localMesh()
        if fillMode == .cover && kind != .curvedText3D {
            return placedSingle(local: base)
        }
        let instances = symmetryInstances
        if base.isEmpty || (instances.count == 1 && !instances[0].mirrorLocalX && !instances[0].flipArc) {
            return placedSingle(local: base)
        }

        struct TemplateKey: Hashable {
            let mirrorLocalX: Bool
            let flipArc: Bool
            let rotationBits: UInt64
        }

        var mirroredBase: TriangleMesh?
        var templateInfoByKey: [TemplateKey: (index: Int, baseAngleDeg: Double)] = [:]
        var templates: [TriangleMesh] = []
        var placements: [(templateIndex: Int, angleDeg: Double)] = []
        placements.reserveCapacity(instances.count)

        for inst in instances {
            let mirror = kind != .curvedText3D && inst.mirrorLocalX
            let flip = kind == .curvedText3D && inst.flipArc
            let key = TemplateKey(mirrorLocalX: mirror, flipArc: flip, rotationBits: inst.rotationDeg.bitPattern)
            if let existing = templateInfoByKey[key] {
                placements.append((existing.index, inst.angleDeg - existing.baseAngleDeg))
            } else {
                var copy = self
                copy.angleDeg = inst.angleDeg
                copy.rotationDeg = inst.rotationDeg
                if flip, case .curvedText3D(var spec) = copy.content {
                    spec.flipForBottomArc.toggle()
                    copy.content = .curvedText3D(spec)
                }
                let src: TriangleMesh
                if mirror {
                    if mirroredBase == nil { mirroredBase = base.mirroredX() }
                    src = mirroredBase!
                } else {
                    src = base
                }
                let tmplIdx = templates.count
                templates.append(copy.placedSingle(local: src))
                templateInfoByKey[key] = (tmplIdx, inst.angleDeg)
                placements.append((tmplIdx, 0))
            }
        }
        return TriangleMesh.instancedAboutZ(templates: templates, instances: placements)
    }

    /// One copy at `angleDeg` (disc mm, XY on the disc, +Z above the label).
    func placedSingle(local: TriangleMesh) -> TriangleMesh {
        var mesh = local
        guard !mesh.isEmpty else { return mesh }
        let strength = curveAroundDisc ? curveStrength : 0
        switch content {
        case .curvedText3D(let spec):
            mesh = mesh.affine(scale: SIMD3(1, 1, Float(depthScale)), rotationZDeg: Float(rotationDeg))
            mesh = CurvedText3D.bendOntoDiscArc(mesh, spec: spec, radiusMm: radiusMm, centerAngleDeg: angleDeg,
                                                curveStrength: strength)
            if abs(zOffsetMm) > 1e-9 {
                let dz = Float(zOffsetMm)
                mesh.positions = mesh.positions.map { SIMD3($0.x, $0.y, $0.z + dz) }
            }
            return mesh
        case .model3D, .design2D:
            if fillMode == .cover {
                if case .model3D = content,
                   abs(yaw3DDeg) > 1e-9 || abs(pitch3DDeg) > 1e-9 || abs(roll3DDeg) > 1e-9 {
                    mesh = mesh.transformed(TriangleMesh.eulerRotation4x4(yawDeg: yaw3DDeg, pitchDeg: pitch3DDeg, rollDeg: roll3DDeg))
                }
                let (lo, hi) = mesh.bounds
                let size = hi - lo
                let centerXY = SIMD2<Float>((lo.x + hi.x) * 0.5, (lo.y + hi.y) * 0.5)
                let minSide = max(1e-4, min(size.x, size.y))
                let baseCoverScale = Float(2.0 * BD.outerRadiusMm) / minSide
                let xyScale = baseCoverScale * Float(coverZoom)
                // Scale physical sculptural Z relief proportionally with coverZoom (capped at 1.5× on zoom-in)
                // so zoomed-out Full Disc 3D subjects stay in the white-light stereo sharp-focus budget
                // instead of inflating to 40+ mm depth.
                let zScale = baseCoverScale * min(1.5, Float(coverZoom)) * 0.20 * Float(depthScale)
                let transform = simd_float4x4.translation(SIMD3(Float(coverOffsetXMm), Float(coverOffsetYMm), 0))
                    * simd_float4x4.rotationZ(Float(rotationDeg * .pi / 180))
                    * simd_float4x4.scale(SIMD3(xyScale, xyScale, zScale))
                    * simd_float4x4.translation(SIMD3(-centerXY.x, -centerXY.y, -lo.z))
                mesh = mesh.transformed(transform)
                mesh = mesh.clippedToAnnulus(innerRadius: Float(BD.innerRadiusMm),
                                             outerRadius: Float(BD.outerRadiusMm))
                if !mesh.isEmpty {
                    let clippedMinZ = mesh.bounds.min.z
                    let dz = Float(zOffsetMm) - clippedMinZ
                    if abs(dz) > 1e-6 {
                        mesh.positions = mesh.positions.map { SIMD3($0.x, $0.y, $0.z + dz) }
                    }
                }
                return mesh
            }
            // Fuse Euler + scale + rotationZ into a single matrix pass and rest Z in place
            // (bendMeshOntoDiscArc recalculates the final bent surface normals once).
            let s = Float(scale)
            var m = simd_float4x4.rotationZ(Float(rotationDeg * .pi / 180))
                * simd_float4x4.scale(SIMD3(s, s, s * Float(depthScale)))
            if case .model3D = content,
               abs(yaw3DDeg) > 1e-9 || abs(pitch3DDeg) > 1e-9 || abs(roll3DDeg) > 1e-9 {
                m = m * TriangleMesh.eulerRotation4x4(yawDeg: yaw3DDeg, pitchDeg: pitch3DDeg, rollDeg: roll3DDeg)
            }
            var minZ = Float.infinity
            let count = mesh.positions.count
            var transformedPos = [SIMD3<Float>](unsafeUninitializedCapacity: count) { buf, written in
                mesh.positions.withUnsafeBufferPointer { sp in
                    for i in 0..<count {
                        let v = m * SIMD4(sp[i], 1)
                        let p = SIMD3(v.x, v.y, v.z)
                        if p.z < minZ { minZ = p.z }
                        buf[i] = p
                    }
                }
                written = count
            }
            let dz = -minZ + Float(zOffsetMm)
            if abs(dz) > 1e-6 {
                for i in 0..<count { transformedPos[i].z += dz }
            }
            mesh.positions = transformedPos
            return bendMeshOntoDiscArc(mesh, placement: DiscArcPlacement(
                radiusMm: radiusMm, centerAngleDeg: angleDeg, curveStrength: strength))
        }
    }
}

public enum MediaPosition: String, Sendable, Codable, CaseIterable, Identifiable {
    case inner, outer
    public var id: String { rawValue }
    public var label: String { self == .inner ? "Inner" : "Outer" }
}

/// One real file (or folder member) burned into the ISO-9660 + Joliet tree.
public struct MediaFile: Sendable, Hashable, Identifiable {
    public var id: UUID
    /// Source on disk.
    public var url: URL
    /// Path inside the disc, '/'-separated, e.g. "Media/Clips/intro.mov".
    public var discPath: String
    public var sizeBytes: Int64

    public init(id: UUID = UUID(), url: URL, discPath: String, sizeBytes: Int64) {
        self.id = id
        self.url = url
        self.discPath = discPath
        self.sizeBytes = sizeBytes
    }

    /// Expand a file or folder into media entries (folders keep their tree).
    public static func collect(_ url: URL, under prefix: String = "") throws -> [MediaFile] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return [] }
        let base = prefix.isEmpty ? url.lastPathComponent : prefix + "/" + url.lastPathComponent
        if !isDir.boolValue {
            let size = (try fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            return [MediaFile(url: url, discPath: base, sizeBytes: size)]
        }
        var out: [MediaFile] = []
        let children = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                                  options: [.skipsHiddenFiles])
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            out += try collect(child, under: base)
        }
        return out
    }
}

/// Disc span presets: how much of the data zone the burn actually writes.
public enum DiscSpan: Sendable, Hashable, Identifiable, CaseIterable {
    case lab, band, track, autoFit, quickRing, halfDisc, full

    public var id: String { label }
    public var label: String {
        switch self {
        case .lab: "64 Lab"
        case .band: "1024 Band"
        case .track: "2048 Track"
        case .autoFit: "Auto-Fit"
        case .quickRing: "Quick 7 mm"
        case .halfDisc: "Half 20 mm"
        case .full: "Full 34 mm (25 GB)"
        }
    }

    /// Blu-ray counts for callers that don't have a project.
    public var fixedClusters: Int? { fixedClusters(for: .bdr25) }

    /// Match the desktop encoder's physical spans. CDs use the calibrated
    /// radii in cdDiscClusters when the project has a measured track pitch.
    public func fixedClusters(for format: DiscFormat) -> Int? {
        switch self {
        case .lab: 64
        case .band: 1024
        case .track: 2048
        case .autoFit: nil
        case .quickRing:
            switch format {
            case .bdr25: 56_000
            case .dvdr47: 9_000
            case .cdr700: CD.nominalCalibration.clusters(toRadius: 32)
            }
        case .halfDisc:
            switch format {
            case .bdr25: 190_928
            case .dvdr47: 34_000
            case .cdr700: CD.nominalCalibration.clusters(toRadius: 45)
            }
        case .full: format.clustersPerLayer
        }
    }

    /// Presets offered in the Burn sheet for a real BD-R (wide enough to see).
    public static let hardwarePresets: [DiscSpan] = [.quickRing, .halfDisc, .full, .band]
}

/// Radial layout of a hybrid disc (all radii physical mm).
public struct DiscRadialMap: Sendable, Hashable {
    public var totalClusters: Int
    public var metadataClusters: Int
    public var mediaClusters: Int
    public var hologramClusters: Int
    /// [start, end) cluster ranges.
    public var metadataRange: Range<Int>
    public var mediaRange: Range<Int>
    public var hologramRange: Range<Int>
    public var coveredRadiusMm: ClosedRange<Double>
    public var metadataRadiusMm: ClosedRange<Double>
    public var mediaRadiusMm: ClosedRange<Double>?
    public var hologramRadiusMm: ClosedRange<Double>
    /// True when Smart Outer-Ring Trim shortened a `.full` disc while keeping exact 1:1 physical coordinates.
    public var isTrimmed1to1: Bool = false
    /// Also true for a CD calibration spoke and for an enabled trim that found no blank margin.
    public var usesDirectPhysicalRadius: Bool = false

    /// Physical bounds of the texture. A short burn fits the entire design inside the written band.
    public func previewFieldRadii(_ field: HologramField) -> ClosedRange<Double> {
        usesDirectPhysicalRadius ? field.rMinMm...max(field.rMinMm, field.rMaxMm) : coveredRadiusMm
    }

    /// Keep the project medium even before a probe, or after ejection.
    public var discFormat: DiscFormat = .bdr25

    public var fits: Bool { totalClusters <= BD.clustersPerLayer && hologramClusters >= 0 }

    /// Physical radial width of the written band (mm).
    public var coveredWidthMm: Double { coveredRadiusMm.upperBound - coveredRadiusMm.lowerBound }

    /// Estimated writing time, excluding preparation and finalization.
    public func estimatedBurnSeconds(speed: BurnSpeed, probe: DiscProbe? = nil) -> Double {
        let oneX = discFormat.oneXKilobytesPerSecond
        let multiplier: Double
        if speed == .max, probe?.detectedDiscFormat == discFormat,
           let maximum = probe?.maxWriteSpeedKBs, maximum > 0 {
            multiplier = Double(maximum) / oneX
        } else {
            multiplier = speed == .max && discFormat == .dvdr47 ? 8 : Double(speed.rawValue)
        }
        // CD reports 2352 raw bytes per sector but the ISO holds only 2048.
        let bytesPerSecond = discFormat == .cdr700 ? 75 * Double(BD.bytesPerSector) : oneX * 1000
        return Double(totalClusters) * Double(BD.payloadBytesPerCluster) / (bytesPerSecond * multiplier)
    }
}

/// A multi-layer hybrid hologram disc project.
/// How the composition is turned into recorded marks.
public enum HologramRenderStyle: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    /// Normal-mapped 1-7PP grating relief with continuous 3D facet shading.
    case sculpted3D
    /// 5-view FISTA stereo light-field across tilt angles & left/right eyes.
    case stereoParallax3D
    /// High-contrast flat 2D diffraction for sharp logos & graphic text.
    case crispHologram

    /// Backward-compatible alias for legacy code that referenced `.deepParallax`.
    public static let deepParallax: HologramRenderStyle = .sculpted3D

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .sculpted3D: "3D Sculpted"
        case .stereoParallax3D: "3D Stereo"
        case .crispHologram: "2D Crisp"
        }
    }

    public var subtitle: String {
        switch self {
        case .sculpted3D: "Normal-mapped 1-7PP grating relief with continuous 3D shading & directional glints"
        case .stereoParallax3D: "Straight-on binocular stereo light-field — crisp left/right eye depth under a compact white light"
        case .crispHologram: "High-contrast flat 2D diffraction for sharp logos & graphic text"
        }
    }

    public static func decodeTolerant(_ raw: String) -> HologramRenderStyle? {
        switch raw {
        case "sculpted3D", "deepParallax": return .sculpted3D
        case "stereoParallax3D": return .stereoParallax3D
        case "crispHologram": return .crispHologram
        default: return nil
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let decoded = Self.decodeTolerant(raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown HologramRenderStyle raw value: \(raw)"
            )
        }
        self = decoded
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// One sector of the 6-sector Vernier shear sweep in `HOLODISC_CAL_V1`.
public struct CalibrationVernierSector: Sendable, Hashable {
    /// Pre-sheared target trim in degrees (e.g. `-20, -10, 0, +10, +20, +30`).
    /// When burned onto a spindle whose true CW warp equals `shearDeg`, this sector's
    /// ticks stand straight radial.
    public var shearDeg: Double
    /// Etched angular label (`"-20"`, `"-10"`, `"0"`, `"+10"`, `"+20"`, `"+30"`).
    public var label: String
    /// Polar angle (deg, CCW from +X) of the sector center spoke.
    public var centerAngleDeg: Double
    /// Polar angles (deg) of the pre-sheared Vernier ticks inside this sector.
    public var tickAnglesDeg: [Double]
    /// Polar angle (deg) of the etched angular label inside the outer ring band.
    public var labelAngleDeg: Double
    /// Whether the curved label reads along the bottom arc (`flipForBottomArc`).
    public var flipLabelForBottomArc: Bool

    public init(shearDeg: Double, label: String, centerAngleDeg: Double, tickAnglesDeg: [Double],
                labelAngleDeg: Double, flipLabelForBottomArc: Bool) {
        self.shearDeg = shearDeg
        self.label = label
        self.centerAngleDeg = centerAngleDeg
        self.tickAnglesDeg = tickAnglesDeg
        self.labelAngleDeg = labelAngleDeg
        self.flipLabelForBottomArc = flipLabelForBottomArc
    }
}

public struct DiscProject: Sendable, Hashable {
    @discardableResult
    public mutating func groupLayers(_ ids: Set<UUID>) -> Bool {
        let members = layers.indices.filter { ids.contains(layers[$0].id) }
        guard members.count >= 2, members.count == ids.count,
              members.allSatisfy({ layers[$0].canGroup }) else { return false }
        let group = LayerGroup()
        for index in members { layers[index].group = group }
        return true
    }

    public mutating func updateGroup(_ id: UUID, repeatCount: Int, spacing: Double) {
        let group = LayerGroup(id: id, repeatCount: repeatCount, spacing: spacing)
        for index in layers.indices where layers[index].group?.id == id {
            layers[index].group = group
        }
    }

    /// Match the portable editor when a member is deleted or a project is imported.
    /// The first eligible member supplies the group's shared settings.
    public mutating func normalizeGroups() {
        var groups: [UUID: LayerGroup] = [:]
        var multiple = Set<UUID>()
        for layer in layers where layer.fillMode == .ring || layer.kind == .curvedText3D {
            guard let group = layer.group else { continue }
            if groups[group.id] == nil { groups[group.id] = group }
            else { multiple.insert(group.id) }
        }
        for index in layers.indices {
            guard let id = layers[index].group?.id else { continue }
            let eligible = layers[index].fillMode == .ring || layers[index].kind == .curvedText3D
            layers[index].group = eligible && multiple.contains(id) ? groups[id] : nil
        }
    }

    public mutating func ungroup(_ id: UUID) {
        for index in layers.indices where layers[index].group?.id == id {
            layers[index].group = nil
        }
    }


    public var title: String
    public var layers: [DiscLayer]
    public var mediaFiles: [MediaFile]
    public var mediaPosition: MediaPosition
    /// Multi-view count (8–36).
    public var views: Int
    public var lightElevationDeg: Double
    public var lightAzimuthDeg: Double
    public var discSpan: DiscSpan
    /// Tilt-angle animation (static 3-D depth by default).
    public var animation: DiscAnimation
    /// 3D Sculpted (default), 3D Parallax stereo light-field, or 2D Crisp art.
    public var renderStyle: HologramRenderStyle
    /// Real BD-R stock the spiral is fitted to.
    public var mediaPreset: BluRayMediaPreset
    /// Per-spindle spiral straightness calibration (observed CW lean in degrees;
    /// `+20°` compensates outer shapes leaning 20° clockwise toward the rim).
    public var spiralShearTrimDeg: Double = 0
    /// When enabled on `.full` discs, stops writing after the outermost active
    /// artwork ring + guard margin while strictly preserving 1:1 physical coordinates.
    public var trimUnusedOuterMargin: Bool = false
    /// Optional binocular stereo view preset for `.stereoParallax3D` (when set, enables
    /// continuous-frequency 32-carrier FISTA + RayInk 17PP Viterbi trellis synthesis).
    public var stereoViewPreset: StereoViewPreset? = nil
    /// Projection geometry for `.stereoParallax3D` (defaults to global upright `+x̂`).
    public var stereoProjectionMode: StereoProjectionMode = .uprightTopArc
    /// Optional multi-disc holographic wall grid (`cols × rows`, up to 12×12 = 144 discs).
    public var tileGrid: TileGridConfig? = nil
    /// Resolved optical disc format implied by `mediaPreset`.
    public var discFormat: DiscFormat { mediaPreset.discFormat }

    /// Resolved cluster count for the ISO / burn.
    public var discClusters: Int {
        if discFormat == .cdr700 {
            return cdDiscClusters(calibration: CD.nominalCalibration)
        }
        if let fixed = discSpan.fixedClusters(for: discFormat) {
            return min(discFormat.clustersPerLayer, max(fixed, minimumClusters))
        }
        return autoFitClusters
    }

    private func cdDiscClusters(calibration: CD.Calibration) -> Int {
        let count = switch discSpan {
        case .quickRing: calibration.clusters(toRadius: 32)
        case .halfDisc: calibration.clusters(toRadius: 45)
        case .full: CD.clustersPerLayer
        default: discSpan.fixedClusters(for: .cdr700) ?? CD.clustersPerLayer
        }
        return min(CD.clustersPerLayer, max(minimumClusters, count))
    }

    public init(title: String = "HOLODISC", layers: [DiscLayer] = [], mediaFiles: [MediaFile] = [],
                mediaPosition: MediaPosition = .inner, views: Int = 16, lightElevationDeg: Double = 35,
                lightAzimuthDeg: Double = 225, discSpan: DiscSpan = .band, animation: DiscAnimation = DiscAnimation(),
                renderStyle: HologramRenderStyle = .sculpted3D, mediaPreset: BluRayMediaPreset = .verbatimHTL,
                spiralShearTrimDeg: Double = 0, trimUnusedOuterMargin: Bool = false,
                stereoViewPreset: StereoViewPreset? = nil,
                stereoProjectionMode: StereoProjectionMode = .uprightTopArc,
                tileGrid: TileGridConfig? = nil) {
        self.animation = animation
        self.renderStyle = renderStyle
        self.mediaPreset = mediaPreset
        self.spiralShearTrimDeg = spiralShearTrimDeg
        self.trimUnusedOuterMargin = trimUnusedOuterMargin
        self.stereoViewPreset = stereoViewPreset
        self.stereoProjectionMode = stereoProjectionMode
        self.tileGrid = tileGrid
        self.title = title
        self.layers = layers
        self.mediaFiles = mediaFiles
        self.mediaPosition = mediaPosition
        self.views = views
        self.lightElevationDeg = lightElevationDeg
        self.lightAzimuthDeg = lightAzimuthDeg
        self.discSpan = discSpan
    }

    /// Starter composition: sculpted 3-D star at the centre band + curved 3-D text
    /// "HOLODISC · 2026" arcing around the top rim.
    public static func starter() -> DiscProject {
        DiscProject(layers: [
            DiscLayer(name: "Star", content: .model3D(StarterModel.star.mesh), radiusMm: 40, angleDeg: 270, scale: 11,
                      depthScale: 0.6, carrierPeriodUm: 1.19),
            DiscLayer(name: "HOLODISC · 2026",
                      content: .curvedText3D(CurvedTextSpec(text: "HOLODISC · 2026", fontSizeMm: 5.6,
                                                            trackingEm: 0.12, extrusionDepthMm: 1.4)),
                      radiusMm: 50, angleDeg: 90, scale: 1, curveAroundDisc: true, curveStrength: 1,
                      carrierPeriodUm: 1.02),
        ], renderStyle: .sculpted3D)
    }

    /// Canonical title of the true 3D rotating parallax depth showcase disc.
    public static let rotating3DShowcaseTitle = "HOLODISC_3D_DEPTH_V1"

    /// Full-disc (`24–58 mm`) true 3D rotating parallax showcase (`HOLODISC_3D_DEPTH_V1`):
    /// - **6 large `~24 mm` open-frame cube + floating crystal sculptures** placed around
    ///   `r = 41 mm` (filling `r = 27…55 mm`) at `0°, 60°, 120°, 180°, 240°, 300°`, upright
    ///   when each sector is held at 12 o'clock and stepped in `60°` 3D yaw increments for a
    ///   full `360°` turntable progression around the disc (`pitch3DDeg = 22°`, `depthScale = 1.6`).
    /// - **4-frame `.turn3D` tilt flipbook** (`−36° → +36°` yaw sweep across the calibrated
    ///   `7T…16T` Phone LED carrier peak band) with 4-level FISTA shaded relief.
    /// - **Subtle inner & outer framing ring hairlines** (`r = 25.5 mm`, `r = 56.5 mm`) that
    ///   anchor the horizon cleanly while the 6 3D cubes turn inside.
    public static func rotating3DShowcase(preset: BluRayMediaPreset = .cmcmagBA5,
                                          shearTrimDeg: Double = -3.0) -> DiscProject {
        let cubeCrystal = ShapeLibrary.hologramCubeAndCrystal()
        var layers: [DiscLayer] = []

        // Subtle inner/outer framing ring hairlines (anchored across tilt frames).
        let hairlineHalfThicknessMm = 0.28
        for (label, radius) in [("Inner Frame Ring", 25.5), ("Outer Frame Ring", 56.5)] {
            let segmentScale = radius * .pi / 12.0 * 1.01
            let halfHeight = Float(hairlineHalfThicknessMm / segmentScale)
            let arcMesh = ShapeLibrary.calibrationArcSegment(halfWidth: 1.0, halfHeight: halfHeight, halfDepth: 0.04)
            layers.append(DiscLayer(
                name: label,
                content: .model3D(arcMesh),
                radiusMm: radius,
                angleDeg: 15,
                scale: segmentScale,
                depthScale: 0.4,
                curveAroundDisc: true,
                curveStrength: 1.0,
                carrierPeriodUm: 0.90,
                repeatCount: 12,
                symmetryMode: .radial
            ))
        }

        // 6 bold 3D cube-crystal sectors around 360° (each upright at 12 o'clock,
        // stepping yaw3DDeg by 60° per sector and sweeping ±36° across the 4 tilt views).
        for k in 0..<6 {
            let angle = Double(k) * 60.0
            layers.append(DiscLayer(
                name: "3D Cube Crystal \(k + 1) (\(Int(angle))°)",
                content: .model3D(cubeCrystal),
                radiusMm: 41.0,
                angleDeg: angle,
                scale: 9.5,
                rotationDeg: 0,
                yaw3DDeg: angle,
                pitch3DDeg: 22.0,
                roll3DDeg: 0,
                depthScale: 1.6,
                curveAroundDisc: false,
                carrierPeriodUm: 1.19
            ))
        }

        return DiscProject(
            title: rotating3DShowcaseTitle,
            layers: layers,
            views: 1,
            lightElevationDeg: 46,
            lightAzimuthDeg: 225,
            discSpan: .full,
            animation: DiscAnimation(mode: .tiltFlipbook, preset: .turn3D, frameCount: 4, illuminant: .phoneLED),
            renderStyle: .sculpted3D,
            mediaPreset: preset,
            spiralShearTrimDeg: shearTrimDeg
        )
    }

    /// Creates and writes a `HOLODISC_3D_DEPTH_V1` `.holodisc` project package at `url`.
    @discardableResult
    public static func createRotating3DShowcasePackage(at url: URL,
                                                       preset: BluRayMediaPreset = .cmcmagBA5,
                                                       shearTrimDeg: Double = -3.0) throws -> DiscProject {
        let project = rotating3DShowcase(preset: preset, shearTrimDeg: shearTrimDeg)
        try ProjectStore.save(project, to: url)
        return project
    }

    /// Canonical title of the true binocular stereo showcase disc (`HOLODISC_STEREO_V2`).
    public static let trueStereoShowcaseTitle = "HOLODISC_STEREO_V2"

    /// Full-disc (`24–58 mm`) true binocular stereo showcase (`HOLODISC_STEREO_V2`):
    /// - **Upright open-frame cube + floating crystal** centered in the 12-o'clock window
    ///   (`r = 41 mm, angleDeg = 90°`), straddling the disc plane (`zOffsetMm = -14.0`,
    ///   `depthScale = 1.6`) to halve white-light blur, with all `z > 0` foreground strictly
    ///   inside `r ∈ [31, 51] mm` to eliminate stereo window violation.
    /// - **Razor-sharp `z = 0.00 mm` ground reticle ring anchor** on the disc surface as a
    ///   zero-blur convergence reference framing the floating sculpture.
    /// - **Global horizontal stereopsis (`.uprightTopArc`)** + `StereoViewPreset` (default
    ///   `.ultraBrightPair`: `[-6.0°, +6.0°]` on eye-matched `13.40T`/`10.10T` carriers over a
    ///   `6.00T` deep-UV dark field) synthesized with the RayInk-class 17PP Viterbi trellis.
    public static func trueStereoShowcase(preset: BluRayMediaPreset = .cmcmagBA5,
                                          shearTrimDeg: Double = -3.0,
                                          viewPreset: StereoViewPreset = .ultraBrightPair) -> DiscProject {
        let reticle = ShapeLibrary.stereoDepthReticle()
        let cubeCrystal = ShapeLibrary.hologramCubeAndCrystal()

        let layers: [DiscLayer] = [
            // Razor-sharp z = 0.00 mm contact reticle ring (top surface sits at exact z = 0.000 mm,
            // zero stereo disparity, zero optical blur).
            DiscLayer(
                name: "Depth Anchor Reticle (z = 0)",
                content: .model3D(reticle),
                radiusMm: 41.0,
                angleDeg: 90.0,
                scale: 11.2,
                rotationDeg: 0,
                depthScale: 0.25,
                zOffsetMm: -0.0112,
                curveAroundDisc: false,
                carrierPeriodUm: 0.90
            ),
            // Upright 3D cube + floating crystal straddling z ∈ [-14, +18] mm with foreground
            // strictly inside r ∈ [31, 51] mm.
            DiscLayer(
                name: "True Stereo Cube Crystal",
                content: .model3D(cubeCrystal),
                radiusMm: 41.0,
                angleDeg: 90.0,
                scale: 6.2,
                rotationDeg: 0,
                yaw3DDeg: 28.0,
                pitch3DDeg: 20.0,
                roll3DDeg: 0,
                depthScale: 1.6,
                zOffsetMm: -14.0,
                curveAroundDisc: false,
                carrierPeriodUm: 1.19
            ),
        ]

        return DiscProject(
            title: trueStereoShowcaseTitle,
            layers: layers,
            views: 1,
            lightElevationDeg: 46,
            lightAzimuthDeg: 225,
            discSpan: .full,
            animation: DiscAnimation(mode: .static3D, preset: nil, frameCount: viewPreset.viewAnglesDeg.count,
                                     illuminant: viewPreset.recommendedIlluminant),
            renderStyle: .stereoParallax3D,
            mediaPreset: preset,
            spiralShearTrimDeg: shearTrimDeg,
            stereoViewPreset: viewPreset,
            stereoProjectionMode: .uprightTopArc
        )
    }

    /// Creates and writes a `HOLODISC_STEREO_V2` `.holodisc` project package at `url`.
    @discardableResult
    public static func createTrueStereoShowcasePackage(at url: URL,
                                                       preset: BluRayMediaPreset = .cmcmagBA5,
                                                       shearTrimDeg: Double = -3.0,
                                                       viewPreset: StereoViewPreset = .ultraBrightPair) throws -> DiscProject {
        let project = trueStereoShowcase(preset: preset, shearTrimDeg: shearTrimDeg, viewPreset: viewPreset)
        try ProjectStore.save(project, to: url)
        return project
    }

    /// Canonical title of the full-disc calibration diagnostic pattern.
    public static let calibrationDiagnosticTitle = "HOLODISC_CAL_V1"
    /// Concentric radius target rings (mm) spanning the full writable BD-R annulus (`24–58 mm`).
    public static let calibrationDiagnosticRingRadiiMm: [Double] = [26, 33, 40, 47, 54]
    /// Six 60° Vernier shear sweep sectors (`-20°` … `+30°`), ordered clockwise from 12 o'clock.
    /// Each sector places two pre-sheared radial test ticks at `center ± 15°` (straddling its
    /// center straight spoke across `r = 34.5…45.5 mm`) and an etched label at `r = 50.5 mm`
    /// completely clear of clock spokes and `"HOLODISC_CAL_V1"`.
    public static let calibrationDiagnosticVernierSectors: [CalibrationVernierSector] = [
        CalibrationVernierSector(shearDeg: -20, label: "-20", centerAngleDeg: 60, tickAnglesDeg: [45, 75],
                                 labelAngleDeg: 45, flipLabelForBottomArc: false),
        CalibrationVernierSector(shearDeg: -10, label: "-10", centerAngleDeg: 0, tickAnglesDeg: [345, 15],
                                 labelAngleDeg: 15, flipLabelForBottomArc: false),
        CalibrationVernierSector(shearDeg: 0, label: "0", centerAngleDeg: 300, tickAnglesDeg: [285, 315],
                                 labelAngleDeg: 315, flipLabelForBottomArc: true),
        CalibrationVernierSector(shearDeg: 10, label: "+10", centerAngleDeg: 240, tickAnglesDeg: [225, 255],
                                 labelAngleDeg: 225, flipLabelForBottomArc: true),
        CalibrationVernierSector(shearDeg: 20, label: "+20", centerAngleDeg: 180, tickAnglesDeg: [165, 195],
                                 labelAngleDeg: 165, flipLabelForBottomArc: false),
        CalibrationVernierSector(shearDeg: 30, label: "+30", centerAngleDeg: 120, tickAnglesDeg: [105, 135],
                                 labelAngleDeg: 135, flipLabelForBottomArc: false),
    ]

    /// Full-disc (`24–58 mm`) `HOLODISC_CAL_V1` calibration diagnostic disc:
    /// - **12 straight clock spokes** spanning `r = 25…57 mm` (4 thicker cardinal spokes at
    ///   12, 3, 6, 9 o'clock + 8 hour spokes at every 30°) for radius-dependent twist inspection.
    /// - **5 concentric radius target rings** at `r = 26, 33, 40, 47, 54 mm` plus engraved
    ///   `"HOLODISC_CAL_V1"` label.
    /// - **6-sector Vernier shear sweep** (`-20°, -10°, 0°, +10°, +20°, +30°`) with etched
    ///   angular labels and pre-sheared radial test ticks across `r = 34.5…45.5 mm` so a single
    ///   burn reveals the exact shear trim where ticks stand dead-straight radial.
    public static func calibrationDiagnostic(preset: BluRayMediaPreset = .cmcmagBA5,
                                             shearTrimDeg: Double = 0) -> DiscProject {
        // 12 straight clock spokes spanning r = 25…57 mm (radiusMm 41, scale 16).
        // Cardinal spokes (0°, 90°, 180°, 270°) are ~1.85× wider than the 8 hour spokes.
        let cardinalSpokeMesh = ShapeLibrary.calibrationBar(halfWidth: 0.052, halfHeight: 1.0, halfDepth: 0.04)
        let hourSpokeMesh = ShapeLibrary.calibrationBar(halfWidth: 0.028, halfHeight: 1.0, halfDepth: 0.035)

        var layers: [DiscLayer] = [
            DiscLayer(name: "Cardinal Spokes (4×)", content: .model3D(cardinalSpokeMesh),
                      radiusMm: 41.0, angleDeg: 0, scale: 16.0, depthScale: 0.45,
                      curveAroundDisc: false, carrierPeriodUm: 1.19, repeatCount: 4, symmetryMode: .radial),
            DiscLayer(name: "Hour Spokes (8×)", content: .model3D(hourSpokeMesh),
                      radiusMm: 41.0, angleDeg: 30, scale: 16.0, depthScale: 0.4,
                      curveAroundDisc: false, carrierPeriodUm: 1.19, repeatCount: 4, symmetryMode: .kaleidoscope),
        ]

        // 5 concentric radius target rings (r = 26, 33, 40, 47, 54 mm) with uniform 0.70 mm radial width.
        let ringHalfThicknessMm = 0.35
        for radius in calibrationDiagnosticRingRadiiMm {
            let segmentScale = radius * .pi / 12.0 * 1.01
            let halfHeight = Float(ringHalfThicknessMm / segmentScale)
            let arcMesh = ShapeLibrary.calibrationArcSegment(halfWidth: 1.0, halfHeight: halfHeight, halfDepth: 0.04)
            layers.append(DiscLayer(
                name: "Radius Ring \(Int(radius)) mm",
                content: .model3D(arcMesh),
                radiusMm: radius,
                angleDeg: 15,
                scale: segmentScale,
                depthScale: 0.4,
                curveAroundDisc: true,
                curveStrength: 1.0,
                carrierPeriodUm: 0.90,
                repeatCount: 12,
                symmetryMode: .radial
            ))
        }

        // Legible engraved title label in the 47–54 mm outer band.
        layers.append(DiscLayer(
            name: calibrationDiagnosticTitle,
            content: .curvedText3D(CurvedTextSpec(
                text: calibrationDiagnosticTitle,
                fontSizeMm: 3.6,
                trackingEm: 0.10,
                extrusionDepthMm: 1.4
            )),
            radiusMm: 50.5,
            angleDeg: 90,
            scale: 1.0,
            curveAroundDisc: true,
            curveStrength: 1.0,
            carrierPeriodUm: 0.65
        ))

        // 6-sector Vernier shear sweep (-20°, -10°, 0°, +10°, +20°, +30°):
        // pre-sheared ticks spanning r = 34.5…45.5 mm (centered at rRef = 40 mm) + etched labels at r = 50.5 mm.
        let vernierRadiusMm = BluRaySpiralGeometry.calibrationRefRadiusMm
        for sector in calibrationDiagnosticVernierSectors {
            let offsets = sector.tickAnglesDeg.map { tickAngle -> Double in
                var delta = tickAngle - sector.centerAngleDeg
                while delta > 180 { delta -= 360 }
                while delta < -180 { delta += 360 }
                return delta
            }
            let tickMesh = ShapeLibrary.calibrationVernierSectorMesh(
                shearDeg: sector.shearDeg,
                radiusMm: vernierRadiusMm,
                radialHalfSpanMm: 5.5,
                halfWidthMm: 0.55,
                angularOffsetsDeg: offsets,
                halfDepthMm: 0.25,
                segments: 12
            )
            layers.append(DiscLayer(
                name: "Vernier \(sector.label)° Ticks",
                content: .model3D(tickMesh),
                radiusMm: vernierRadiusMm,
                angleDeg: sector.centerAngleDeg,
                scale: 1.0,
                depthScale: 1.0,
                curveAroundDisc: true,
                curveStrength: 1.0,
                carrierPeriodUm: 1.02
            ))
            layers.append(DiscLayer(
                name: "Vernier \(sector.label)° Label",
                content: .curvedText3D(CurvedTextSpec(
                    text: sector.label,
                    fontSizeMm: 3.8,
                    trackingEm: 0.08,
                    extrusionDepthMm: 1.4,
                    flipForBottomArc: sector.flipLabelForBottomArc
                )),
                radiusMm: 50.5,
                angleDeg: sector.labelAngleDeg,
                scale: 1.0,
                curveAroundDisc: true,
                curveStrength: 1.0,
                carrierPeriodUm: 1.02
            ))
        }

        return DiscProject(
            title: calibrationDiagnosticTitle,
            layers: layers,
            views: 1,
            discSpan: .full,
            renderStyle: .crispHologram,
            mediaPreset: preset,
            spiralShearTrimDeg: shearTrimDeg
        )
    }

    /// Standalone vector SVG representation of `HOLODISC_CAL_V1` in physical disc millimetres
    /// (`viewBox="-60 -60 120 120"`, +Y up on disc mapped to SVG `-y`) for inspection, printing,
    /// or relief rasterization verification.
    public static func calibrationDiagnosticSVG(preset: BluRayMediaPreset = .cmcmagBA5,
                                                shearTrimDeg: Double = 0,
                                                sizePx: Int = 1024) -> String {
        func fmt(_ v: Double) -> String { String(format: "%.3f", v) }
        func svgXY(r: Double, deg: Double) -> (x: Double, y: Double) {
            let rad = deg * .pi / 180.0
            return (r * cos(rad), -r * sin(rad))
        }

        let side = max(128, sizePx)
        var lines: [String] = [
            #"<svg xmlns="http://www.w3.org/2000/svg" width="\#(side)" height="\#(side)" viewBox="-60 -60 120 120">"#,
            #"  <title>\#(calibrationDiagnosticTitle) (\#(preset.rawValue), trim \#(fmt(shearTrimDeg)) deg)</title>"#,
            ##"  <g fill="none" stroke="#000000" stroke-linecap="butt">"##,
        ]

        // 12 straight clock spokes spanning r = 25…57 mm (cardinal thicker than hour spokes).
        for k in 0..<12 {
            let deg = Double(k) * 30.0
            let isCardinal = k % 3 == 0
            let p0 = svgXY(r: 25.0, deg: deg)
            let p1 = svgXY(r: 57.0, deg: deg)
            let width = isCardinal ? 1.66 : 0.90
            lines.append(#"    <line x1="\#(fmt(p0.x))" y1="\#(fmt(p0.y))" x2="\#(fmt(p1.x))" y2="\#(fmt(p1.y))" stroke-width="\#(fmt(width))"/>"#)
        }

        // 5 concentric radius target rings.
        for r in calibrationDiagnosticRingRadiiMm {
            lines.append(#"    <circle cx="0" cy="0" r="\#(fmt(r))" stroke-width="0.70"/>"#)
        }

        // 6-sector Vernier pre-sheared ticks (r = 34.5…45.5 mm).
        let rRef = BluRaySpiralGeometry.calibrationRefRadiusMm
        for sector in calibrationDiagnosticVernierSectors {
            let tanS = tan(sector.shearDeg * .pi / 180.0)
            for baseDeg in sector.tickAnglesDeg {
                var pts: [String] = []
                for step in 0...12 {
                    let r = 34.5 + 11.0 * Double(step) / 12.0
                    let dThetaDeg = ((r - rRef) / rRef) * tanS * 180.0 / .pi
                    let p = svgXY(r: r, deg: baseDeg + dThetaDeg)
                    pts.append("\(fmt(p.x)),\(fmt(p.y))")
                }
                lines.append(#"    <polyline points="\#(pts.joined(separator: " "))" stroke-width="1.10"/>"#)
            }
        }
        lines.append("  </g>")

        // Engraved labels.
        lines.append(##"  <g fill="#000000" font-family="Helvetica Neue, sans-serif" font-weight="bold" text-anchor="middle" dominant-baseline="central">"##)
        let titlePos = svgXY(r: 50.5, deg: 90.0)
        lines.append(#"    <text x="\#(fmt(titlePos.x))" y="\#(fmt(titlePos.y))" font-size="3.6">\#(calibrationDiagnosticTitle)</text>"#)
        for sector in calibrationDiagnosticVernierSectors {
            let p = svgXY(r: 50.5, deg: sector.labelAngleDeg)
            lines.append(#"    <text x="\#(fmt(p.x))" y="\#(fmt(p.y))" font-size="3.8">\#(sector.label)</text>"#)
        }
        lines.append("  </g>")
        lines.append("</svg>")
        return lines.joined(separator: "\n")
    }

    /// Creates and writes a `HOLODISC_CAL_V1` `.holodisc` project package at `url` (testable / CLI helper).
    @discardableResult
    public static func createCalibrationDiagnosticPackage(at url: URL,
                                                          preset: BluRayMediaPreset = .cmcmagBA5,
                                                          shearTrimDeg: Double = 0) throws -> DiscProject {
        let project = calibrationDiagnostic(preset: preset, shearTrimDeg: shearTrimDeg)
        try ProjectStore.save(project, to: url)
        return project
    }

    /// A separate test image. Only the displayed medium and spiral adjustment carry over.
    public func calibrationProject() -> DiscProject {
        Self.calibrationSpokes(preset: mediaPreset, shearTrimDeg: spiralShearTrimDeg)
    }

    /// A Quick ring with twelve clock spokes, two bounding rings and reference
    /// ticks. CD uses its own 35–45 mm pattern. Write time depends on the drive.
    public static func calibrationSpokes(preset: BluRayMediaPreset = .verbatimHTL,
                                         shearTrimDeg: Double = 0) -> DiscProject {
        if preset == .cdR700 { return cdRWCalibrationSpoke(shearTrimDeg: shearTrimDeg) }
        let spokeMesh = ShapeLibrary.calibrationBar(halfWidth: 0.045, halfHeight: 1.0, halfDepth: 0.04)
        let hashMesh = ShapeLibrary.calibrationBar(halfWidth: 0.14, halfHeight: 1.0, halfDepth: 0.04)
        let innerArcMesh = ShapeLibrary.calibrationArcSegment(halfWidth: 1.0, halfHeight: 0.08, halfDepth: 0.04)
        let outerArcMesh = ShapeLibrary.calibrationArcSegment(halfWidth: 1.0, halfHeight: 0.04, halfDepth: 0.04)
        return DiscProject(
            title: "CALIBRATION",
            layers: [
                DiscLayer(name: "Clock Spokes (12×)", content: .model3D(spokeMesh),
                          radiusMm: 41.0, angleDeg: 0, scale: 15.0, depthScale: 0.4,
                          curveAroundDisc: false, carrierPeriodUm: 1.19, repeatCount: 12, symmetryMode: .radial),
                DiscLayer(name: "±15° Reference Ticks", content: .model3D(hashMesh),
                          radiusMm: 53.0, angleDeg: 15, scale: 3.0, depthScale: 0.4,
                          curveAroundDisc: false, carrierPeriodUm: 1.02, repeatCount: 12, symmetryMode: .radial),
                DiscLayer(name: "Inner Bounding Ring", content: .model3D(innerArcMesh),
                          radiusMm: 26.0, angleDeg: 15, scale: 6.85, depthScale: 0.4,
                          curveAroundDisc: true, curveStrength: 1.0, carrierPeriodUm: 0.90, repeatCount: 12, symmetryMode: .radial),
                DiscLayer(name: "Outer Bounding Ring", content: .model3D(outerArcMesh),
                          radiusMm: 56.0, angleDeg: 15, scale: 14.70, depthScale: 0.4,
                          curveAroundDisc: true, curveStrength: 1.0, carrierPeriodUm: 0.90, repeatCount: 12, symmetryMode: .radial),
            ],
            views: 1,
            discSpan: .quickRing,
            renderStyle: .crispHologram,
            mediaPreset: preset,
            spiralShearTrimDeg: shearTrimDeg
        )
    }

    public static let cdRWCalibrationSpokeTitle = "CD-RW Calibration Spoke"

    public static func cdRWCalibrationSpoke(shearTrimDeg: Double = 0) -> DiscProject {
        let spoke = ShapeLibrary.calibrationBar(halfWidth: 0.06, halfHeight: 1, halfDepth: 0.04)
        return DiscProject(
            title: cdRWCalibrationSpokeTitle,
            layers: [DiscLayer(name: cdRWCalibrationSpokeTitle, content: .model3D(spoke),
                               radiusMm: 40, angleDeg: 90, scale: 5, curveAroundDisc: false,
                               repeatCount: 12, symmetryMode: .radial)],
            views: 1, discSpan: .halfDisc, renderStyle: .crispHologram,
            mediaPreset: .cdR700, spiralShearTrimDeg: shearTrimDeg
        )
    }

    public var mediaBytes: Int64 { mediaFiles.reduce(0) { $0 + $1.sizeBytes } }

    /// Sectors a file occupies (at least one).
    static func sectors(_ bytes: Int64) -> Int { max(1, Int((bytes + 2047) / 2048)) }

    public var mediaSectors: Int { mediaFiles.reduce(0) { $0 + Self.sectors($1.sizeBytes) } }
    public var mediaClusters: Int { (mediaSectors + BD.sectorsPerCluster - 1) / BD.sectorsPerCluster }

    /// Smallest disc that holds metadata + media + 32 hologram clusters.
    public var minimumClusters: Int { 2 + HybridISOLayout.estimatedMetadataClusters(self) + mediaClusters }

    /// Auto-fit fills the full single layer (25 GB BD-R or 4.7 GB DVD-R), so media
    /// never squeezes the hologram into a sub-millimetre band.
    public var autoFitClusters: Int {
        discFormat.clustersPerLayer
    }

    /// Outer physical radius (mm) written when Smart Outer-Ring Trim is active
    /// on a `.full` disc; returns `BD.outerRadiusMm` otherwise or when `field`
    /// has no active content.
    public func trimmedOuterRadiusMm(field: HologramField?) -> Double {
        guard trimUnusedOuterMargin, discSpan == .full, let active = field?.activeOuterRadiusMm() else {
            return BD.outerRadiusMm
        }
        return min(BD.outerRadiusMm, max(BD.innerRadiusMm, active))
    }

    /// Resolved cluster count, applying Smart Outer-Ring Trim when enabled on
    /// `.full` discs while preserving exact 1:1 physical coordinates.
    public func discClusters(activeOuterRadiusMm: Double?, cdCalibration: CD.Calibration = CD.nominalCalibration) -> Int {
        guard trimUnusedOuterMargin, discSpan == .full, let active = activeOuterRadiusMm else {
            return discFormat == .cdr700 ? cdDiscClusters(calibration: cdCalibration) : discClusters
        }
        let clamped = min(BD.outerRadiusMm, max(BD.innerRadiusMm, active))
        let mediaTail = mediaPosition == .outer ? mediaClusters : 0
        let clustersToOuter: Int
        switch discFormat {
        case .cdr700: clustersToOuter = cdCalibration.clusters(toRadius: clamped)
        case .dvdr47: clustersToOuter = DVD.geometry.clustersToRadius(clamped)
        case .bdr25: clustersToOuter = BD.geometry.clustersToRadius(clamped)
        }
        let trimmed = clustersToOuter + mediaTail
        return min(discFormat.clustersPerLayer, max(minimumClusters, trimmed))
    }

    public func radialMap(metadataClusters overrideMeta: Int? = nil,
                          activeOuterRadiusMm: Double? = nil,
                          cdCalibration: CD.Calibration = CD.nominalCalibration) -> DiscRadialMap {
        let inner = discFormat == .cdr700 ? CD.innerRadiusMm : BD.innerRadiusMm
        let maxClusters = discFormat.clustersPerLayer
        let total = discClusters(activeOuterRadiusMm: activeOuterRadiusMm, cdCalibration: cdCalibration)
        let isTrimmed = trimUnusedOuterMargin && discSpan == .full && activeOuterRadiusMm != nil && total < maxClusters
        let calibrationSpoke = discFormat == .cdr700 && layers.contains {
            $0.isVisible && $0.name == Self.cdRWCalibrationSpokeTitle
        }
        let meta = min(total, max(0, overrideMeta ?? HybridISOLayout.estimatedMetadataClusters(self)))
        let media = mediaClusters
        let metaRange = 0..<meta
        let mediaRange: Range<Int>
        let holoRange: Range<Int>
        if mediaFiles.isEmpty {
            mediaRange = meta..<meta
            holoRange = meta..<total
        } else if mediaPosition == .inner {
            mediaRange = meta..<min(total, meta + media)
            holoRange = mediaRange.upperBound..<total
        } else {
            let start = max(meta, total - media)
            mediaRange = start..<total
            holoRange = meta..<start
        }
        func r(_ c: Int) -> Double {
            switch discFormat {
            case .cdr700: cdCalibration.radius(afterClusters: c)
            case .dvdr47: DVD.geometry.radiusAfterClusters(c)
            case .bdr25: BD.geometry.radiusAfterClusters(c)
            }
        }
        return DiscRadialMap(
            totalClusters: total, metadataClusters: meta, mediaClusters: media, hologramClusters: holoRange.count,
            metadataRange: metaRange, mediaRange: mediaRange, hologramRange: holoRange,
            coveredRadiusMm: inner...r(total),
            metadataRadiusMm: inner...r(meta),
            mediaRadiusMm: mediaRange.isEmpty ? nil : r(mediaRange.lowerBound)...r(mediaRange.upperBound),
            hologramRadiusMm: r(holoRange.lowerBound)...max(r(holoRange.lowerBound), r(holoRange.upperBound)),
            isTrimmed1to1: isTrimmed,
            usesDirectPhysicalRadius: (trimUnusedOuterMargin && discSpan == .full) || calibrationSpoke,
            discFormat: discFormat
        )
    }

    /// Map a physical radius of the written band onto design radius
    /// [24, 58] (lab samples squeeze the full design onto a short band;
    /// `directPhysical: true` preserves exact 1:1 `rDesign == rPhys`).
    public static func designRadius(physical: Double, covered: ClosedRange<Double>,
                                    directPhysical: Bool = false) -> Double {
        if directPhysical { return physical }
        let span = max(covered.upperBound - covered.lowerBound, 1e-9)
        return BD.innerRadiusMm + (physical - covered.lowerBound) / span * (BD.outerRadiusMm - BD.innerRadiusMm)
    }

    /// Accurate viewing instructions for a burned disc of this project.
    public var viewingInstruction: String {
        if discFormat == .cdr700 { return CD.effectDescription }
        if renderStyle == .stereoParallax3D && animation.mode == .static3D {
            switch stereoViewPreset {
            case .continuousFullBand8:
                if discFormat == .bdr25 {
                    return "Hold the disc about 35 cm away and look straight at it. Put one small white LED about 55° to the left of your line of sight. Rotate the logo to the top of the disc. If edges look doubled, try moving the disc closer."
                }
                return "Hold straight on at ~35 cm with a single white LED ~40° to the side, or bring a phone LED closer to your head/disc axis to widen the bright sweet spot across 11°–50°."
            case .ultraBrightPair:
                return "Hold the disc straight on at ~35 cm with a single compact white light ~40° to the left."
            case .balancedStereo4:
                return "Hold straight on at ~35 cm under a bright point LED (close to the disc axis for a wider sweet spot) and tilt gently left/right for 4-view parallax."
            case .narrowband8:
                return "Illuminate with a 532 nm narrowband light source at ~35 cm and rock gently for 8-view light-field depth."
            case nil:
                return "Shine a single point light (phone flashlight held near your head/disc axis) onto the data side and tilt gently left/right."
            }
        }
        return "Shine a single point light (phone flashlight held near your head/disc axis) onto the data side and tilt slowly."
    }

    /// Concise 1-line summary of the active hologram style for pre-flight displays.
    public var hologramStyleSummary: String {
        if discFormat == .cdr700 { return CD.effectLabel }
        switch animation.mode {
        case .tiltFlipbook:
            return "\(renderStyle.label) · \(animation.resolvedFrameCount)-frame tilt flipbook"
        case .turntable:
            return "\(renderStyle.label) · \(animation.resolvedFrameCount)-frame turntable"
        case .static3D:
            if renderStyle == .stereoParallax3D {
                if let preset = stereoViewPreset {
                    return "\(renderStyle.label) · \(preset.shortLabel) · \(preset.carrierSummary) on \(preset.darkFieldSummary)"
                }
                return "\(renderStyle.label) · Legacy 5-View · 1-7PP FISTA"
            }
            return "\(renderStyle.label) · \(renderStyle.subtitle)"
        }
    }

    /// Physical tilt-response angles (deg) in `FieldAnimation.posesDeg` for Left, Center,
    /// and Right binocular eye preview on the Metal bench.
    public func stereoEyePreviewTiltDeg() -> (left: Double, center: Double, right: Double) {
        if let preset = stereoViewPreset {
            return preset.eyePreviewTiltDeg(illuminant: animation.illuminant)
        }
        let solver = TiltAnimationSolver(illuminant: animation.illuminant, codebook: .bdr)
        let centers = solver.windowCentersDeg(frames: MultiviewProjector.stereoTiltAnglesDeg.count)
        let right = centers.indices.contains(1) ? centers[1] : -10.0
        let center = centers.indices.contains(2) ? centers[2] : 0.0
        let left = centers.indices.contains(3) ? centers[3] : 10.0
        return (left: left, center: center, right: right)
    }

    /// Media exclusion zone in design radius coordinates.
    public func mediaDesignBand() -> ClosedRange<Double>? {
        let map = radialMap()
        guard let media = map.mediaRadiusMm else { return nil }
        let direct = trimUnusedOuterMargin && discSpan == .full
        let lo = Self.designRadius(physical: media.lowerBound, covered: map.coveredRadiusMm, directPhysical: direct)
        let hi = Self.designRadius(physical: media.upperBound, covered: map.coveredRadiusMm, directPhysical: direct)
        return min(lo, hi)...max(lo, hi)
    }
}
