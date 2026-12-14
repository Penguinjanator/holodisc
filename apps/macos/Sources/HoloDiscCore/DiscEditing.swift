import Foundation
import simd

// MARK: - Camera math shared by the Metal renderer and on-disc gestures

public extension DiscRenderSettings {
    /// Disc → world: tilt about the screen-vertical (+Y) axis, then spin.
    var discModel: simd_float4x4 {
        simd_float4x4.rotationY(Float(tiltDeg * .pi / 180)) * simd_float4x4.rotationZ(Float(spinDeg * .pi / 180))
    }

    func viewProjection(aspect: Float) -> simd_float4x4 {
        let view = simd_float4x4.lookAt(eye: eye, center: .zero, up: SIMD3(0, 0, 1))
        let proj = simd_float4x4.perspective(fovyRadians: 35 * .pi / 180, aspect: aspect, near: 5, far: 2000)
        return proj * view
    }

    /// Disc-plane point (mm) → normalised view coordinates (0…1, y down).
    func viewPoint(disc p: SIMD2<Double>, height: Double = 0, aspect: Float) -> SIMD2<Double>? {
        Self.viewPoint(disc: p, height: height, transform: viewProjection(aspect: aspect) * discModel)
    }

    /// Project multiple guide vertices with one transform per displayed frame.
    static func viewPoint(disc p: SIMD2<Double>, height: Double = 0, transform mvp: simd_float4x4) -> SIMD2<Double>? {
        let clip: SIMD4<Float> = mvp * SIMD4<Float>(Float(p.x), Float(p.y), Float(height), 1)
        guard clip.w > 1e-6 else { return nil }
        let ndc = SIMD2(Double(clip.x / clip.w), Double(clip.y / clip.w))
        return SIMD2((ndc.x + 1) / 2, (1 - ndc.y) / 2)
    }

    /// Normalised view coordinates (0…1, y down) → disc-plane point (mm),
    /// intersecting the pick ray with the (tilted, spun) disc plane lifted to
    /// `height` mm (e.g. the 3-D overlay surface).
    func discPoint(view v: SIMD2<Double>, height: Double = 0, aspect: Float) -> SIMD2<Double>? {
        let inv = simd_inverse(viewProjection(aspect: aspect))
        let ndc = SIMD2(Float(v.x * 2 - 1), Float(1 - v.y * 2))
        func unproject(_ z: Float) -> SIMD3<Float> {
            let w = inv * SIMD4(ndc.x, ndc.y, z, 1)
            return SIMD3(w.x, w.y, w.z) / w.w
        }
        let toLocal = simd_inverse(discModel)
        func local(_ p: SIMD3<Float>) -> SIMD3<Float> {
            let q = toLocal * SIMD4(p, 1)
            return SIMD3(q.x, q.y, q.z)
        }
        let a = local(unproject(0)), b = local(unproject(1))
        let d = b - a
        guard abs(d.z) > 1e-7 else { return nil }
        let t = (Float(height) - a.z) / d.z
        guard t > 0 else { return nil }
        let hit = a + d * t
        return SIMD2(Double(hit.x), Double(hit.y))
    }
}

// MARK: - Hit testing

public enum DiscHitTester {
    /// Topmost visible layer under a disc-plane point (mm), honouring symmetry copies.
    public static func layer(at point: SIMD2<Double>, in layers: [DiscLayer]) -> DiscLayer? {
        hit(at: point, in: layers)?.layer
    }

    /// Topmost visible layer and the specific symmetry copy under a point.
    public static func hit(at point: SIMD2<Double>,
                           in layers: [DiscLayer]) -> (layer: DiscLayer, instance: LayerSymmetryInstance)? {
        for layer in layers.reversed() where layer.isVisible {
            if let instance = matchedInstance(of: layer, at: point) { return (layer, instance) }
        }
        return nil
    }

    public static func contains(_ layer: DiscLayer, _ point: SIMD2<Double>) -> Bool {
        matchedInstance(of: layer, at: point) != nil
    }

