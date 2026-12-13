import Foundation
import simd

/// Combined (radial × angular) hologram diffraction field of all visible
/// layers. Row-major `brightness[ri * angularBins + ai]`, ri = 0 at rMin.
public struct HologramField: Sendable, Hashable {
    public var views: Int
    public var radialBins: Int
    public var angularBins: Int
    public var binsPerView: Int
    public var rMinMm: Double
    public var rMaxMm: Double
    /// Brightness 0…1 per cell (0 = TIR dark field).
    public var brightness: [Float]
    /// Index into `cells` per cell (255 = dark filler).
    public var layerIndex: [UInt8]
    /// 1 where real media occupies the cell (excluded from the hologram).
    public var mediaMask: [UInt8]
    /// Grating cell per layer index.
    public var cells: [GratingCell]
    public var mediaDesignBand: ClosedRange<Double>?
    public var darkFieldRatio: Double
    public var meanCoverage: Double
    public var viewSlotDeg: Double
    /// Tangential surface normal component `N_t = clamp(dot(n, t̂), -1, 1)` per cell
    /// for `.sculpted3D` normal-mapped gratings (empty when unused).
    public var normalTangential: [Float] = []
    /// Optional per-cell 3D surface elevation relative to the disc plane in mm
    /// (signed: positive floats in front of the disc, negative recesses behind; empty when unused).
    public var depthMm: [Float] = []
    /// Tilt-animation or `.stereoParallax3D` light-field codebook weights (nil for static single-view).
    public var animation: FieldAnimation? = nil
    public var parallax: ParallaxReport? = nil

    public var fillerBytes: [UInt8] { CarrierLibrary.darkField.bytes }

    /// Outermost physical radius (mm) with visible hologram content
    /// (`brightness >= 0.02` or an active tilt-animation cell) plus a
    /// `marginMm` guard ring, clamped to `rMinMm...rMaxMm`. Returns `nil`
    /// when the field has no active hologram cells.
    public func activeOuterRadiusMm(marginMm: Double = 0.6) -> Double? {
        guard radialBins > 0, angularBins > 0, brightness.count >= radialBins * angularBins else { return nil }
        let hasMedia = mediaMask.count >= radialBins * angularBins
        let animIndices = animation?.patternIndex
        for ri in stride(from: radialBins - 1, through: 0, by: -1) {
            let rowBase = ri * angularBins
            for ai in 0..<angularBins {
                let cell = rowBase + ai
                if hasMedia && mediaMask[cell] != 0 { continue }
                let lit = brightness[cell] >= 0.02
                let animated = animIndices.map { cell < $0.count && $0[cell] != 0 } ?? false
                if lit || animated {
                    let binOuter = rMinMm + Double(ri + 1) / Double(radialBins) * (rMaxMm - rMinMm)
                    return min(rMaxMm, max(rMinMm, binOuter + max(0, marginMm)))
                }
            }
        }
        return nil
    }

    /// Nearest-cell lookup at a design radius / angle (radians).
    @inline(__always)
    public func sample(radiusMm: Double, thetaRad: Double) -> (brightness: Float, layer: Int) {
        guard radialBins > 0, angularBins > 0, rMaxMm > rMinMm,
              radiusMm >= rMinMm, radiusMm < rMaxMm else { return (0, 255) }
        let ri = min(radialBins - 1, Int((radiusMm - rMinMm) / (rMaxMm - rMinMm) * Double(radialBins)))
        let twoPi = 2 * Double.pi
        var t = thetaRad.truncatingRemainder(dividingBy: twoPi)
        if t < 0 { t += twoPi }
        let ai = min(angularBins - 1, Int(t / twoPi * Double(angularBins)))
        let k = ri * angularBins + ai
        guard k < brightness.count, k < layerIndex.count else { return (0, 255) }
        return (brightness[k], Int(layerIndex[k]))
    }

    /// RGBA8 texture payload: R brightness, G carrier period, B media mask, A layer.
    public func textureRGBA() -> [UInt8] {
        let count = brightness.count
        guard count > 0 else { return [] }
        let hasNormals = normalTangential.count == count
        let cellCount = cells.count
        let darkPeriod = CarrierLibrary.darkField.periodUm
        let anim = animation
        return [UInt8](unsafeUninitializedCapacity: count * 4) { buf, written in
            let dst = buf.baseAddress!
            brightness.withUnsafeBufferPointer { bPtr in
                layerIndex.withUnsafeBufferPointer { lPtr in
                    mediaMask.withUnsafeBufferPointer { mPtr in
                        normalTangential.withUnsafeBufferPointer { nPtr in
                            for k in 0..<count {
                                let b = bPtr[k]
                                let layer = Int(lPtr[k])
                                var period = layer < cellCount ? cells[layer].carrier.periodUm : darkPeriod
                                if let anim, let entry = anim.dominantEntry(pattern: Int(anim.patternIndex[k])) {
                                    period = anim.carriers[entry].periodUm
                                } else if hasNormals && layer < cellCount && b > 0.01 {
                                    period = SculptedCarrierLadder.rung(forNormalTangential: nPtr[k]).periodUm
                                }
                                let o = k &* 4
                                dst[o] = UInt8(min(255.0, max(0.0, b * 255.0)))
                                dst[o &+ 1] = UInt8(min(255.0, max(0.0, (period - 0.25) / 1.2 * 255.0)))
                                dst[o &+ 2] = mPtr[k] &* 255
                                dst[o &+ 3] = UInt8(min(255, layer))
                            }
                        }
                    }
                }
            }
            written = count * 4
        }
    }

    public static func blank(radialBins: Int = 8, angularBins: Int = 16) -> HologramField {
        HologramField(views: 1, radialBins: radialBins, angularBins: angularBins, binsPerView: angularBins,
                      rMinMm: BD.innerRadiusMm, rMaxMm: BD.outerRadiusMm,
                      brightness: .init(repeating: 0, count: radialBins * angularBins),
                      layerIndex: .init(repeating: 255, count: radialBins * angularBins),
                      mediaMask: .init(repeating: 0, count: radialBins * angularBins), cells: [],
                      mediaDesignBand: nil, darkFieldRatio: 1, meanCoverage: 0, viewSlotDeg: 360)
    }
}

/// How `.stereoParallax3D` projects 3D elevation `z` into binocular horizontal parallax.
public enum StereoProjectionMode: Sendable, Hashable, Codable {
    /// Global horizontal-parallax-only projection along `+x̂` (`q = (px + pz·tan(τ)·gain, py)`):
    /// zero vertical diplopia and zero pseudoscopic inversion across the 12-o'clock top arc.
    case uprightTopArc
    /// Divides azimuth into `sectorCount` upright sectors; inside sector centered at `angleC`,
    /// projects along `hHat = (sin(angleC), -cos(angleC))` so holding any sector at 12 o'clock
    /// gives true horizontal binocular disparity (`angleC = 90° => hHat = (1, 0) = +x̂`).
    case sectorUpright(sectorCount: Int)
    /// Clockwise local tangential projection `hHat = (+y/r, -x/r)` (with rigid per-copy tangent
    /// snapping for radial/kaleidoscope rings): matches `(+1, 0)` at 12 o'clock and rotates
    /// smoothly around all 360° so every radial copy tilts left↔right without up/down nodding.
    case tangential
}

/// Projects the layered composition into the multi-view hologram field.
///
/// The annulus is split into N azimuthal view sectors. Sector v shows the
/// composed 3-D scene (in disc millimetres) as seen along a direction tilted
/// from the disc normal toward the sector's azimuth, so tall geometry
/// shifts between sectors: when the disc spins under a fixed lamp the glint
/// wedge sweeps the sectors and the +1 order replays the views with parallax.
public enum MultiviewProjector {
    public struct Options: Sendable, Hashable {
        public var radialBins = 160
        public var angularBins = 768
        public var rasterSize = 384
        // Turntable wedges are rendered as static frames, but keep their original stereo optics.
        var isTurntableFrame = false
        public init(radialBins: Int = 160, angularBins: Int = 768, rasterSize: Int = 384) {
            self.radialBins = radialBins
            self.angularBins = angularBins
            self.rasterSize = rasterSize
        }

        /// Coarse draft used while the user drags / scrubs sliders.
        public static let interactive = Options(radialBins: 64, angularBins: 256, rasterSize: 160)

        /// Master field for export / burn.
        public static let burnMaster = Options(radialBins: 320, angularBins: 1536, rasterSize: 768)
    }

    /// Five stereo camera tilt angles synthesized for `.stereoParallax3D`.
    public static let stereoTiltAnglesDeg: [Double] = [-20, -10, 0, 10, 20]
    /// Height-to-tangential parallax gain for `.stereoParallax3D`.
    public static let stereoParallaxGain: Double = 1.6

    /// Disjoint per-view result slots written from `concurrentPerform`.
    private final class IndexedSlots<T: Sendable>: @unchecked Sendable {
        private var storage: [T?]
        private let lock = NSLock()
        init(count: Int) { storage = Array(repeating: nil, count: count) }
        func set(_ i: Int, _ value: T) { lock.lock(); storage[i] = value; lock.unlock() }
        var results: [T?] { lock.lock(); defer { lock.unlock() }; return storage }
    }

    /// Polar bins of one view sector (column-major within the sector).
    private struct SectorResult: Sendable {
        var brightness: [Float]
        var layerIndex: [UInt8]
        var mediaMask: [UInt8]
        var normalTangential: [Float]
        var depthMm: [Float]
        var coverage: Double
    }

    /// Full-disc polar raster of one stereo camera view.
    private struct StereoViewResult: Sendable {
        var brightness: [Float]
        var layerIndex: [UInt8]
        var depthMm: [Float]
        var coverage: Double
    }

    /// Content fingerprint for caching placed layer meshes using a strided 64-bit FNV-1a
    /// digest so interior mesh/bitmap edits never collide with stale cached geometry.
    public enum LayerContentFingerprint: Hashable, Sendable {
        case model3D(posCount: Int, idxCount: Int, normCount: Int, digest: UInt64)
        case design2D(width: Int, height: Int, settings: ReliefSettings, digest: UInt64)
        case curvedText3D(CurvedTextSpec)

        public init(_ content: LayerContent) {
            switch content {
            case .model3D(let mesh):
                self = .model3D(
                    posCount: mesh.positions.count,
                    idxCount: mesh.indices.count,
                    normCount: mesh.normals.count,
                    digest: mesh.contentDigest
                )
            case .design2D(let bmp, let settings):
                self = .design2D(
                    width: bmp.width,
                    height: bmp.height,
                    settings: settings,
                    digest: bmp.contentDigest
                )
            case .curvedText3D(let spec):
                self = .curvedText3D(spec)
            }
        }
    }

    /// Exact O(1) geometric identity of a placed layer mesh for CPU and GPU buffer caching.
    public struct PlacedMeshIdentity: Hashable, Sendable {
        public let id: UUID
        let radiusBits: UInt64
        let angleBits: UInt64
        let scaleBits: UInt64
        let rotationBits: UInt64
        let yawBits: UInt64
        let pitchBits: UInt64
        let rollBits: UInt64
        let depthScaleBits: UInt64
        let zOffsetBits: UInt64
        let curveAroundDisc: Bool
        let curveStrengthBits: UInt64
        let symmetryMode: SymmetryMode
        let group: LayerGroup?
        let symmetrySpacingBits: UInt64
        let repeatCount: Int
        let fillMode: LayerFillMode
        let coverZoomBits: UInt64
        let coverOffsetXBits: UInt64
        let coverOffsetYBits: UInt64
        let content: LayerContentFingerprint

        public init(_ layer: DiscLayer) {
            id = layer.id
            radiusBits = layer.radiusMm.bitPattern
            angleBits = layer.angleDeg.bitPattern
            scaleBits = layer.scale.bitPattern
            rotationBits = layer.rotationDeg.bitPattern
            yawBits = layer.yaw3DDeg.bitPattern
            pitchBits = layer.pitch3DDeg.bitPattern
            rollBits = layer.roll3DDeg.bitPattern
            depthScaleBits = layer.depthScale.bitPattern
            zOffsetBits = layer.zOffsetMm.bitPattern
            curveAroundDisc = layer.curveAroundDisc
            curveStrengthBits = layer.curveStrength.bitPattern
            group = layer.group
            symmetryMode = layer.symmetryMode
            symmetrySpacingBits = layer.symmetrySpacing.bitPattern
            repeatCount = layer.repeatCount
            fillMode = layer.fillMode
            coverZoomBits = layer.coverZoom.bitPattern
            coverOffsetXBits = layer.coverOffsetXMm.bitPattern
            coverOffsetYBits = layer.coverOffsetYMm.bitPattern
            content = LayerContentFingerprint(layer.content)
        }
    }

    /// One placed layer mesh paired with its O(1) cache identity so `DiscRenderer` can upload
    /// only layers that actually moved and reuse GPU buffers for unchanged layers.
    public struct PlacedLayerMesh: Sendable {
        public let layerID: UUID
        public let identity: PlacedMeshIdentity
        public let mesh: TriangleMesh

        public init(layerID: UUID, identity: PlacedMeshIdentity, mesh: TriangleMesh) {
            self.layerID = layerID
            self.identity = identity
            self.mesh = mesh
        }
    }

    private final class PlacedMeshCache: @unchecked Sendable {
        static let shared = PlacedMeshCache()
        private let lock = NSLock()
        private var entries: [PlacedMeshIdentity: TriangleMesh] = [:]
        private var order: [PlacedMeshIdentity] = []
        private let capacity = 96

        func get(_ key: PlacedMeshIdentity) -> TriangleMesh? {
            lock.lock(); defer { lock.unlock() }
            guard let mesh = entries[key] else { return nil }
            if let idx = order.firstIndex(of: key), idx != order.count - 1 {
                order.remove(at: idx)
                order.append(key)
            }
            return mesh
        }

        func set(_ key: PlacedMeshIdentity, _ mesh: TriangleMesh) {
            lock.lock(); defer { lock.unlock() }
            if let idx = order.firstIndex(of: key) {
                order.remove(at: idx)
            }
            order.append(key)
            entries[key] = mesh
            while order.count > capacity {
                let evicted = order.removeFirst()
                entries.removeValue(forKey: evicted)
            }
        }

        func clear() {
            lock.lock(); defer { lock.unlock() }
            entries.removeAll(keepingCapacity: true)
            order.removeAll(keepingCapacity: true)
        }
    }

    /// Clears cached placed layer meshes (for example after newly downloaded fonts register).
    public static func clearPlacedMeshCache() {
        PlacedMeshCache.shared.clear()
    }

    /// Fast synchronous O(N) cache lookup: returns every placed layer immediately when all
    /// visible layers are already cached (e.g., layer reordering or visibility toggles).
    public static func cachedPlacedLayerMeshes(_ project: DiscProject) -> [PlacedLayerMesh]? {
        let count = project.layers.count
        guard count > 0 else { return [] }
        let cache = PlacedMeshCache.shared
        var out: [PlacedLayerMesh] = []
        out.reserveCapacity(count)
        for layer in project.layers {
            let key = PlacedMeshIdentity(layer)
            guard layer.isVisible else {
                out.append(PlacedLayerMesh(layerID: layer.id, identity: key, mesh: .empty))
                continue
            }
            guard let hit = cache.get(key) else { return nil }
            out.append(PlacedLayerMesh(layerID: layer.id, identity: key, mesh: hit))
        }
        return out
    }