    /// The symmetry copy of `layer` under `point`, if any.
    public static func matchedInstance(of layer: DiscLayer, at point: SIMD2<Double>) -> LayerSymmetryInstance? {
        let r = simd_length(point)
        let theta = DiscLayer.normalizedAngle(atan2(point.y, point.x) * 180 / .pi)
        for inst in layer.symmetryInstances {
            let angle = inst.angleDeg
            switch layer.content {
            case .curvedText3D(let spec):
                // Symmetric band so top- and bottom-arc text pick the same way.
                let halfR = max(spec.fontSizeMm * 0.75, 3.2)
                let lo = layer.radiusMm - halfR
                let hi = layer.radiusMm + halfR
                guard r >= lo, r <= hi else { continue }
                let span = spec.arcSpanDeg ?? CurvedText3D.autoArcSpanDeg(spec, radiusMm: layer.radiusMm)
                let half = layer.curveAroundDisc ? span / 2 : atan(span * .pi / 360) * 180 / .pi
                if angularDistance(theta, angle) <= half + 4 { return inst }
            case .model3D, .design2D:
                if layer.fillMode == .cover {
                    if r >= BD.innerRadiusMm && r <= BD.outerRadiusMm {
                        return LayerSymmetryInstance(angleDeg: 0, rotationDeg: layer.rotationDeg)
                    }
                    return nil
                }
                let anchor = SIMD2(cos(angle * .pi / 180), sin(angle * .pi / 180)) * layer.radiusMm
                if simd_distance(anchor, point) <= max(3, layer.scale * 1.1) { return inst }
            }
        }
        return nil
    }

    public static func angularDistance(_ a: Double, _ b: Double) -> Double {
        let d = abs(DiscLayer.normalizedAngle(a) - DiscLayer.normalizedAngle(b))
        return min(d, 360 - d)
    }

    public static func polar(_ p: SIMD2<Double>) -> (radiusMm: Double, angleDeg: Double) {
        (simd_length(p), DiscLayer.normalizedAngle(atan2(p.y, p.x) * 180 / .pi))
    }
}

// MARK: - Snap guides

public struct PolarSnapResult: Sendable, Hashable {
    public var radiusMm: Double
    public var angleDeg: Double
    /// Guide ring the radius locked onto.
    public var ring: Double?
    /// Clock axis (0 / 90 / 180 / 270) the angle locked onto.
    public var axis: Double?
}

public enum PolarSnap {
    /// Inner edge, middle and outer edge of the hologram band.
    public static let rings: [Double] = [24, 41, 58]
    /// 3, 12, 9 and 6 o'clock.
    public static let axes: [Double] = [0, 90, 180, 270]
    public static let angleStepDeg = 15.0
    public static let ringMagnetMm = 2.0
    public static let axisMagnetDeg = 3.0

    public static func snap(radiusMm: Double, angleDeg: Double, enabled: Bool,
                            radiusRange: ClosedRange<Double> = 20...58) -> PolarSnapResult {
        var r = min(radiusRange.upperBound, max(radiusRange.lowerBound, radiusMm))
        var a = DiscLayer.normalizedAngle(angleDeg)
        guard enabled else {
            return PolarSnapResult(radiusMm: r, angleDeg: a, ring: nil, axis: nil)
        }
        var ring: Double?
        var axis: Double?
        if let near = rings.min(by: { abs($0 - r) < abs($1 - r) }), abs(near - r) <= ringMagnetMm {
            r = min(radiusRange.upperBound, max(radiusRange.lowerBound, near))
            ring = near
        }
        a = DiscLayer.normalizedAngle((a / angleStepDeg).rounded() * angleStepDeg)
        if let near = axes.min(by: { DiscHitTester.angularDistance($0, a) < DiscHitTester.angularDistance($1, a) }),
           DiscHitTester.angularDistance(near, a) <= 0.01 {
            a = near
            axis = near
        }
        return PolarSnapResult(radiusMm: r, angleDeg: a, ring: ring, axis: axis)
    }

    /// Nearest guide ring (Snap to Ring action).
    public static func nearestRing(_ radiusMm: Double) -> Double {
        rings.min { abs($0 - radiusMm) < abs($1 - radiusMm) } ?? radiusMm
    }
}

// MARK: - Undo / redo

/// Immutable snapshot stack for ⌘Z / ⇧⌘Z.
public struct StudioHistory<State: Equatable>: Sendable where State: Sendable {
    public private(set) var undoStack: [State] = []
    public private(set) var redoStack: [State] = []
    public var limit: Int

    public init(limit: Int = 100) { self.limit = limit }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    /// Record the state *before* a change.
    public mutating func record(_ before: State) {
        if undoStack.last == before { return }
        undoStack.append(before)
        if undoStack.count > limit { undoStack.removeFirst(undoStack.count - limit) }
        redoStack.removeAll()
    }

    public mutating func undo(current: State) -> State? {
        guard let previous = undoStack.popLast() else { return nil }
        redoStack.append(current)
        return previous
    }

    public mutating func redo(current: State) -> State? {
        guard let next = redoStack.popLast() else { return nil }
        undoStack.append(current)
        return next
    }

    public mutating func clear() {
        undoStack.removeAll()
        redoStack.removeAll()
    }
}

// MARK: - Starter templates

public enum StarterTemplate: String, Sendable, CaseIterable, Identifiable {
    case moonlitCat
    case cyberValkyrie
    case celestialDragon
    case twinKoi
    case animatedTiltEmblem
    case merkabaMandala
    case metatronCube
    case celestialMandala
    case rotating3DDepth
    case trueStereoV2

    /// Curated 9-template gallery shown in Home, Sidebar, and Desktop (excludes technical diagnostic `.trueStereoV2`).
    public static let galleryCases: [StarterTemplate] = [
        .moonlitCat,
        .cyberValkyrie,
        .celestialDragon,
        .twinKoi,
        .animatedTiltEmblem,
        .merkabaMandala,
        .metatronCube,
        .celestialMandala,
        .rotating3DDepth,
    ]

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .moonlitCat: "Moonlit Cat"
        case .cyberValkyrie: "Cyber Valkyrie"
        case .celestialDragon: "Celestial Dragon"
        case .twinKoi: "Twin Koi"
        case .animatedTiltEmblem: "Phoenix Crest"
        case .merkabaMandala: "Merkaba Mandala"
        case .metatronCube: "Metatron's Cube"
        case .celestialMandala: "Sacred Torus Lotus"
        case .rotating3DDepth: "3D Rotating Depth"
        case .trueStereoV2: "True Stereo Showcase"
        }
    }

    public var subtitle: String {
        switch self {
        case .moonlitCat: "High-res sleeping cat over a recessed lunar orbit"
        case .cyberValkyrie: "Chrome android visage & wings over orbital telemetry"
        case .celestialDragon: "Imperial dragon coiling over a celestial compass"
        case .twinKoi: "High-res yin-yang sculpted koi in water ribbons"
        case .animatedTiltEmblem: "Art Nouveau phoenix turning across 4 tilt views"
        case .merkabaMandala: "3D Star Tetrahedra floating over Flower of Life"
        case .metatronCube: "Beveled Metatron's Cube over a 12-fold Seed of Life"
        case .celestialMandala: "12-petal Sacred Lotus over a golden torus vortex"
        case .rotating3DDepth: "6 rotating 3D cube-crystals across 4 tilt views"
        case .trueStereoV2: "Straight-on binocular cube-crystal + z=0 reticle"
        }
    }

    public var symbol: String {
        switch self {
        case .moonlitCat: "cat.fill"
        case .cyberValkyrie: "shield.lefthalf.filled"
        case .celestialDragon: "flame.fill"
        case .twinKoi: "drop.fill"
        case .animatedTiltEmblem: "sparkles"
        case .merkabaMandala: "staroflife.fill"
        case .metatronCube: "hexagon.fill"
        case .celestialMandala: "sun.max"
        case .rotating3DDepth: "rotate.3d"
        case .trueStereoV2: "eyeglasses"
        }
    }

    private static func coverLayer(
        _ mesh: SculptedStarterMesh,
        coverZoom: Double,
        coverOffsetXMm: Double = 0,
        coverOffsetYMm: Double = 0,
        depthScale: Double,
        zOffsetMm: Double,
        carrierPeriodUm: Double,
        spectralTint: LayerSpectralTint
    ) -> DiscLayer {
        DiscLayer(
            name: mesh.label,
            content: .model3D(mesh.mesh),
            radiusMm: 41.0,
            angleDeg: 90,
            scale: 12.0,
            depthScale: depthScale,
            zOffsetMm: zOffsetMm,
            carrierPeriodUm: carrierPeriodUm,
            spectralTint: spectralTint,
            fillMode: .cover,
            coverZoom: coverZoom,
            coverOffsetXMm: coverOffsetXMm,
            coverOffsetYMm: coverOffsetYMm
        )
    }

    private static func stereoProject(title: String, layers: [DiscLayer]) -> DiscProject {
        DiscProject(
            title: title,
            layers: layers,
            renderStyle: .stereoParallax3D,
            stereoViewPreset: .continuousFullBand8,
            stereoProjectionMode: .uprightTopArc
        )
    }

    public func project(title: String = "HOLODISC") -> DiscProject {
        switch self {
        case .moonlitCat:
            return Self.stereoProject(title: title, layers: [
                Self.coverLayer(
                    .moonlitCat,
                    coverZoom: 0.5477,
                    coverOffsetXMm: -16.033,
                    coverOffsetYMm: 2.112,
                    depthScale: 0.96,
                    zOffsetMm: -2.0,
                    carrierPeriodUm: 0.98,
                    spectralTint: .prismNebula
                ),
                Self.coverLayer(
                    .backdropLunarOrbital,
                    coverZoom: 0.848,
                    coverOffsetXMm: 0.696,
                    coverOffsetYMm: 0.0,
                    depthScale: 2.586,
                    zOffsetMm: -5.2,
                    carrierPeriodUm: 0.78,
                    spectralTint: .electricBlue
                ),
            ])

        case .cyberValkyrie:
            return Self.stereoProject(title: title, layers: [
                Self.coverLayer(
                    .cyberValkyrie,
                    coverZoom: 0.8361,
                    coverOffsetXMm: 0.001,
                    coverOffsetYMm: 2.626,
                    depthScale: 0.92,
                    zOffsetMm: -2.0,
                    carrierPeriodUm: 0.78,
                    spectralTint: .electricBlue
                ),
                Self.coverLayer(
                    .backdropCyberHalo,
                    coverZoom: 0.944,
                    depthScale: 2.874,
                    zOffsetMm: -5.2,
                    carrierPeriodUm: 1.04,
                    spectralTint: .neutral
                ),
            ])

        case .celestialDragon:
            return Self.stereoProject(title: title, layers: [
                Self.coverLayer(
                    .celestialDragon,
                    coverZoom: 0.8289,
                    coverOffsetXMm: 0.374,
                    coverOffsetYMm: -0.530,
                    depthScale: 0.92,
                    zOffsetMm: -2.0,
                    carrierPeriodUm: 0.92,
                    spectralTint: .emerald
                ),
                Self.coverLayer(
                    .backdropEclipseCompass,
                    coverZoom: 0.975,
                    depthScale: 2.351,
                    zOffsetMm: -5.2,
                    carrierPeriodUm: 1.12,
                    spectralTint: .prismSolar
                ),
            ])

        case .twinKoi:
            return Self.stereoProject(title: title, layers: [
                Self.coverLayer(
                    .twinKoi,
                    coverZoom: 0.8438,
                    coverOffsetXMm: 0.079,
                    coverOffsetYMm: -0.297,
                    depthScale: 1.078,
                    zOffsetMm: -4.0,
                    carrierPeriodUm: 1.02,
                    spectralTint: .prismSolar
                ),
            ])

        case .animatedTiltEmblem:
            var animation = DiscAnimation()
            animation.mode = .tiltFlipbook
            animation.preset = .spin
            animation.frameCount = 4
            return DiscProject(title: title, layers: [
                Self.coverLayer(
                    .phoenixCrest,
                    coverZoom: 0.8769,
                    coverOffsetXMm: 0.227,
                    coverOffsetYMm: 0.780,
                    depthScale: 1.079,
                    zOffsetMm: -4.0,
                    carrierPeriodUm: 1.12,
                    spectralTint: .prismSolar
                ),
            ], animation: animation)

        case .merkabaMandala:
            return Self.stereoProject(title: title, layers: [
                Self.coverLayer(
                    .sacredMerkabaCrown,
                    coverZoom: 0.814,
                    depthScale: 2.707,
                    zOffsetMm: 0.6,
                    carrierPeriodUm: 1.12,
                    spectralTint: .prismSolar
                ),
                Self.coverLayer(
                    .sacredHorizonRings,
                    coverZoom: 0.974,
                    depthScale: 2.155,
                    zOffsetMm: -0.45,
                    carrierPeriodUm: 1.00,
                    spectralTint: .neutral
                ),
                Self.coverLayer(
                    .sacredFlowerLattice,
                    coverZoom: 0.96,
                    depthScale: 6.911,
                    zOffsetMm: -5.6,
                    carrierPeriodUm: 0.92,
                    spectralTint: .emerald
                ),
            ])

        case .metatronCube:
            return Self.stereoProject(title: title, layers: [
                Self.coverLayer(
                    .sacredMetatronFG,
                    coverZoom: 0.8528,
                    depthScale: 2.793,
                    zOffsetMm: 0.8,
                    carrierPeriodUm: 0.78,
                    spectralTint: .electricBlue
                ),
                Self.coverLayer(
                    .sacredMetatronBG,
                    coverZoom: 0.953,
                    depthScale: 7.24,
                    zOffsetMm: -5.2,
                    carrierPeriodUm: 0.98,
                    spectralTint: .prismNebula
                ),
            ])

        case .celestialMandala:
            return Self.stereoProject(title: title, layers: [
                Self.coverLayer(
                    .sacredLotusFG,
                    coverZoom: 0.955,
                    depthScale: 4.289,
                    zOffsetMm: 0.8,
                    carrierPeriodUm: 1.08,
                    spectralTint: .warmGold
                ),
                Self.coverLayer(
                    .sacredTorusVortex,
                    coverZoom: 0.963,
                    depthScale: 2.933,
                    zOffsetMm: -5.2,
                    carrierPeriodUm: 0.86,
                    spectralTint: .prismSpectrum
                ),
            ])

        case .rotating3DDepth:
            var showcase = DiscProject.rotating3DShowcase()
            if !title.isEmpty && title != "HOLODISC" { showcase.title = title }
            return showcase
        case .trueStereoV2:
            var showcase = DiscProject.trueStereoShowcase()
            if !title.isEmpty && title != "HOLODISC" { showcase.title = title }
            return showcase
        }
    }
}