    /// Placed meshes with cache identities for every layer (index-aligned with `project.layers`,
    /// hidden layers carry `.empty`). Unchanged layers reuse cached meshes in O(1).
    public static func placedLayerMeshes(_ project: DiscProject) -> [PlacedLayerMesh] {
        let count = project.layers.count
        guard count > 0 else { return [] }
        let cache = PlacedMeshCache.shared
        var identities: [PlacedMeshIdentity] = []
        identities.reserveCapacity(count)
        var meshes = [TriangleMesh](repeating: .empty, count: count)
        var misses: [(index: Int, key: PlacedMeshIdentity)] = []
        for i in 0..<count {
            let layer = project.layers[i]
            let key = PlacedMeshIdentity(layer)
            identities.append(key)
            guard layer.isVisible else { continue }
            if let hit = cache.get(key) {
                meshes[i] = hit
            } else {
                misses.append((i, key))
            }
        }
        if misses.count == 1 {
            let miss = misses[0]
            let built = project.layers[miss.index].placedMesh()
            cache.set(miss.key, built)
            meshes[miss.index] = built
        } else if misses.count > 1 {
            let pendingMisses = misses
            let slots = IndexedSlots<TriangleMesh>(count: pendingMisses.count)
            let layers = project.layers
            DispatchQueue.concurrentPerform(iterations: pendingMisses.count) { m in
                let miss = pendingMisses[m]
                let built = layers[miss.index].placedMesh()
                cache.set(miss.key, built)
                slots.set(m, built)
            }
            let builtMeshes = slots.results
            for m in 0..<pendingMisses.count {
                if let mesh = builtMeshes[m] {
                    meshes[pendingMisses[m].index] = mesh
                }
            }
        }
        var out: [PlacedLayerMesh] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            out.append(PlacedLayerMesh(layerID: project.layers[i].id, identity: identities[i], mesh: meshes[i]))
        }
        return out
    }

    /// Placed meshes of every visible layer (disc mm), index-aligned with
    /// `project.layers` (hidden layers yield empty meshes). Unchanged layers
    /// reuse cached placed meshes in O(1); uncached layers build in parallel.
    public static func placedMeshes(_ project: DiscProject) -> [TriangleMesh] {
        placedLayerMeshes(project).map(\.mesh)
    }

    /// Combined 3-D preview geometry (disc mm) of all visible layers.
    public static func previewGeometry(_ project: DiscProject, placed: [TriangleMesh]? = nil) -> TriangleMesh {
        TriangleMesh.merged(placed ?? placedMeshes(project))
    }

    public static func project(_ source: DiscProject, placed: [TriangleMesh]? = nil,
                               options: Options = Options()) -> HologramField {
        let baseProject: DiscProject
        if source.discFormat == .cdr700 {
            var flat = source
            flat.renderStyle = .crispHologram
            flat.views = 1
            baseProject = flat
        } else {
            baseProject = source
        }
        let baseMeshes = placed ?? placedMeshes(baseProject)
        if baseProject.renderStyle == .stereoParallax3D && baseProject.animation.mode == .static3D {
            return projectStereoParallax(baseProject, placed: baseMeshes, options: options)
        }
        let prepared = TileWall.prepareForActiveTile(baseProject, placed: baseMeshes)
        let project = prepared.project
        let meshes = prepared.placed
        let views = max(1, min(64, project.views))
        let binsPerView = max(4, Int((Double(options.angularBins) / Double(views)).rounded()))
        let angularBins = binsPerView * views
        let radialBins = max(4, options.radialBins)
        let rMin = BD.innerRadiusMm, rMax = BD.outerRadiusMm
        let G = max(64, options.rasterSize)
        let extent = BD.rimMm
        let cells = project.layers.map { layer in
            solveGratingCell(targetPeriodUm: layer.carrierPeriodUm, brilliance: 1, dark: !layer.isVisible)
        }
        let mediaBand = project.mediaDesignBand()
        let elevation = project.lightElevationDeg * .pi / 180
        let azimuth = project.lightAzimuthDeg * .pi / 180
        let light = simd_normalize(SIMD3(cos(elevation) * cos(azimuth), cos(elevation) * sin(azimuth), sin(elevation)))
        let sculpted = project.renderStyle == .sculpted3D
        let layerKinds: [LayerKind] = meshes.indices.map { li in
            li < project.layers.count ? project.layers[li].kind : .model3D
        }
        // Keep curved text and single-view projections free of arbitrary oblique shear;
        // multi-view static scenes get subtle azimuthal tilt per sector.
        let layerStyles: [(tilt: Double, base: Double, gain: Double)] = meshes.indices.map { li in
            let kind = layerKinds[li]
            let tilt = (kind == .curvedText3D || views == 1) ? 0.0 : 0.28
            return kind == .curvedText3D ? (tilt, 0.78, 0.22) : (tilt, 0.50, 0.50)
        }

        let toPx: @Sendable (Double) -> Double = { v in (v + extent) / (2 * extent) * Double(G - 1) }

        @Sendable func renderSector(_ v: Int) -> SectorResult {
            var shade = [Float](repeating: 0, count: G * G)
            var depth = [Float](repeating: -.infinity, count: G * G)
            var owner = [UInt8](repeating: 255, count: G * G)
            var normX = sculpted ? [Float](repeating: 0, count: G * G) : []
            var normY = sculpted ? [Float](repeating: 0, count: G * G) : []
            var sBrightness = [Float](repeating: 0, count: radialBins * binsPerView)
            var sLayer = [UInt8](repeating: 255, count: radialBins * binsPerView)
            var sMedia = [UInt8](repeating: 0, count: radialBins * binsPerView)
            var sNormalT = sculpted ? [Float](repeating: 0, count: radialBins * binsPerView) : []
            var sDepth = sculpted ? [Float](repeating: 0, count: radialBins * binsPerView) : []
            let phi = (Double(v) + 0.5) / Double(views) * 2 * .pi
            let direction = SIMD2(cos(phi), sin(phi))
            let a0 = Double(v) / Double(views) * 2 * .pi, a1 = Double(v + 1) / Double(views) * 2 * .pi
            // Sector bounding box in raster pixels.
            var lo = SIMD2(Double.infinity, .infinity), hi = SIMD2(-Double.infinity, -.infinity)
            for k in 0...8 {
                let a = a0 + (a1 - a0) * Double(k) / 8
                for r in [rMin, rMax] {
                    let p = SIMD2(toPx(r * cos(a)), toPx(r * sin(a)))
                    lo = simd_min(lo, p)
                    hi = simd_max(hi, p)
                }
            }
            let bx0 = max(0, Int(lo.x) - 1), bx1 = min(G - 1, Int(hi.x) + 1)
            let by0 = max(0, Int(lo.y) - 1), by1 = min(G - 1, Int(hi.y) + 1)
            for (li, mesh) in meshes.enumerated() where !mesh.isEmpty && li < 255 {
                let pos = mesh.positions
                let ix = mesh.indices
                let style = layerStyles[li]
                let kind = layerKinds[li]
                let shift = direction * style.tilt
                let viewVec = simd_normalize(SIMD3(direction.x * style.tilt, direction.y * style.tilt, 1.0))
                let halfVec = simd_normalize(light + viewVec)
                var t = 0
                while t + 2 < ix.count {
                    let pa = pos[Int(ix[t])], pb = pos[Int(ix[t + 1])], pc = pos[Int(ix[t + 2])]
                    t += 3
                    let n3 = simd_cross(SIMD3<Double>(pb - pa), SIMD3<Double>(pc - pa))
                    let nl = simd_length(n3)
                    guard nl > 1e-12 else { continue }
                    var n = n3 / nl
                    if n.z < 0 { n = -n }
                    let lit: Float
                    if sculpted {
                        let diff = max(0.0, simd_dot(n, light))
                        let spec = pow(max(0.0, simd_dot(n, halfVec)), 28.0)
                        if kind == .curvedText3D {
                            let bevelBoost = (1.0 - min(1.0, max(0.0, n.z))) * 0.28 * diff
                            lit = Float(min(1.0, max(0.38, 0.38 + 0.44 * diff + 0.18 * spec + bevelBoost)))
                        } else {
                            lit = Float(min(1.0, max(0.14, 0.14 + 0.68 * diff + 0.18 * spec)))
                        }
                    } else {
                        lit = Float(style.base + style.gain * max(0, simd_dot(n, light)))
                    }
                    let nx = Float(n.x), ny = Float(n.y)
                    func project(_ p: SIMD3<Float>) -> SIMD3<Double> {
                        let q = SIMD2(Double(p.x), Double(p.y)) + shift * Double(p.z)
                        return SIMD3(toPx(q.x), toPx(q.y), Double(p.z))
                    }
                    let A = project(pa), B = project(pb), C = project(pc)
                    let minX = max(bx0, Int(min(A.x, B.x, C.x).rounded(.down)))
                    let maxX = min(bx1, Int(max(A.x, B.x, C.x).rounded(.up)))
                    let minY = max(by0, Int(min(A.y, B.y, C.y).rounded(.down)))
                    let maxY = min(by1, Int(max(A.y, B.y, C.y).rounded(.up)))
                    guard minX <= maxX, minY <= maxY else { continue }
                    let area = (B.x - A.x) * (C.y - A.y) - (C.x - A.x) * (B.y - A.y)
                    guard abs(area) > 1e-9 else { continue }
                    for py in minY...maxY {
                        let fy = Double(py)
                        for px in minX...maxX {
                            let fx = Double(px)
                            let w0 = ((B.x - fx) * (C.y - fy) - (C.x - fx) * (B.y - fy)) / area
                            let w1 = ((C.x - fx) * (A.y - fy) - (A.x - fx) * (C.y - fy)) / area
                            let w2 = 1 - w0 - w1
                            if w0 < -1e-6 || w1 < -1e-6 || w2 < -1e-6 { continue }
                            let z = Float(w0 * A.z + w1 * B.z + w2 * C.z)
                            let k = py * G + px
                            if z > depth[k] {
                                depth[k] = z
                                shade[k] = lit
                                owner[k] = UInt8(li)
                                if sculpted {
                                    normX[k] = nx
                                    normY[k] = ny
                                }
                            }
                        }
                    }
                }
            }
            // Resample the sector into polar bins.
            var covered = 0
            for col in 0..<binsPerView {
                let ai = v * binsPerView + col
                let theta = (Double(ai) + 0.5) / Double(angularBins) * 2 * .pi
                let c = cos(theta), s = sin(theta)
                let tx = Float(-s), ty = Float(c)
                for ri in 0..<radialBins {
                    let r = rMin + (Double(ri) + 0.5) / Double(radialBins) * (rMax - rMin)
                    let k = col * radialBins + ri
                    if let band = mediaBand, band.contains(r) {
                        sMedia[k] = 1
                        continue
                    }
                    let px = min(G - 1, max(0, Int(toPx(r * c).rounded())))
                    let py = min(G - 1, max(0, Int(toPx(r * s).rounded())))
                    let p = py * G + px
                    if owner[p] != 255 {
                        sBrightness[k] = shade[p]
                        sLayer[k] = owner[p]
                        if sculpted {
                            sNormalT[k] = min(1.0, max(-1.0, normX[p] * tx + normY[p] * ty))
                            sDepth[k] = max(0, depth[p])
                        }
                        covered += 1
                    }
                }
            }
            return SectorResult(brightness: sBrightness, layerIndex: sLayer, mediaMask: sMedia,
                                normalTangential: sNormalT, depthMm: sDepth,
                                coverage: Double(covered) / Double(binsPerView * radialBins))
        }

        // Each view sector rasterises into its own buffers, so sectors run in
        // parallel; results are merged in view order (bit-identical output).
        let slots = IndexedSlots<SectorResult>(count: views)
        DispatchQueue.concurrentPerform(iterations: views) { v in
            slots.set(v, renderSector(v))
        }
        let sectors = slots.results

        var brightness = [Float](repeating: 0, count: radialBins * angularBins)
        var layerIndex = [UInt8](repeating: 255, count: radialBins * angularBins)
        var mediaMask = [UInt8](repeating: 0, count: radialBins * angularBins)
        var normalTangential = sculpted ? [Float](repeating: 0, count: radialBins * angularBins) : []
        var depthMm = sculpted ? [Float](repeating: 0, count: radialBins * angularBins) : []
        var coverageSum = 0.0
        for v in 0..<views {
            guard let sector = sectors[v] else { continue }
            for col in 0..<binsPerView {
                let ai = v * binsPerView + col
                for ri in 0..<radialBins {
                    let src = col * radialBins + ri
                    let k = ri * angularBins + ai
                    brightness[k] = sector.brightness[src]
                    layerIndex[k] = sector.layerIndex[src]
                    mediaMask[k] = sector.mediaMask[src]
                    if sculpted {
                        normalTangential[k] = sector.normalTangential[src]
                        depthMm[k] = sector.depthMm[src]
                    }
                }
            }
            coverageSum += sector.coverage
        }
        var dark = 0, holo = 0
        for k in brightness.indices where mediaMask[k] == 0 {
            holo += 1
            if brightness[k] < 0.05 { dark += 1 }
        }
        return HologramField(
            views: views, radialBins: radialBins, angularBins: angularBins, binsPerView: binsPerView,
            rMinMm: rMin, rMaxMm: rMax, brightness: brightness, layerIndex: layerIndex, mediaMask: mediaMask,
            cells: cells, mediaDesignBand: mediaBand,
            darkFieldRatio: holo > 0 ? Double(dark) / Double(holo) : 1,
            meanCoverage: coverageSum / Double(views), viewSlotDeg: 360 / Double(views),
            normalTangential: normalTangential, depthMm: depthMm
        )
    }

    /// True multi-angle binocular stereo light-field (`.stereoParallax3D`):
    /// renders K stereo views with horizontal-parallax-only projection (global `+x̂` in
    /// `.uprightTopArc` or per-sector upright axis in `.sectorUpright`), GGX/Cook-Torrance
    /// specular glints, Fresnel grazing rim lighting, signed straddling depth `z`, and
    /// linear-light (`I_lin = pow(I_srgb, 2.2)`) FISTA codebook solving.
    public static func projectStereoParallax(_ project: DiscProject, placed: [TriangleMesh]? = nil,
                                             options: Options = Options()) -> HologramField {
        let baseMeshes = placed ?? placedMeshes(project)
        let prepared = TileWall.prepareForActiveTile(project, placed: baseMeshes)
        let project = prepared.project
        let meshes = prepared.placed
        let preset = project.stereoViewPreset
        let tiltAngles = preset?.viewAnglesDeg ?? stereoTiltAnglesDeg
        let kViews = tiltAngles.count
        let isDirectFullBand8 = (preset == .continuousFullBand8 && kViews == 8)
        let centeredFullBand = isDirectFullBand8 && project.discFormat == .bdr25
            && project.animation.mode == .static3D && !options.isTurntableFrame
        let projectionMode = project.stereoProjectionMode
        let binsPerView = max(4, Int((Double(options.angularBins) / Double(kViews)).rounded()))
        let angularBins = binsPerView * kViews
        let radialBins = max(4, options.radialBins)
        let totalCells = radialBins * angularBins
        let rMin = BD.innerRadiusMm, rMax = BD.outerRadiusMm
        let G = max(64, options.rasterSize)
        let extent = BD.rimMm
        let cells = project.layers.map { layer in
            solveGratingCell(targetPeriodUm: layer.carrierPeriodUm, brilliance: 1, dark: !layer.isVisible)
        }
        let mediaBand = project.mediaDesignBand()
        let elevation = project.lightElevationDeg * .pi / 180
        let azimuth = project.lightAzimuthDeg * .pi / 180
        let light = simd_normalize(SIMD3(cos(elevation) * cos(azimuth), cos(elevation) * sin(azimuth), sin(elevation)))
        // Soft studio fill light from the opposite horizontal side and higher elevation so extreme
        // side-lighting never starves one half of the 8 stereo views into 1-bit shadow speckles,
        // while recessed creases and undercuts still stay crisp and dark.
        let fillLight = simd_normalize(SIMD3(-0.65 * light.x, 0.35 * max(0.25, abs(light.y)), max(0.70, light.z + 0.35)))
        let layerKinds: [LayerKind] = meshes.indices.map { li in
            li < project.layers.count ? project.layers[li].kind : .model3D
        }
        let layerViewMasks: [UInt8] = meshes.indices.map { li in
            li < project.layers.count ? project.layers[li].stereoViewMask : 0xFF
        }
        // A static project can contain animated poses. Keep the directional highlights
        // that feed their individual carriers, even alongside balanced solid objects.
        let balanceSidewalls = meshes.indices.map { li in
            centeredFullBand && (li >= project.layers.count || project.layers[li].spectralTint != .prismMotion)
        }
        // For radial / kaleidoscope ring arrays under `.tangential`, precompute the exact angle
        // (radians) of every symmetry copy (including reflected kaleidoscope pairs and spacing < 1)
        // so every triangle in copy #k shares one rigid clockwise tangent `(+sin(ca), -cos(ca))`.
        let layerRadialSnapAngles: [[Double]?] = meshes.indices.map { li in
            guard li < project.layers.count else { return nil }
            let layer = project.layers[li]
            guard layer.fillMode == .ring, layer.radialArrayCount >= 2 else { return nil }
            let angles = layer.symmetryInstances.map { $0.angleDeg * Double.pi / 180.0 }
            return angles.isEmpty ? nil : angles
        }
        let pxScale = Double(G - 1) / (2.0 * extent)
        let invAngular = (2.0 * Double.pi) / Double(angularBins)
        let cosTable: [Double] = (0..<angularBins).map { ai -> Double in
            cos((Double(ai) + 0.5) * invAngular)
        }
        let sinTable: [Double] = (0..<angularBins).map { ai -> Double in
            sin((Double(ai) + 0.5) * invAngular)
        }

        /// Upright horizontal parallax unit vector for a given 2D point on the disc.
        @Sendable func stereoAxis(x: Double, y: Double, radialSnapAngles: [Double]? = nil) -> SIMD2<Double> {
            switch projectionMode {
            case .uprightTopArc:
                return SIMD2(1.0, 0.0)
            case .sectorUpright(let rawCount):
                let n = max(1, rawCount)
                let step = 2.0 * Double.pi / Double(n)
                let phi = atan2(y, x)
                // Anchor sector centers at 12 o'clock (π/2) so 12:00 and 6:00 never fall on a seam.
                let anchor = Double.pi / 2.0
                let sectorIdx = ((phi - anchor) / step).rounded()
                let angleC = anchor + sectorIdx * step
                return SIMD2(sin(angleC), -cos(angleC))
            case .tangential:
                if let angles = radialSnapAngles, !angles.isEmpty {
                    let phi = atan2(y, x)
                    var bestAngle = angles[0]
                    var bestDist = Double.infinity
                    for candidate in angles {
                        var d = (phi - candidate).truncatingRemainder(dividingBy: 2.0 * Double.pi)
                        if d > Double.pi { d -= 2.0 * Double.pi }
                        if d < -Double.pi { d += 2.0 * Double.pi }
                        let ad = abs(d)
                        if ad < bestDist {
                            bestDist = ad
                            bestAngle = candidate
                        }
                    }
                    return SIMD2(sin(bestAngle), -cos(bestAngle))
                }
                let pr = hypot(x, y)
                // Clockwise tangent (+y/r, -x/r) = (+sin(θ), -cos(θ)): (+1, 0) at 12 o'clock,
                // (0, -1) at 3 o'clock, (-1, 0) at 6 o'clock, (0, +1) at 9 o'clock.
                return pr > 1e-6 ? SIMD2(y / pr, -x / pr) : SIMD2(1.0, 0.0)
            }
        }

        @Sendable func renderStereoView(_ viewIdx: Int) -> StereoViewResult {
            let tauRad = tiltAngles[viewIdx] * .pi / 180
            let tanTauGain = tan(tauRad) * stereoParallaxGain
            let sinTau = sin(tauRad)
            let cosTau = cos(tauRad)
            let uprightViewDir = simd_normalize(SIMD3(-sinTau, 0.0, cosTau))
            let uprightHalfVec = simd_normalize(light + uprightViewDir)

            var shade = [Float](repeating: 0, count: G * G)
            var depth = [Float](repeating: -.infinity, count: G * G)
            var owner = [UInt8](repeating: 255, count: G * G)

            for (li, mesh) in meshes.enumerated() where !mesh.isEmpty && li < 255 {
                if viewIdx < 8 && (layerViewMasks[li] & (UInt8(1) << UInt8(viewIdx))) == 0 { continue }
                let pos = mesh.positions
                let norms = mesh.normals
                let hasVertNormals = norms.count == pos.count
                let ix = mesh.indices
                let kind = layerKinds[li]
                let isText = (kind == .curvedText3D)
                let radialSnapAngles = layerRadialSnapAngles[li]
                let layerByte = UInt8(li)
                var t = 0
                while t + 2 < ix.count {
                    let ia = Int(ix[t]), ib = Int(ix[t + 1]), ic = Int(ix[t + 2])
                    let pa = pos[ia], pb = pos[ib], pc = pos[ic]
                    t += 3

                    // Project vertices and reject off-screen / zero-area triangles BEFORE shading.
                    let ax: Double, ay: Double, bx: Double, by: Double, cx: Double, cy: Double
                    let az = Double(pa.z), bz = Double(pb.z), cz = Double(pc.z)
                    let hHat: SIMD2<Double>
                    switch projectionMode {
                    case .uprightTopArc:
                        hHat = SIMD2(1.0, 0.0)
                        ax = (Double(pa.x) + az * tanTauGain + extent) * pxScale
                        ay = (Double(pa.y) + extent) * pxScale
                        bx = (Double(pb.x) + bz * tanTauGain + extent) * pxScale
                        by = (Double(pb.y) + extent) * pxScale
                        cx = (Double(pc.x) + cz * tanTauGain + extent) * pxScale
                        cy = (Double(pc.y) + extent) * pxScale
                    case .sectorUpright:
                        let centX = Double(pa.x + pb.x + pc.x) * (1.0 / 3.0)
                        let centY = Double(pa.y + pb.y + pc.y) * (1.0 / 3.0)
                        hHat = stereoAxis(x: centX, y: centY)
                        let hx = hHat.x * tanTauGain, hy = hHat.y * tanTauGain
                        ax = (Double(pa.x) + az * hx + extent) * pxScale
                        ay = (Double(pa.y) + az * hy + extent) * pxScale
                        bx = (Double(pb.x) + bz * hx + extent) * pxScale
                        by = (Double(pb.y) + bz * hy + extent) * pxScale
                        cx = (Double(pc.x) + cz * hx + extent) * pxScale
                        cy = (Double(pc.y) + cz * hy + extent) * pxScale
                    case .tangential:
                        let centX = Double(pa.x + pb.x + pc.x) * (1.0 / 3.0)
                        let centY = Double(pa.y + pb.y + pc.y) * (1.0 / 3.0)
                        hHat = stereoAxis(x: centX, y: centY, radialSnapAngles: radialSnapAngles)
                        if radialSnapAngles != nil {
                            // Rigid per-copy orthographic horizontal shift along copy's clockwise tangent.
                            let hx = hHat.x * tanTauGain, hy = hHat.y * tanTauGain
                            ax = (Double(pa.x) + az * hx + extent) * pxScale
                            ay = (Double(pa.y) + az * hy + extent) * pxScale
                            bx = (Double(pb.x) + bz * hx + extent) * pxScale
                            by = (Double(pb.y) + bz * hy + extent) * pxScale
                            cx = (Double(pc.x) + cz * hx + extent) * pxScale
                            cy = (Double(pc.y) + cz * hy + extent) * pxScale
                        } else {
                            let pax = Double(pa.x), pay = Double(pa.y)
                            let pra = hypot(pax, pay)
                            let tax = pra > 1e-6 ? pay / pra : 1.0, tay = pra > 1e-6 ? -pax / pra : 0.0
                            ax = (pax + tax * (az * tanTauGain) + extent) * pxScale
                            ay = (pay + tay * (az * tanTauGain) + extent) * pxScale
                            let pbx = Double(pb.x), pby = Double(pb.y)
                            let prb = hypot(pbx, pby)
                            let tbx = prb > 1e-6 ? pby / prb : 1.0, tby = prb > 1e-6 ? -pbx / prb : 0.0
                            bx = (pbx + tbx * (bz * tanTauGain) + extent) * pxScale
                            by = (pby + tby * (bz * tanTauGain) + extent) * pxScale
                            let pcx = Double(pc.x), pcy = Double(pc.y)
                            let prc = hypot(pcx, pcy)
                            let tcx = prc > 1e-6 ? pcy / prc : 1.0, tcy = prc > 1e-6 ? -pcx / prc : 0.0
                            cx = (pcx + tcx * (cz * tanTauGain) + extent) * pxScale
                            cy = (pcy + tcy * (cz * tanTauGain) + extent) * pxScale
                        }
                    }

                    let minX = max(0, Int(floor(min(ax, min(bx, cx)))))
                    let maxX = min(G - 1, Int(ceil(max(ax, max(bx, cx)))))
                    if minX > maxX { continue }
                    let minY = max(0, Int(floor(min(ay, min(by, cy)))))
                    let maxY = min(G - 1, Int(ceil(max(ay, max(by, cy)))))
                    if minY > maxY { continue }

                    let area = (bx - ax) * (cy - ay) - (cx - ax) * (by - ay)
                    if abs(area) <= 1e-9 { continue }

                    let n3 = simd_cross(SIMD3<Double>(pb - pa), SIMD3<Double>(pc - pa))
                    let nl = simd_length(n3)
                    guard nl > 1e-12 else { continue }
                    var n: SIMD3<Double>
                    if hasVertNormals {
                        let vn = SIMD3<Double>(norms[ia]) + SIMD3<Double>(norms[ib]) + SIMD3<Double>(norms[ic])
                        let vl = simd_length(vn)
                        n = vl > 1e-8 ? (vn / vl) : (n3 / nl)
                    } else {
                        n = n3 / nl
                    }
                    if n.z < 0 { n = -n }

                    // Rotate the rig into the sector's frame. Mirror only its local horizontal
                    // component so the same sidewall balance holds around a radial array.
                    func oriented(_ source: SIMD3<Double>, mirrored: Bool = false) -> SIMD3<Double> {
                        let x = mirrored ? -source.x : source.x
                        return SIMD3(x * hHat.x - source.y * hHat.y,
                                     x * hHat.y + source.y * hHat.x, source.z)
                    }
                    let localLight: SIMD3<Double>
                    let localFill: SIMD3<Double>
                    let viewDir: SIMD3<Double>
                    let halfVec: SIMD3<Double>
                    switch projectionMode {
                    case .uprightTopArc:
                        localLight = light
                        localFill = fillLight
                        viewDir = uprightViewDir
                        halfVec = uprightHalfVec
                    case .sectorUpright, .tangential:
                        localLight = oriented(light)
                        localFill = oriented(fillLight)
                        viewDir = simd_normalize(SIMD3(-hHat.x * sinTau, -hHat.y * sinTau, cosTau))
                        halfVec = simd_normalize(localLight + viewDir)
                    }
                    let ndotv = max(0.0, simd_dot(n, viewDir))
                    let fresnel = pow(1.0 - ndotv, 2.5)
                    func shading(key: SIMD3<Double>, fill: SIMD3<Double>, half: SIMD3<Double>) -> Double {
                        let ndotl = max(0.0, simd_dot(n, key))
                        let ndoth = max(0.0, simd_dot(n, half))
                        // Cook-Torrance / GGX microfacet specular distribution (roughness ~ 0.53).
                        let alpha = 0.28
                        let alpha2 = alpha * alpha
                        let denom = ndoth * ndoth * (alpha2 - 1.0) + 1.0
                        let ggxD = alpha2 / (Double.pi * denom * denom + 1e-9)
                        let ggxSpec = min(1.0, ggxD * 0.28 * (0.25 + 0.75 * ndotl))
                        let diffuse = pow(ndotl, 0.85)
                        if isText {
                            return min(1.0, max(0.42, 0.46 + 0.34 * diffuse + 0.20 * ggxSpec + 0.22 * fresnel))
                        }
                        let fillDiffuse = pow(max(0.0, simd_dot(n, fill)), 1.15)
                        return min(1.0, max(0.02, 0.02 + 0.64 * diffuse + 0.22 * fillDiffuse + 0.34 * ggxSpec + 0.28 * fresnel))
                    }

                    let primary = shading(key: localLight, fill: localFill, half: halfVec)
                    let lit: Float
                    if balanceSidewalls[li] && abs(n.z) < 0.7 {
                        let key = oriented(light, mirrored: true)
                        let mirrored = shading(key: key, fill: oriented(fillLight, mirrored: true),
                                               half: simd_normalize(key + viewDir))
                        // Fade from the two clamped values' mean to directional front lighting.
                        let t = max(0.0, (abs(n.z) - 0.3) / 0.4)
                        let sidewall = 1.0 - t * t * (3.0 - 2.0 * t)
                        lit = Float(primary + 0.5 * sidewall * (mirrored - primary))
                    } else {
                        lit = Float(primary)
                    }

                    let invArea = 1.0 / area
                    let dw0dx = (by - cy) * invArea
                    let dw0dy = (cx - bx) * invArea
                    let dw1dx = (cy - ay) * invArea
                    let dw1dy = (ax - cx) * invArea
                    let startFx = Double(minX)
                    let startFy = Double(minY)
                    var w0Row = ((bx - startFx) * (cy - startFy) - (cx - startFx) * (by - startFy)) * invArea
                    var w1Row = ((cx - startFx) * (ay - startFy) - (ax - startFx) * (cy - startFy)) * invArea

                    for py in minY...maxY {
                        var w0 = w0Row
                        var w1 = w1Row
                        let rowBase = py * G
                        for px in minX...maxX {
                            let w2 = 1.0 - w0 - w1
                            if w0 >= -1e-6 && w1 >= -1e-6 && w2 >= -1e-6 {
                                let z = Float(w0 * az + w1 * bz + w2 * cz)
                                let k = rowBase + px
                                if z > depth[k] {
                                    depth[k] = z
                                    shade[k] = lit
                                    owner[k] = layerByte
                                }
                            }
                            w0 += dw0dx
                            w1 += dw1dx
                        }
                        w0Row += dw0dy
                        w1Row += dw1dy
                    }
                }
            }

            var vBrightness = [Float](repeating: 0, count: totalCells)
            var vLayer = [UInt8](repeating: 255, count: totalCells)
            var vDepth = [Float](repeating: 0, count: totalCells)
            var covered = 0
            for ri in 0..<radialBins {
                let r = rMin + (Double(ri) + 0.5) / Double(radialBins) * (rMax - rMin)
                let inMedia = mediaBand?.contains(r) ?? false
                if inMedia { continue }
                let rowBase = ri * angularBins
                for ai in 0..<angularBins {
                    let px = min(G - 1, max(0, Int((r * cosTable[ai] + extent) * pxScale + 0.5)))
                    let py = min(G - 1, max(0, Int((r * sinTable[ai] + extent) * pxScale + 0.5)))
                    let p = py * G + px
                    if owner[p] != 255 {
                        let c = rowBase + ai
                        vBrightness[c] = shade[p]
                        vLayer[c] = owner[p]
                        // Preserve signed elevation (negative = recessed behind disc plane).
                        vDepth[c] = depth[p]
                        covered += 1
                    }
                }
            }
            return StereoViewResult(brightness: vBrightness, layerIndex: vLayer, depthMm: vDepth,
                                    coverage: Double(covered) / Double(totalCells))
        }

        let viewSlots = IndexedSlots<StereoViewResult>(count: kViews)
        DispatchQueue.concurrentPerform(iterations: kViews) { v in
            viewSlots.set(v, renderStereoView(v))
        }
        let stereoViews = viewSlots.results.compactMap { $0 }
        guard stereoViews.count == kViews else { return .blank(radialBins: radialBins, angularBins: angularBins) }

        var mediaMask = [UInt8](repeating: 0, count: totalCells)
        if let band = mediaBand {
            for ri in 0..<radialBins {
                let r = rMin + (Double(ri) + 0.5) / Double(radialBins) * (rMax - rMin)
                guard band.contains(r) else { continue }
                let rowBase = ri * angularBins
                for ai in 0..<angularBins { mediaMask[rowBase + ai] = 1 }
            }
        }

        let isDirectStraightOnPair = (preset == .ultraBrightPair && kViews == 2)

        // Quantize per-view luminance with dark-BD-R calibrated tone mapping:
        // direct stereo modes skip pow(2.2) midtone crushing so bright surfaces pack dense
        // carrier area on dark BD-R media; 8-view full-band adapts level count cleanly if a
        // noisy mesh ever exceeds UInt16 pattern capacity.
        let gamma: Double = isDirectStraightOnPair ? 1.05 : (isDirectFullBand8 ? 1.10 : 1.35)
        let levelCandidates: [[Double]]
        if isDirectStraightOnPair {
            levelCandidates = [[0.0] + (0..<15).map { 0.10 + 0.90 * Double($0) / 14.0 }]
        } else if isDirectFullBand8 {
            levelCandidates = [
                [0.0, 0.20, 0.40, 0.60, 0.80, 1.0],
                [0.0, 0.25, 0.50, 0.75, 1.0],
                [0.0, 0.34, 0.67, 1.0],
                [0.0, 0.52, 1.0],
            ]
        } else if kViews <= 2 {
            levelCandidates = [[0.0, 0.16, 0.30, 0.44, 0.58, 0.72, 0.86, 1.0]]
        } else if kViews <= 4 {
            levelCandidates = [[0.0, 0.28, 0.52, 0.76, 1.0]]
        } else {
            levelCandidates = [[0.0, 0.52, 1.0]]
        }

        let centerIdx = kViews / 2
        var depthMm = stereoViews[centerIdx].depthMm
        // For even-count stereo pairs, fill depth from any view where centerIdx wasn't covered
        // so signed depth spans the whole visible footprint.
        if kViews % 2 == 0 {
            for c in 0..<totalCells where stereoViews[centerIdx].layerIndex[c] == 255 {
                for f in 0..<kViews where stereoViews[f].layerIndex[c] != 255 {
                    depthMm[c] = stereoViews[f].depthMm[c]
                    break
                }
            }
        }

        struct StereoPatternKey: Hashable {
            var quant: UInt64
            var tints: UInt64
        }

        let allTints = LayerSpectralTint.allCases
        let motionTintId = UInt64(allTints.firstIndex(of: .prismMotion) ?? 0)
        let layerTintIds: [UInt64] = meshes.indices.map { li in
            let tint = li < project.layers.count ? project.layers[li].spectralTint : .neutral
            return UInt64(allTints.firstIndex(of: tint) ?? 0)
        }
        let hasPerLayerTint = isDirectFullBand8 && layerTintIds.contains { $0 != 0 }
        let tintProfiles = allTints.map(\.fullBand8Profile)

        var chosenLevels = levelCandidates[0]
        var linearLevels = chosenLevels.map { $0 > 0 ? pow($0, gamma) : 0.0 }
        var radix = UInt64(chosenLevels.count)
        let emptyKey = StereoPatternKey(quant: 0, tints: 0)
        var uniqueKeys: [StereoPatternKey] = [emptyKey]
        var patternIndex = [UInt16](repeating: 0, count: totalCells)
        var layerIndex = [UInt8](repeating: 255, count: totalCells)
        var usedEffectiveWeightQuant = false
        var chosenWeightStops: [Double] = []
        var fittedExactLevels = false

        for candidate in levelCandidates {
            let maxQuant = candidate.count - 1
            let candRadix = UInt64(candidate.count)
            var keyToID: [StereoPatternKey: UInt16] = [emptyKey: 0]
            var keys: [StereoPatternKey] = [emptyKey]
            var patIdx = [UInt16](repeating: 0, count: totalCells)
            var layIdx = [UInt8](repeating: 255, count: totalCells)
            var overflowed = false

            for c in 0..<totalCells where mediaMask[c] == 0 {
                var quantKey: UInt64 = 0
                var tintsKey: UInt64 = 0
                var mul: UInt64 = 1
                var owner: UInt8 = stereoViews[centerIdx].layerIndex[c]
                for f in 0..<kViews {
                    let b = stereoViews[f].brightness[c]
                    var q: UInt64 = 0
                    if b >= 0.05 {
                        let viewOwner = stereoViews[f].layerIndex[c]
                        if owner == 255 { owner = viewOwner }
                        let tintIdx = (hasPerLayerTint && Int(viewOwner) < layerTintIds.count)
                            ? Int(layerTintIds[Int(viewOwner)]) : 0
                        let activeInView: Bool
                        if hasPerLayerTint && UInt64(tintIdx) != motionTintId {
                            activeInView = tintProfiles[min(tintProfiles.count - 1, tintIdx)][f] > 1e-6
                        } else {
                            activeInView = true
                        }
                        if activeInView {
                            let scaled = Int(((Double(b) - 0.05) / 0.95 * Double(maxQuant - 1)).rounded()) + 1
                            q = UInt64(min(maxQuant, max(1, scaled)))
                            if hasPerLayerTint {
                                tintsKey |= (UInt64(tintIdx) & 0xF) << UInt64(f * 4)
                            }
                        }
                    }
                    quantKey += q * mul
                    mul *= candRadix
                }
                layIdx[c] = owner
                guard quantKey != 0 else { continue }
                let patKey = StereoPatternKey(quant: quantKey, tints: tintsKey)
                if let id = keyToID[patKey] {
                    patIdx[c] = id
                } else if keys.count < Int(UInt16.max) {
                    let id = UInt16(keys.count)
                    keyToID[patKey] = id
                    keys.append(patKey)
                    patIdx[c] = id
                } else {
                    overflowed = true
                    break
                }
            }

            if !overflowed || (!isDirectFullBand8 && candidate == levelCandidates.last) {
                chosenLevels = candidate
                linearLevels = chosenLevels.map { $0 > 0 ? pow($0, gamma) : 0.0 }
                radix = candRadix
                uniqueKeys = keys
                patternIndex = patIdx
                layerIndex = layIdx
                fittedExactLevels = true
                break
            }
        }

        // If a dense multi-tint, deep-parallax 8-view scene still exceeded UInt16.max with per-view
        // tint keys, fall back to direct post-tint effective-weight quantization whose final 3-stop
        // ladder (3^8 = 6,561 < 65,535) is mathematically guaranteed never to overflow or clip the outer disc.
        if isDirectFullBand8 && !fittedExactLevels {
            let weightPalettes: [[Double]] = [
                [0.0, 0.06, 0.125, 0.19, 0.25, 0.33, 0.42],
                [0.0, 0.125, 0.25, 0.33, 0.42],
                [0.0, 0.125, 0.25, 0.42],
                [0.0, 0.18, 0.42],
            ]
            usedEffectiveWeightQuant = true
            for stops in weightPalettes {
                let stopCount = stops.count
                let candRadix = UInt64(stopCount)
                var keyToID: [UInt64: UInt16] = [0: 0]
                var keys: [StereoPatternKey] = [emptyKey]
                var patIdx = [UInt16](repeating: 0, count: totalCells)
                var layIdx = [UInt8](repeating: 255, count: totalCells)
                var overflowed = false

                for c in 0..<totalCells where mediaMask[c] == 0 {
                    var quantKey: UInt64 = 0
                    var mul: UInt64 = 1
                    var owner: UInt8 = stereoViews[centerIdx].layerIndex[c]
                    for f in 0..<kViews {
                        let b = stereoViews[f].brightness[c]
                        var q: UInt64 = 0
                        if b >= 0.05 {
                            let viewOwner = stereoViews[f].layerIndex[c]
                            if owner == 255 { owner = viewOwner }
                            let tintIdx = (hasPerLayerTint && Int(viewOwner) < layerTintIds.count)
                                ? Int(layerTintIds[Int(viewOwner)]) : 0
                            let weightScale = (hasPerLayerTint && UInt64(tintIdx) == motionTintId)
                                ? 0.42
                                : tintProfiles[min(tintProfiles.count - 1, tintIdx)][f]
                            if weightScale > 1e-6 {
                                let eff = weightScale * pow(Double(b), gamma)
                                var bestIdx = 0
                                var bestDist = abs(eff - stops[0])
                                for si in 1..<stopCount {
                                    let d = abs(eff - stops[si])
                                    if d < bestDist {
                                        bestDist = d
                                        bestIdx = si
                                    }
                                }
                                q = UInt64(bestIdx)
                            }
                        }
                        quantKey += q * mul
                        mul *= candRadix
                    }
                    layIdx[c] = owner
                    guard quantKey != 0 else { continue }
                    if let id = keyToID[quantKey] {
                        patIdx[c] = id
                    } else if keys.count < Int(UInt16.max) {
                        let id = UInt16(keys.count)
                        keyToID[quantKey] = id
                        keys.append(StereoPatternKey(quant: quantKey, tints: 0))
                        patIdx[c] = id
                    } else {
                        overflowed = true
                        break
                    }
                }

                if !overflowed || stops == weightPalettes.last {
                    chosenWeightStops = stops
                    radix = candRadix
                    uniqueKeys = keys
                    patternIndex = patIdx
                    layerIndex = layIdx
                    break
                }
            }
        }

        let animation: FieldAnimation
        let patternWeights: [[Float]]
        if isDirectFullBand8 {
            // Direct full-band 8-carrier area mixing (15.20T .. 5.60T on 4.45T ultra-deep UV dark field):
            // 99.1% flat gap-free brightness across 11°–50°, smooth analog look-around parallax with zero
            // stepping, zero radial cosine-warp cliffs, per-view spectral prism combs & motion layers, and
            // jet-black shadows/eyes even at low grazing angles.
            let codebook = GratingCodebook.continuousFullBandStereo8
            var weights: [[Float]] = [[Float](repeating: 0.0, count: kViews)]
            weights.reserveCapacity(uniqueKeys.count)
            for id in 1..<uniqueKeys.count {
                let patKey = uniqueKeys[id]
                var rem = patKey.quant
                var row = [Double](repeating: 0.0, count: kViews)
                var sum = 0.0
                for f in 0..<kViews {
                    let q = Int(rem % radix)
                    rem /= radix
                    guard q > 0 else { continue }
                    let v: Double
                    if usedEffectiveWeightQuant {
                        v = chosenWeightStops[q]
                    } else {
                        let tintIdx = hasPerLayerTint ? Int((patKey.tints >> UInt64(f * 4)) & 0xF) : 0
                        let weightScale: Double
                        if hasPerLayerTint && UInt64(tintIdx) == motionTintId {
                            weightScale = 0.42
                        } else {
                            let clampedIdx = min(tintProfiles.count - 1, tintIdx)
                            weightScale = tintProfiles[clampedIdx][f]
                        }
                        v = weightScale * linearLevels[q]
                    }
                    row[f] = v
                    sum += v
                }
                if sum > 1.0 {
                    let inv = 1.0 / sum
                    for f in 0..<kViews { row[f] *= inv }
                }
                weights.append(row.map(Float.init))
            }
            patternWeights = weights
            let stereoResp = GratingCodebook.continuousFullBandStereoResponse(
                illuminant: project.animation.illuminant,
                lampAngleDeg: centeredFullBand ? GratingCodebook.fullBandLampAngleDeg : GratingCodebook.straightOnLampAngleDeg
            )
            var peak: Float = 0
            for w in patternWeights.dropFirst() {
                for row in stereoResp.response {
                    var sum: Float = 0
                    for f in 0..<kViews { sum += row[f] * w[f] }
                    if sum > peak { peak = sum }
                }
            }
            animation = FieldAnimation(
                mode: .static3D,
                frameCount: kViews,
                illuminant: project.animation.illuminant,
                posesDeg: stereoResp.posesDeg,
                response: stereoResp.response,
                carriers: codebook.entries.map(\.carrier),
                patternIndex: patternIndex,
                patternWeights: patternWeights,
                separation: stereoResp.separation,
                displayGain: peak > 1e-4 ? min(8, 1 / peak) : 3.0,
                usesContinuousTrellis: true,
                trellisDarkPeriodUm: GratingCodebook.fullBandStereoDarkT * BD.channelBitLengthNm / 1000.0,
                disableStereoCosineWarp: true
            )
        } else if isDirectStraightOnPair {
            // Direct eye-matched 2-carrier area mixing (13.40T & 10.10T on 6.00T deep-UV dark field):
            // 100% of each eye's 50% area budget concentrates at peak 555 nm photopic sensitivity
            // with zero FISTA smearing and 36–56:1 straight-on binocular isolation at 35 cm.
            let codebook = GratingCodebook.straightOnStereoPair
            var weights: [[Float]] = [[0.0, 0.0]]
            weights.reserveCapacity(uniqueKeys.count)
            for id in 1..<uniqueKeys.count {
                let key = uniqueKeys[id].quant
                let q0 = Int(key % radix)
                let q1 = Int((key / radix) % radix)
                let w0 = Float(0.5 * linearLevels[q0])
                let w1 = Float(0.5 * linearLevels[q1])
                weights.append([w0, w1])
            }
            patternWeights = weights
            let stereoResp = GratingCodebook.straightOnStereoResponse(illuminant: project.animation.illuminant)
            var peak: Float = 0
            for w in patternWeights.dropFirst() {
                for row in stereoResp.response {
                    peak = max(peak, row[0] * w[0] + row[1] * w[1])
                }
            }
            animation = FieldAnimation(
                mode: .static3D,
                frameCount: 2,
                illuminant: project.animation.illuminant,
                posesDeg: stereoResp.posesDeg,
                response: stereoResp.response,
                carriers: codebook.entries.map(\.carrier),
                patternIndex: patternIndex,
                patternWeights: patternWeights,
                separation: stereoResp.separation,
                displayGain: peak > 1e-4 ? min(6, 1 / peak) : 2.0,
                usesContinuousTrellis: true
            )
        } else {
            let codebook: GratingCodebook = preset != nil ? .continuousTrellis(count: 32) : .bdr
            let solver = TiltAnimationSolver(illuminant: project.animation.illuminant, codebook: codebook)
            let uniqueCount = uniqueKeys.count
            let solvedSlots = IndexedSlots<[Float]>(count: uniqueCount)
            solvedSlots.set(0, [Float](repeating: 0, count: solver.model.columns))
            let immutableKeys = uniqueKeys
            let immutableLevels = linearLevels
            let immutableRadix = radix
            if uniqueCount > 1 {
                DispatchQueue.concurrentPerform(iterations: uniqueCount - 1) { offset in
                    let id = offset + 1
                    var rem = immutableKeys[id].quant
                    var intensities = [Double](repeating: 0, count: kViews)
                    for f in 0..<kViews {
                        intensities[f] = immutableLevels[Int(rem % immutableRadix)]
                        rem /= immutableRadix
                    }
                    solvedSlots.set(id, solver.solve(intensities: intensities).map(Float.init))
                }
            }
            patternWeights = solvedSlots.results.map { $0 ?? [Float](repeating: 0, count: solver.model.columns) }

            let response = solver.model.matrix.map { $0.map(Float.init) }
            var peak: Float = 0
            for w in patternWeights.dropFirst() {
                for row in response {
                    peak = max(peak, zip(row, w).reduce(0) { $0 + $1.0 * $1.1 })
                }
            }
            animation = FieldAnimation(
                mode: .static3D,
                frameCount: kViews,
                illuminant: project.animation.illuminant,
                posesDeg: solver.model.posesDeg,
                response: response,
                carriers: solver.codebook.entries.map(\.carrier),
                patternIndex: patternIndex,
                patternWeights: patternWeights,
                separation: solver.separation(frames: kViews),
                displayGain: peak > 1e-4 ? min(6, 1 / peak) : 1,
                usesContinuousTrellis: codebook.isContinuousTrellis
            )
        }

        var brightness = [Float](repeating: 0, count: totalCells)
        var dark = 0, holo = 0
        for c in 0..<totalCells where mediaMask[c] == 0 {
            let pid = Int(patternIndex[c])
            let b = pid == 0 ? Float(0) : min(1, patternWeights[pid].reduce(0, +))
            brightness[c] = b
            holo += 1
            if b < 0.05 { dark += 1 }
        }
        let meanCov = stereoViews.reduce(0.0) { $0 + $1.coverage } / Double(kViews)
        return HologramField(
            views: kViews, radialBins: radialBins, angularBins: angularBins, binsPerView: binsPerView,
            rMinMm: rMin, rMaxMm: rMax, brightness: brightness, layerIndex: layerIndex, mediaMask: mediaMask,
            cells: cells, mediaDesignBand: mediaBand,
            darkFieldRatio: holo > 0 ? Double(dark) / Double(holo) : 1,
            meanCoverage: meanCov, viewSlotDeg: 360 / Double(kViews),
            normalTangential: [], depthMm: depthMm, animation: animation,
            parallax: isDirectFullBand8 && layerKinds.contains(.model3D)
                ? ParallaxReport.measure(ids: patternIndex, weights: patternWeights,
                                         depths: stereoViews.map(\.depthMm), media: mediaMask) : nil
        )
    }
}
