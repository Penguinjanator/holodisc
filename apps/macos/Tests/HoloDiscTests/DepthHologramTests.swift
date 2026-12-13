import CoreGraphics
import CoreML
import Foundation
import ImageIO
import Security
import Testing
import os
import simd
@testable import HoloDiscCore

// MARK: - Depth relief

@Suite("Depth relief: height field, mesh and preview")
struct DepthReliefBuilderTests {
    // MARK: Fixtures

    /// Depth map from a per-pixel closure, row 0 at the top.
    static func depthMap(_ width: Int, _ height: Int, _ depth: (_ x: Int, _ y: Int) -> Float) -> DepthMap {
        var samples = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width { samples[y * width + x] = depth(x, y) }
        }
        return DepthMap(width: width, height: height, inverseDepth: samples)
    }

    /// Hemisphere of `radius` pixels rising from a flat far plane, centred in a square frame.
    static func hemisphere(size: Int = 128, radius: Float = 40, far: Float = 0.2, near: Float = 1) -> DepthMap {
        let centre = Float(size - 1) / 2
        return depthMap(size, size) { x, y in
            let d2 = (Float(x) - centre) * (Float(x) - centre) + (Float(y) - centre) * (Float(y) - centre)
            return d2 < radius * radius ? far + (near - far) * (1 - d2 / (radius * radius)).squareRoot() : far
        }
    }

    /// A 96 × 96 scene for the curve and smoothing tests: far background (0), a mid-depth plateau
    /// (0.5) with a single near pixel in its middle, and a separate near tower (1) that pins the
    /// 98.5th percentile, so the plateau normalises to exactly 0.5.
    static func plateauScene(spike: Bool = true) -> DepthMap {
        depthMap(96, 96) { x, y in
            if (8..<24).contains(x) && (8..<24).contains(y) { return 1 }
            if spike && x == 64 && y == 64 { return 1 }
            return (40..<88).contains(x) && (40..<88).contains(y) ? 0.5 : 0
        }
    }

    /// No cut-off, linear curve, no feather, no smoothing: the height is the normalised depth itself.
    static let raw = DepthReliefSettings(backgroundCutoff: 0, gamma: 1, smoothing: 0, edgeFeather: 0)

    /// Deterministic generator (SplitMix64), so every run sees the same maps.
    struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Volume enclosed by the triangles, positive when they are wound outward.
    static func signedVolume(_ mesh: TriangleMesh) -> Double {
        var volume = 0.0
        var t = 0
        while t + 2 < mesh.indices.count {
            let a = SIMD3<Double>(mesh.positions[Int(mesh.indices[t])])
            let b = SIMD3<Double>(mesh.positions[Int(mesh.indices[t + 1])])
            let c = SIMD3<Double>(mesh.positions[Int(mesh.indices[t + 2])])
            volume += simd_dot(a, simd_cross(b, c)) / 6
            t += 3
        }
        return volume
    }

    /// Every directed edge is used by one triangle and its reverse by another, so neighbouring
    /// triangles agree on which side is outside.
    static func isConsistentlyWound(_ mesh: TriangleMesh) -> Bool {
        var directed = Set<UInt64>()
        var t = 0
        while t + 2 < mesh.indices.count {
            for k in 0..<3 {
                let a = UInt64(mesh.indices[t + k]), b = UInt64(mesh.indices[t + (k + 1) % 3])
                guard directed.insert(a << 32 | b).inserted else { return false }
            }
            t += 3
        }
        return !directed.isEmpty && directed.allSatisfy { directed.contains(($0 & 0xFFFF_FFFF) << 32 | $0 >> 32) }
    }

    /// V − E + F: 2 for every closed surface without a hole, 0 for a ring.
    static func eulerCharacteristic(_ mesh: TriangleMesh) -> Int {
        var edges = Set<UInt64>()
        var t = 0
        while t + 2 < mesh.indices.count {
            for k in 0..<3 {
                let a = UInt64(mesh.indices[t + k]), b = UInt64(mesh.indices[t + (k + 1) % 3])
                edges.insert(min(a, b) << 32 | max(a, b))
            }
            t += 3
        }
        return Set(mesh.indices).count - edges.count + mesh.triangleCount
    }

    /// Height of the top surface at a grid corner, nil when no vertex sits there.
    static func topHeight(_ mesh: TriangleMesh, x: Float, y: Float) -> Float? {
        mesh.positions.filter { abs($0.x - x) < 1e-4 && abs($0.y - y) < 1e-4 }.map(\.z).max()
    }

    /// Lowest and highest point of the top surface (everything above the flat back).
    static func topRange(_ mesh: TriangleMesh) -> (min: Float, max: Float) {
        let tops = mesh.positions.filter { $0.z > 0 }.map(\.z)
        return (tops.min() ?? 0, tops.max() ?? 0)
    }

    /// Inclusive pixel bounds of a field's mask.
    static func maskBounds(_ field: NormalizedDepthField) -> (x: ClosedRange<Int>, y: ClosedRange<Int>)? {
        var xs: [Int] = [], ys: [Int] = []
        for k in field.mask.indices where field.mask[k] != 0 {
            xs.append(k % field.width)
            ys.append(k / field.width)
        }
        guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return nil }
        return (x0...x1, y0...y1)
    }

    /// What every relief must be: non-empty, valid, watertight, wound outward, finite, resting on
    /// z = 0, and centred with its longer side spanning exactly [-1, 1].
    static func expectClosedRelief(_ mesh: TriangleMesh, at location: SourceLocation = #_sourceLocation) {
        #expect(!mesh.isEmpty, sourceLocation: location)
        #expect(mesh.hasValidIndices, sourceLocation: location)
        #expect(mesh.isWatertight, "every edge is shared by exactly two triangles", sourceLocation: location)
        #expect(isConsistentlyWound(mesh), "neighbouring triangles agree on the outside", sourceLocation: location)
        #expect(signedVolume(mesh) > 0, "triangles are wound outward", sourceLocation: location)
        let finite = mesh.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }
        #expect(finite, "finite positions", sourceLocation: location)
        #expect(mesh.normals.count == mesh.positions.count, sourceLocation: location)
        #expect(mesh.normals.allSatisfy { abs(simd_length($0) - 1) < 1e-3 }, "unit normals", sourceLocation: location)
        let (lo, hi) = mesh.bounds
        #expect(lo.z == 0, "the back rests on z = 0", sourceLocation: location)
        #expect(abs(lo.x + hi.x) < 1e-4 && abs(lo.y + hi.y) < 1e-4, "centred on the origin", sourceLocation: location)
        #expect(abs(max(hi.x, hi.y) - 1) < 1e-4, "the longer side spans [-1, 1]", sourceLocation: location)
    }

    /// Distance of a vertex from the Z axis.
    static func distanceFromAxis(_ p: SIMD3<Float>) -> Float { (p.x * p.x + p.y * p.y).squareRoot() }

    /// The two tones of the preview's checkerboard, as RGBA bytes.
    static let backdrop: (dark: [UInt8], light: [UInt8]) = ([0x0B, 0x0D, 0x12, 0xFF], [0x11, 0x14, 0x1B, 0xFF])

    /// RGBA bytes of an image as it is drawn, top row first.
    static func drawnRGBA(_ image: CGImage) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        try #require(drawn)
        return bytes
    }

    /// The preview ramp as specified: indigo → cyan at mid height → warm gold.
    static func rampColour(_ height: Float) -> SIMD3<Float> {
        let indigo = SIMD3<Float>(0x31, 0x2E, 0x81), cyan = SIMD3<Float>(0x38, 0xBD, 0xF8)
        let gold = SIMD3<Float>(0xFB, 0xBF, 0x24)
        return height <= 0.5 ? indigo + (cyan - indigo) * (height * 2) : cyan + (gold - cyan) * (height * 2 - 1)
    }

    // MARK: Height field

    @Test func hemisphereMaskIsTheAnalyticDisc() {
        let map = Self.hemisphere()
        let field = DepthReliefBuilder.normalize(map, settings: DepthReliefSettings())
        #expect(field.width == 128 && field.height == 128)
        #expect(field.values.count == 128 * 128 && field.mask.count == 128 * 128)
        var missing = 0, spilled = 0, raisedBackground = 0
        for y in 0..<128 {
            for x in 0..<128 {
                let k = y * 128 + x
                let d = simd_length(SIMD2(Float(x) - 63.5, Float(y) - 63.5))
                if d <= 39 && field.mask[k] != 1 { missing += 1 }
                if d >= 40 && field.mask[k] != 0 { spilled += 1 }
                if field.mask[k] == 0 && field.values[k] != 0 { raisedBackground += 1 }
            }
        }
        #expect(missing == 0, "the dome is foreground to within a pixel of its rim")
        #expect(spilled == 0, "the far plane is cut away")
        #expect(raisedBackground == 0, "cut-away pixels have height 0")
        #expect(field.activeCount > 4778 && field.activeCount < 5027, "between the discs of radius 39 and 40")
        #expect(abs(field.coverage - Double(field.activeCount) / 16384) < 1e-12)
        // The apex is the highest point and the dome rises monotonically towards it.
        let apex = field.values[64 * 128 + 64]
        #expect(apex == field.values.max() && apex > 0.999)
        let row = (26...63).map { field.values[64 * 128 + $0] }
        #expect(zip(row, row.dropFirst()).allSatisfy { $1 >= $0 - 1e-6 })
        #expect(row[0] < 0.35, "the silhouette starts near the base plate")
        #expect(field.values.allSatisfy { $0 >= 0 && $0 <= 1 })
    }

    @Test func zeroCutoffKeepsTheWholeFrame() {
        var settings = DepthReliefSettings()
        settings.backgroundCutoff = 0
        let field = DepthReliefBuilder.normalize(Self.hemisphere(), settings: settings)
        #expect(field.activeCount == 128 * 128 && field.coverage == 1)
        #expect(field.mask.allSatisfy { $0 == 1 })
        // The far plane is the base plate, the dome still rises from it.
        #expect(field.values[64 * 128 + 4] < 0.01 && field.values[64 * 128 + 64] > 0.99)
    }

    @Test func robustRangeIsTheSecondAndNearTopPercentile() throws {
        // 0 … 999 once each: nearest ranks 20 and 984.
        let ramp = (0..<1000).map(Float.init)
        let range = try #require(ramp.withUnsafeBufferPointer(DepthReliefBuilder.robustRange))
        #expect(range.lo == 20 && range.hi == 984)
        let field = DepthReliefBuilder.normalize(DepthMap(width: 40, height: 25, inverseDepth: ramp),
                                                 settings: Self.raw)
        #expect(field.values[20] == 0 && field.values[984] == 1 && field.values[5] == 0 && field.values[999] == 1)
        #expect(abs(field.values[502] - 0.5) < 1e-6)

        // A handful of wild outliers does not stretch the range, and unusable samples are not counted.
        var noisy = ramp
        for (k, outlier) in [Float.greatestFiniteMagnitude, 1e30, 1e30, 4e9, 1e12].enumerated() {
            noisy[990 + k] = outlier
        }
        noisy += [.nan, .infinity, -.infinity, -5, -1e30]
        let robust = try #require(noisy.withUnsafeBufferPointer(DepthReliefBuilder.robustRange))
        #expect(robust.lo == 20 && robust.hi == 984)

        #expect([Float(7)].withUnsafeBufferPointer(DepthReliefBuilder.robustRange).map { [$0.lo, $0.hi] } == [7, 7])
        #expect([Float.nan, -1, .infinity].withUnsafeBufferPointer(DepthReliefBuilder.robustRange) == nil)
        #expect([Float]().withUnsafeBufferPointer(DepthReliefBuilder.robustRange) == nil)
    }

    @Test func robustRangeMatchesASortedReference() {
        // Values over 17 orders of magnitude plus every kind of unusable or awkward sample.
        var generator = Generator(state: 0x00C0_FFEE)
        var samples = (0..<6000).map { _ in Float(exp(Double.random(in: -20...20, using: &generator))) }
        samples += [0, -0.0, .leastNonzeroMagnitude, .leastNormalMagnitude, .greatestFiniteMagnitude]
        samples += [.nan, .signalingNaN, .infinity, -.infinity, -1, -.leastNonzeroMagnitude]
        samples.shuffle(using: &generator)
        samples += [Float](repeating: 3, count: 6100 - samples.count)
        let usable = samples.filter { $0 >= 0 && $0 < .infinity }.sorted()
        let lo = usable[Int((Double(usable.count - 1) * 0.02).rounded())]
        let hi = usable[Int((Double(usable.count - 1) * 0.985).rounded())]

        let field = DepthReliefBuilder.normalize(DepthMap(width: 100, height: 61, inverseDepth: samples),
                                                 settings: Self.raw)
        let wrong = samples.indices.filter { k in
            let v = samples[k]
            guard v >= 0 && v < .infinity else { return field.mask[k] != 0 || field.values[k] != 0 }
            return field.mask[k] != 1 || field.values[k] != min(1, max(0, (v - lo) / (hi - lo)))
        }
        #expect(wrong.isEmpty, "first wrong sample: \(wrong.first.map { "\($0) = \(samples[$0])" } ?? "none")")
    }

    @Test func cutOffKeepsEverythingAtOrAboveIt() {
        // 0 … 999 once each normalises to n = (k − 20) / 964, so n = 0.25 falls exactly on sample 261.
        let map = DepthMap(width: 40, height: 25, inverseDepth: (0..<1000).map(Float.init))
        let quarter = DepthReliefSettings(backgroundCutoff: 0.25, gamma: 1, smoothing: 0)
        let field = DepthReliefBuilder.normalize(map, settings: quarter)
        #expect(field.mask == (0..<1000).map { $0 >= 261 ? 1 : 0 })
        let wrong = (0..<1000).filter { k in
            let n = min(1, max(0, (Float(k) - 20) / 964))
            return abs(field.values[k] - (k >= 261 ? (n - 0.25) / 0.75 : 0)) > 1e-6
        }
        #expect(wrong.isEmpty, "first wrong sample: \(wrong.first ?? -1)")
        #expect(field.values[260] == 0 && field.values[261] == 0 && field.values[984] == 1)
        // The deepest cut-off the slider allows starts at 20 + 0.85 × 964 = 839.4.
        let deepest = DepthReliefBuilder.normalize(map, settings: DepthReliefSettings(backgroundCutoff: 0.85))
        #expect(deepest.mask == (0..<1000).map { $0 >= 840 ? 1 : 0 })
    }

    @Test func flatDepthBecomesAFullHeightPlate() {
        for value: Float in [0, 0.37, 1e-30, 12_000] {
            let field = DepthReliefBuilder.normalize(Self.depthMap(12, 9) { _, _ in value },
                                                     settings: DepthReliefSettings())
            #expect(field.mask.allSatisfy { $0 == 1 }, "\(value)")
            #expect(field.values.allSatisfy { abs($0 - 1) < 1e-6 }, "\(value)")
        }
        // Depth differences at the limit of Float precision are noise, not relief.
        let noise = DepthReliefBuilder.normalize(Self.depthMap(12, 9) { x, _ in x % 2 == 0 ? 2 : 2.000_000_2 },
                                                 settings: DepthReliefSettings())
        #expect(noise.values.allSatisfy { abs($0 - 1) < 1e-6 })
    }

    @Test func gammaBendsMidDepths() {
        let map = Self.plateauScene(spike: false)
        func field(gamma: Double) -> NormalizedDepthField {
            DepthReliefBuilder.normalize(map, settings: DepthReliefSettings(gamma: gamma, smoothing: 0))
        }
        let plateau = 60 * 96 + 60, tower = 16 * 96 + 16, background = 30 * 96 + 30
        let linear = field(gamma: 1), lifted = field(gamma: 0.5), flattened = field(gamma: 2)
        // (0.5 − 0.18) / (1 − 0.18) through each curve.
        let t = Float((0.5 - 0.18) / 0.82)
        #expect(abs(linear.values[plateau] - t) < 1e-5)
        #expect(abs(lifted.values[plateau] - t.squareRoot()) < 1e-5)
        #expect(abs(flattened.values[plateau] - t * t) < 1e-5)
        #expect(lifted.values[plateau] > linear.values[plateau] && linear.values[plateau] > flattened.values[plateau])
        for curved in [linear, lifted, flattened] {
            #expect(curved.values[tower] == 1 && curved.values[background] == 0)
            #expect(curved.mask == linear.mask, "the curve does not move the silhouette")
        }
    }

    @Test func smoothingAttenuatesASpikeButKeepsTheMask() {
        let map = Self.plateauScene()
        func field(smoothing: Double) -> NormalizedDepthField {
            DepthReliefBuilder.normalize(map, settings: DepthReliefSettings(gamma: 1, smoothing: smoothing))
        }
        let spike = 64 * 96 + 64, plateau = 50 * 96 + 50, edge = 60 * 96 + 40, outside = 60 * 96 + 39
        let level = Float((0.5 - 0.18) / 0.82)
        let sharp = field(smoothing: 0), soft = field(smoothing: 1), softer = field(smoothing: 0.5)
        #expect(sharp.values[spike] == 1, "untouched without smoothing")
        #expect(abs(sharp.values[plateau] - level) < 1e-6)

        // sigma = 0.012 × 96 px: the lone pixel sinks most of the way into the plateau and spreads out.
        #expect(soft.values[spike] < 0.55 && soft.values[spike] > level + 0.03)
        #expect(soft.values[spike + 1] > level + 0.01 && soft.values[spike + 96] > level + 0.01)
        #expect(softer.values[spike] > soft.values[spike] && softer.values[spike] < 1, "more smoothing, less spike")
        // Far from the spike and from any edge nothing changes.
        #expect(abs(soft.values[plateau] - level) < 1e-5)
        #expect(abs(soft.values[16 * 96 + 16] - 1) < 1e-5)
        // Cut-away pixels neither pull the silhouette down nor get raised themselves.
        #expect(abs(soft.values[edge] - level) < 1e-5, "the plateau edge keeps its height")
        #expect(soft.values[outside] == 0 && soft.mask[outside] == 0)
        #expect(soft.mask == sharp.mask && softer.mask == sharp.mask)
        #expect(soft.values.allSatisfy { $0 >= 0 && $0 <= 1 })
    }

    @Test func smoothingIsAMaskNormalisedGaussian() {
        // An uneven subject with holes in a wide frame: sigma follows the longer side, 0.012 × 160 px.
        let map = Self.depthMap(160, 64) { x, y in
            let u = Float(x) / 160, v = Float(y) / 64
            return max(0, sin(9 * u + 2 * v) + 0.6 * cos(14 * v - 5 * u))
        }
        let sharp = DepthReliefBuilder.normalize(map, settings: DepthReliefSettings(gamma: 1, smoothing: 0))
        let soft = DepthReliefBuilder.normalize(map, settings: DepthReliefSettings(gamma: 1, smoothing: 1))
        #expect(soft.mask == sharp.mask)
        #expect(sharp.coverage > 0.3 && sharp.coverage < 0.9, "the subject has a silhouette inside the frame")
        // Brute force over every seventh subject pixel: a Gaussian that only sees subject pixels.
        let sigma = 0.012 * 160, reach = 12
        var worst = 0.0, moved = 0.0, checked = 0
        for k in stride(from: 0, to: sharp.mask.count, by: 7) where sharp.mask[k] != 0 {
            let x = k % 160, y = k / 160
            var sum = 0.0, weight = 0.0
            for yy in max(0, y - reach)...min(63, y + reach) {
                for xx in max(0, x - reach)...min(159, x + reach) where sharp.mask[yy * 160 + xx] != 0 {
                    let g = exp(-Double((xx - x) * (xx - x) + (yy - y) * (yy - y)) / (2 * sigma * sigma))
                    sum += g * Double(sharp.values[yy * 160 + xx])
                    weight += g
                }
            }
            worst = max(worst, abs(Double(soft.values[k]) - sum / weight))
            moved = max(moved, abs(Double(soft.values[k]) - Double(sharp.values[k])))
            checked += 1
        }
        #expect(checked > 400 && worst < 2e-3, "worst deviation \(worst) over \(checked) pixels")
        #expect(moved > 0.02, "smoothing changed the field by up to \(moved)")
    }

    @Test func borderFeatherFadesAFullFrameRelief() {
        let map = Self.depthMap(96, 64) { _, _ in 0.8 }
        func field(cutoff: Double, feather: Double, smoothing: Double = 0) -> NormalizedDepthField {
            DepthReliefBuilder.normalize(map, settings: DepthReliefSettings(backgroundCutoff: cutoff, gamma: 1,
                                                                            smoothing: smoothing, edgeFeather: feather))
        }
        // Smoothstep of the distance from the frame edge to the pixel centre over 0.25 × 64 px.
        let feathered = field(cutoff: 0, feather: 0.25)
        var worst: Float = 0
        for y in 0..<64 {
            for x in 0..<96 {
                let t = min(1, (Float(min(x, 95 - x, y, 63 - y)) + 0.5) / 16)
                worst = max(worst, abs(feathered.values[y * 96 + x] - t * t * (3 - 2 * t)))
            }
        }
        #expect(worst < 1e-6)
        #expect(feathered.mask.allSatisfy { $0 == 1 }, "the feather lowers the border, it does not cut it away")
        let border = (0..<96).map { feathered.values[$0] } + (0..<64).map { feathered.values[$0 * 96 + 95] }
        #expect(border.allSatisfy { $0 < 0.01 })
        #expect(feathered.values[32 * 96 + 48] == 1)

        // Off at 0, and ignored as soon as the background is really cut away.
        #expect(field(cutoff: 0, feather: 0).values.allSatisfy { $0 == 1 })
        #expect(field(cutoff: 0.18, feather: 0.25).values.allSatisfy { $0 == 1 })
        #expect(field(cutoff: 0.019, feather: 0.25) == feathered)
        // With the default settings and smoothing the border still ends at the plate.
        let smoothed = DepthReliefBuilder.normalize(map, settings: DepthReliefSettings(backgroundCutoff: 0))
        #expect((0..<96).allSatisfy { smoothed.values[$0] < 0.05 } && smoothed.values[32 * 96 + 48] > 0.999)
    }

    // MARK: Mesh

    @Test func hemisphereMeshIsAWatertightReliefInTheUnitFrame() throws {
        let settings = DepthReliefSettings()
        let mesh = try DepthReliefBuilder.buildMesh(Self.hemisphere())
        #expect(mesh == (try DepthReliefBuilder.buildMesh(Self.hemisphere(), settings: settings)), "default settings")
        Self.expectClosedRelief(mesh)
        #expect(Self.eulerCharacteristic(mesh) == 2, "one closed surface without holes")
        let (lo, hi) = mesh.bounds
        #expect(abs(lo.x + 1) < 1e-4 && abs(hi.x - 1) < 1e-4 && abs(lo.y + 1) < 1e-4 && abs(hi.y - 1) < 1e-4)
        let peak = Float(settings.baseThickness + settings.reliefDepth)
        #expect(hi.z <= peak + 1e-6 && hi.z > peak * 0.97, "the apex reaches base + relief depth")

        // The apex faces the viewer; the back faces away.
        func nearestToAxis(where included: (SIMD3<Float>) -> Bool) -> Int? {
            mesh.positions.indices.filter { included(mesh.positions[$0]) }
                .min { Self.distanceFromAxis(mesh.positions[$0]) < Self.distanceFromAxis(mesh.positions[$1]) }
        }
        let apex = try #require(nearestToAxis { $0.z > 0 })
        #expect(abs(mesh.positions[apex].z - peak) < peak * 0.03 && mesh.normals[apex].z > 0.99)
        let back = try #require(nearestToAxis { $0.z == 0 })
        #expect(mesh.normals[back].z < -0.99)

        // Volume = footprint × mean height, and a dome's mean height sits well between plate and apex.
        var footprint = 0.0
        var t = 0
        while t + 2 < mesh.indices.count {
            let a = mesh.positions[Int(mesh.indices[t])], b = mesh.positions[Int(mesh.indices[t + 1])]
            let c = mesh.positions[Int(mesh.indices[t + 2])]
            if a.z == 0 && b.z == 0 && c.z == 0 { footprint += Double(simd_length(simd_cross(b - a, c - a))) / 2 }
            t += 3
        }
        #expect(abs(footprint - .pi) < 0.1, "a disc of radius 1")
        let meanHeight = Self.signedVolume(mesh) / footprint
        #expect(meanHeight > 0.27 && meanHeight < 0.37, "mean height \(meanHeight)")
    }

    @Test func meshFollowsTheMapOrientation() throws {
        // Nearest at the top-right pixel, farthest at the bottom-left.
        let map = Self.depthMap(64, 48) { x, y in 1 + Float(x) / 63 + 0.5 * Float(47 - y) / 47 }
        var settings = Self.raw
        settings.resolution = 96
        let mesh = try DepthReliefBuilder.buildMesh(map, settings: settings)
        Self.expectClosedRelief(mesh)
        let (lo, hi) = mesh.bounds
        #expect(abs(hi.x - 1) < 1e-4 && abs(hi.y - 0.75) < 1e-4 && abs(lo.y + 0.75) < 1e-4, "64 : 48 keeps its shape")
        let topRight = try #require(Self.topHeight(mesh, x: 1, y: 0.75))
        let topLeft = try #require(Self.topHeight(mesh, x: -1, y: 0.75))
        let bottomRight = try #require(Self.topHeight(mesh, x: 1, y: -0.75))
        let bottomLeft = try #require(Self.topHeight(mesh, x: -1, y: -0.75))
        #expect(abs(topRight - 0.48) < 1e-4, "row 0 is +Y, the last column is +X")
        #expect(abs(bottomLeft - 0.03) < 1e-4)
        #expect(bottomRight > topLeft + 0.05 && topRight > bottomRight + 0.05 && topLeft > bottomLeft + 0.05)
    }

    @Test(arguments: [64, 384])
    func cornerHeightsInterpolateTheField(width: Int) throws {
        // Depth = column index. A grid finer than the map (64 px) interpolates between pixel centres;
        // a coarser one (384 px) averages the pixels around each corner. Either way a linear ramp stays linear.
        let map = Self.depthMap(width, 32) { x, _ in Float(x) }
        var settings = Self.raw
        settings.resolution = 96
        let mesh = try DepthReliefBuilder.buildMesh(map, settings: settings)
        Self.expectClosedRelief(mesh)
        let sorted = map.inverseDepth.sorted()
        let lo = sorted[Int((Double(sorted.count - 1) * 0.02).rounded())]
        let hi = sorted[Int((Double(sorted.count - 1) * 0.985).rounded())]
        var worst: Float = 0, checked = 0
        for p in mesh.positions where p.z > 0 {
            // The corner's position in pixels; pixel k is centred on k + 0.5.
            let column = (p.x + 1) / 2 * Float(width) - 0.5
            // Stay clear of the two kinks where the ramp is clamped.
            guard column > lo + 5 && column < hi - 5 else { continue }
            worst = max(worst, abs(p.z - (0.03 + 0.45 * (column - lo) / (hi - lo))))
            checked += 1
        }
        #expect(checked > 150 && worst < 1e-4, "worst deviation \(worst) over \(checked) corners")
    }

    @Test func wideSubjectKeepsItsAspectRatio() throws {
        // An elliptical dome twice as wide as it is tall.
        let map = Self.depthMap(160, 96) { x, y in
            let q = pow((Float(x) - 79.5) / 60, 2) + pow((Float(y) - 47.5) / 30, 2)
            return q < 1 ? 0.2 + 0.8 * (1 - q).squareRoot() : 0.2
        }
        let mesh = try DepthReliefBuilder.buildMesh(map)
        Self.expectClosedRelief(mesh)
        let bounds = try #require(Self.maskBounds(DepthReliefBuilder.normalize(map, settings: DepthReliefSettings())))
        let (lo, hi) = mesh.bounds
        #expect(abs(lo.x + 1) < 1e-4 && abs(hi.x - 1) < 1e-4)
        // 160 cells along the long side, the short side by the aspect ratio of the subject's bounds.
        let rows = (160 * Double(bounds.y.count) / Double(bounds.x.count)).rounded()
        #expect(abs(Double(hi.y) - rows / 160) < 1e-4 && abs(Double(lo.y) + rows / 160) < 1e-4)
        #expect(hi.y > 0.45 && hi.y < 0.55, "half as tall as wide, short side well inside 1")

        // A tall subject is framed on its height instead.
        let tall = Self.depthMap(96, 160) { x, y in map.inverseDepth[x * 160 + y] }
        let upright = try DepthReliefBuilder.buildMesh(tall)
        Self.expectClosedRelief(upright)
        #expect(abs(upright.bounds.max.y - 1) < 1e-4 && abs(upright.bounds.max.x - hi.y) < 1e-4)
    }

    @Test func pinchCornerBetweenTwoBlocksIsSplit() throws {
        // Two 24 px blocks touching only at the pixel corner (32, 32).
        let map = Self.depthMap(64, 64) { x, y in
            ((8..<32).contains(x) && (8..<32).contains(y)) || ((32..<56).contains(x) && (32..<56).contains(y)) ? 1 : 0.1
        }
        var settings = DepthReliefSettings()
        settings.resolution = 96
        let mesh = try DepthReliefBuilder.buildMesh(map, settings: settings)
        Self.expectClosedRelief(mesh)
        // 48 × 48 cells per block: 4 triangles per cell plus 2 per perimeter edge, and every corner
        // as a top / bottom pair — the touching corner once for each block.
        #expect(mesh.triangleCount == 2 * (4 * 48 * 48 + 2 * 4 * 48))
        #expect(mesh.positions.count == 2 * 2 * 49 * 49)
        #expect(mesh.positions.filter { abs($0.x) < 1e-5 && abs($0.y) < 1e-5 }.count == 4)
        #expect(Self.eulerCharacteristic(mesh) == 4, "two closed boxes")
        // The construction with one shared vertex per corner hangs four walls on the pinch edge.
        #expect(!mesh.welded().isWatertight)
        // Flat tops at full height all the way to the silhouette, so the volume is exact.
        let tops = Self.topRange(mesh)
        #expect(abs(tops.min - 0.48) < 1e-5 && abs(tops.max - 0.48) < 1e-5)
        #expect(abs(Self.signedVolume(mesh) - 2 * 0.48) < 1e-3)
    }

    @Test func checkerboardStaysWatertight() throws {
        // Every inner pixel corner is a pinch.
        let map = Self.depthMap(6, 6) { x, y in (x + y) % 2 == 0 ? 1 : 0.1 }
        var settings = DepthReliefSettings()
        settings.resolution = 96
        let mesh = try DepthReliefBuilder.buildMesh(map, settings: settings)
        Self.expectClosedRelief(mesh)
        #expect(Self.eulerCharacteristic(mesh) == 2 * 18, "18 separate boxes")
        #expect(mesh.triangleCount == 18 * (4 * 16 * 16 + 2 * 4 * 16))
        #expect(!mesh.welded().isWatertight)
        #expect(abs(Self.signedVolume(mesh) - 18 * (4.0 / 36) * 0.48) < 1e-3)
    }

    @Test func ringKeepsItsHole() throws {
        let map = Self.depthMap(96, 96) { x, y in
            let d = simd_length(SIMD2(Float(x) - 47.5, Float(y) - 47.5))
            return d < 40 && d >= 16 ? 1 : 0.1
        }
        let mesh = try DepthReliefBuilder.buildMesh(map)
        Self.expectClosedRelief(mesh)
        #expect(Self.eulerCharacteristic(mesh) == 0, "a ring has one hole")
        #expect(!mesh.positions.contains { Self.distanceFromAxis($0) < 0.38 }, "nothing is built inside the hole")
        let innerRim = mesh.positions.contains { Self.distanceFromAxis($0) < 0.43 && $0.z > 0.4 }
        #expect(innerRim, "the inner rim stands at full height")
        // Outer radius 1, inner radius 0.4.
        #expect(abs(Self.signedVolume(mesh) - .pi * (1 - 0.16) * 0.48) < 0.03)
    }

    @Test func fullFrameReliefIsABoxThatFeathersToThePlate() throws {
        // A pit: nearest along the frame border, farthest in the middle.
        let map = Self.depthMap(96, 64) { x, y in
            0.5 + simd_length(SIMD2(Float(x) - 47.5, Float(y) - 31.5)) / 60
        }
        func mesh(feather: Double) throws -> TriangleMesh {
            try DepthReliefBuilder.buildMesh(map, settings: DepthReliefSettings(backgroundCutoff: 0, resolution: 96,
                                                                                edgeFeather: feather))
        }
        func borderHeights(_ mesh: TriangleMesh) -> [Float] {
            mesh.positions.filter { $0.z > 0 && (abs(abs($0.x) - 1) < 1e-4 || abs(abs($0.y) - 2.0 / 3) < 1e-4) }
                .map(\.z)
        }
        let plain = try mesh(feather: 0), feathered = try mesh(feather: 0.08)
        for box in [plain, feathered] {
            Self.expectClosedRelief(box)
            #expect(Self.eulerCharacteristic(box) == 2)
            // Every cell of the 96 × 64 grid, plus a wall all the way round.
            #expect(box.triangleCount == 4 * 96 * 64 + 2 * 2 * (96 + 64))
            #expect(box.positions.count == 2 * 97 * 65)
            #expect(abs(box.bounds.max.y - 2.0 / 3) < 1e-4 && abs(box.bounds.min.y + 2.0 / 3) < 1e-4)
        }
        #expect(borderHeights(plain).count == 2 * (97 + 65) - 4)
        #expect(borderHeights(plain).allSatisfy { $0 > 0.03 + 0.45 * 0.5 }, "without a feather the border is a cliff")
        #expect(borderHeights(feathered).allSatisfy { $0 < 0.03 + 0.45 * 0.05 }, "with one it ends at the plate")
        #expect(Self.signedVolume(feathered) < Self.signedVolume(plain))
    }

    @Test func cellsAreBuiltByCoverageAndCornersIgnoreCutAwayPixels() throws {
        // 192 px at 96 cells: every cell is exactly 2 × 2 pixels. The left third of the columns has
        // one pixel of four near (not built), the middle third the right-hand two, the right third
        // three; the left corner cells are solid so the subject spans the frame.
        let map = Self.depthMap(192, 192) { x, y in
            let i = x / 2, j = y / 2, px = x % 2, py = y % 2
            if i == 0 && (j == 0 || j == 95) { return 1 }
            if i < 32 { return px == 0 && py == 0 ? 1 : 0.1 }
            if i < 64 { return px == 1 ? 1 : 0.1 }
            return px == 1 || py == 0 ? 1 : 0.1
        }
        var settings = DepthReliefSettings()
        settings.resolution = 96
        let mesh = try DepthReliefBuilder.buildMesh(map, settings: settings)
        Self.expectClosedRelief(mesh)
        // Flat tops at full height everywhere — also at corners whose own footprint holds only
        // cut-away pixels (the column where the second third begins) — so volume counts the cells.
        let tops = Self.topRange(mesh)
        #expect(abs(tops.min - 0.48) < 1e-5 && abs(tops.max - 0.48) < 1e-5)
        let cells = Self.signedVolume(mesh) / (0.48 * pow(2.0 / 96, 2))
        #expect(abs(cells - Double(96 * 64 + 2)) < 0.5, "half-covered cells count, quarter-covered do not: \(cells)")
    }

    @Test func resolutionScalesTheTriangleCount() throws {
        let map = Self.hemisphere()
        var counts: [Int] = []
        for resolution in [96, 160, 224] {
            var settings = DepthReliefSettings()
            settings.resolution = resolution
            let mesh = try DepthReliefBuilder.buildMesh(map, settings: settings)
            Self.expectClosedRelief(mesh)
            counts.append(mesh.triangleCount)
        }
        #expect(counts[0] < counts[1] && counts[1] < counts[2])
        // The grid spans the subject's bounds, so it is covered in the proportion the mask covers them:
        // four triangles per covered cell, plus two per rim edge (4 × resolution edges round a convex shape).
        let field = DepthReliefBuilder.normalize(map, settings: DepthReliefSettings())
        let bounds = try #require(Self.maskBounds(field))
        let covered = Double(field.activeCount) / Double(bounds.x.count * bounds.y.count)
        for (count, resolution) in zip(counts, [96.0, 160, 224]) {
            let expected = 4 * covered * resolution * resolution + 8 * resolution
            #expect(abs(Double(count) / expected - 1) < 0.01, "\(resolution): \(count), expected about \(expected)")
        }
    }

    @Test(arguments: [1, 2, 3, 4])
    func randomMasksAlwaysCloseUp(seed: UInt64) throws {
        var generator = Generator(state: seed)
        var settings = DepthReliefSettings()
        settings.resolution = 96
        // Pixel noise on a grid finer than the map: cells line up with pixels and diagonal
        // neighbours pinch everywhere.
        var noise = Self.depthMap(24, 20) { _, _ in
            Float.random(in: 0..<1, using: &generator) < 0.55 ? Float.random(in: 0.6...1, using: &generator) : 0.05
        }
        for _ in 0..<24 { noise.inverseDepth[Int.random(in: 0..<480, using: &generator)] = .nan }
        let fine = try DepthReliefBuilder.buildMesh(noise, settings: settings)
        Self.expectClosedRelief(fine)
        #expect(!fine.welded().isWatertight, "the map has pinch corners")

        // The same on a grid coarser than the map, where coverage decides and nothing lines up.
        let speckle = Self.depthMap(200, 150) { _, _ in
            Float.random(in: 0..<1, using: &generator) < 0.5 ? Float.random(in: 0.6...1, using: &generator) : 0.05
        }
        let coarse = try DepthReliefBuilder.buildMesh(speckle, settings: settings)
        Self.expectClosedRelief(coarse)
        #expect(!coarse.welded().isWatertight)

        // Smooth blobs with holes, necks and islands.
        let phases = (0..<6).map { _ in Float.random(in: 0..<(2 * .pi), using: &generator) }
        let blobs = Self.depthMap(240, 180) { x, y in
            let u = Float(x) / 240, v = Float(y) / 180
            let wave = sin(11 * u + phases[0]) * cos(9 * v + phases[1]) + sin(17 * (u + v) + phases[2])
                + cos(23 * u - 13 * v + phases[3]) * 0.6 + sin(29 * v + phases[4]) * cos(7 * u + phases[5]) * 0.5
            return max(0, wave)
        }
        Self.expectClosedRelief(try DepthReliefBuilder.buildMesh(blobs, settings: settings))
    }

    // MARK: Robustness

    @Test func unusableSamplesNeverBecomeGeometry() throws {
        var map = Self.hemisphere()
        var poisoned: [Int] = []
        for y in 60..<64 {
            for x in 60..<64 { poisoned.append(y * 128 + x) }
        }
        for k in poisoned { map.inverseDepth[k] = .nan }
        for (k, bad) in [Float.infinity, -.infinity, -1, -.greatestFiniteMagnitude, .signalingNaN].enumerated() {
            map.inverseDepth[80 * 128 + 50 + k] = bad
            poisoned.append(80 * 128 + 50 + k)
        }
        for cutoff in [0, 0.18, 0.85] {
            var settings = DepthReliefSettings()
            settings.backgroundCutoff = cutoff
            let field = DepthReliefBuilder.normalize(map, settings: settings)
            #expect(poisoned.allSatisfy { field.mask[$0] == 0 && field.values[$0] == 0 }, "cut-off \(cutoff)")
            #expect(field.values.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
            #expect(field.mask[64 * 128 + 64] == 1, "the rest of the dome is still there")
            let mesh = try DepthReliefBuilder.buildMesh(map, settings: settings)
            Self.expectClosedRelief(mesh)
            #expect(DepthReliefBuilder.renderPreviewCGImage(map, settings: settings) != nil)
        }
        // Both poisoned patches lie inside the dome and are holes in the mesh. The dome spans
        // pixels 25 … 102, so the 4 × 4 px block is the square just left of and above the centre.
        let mesh = try DepthReliefBuilder.buildMesh(map)
        #expect(Self.eulerCharacteristic(mesh) == -2, "one closed surface with two holes")
        #expect(!mesh.positions.contains { $0.x > -0.09 && $0.x < -0.01 && $0.y > 0.01 && $0.y < 0.09 })
    }

    @Test func tinyAndConstantMapsBuildABox() throws {
        var settings = DepthReliefSettings()
        settings.resolution = 96
        // One pixel and a constant frame: a full-height box over the whole grid.
        for map in [DepthMap(width: 1, height: 1, inverseDepth: [0.4]), Self.depthMap(5, 5) { _, _ in 3 },
                    DepthMap(width: 1, height: 1, inverseDepth: [0])] {
            let field = DepthReliefBuilder.normalize(map, settings: settings)
            #expect(field.mask.allSatisfy { $0 == 1 } && field.values.allSatisfy { abs($0 - 1) < 1e-6 })
            let box = try DepthReliefBuilder.buildMesh(map, settings: settings)
            Self.expectClosedRelief(box)
            #expect(box.triangleCount == 4 * 96 * 96 + 2 * 4 * 96)
            #expect(abs(Self.signedVolume(box) - 4 * 0.48) < 1e-3)
        }
        // 2 × 2 with one unusable pixel: the two pixels in front of the cut-off touch diagonally.
        let diagonal = DepthMap(width: 2, height: 2, inverseDepth: [0.1, 0.9, 0.5, .nan])
        let field = DepthReliefBuilder.normalize(diagonal, settings: settings)
        #expect(field.mask == [0, 1, 1, 0])
        let pinched = try DepthReliefBuilder.buildMesh(diagonal, settings: settings)
        Self.expectClosedRelief(pinched)
        #expect(Self.eulerCharacteristic(pinched) == 4 && !pinched.welded().isWatertight)
        // A single row and a single column: the short side still gets its two cells.
        let row = try DepthReliefBuilder.buildMesh(Self.depthMap(200, 1) { x, _ in Float(x) }, settings: settings)
        let column = try DepthReliefBuilder.buildMesh(Self.depthMap(1, 200) { _, y in Float(y) }, settings: settings)
        Self.expectClosedRelief(row)
        Self.expectClosedRelief(column)
        #expect(abs(row.bounds.max.y - 2.0 / 96) < 1e-5 && abs(column.bounds.max.x - 2.0 / 96) < 1e-5)
        #expect(row.triangleCount == 4 * 96 * 2 + 2 * 2 * (96 + 2) && column.triangleCount == row.triangleCount)
    }

    @Test func invalidAndEmptyMapsAreRejected() {
        let invalid = [
            DepthMap(width: 0, height: 0, inverseDepth: []),
            DepthMap(width: 4, height: 3, inverseDepth: [1, 2]),
            DepthMap(width: 2, height: 2, inverseDepth: [1, 2, 3, 4, 5]),
            DepthMap(width: 4, height: 0, inverseDepth: []),
            DepthMap(width: -2, height: 3, inverseDepth: [1, 2, 3, 4, 5, 6]),
            DepthMap(width: .max, height: .max, inverseDepth: [1]),
            DepthMap(width: 1 << 20, height: 1 << 20, inverseDepth: []),
        ]
        for map in invalid {
            #expect(!map.isValid)
            #expect(throws: DepthReliefError.emptyDepthMap) { try DepthReliefBuilder.buildMesh(map) }
            #expect(DepthReliefBuilder.renderPreviewCGImage(map, settings: DepthReliefSettings()) == nil)
            let field = DepthReliefBuilder.normalize(map, settings: DepthReliefSettings())
            #expect(field.width == map.width && field.height == map.height)
            #expect(field.activeCount == 0 && field.coverage == 0 && field.values.allSatisfy { $0 == 0 })
            #expect(field.values.count == field.mask.count)
        }
        // A mismatched map still reports a frame of its stated size.
        let stated = DepthReliefBuilder.normalize(invalid[1], settings: DepthReliefSettings())
        #expect(stated.mask == [UInt8](repeating: 0, count: 12) && stated.values.count == 12)

        // Valid size, but not one sample to read a depth from.
        let unusable = DepthMap(width: 3, height: 2, inverseDepth: [.nan, .infinity, -.infinity, -1, .nan, -0.5])
        #expect(unusable.isValid)
        let field = DepthReliefBuilder.normalize(unusable, settings: DepthReliefSettings())
        #expect(field.mask == [0, 0, 0, 0, 0, 0] && field.values == [0, 0, 0, 0, 0, 0])
        #expect(throws: DepthReliefError.emptyDepthMap) { try DepthReliefBuilder.buildMesh(unusable) }
    }

    @Test func cutOffLeavingOnlySpecksHasNoForeground() throws {
        // Lone near pixels every 6 px: they survive the cut-off, but none covers half of a grid cell.
        let specks = Self.depthMap(256, 256) { x, y in x % 6 == 3 && y % 6 == 3 ? 1 : 0.1 }
        var settings = DepthReliefSettings()
        settings.resolution = 96
        #expect(DepthReliefBuilder.normalize(specks, settings: settings).activeCount == 43 * 43)
        #expect(throws: DepthReliefError.noForeground) { try DepthReliefBuilder.buildMesh(specks, settings: settings) }
        // Keeping the background brings the plate back.
        settings.backgroundCutoff = 0
        Self.expectClosedRelief(try DepthReliefBuilder.buildMesh(specks, settings: settings))
        #expect(DepthReliefError.noForeground.errorDescription?.contains("Background Cutoff") == true)
    }

    @Test func strayPixelsDoNotShrinkOrShiftTheSubject() throws {
        // A block in the lower right and one lone near pixel in the far corner. The pixel is too
        // small to build, so the mesh is framed on the block alone.
        let map = Self.depthMap(256, 256) { x, y in
            (x == 2 && y == 2) || ((150..<250).contains(x) && (180..<230).contains(y)) ? 1 : 0.1
        }
        var settings = DepthReliefSettings()
        settings.resolution = 96
        let mesh = try DepthReliefBuilder.buildMesh(map, settings: settings)
        Self.expectClosedRelief(mesh)
        #expect(Self.eulerCharacteristic(mesh) == 2)
        let (lo, hi) = mesh.bounds
        #expect(abs(hi.x - 1) < 1e-4 && abs(lo.x + 1) < 1e-4 && hi.y > 0.4 && hi.y < 0.6, "a 2 : 1 block")
    }

    @Test func outOfRangeSettingsActLikeClampedOnes() throws {
        let map = Self.hemisphere(size: 96, radius: 30)
        let wild = [
            DepthReliefSettings(reliefDepth: 9, backgroundCutoff: -3, gamma: 0, smoothing: 7, resolution: 10_000,
                                baseThickness: 0, edgeFeather: 5),
            DepthReliefSettings(reliefDepth: -1, backgroundCutoff: 2, gamma: 50, smoothing: -1, resolution: -4,
                                baseThickness: 3, edgeFeather: -1),
            DepthReliefSettings(reliefDepth: .nan, backgroundCutoff: .infinity, gamma: -.infinity, smoothing: .nan,
                                resolution: .min, baseThickness: .nan, edgeFeather: .nan),
        ]
        for settings in wild {
            #expect(settings.clamped != settings && settings.clamped.clamped == settings.clamped)
            #expect(DepthReliefBuilder.normalize(map, settings: settings)
                == DepthReliefBuilder.normalize(map, settings: settings.clamped))
            let mesh = try DepthReliefBuilder.buildMesh(map, settings: settings)
            #expect(mesh == (try DepthReliefBuilder.buildMesh(map, settings: settings.clamped)))
            Self.expectClosedRelief(mesh)
            let preview = try #require(DepthReliefBuilder.renderPreviewCGImage(map, settings: settings))
            let clamped = try #require(DepthReliefBuilder.renderPreviewCGImage(map, settings: settings.clamped))
            #expect(try Self.drawnRGBA(preview) == Self.drawnRGBA(clamped))
        }
        // The limits themselves: 224 and 96 cells, a base plate that never vanishes, relief depth 1 and 0.08.
        let deep = try DepthReliefBuilder.buildMesh(map, settings: wild[0])
        let shallow = try DepthReliefBuilder.buildMesh(map, settings: wild[1])
        #expect(Self.topRange(deep).min >= 0.005 && abs(deep.bounds.max.z - 1.005) < 1e-4)
        #expect(abs(shallow.bounds.max.z - 0.28) < 1e-4)
        #expect(deep.triangleCount > 4 * shallow.triangleCount)
        // Non-finite values fall back to the defaults.
        #expect(wild[2].clamped == DepthReliefSettings(resolution: 96))
    }

    @Test func concurrentCallsAgree() async throws {
        let map = Self.hemisphere(size: 96, radius: 30)
        let settings = DepthReliefSettings(resolution: 96)
        let field = DepthReliefBuilder.normalize(map, settings: settings)
        let mesh = try DepthReliefBuilder.buildMesh(map, settings: settings)
        let image = try #require(DepthReliefBuilder.renderPreviewCGImage(map, settings: settings))
        let preview = try Self.drawnRGBA(image)
        let agreed = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    guard let again = DepthReliefBuilder.renderPreviewCGImage(map, settings: settings) else {
                        return false
                    }
                    return DepthReliefBuilder.normalize(map, settings: settings) == field
                        && (try? DepthReliefBuilder.buildMesh(map, settings: settings)) == mesh
                        && (try? Self.drawnRGBA(again)) == preview
                }
            }
            return await group.reduce(true) { $0 && $1 }
        }
        #expect(agreed, "twelve concurrent callers got the same field, mesh and preview")
    }

    // MARK: Preview

    @Test func previewColoursTheSubjectOverACheckerboard() throws {
        let map = Self.hemisphere()
        let settings = DepthReliefSettings()
        let image = try #require(DepthReliefBuilder.renderPreviewCGImage(map, settings: settings))
        #expect(image.width == 128 && image.height == 128)
        #expect(image.bitsPerPixel == 32 && image.bitsPerComponent == 8 && image.bytesPerRow == 128 * 4)
        let bytes = try Self.drawnRGBA(image)
        func colour(_ x: Int, _ y: Int) -> [UInt8] { Array(bytes[(y * 128 + x) * 4..<(y * 128 + x) * 4 + 4]) }

        // Cut-away pixels: the two backdrop tones in 8 px squares.
        let (dark, light) = Self.backdrop
        #expect(colour(0, 0) == dark && colour(7, 7) == dark && colour(8, 8) == dark && colour(127, 127) == dark)
        #expect(colour(8, 0) == light && colour(0, 8) == light && colour(15, 7) == light && colour(127, 0) == light)
        // The apex is warm gold; every subject pixel is the ramp colour of its height, opaque.
        #expect(colour(64, 64) == [0xFB, 0xBF, 0x24, 0xFF])
        let field = DepthReliefBuilder.normalize(map, settings: settings)
        var offRamp = 0, offBackdrop = 0
        for k in field.mask.indices {
            let pixel = Array(bytes[k * 4..<k * 4 + 4])
            if field.mask[k] != 0 {
                let rgb = SIMD3(Float(pixel[0]), Float(pixel[1]), Float(pixel[2]))
                let off = simd_reduce_max(simd_abs(rgb - Self.rampColour(field.values[k])))
                if off > 1.5 || pixel[3] != 255 { offRamp += 1 }
            } else if pixel != dark && pixel != light {
                offBackdrop += 1
            }
        }
        #expect(offRamp == 0 && offBackdrop == 0)
        // Far side of the dome is bluer than it is red, the near side the other way round.
        #expect(colour(27, 64)[2] > colour(27, 64)[0] && colour(64, 64)[0] > colour(64, 64)[2])
        // The preview survives the PNG round trip the cache uses.
        let png = try #require(DepthImageIO.pngData(image))
        #expect(DepthImageIO.isDecodable(png) && !DepthImageIO.isDecodable(Data("not an image".utf8)))
        let decoded = try #require(DepthImageIO.cgImage(from: png))
        #expect(decoded.width == 128 && decoded.height == 128)
        #expect(DepthImageIO.cgImage(from: png, maxDimension: 32)?.width == 32)
    }

    @Test func previewRampHitsItsThreeStopsWithRowZeroOnTop() throws {
        // Heights 0, 0.5 and 1 in the top row, cut-away pixels below.
        let map = DepthMap(width: 3, height: 2, inverseDepth: [0, 0.5, 1, .nan, .nan, .nan])
        let image = try #require(DepthReliefBuilder.renderPreviewCGImage(map, settings: Self.raw))
        #expect(image.width == 3 && image.height == 2)
        let bytes = try Self.drawnRGBA(image)
        let stops: [UInt8] = [0x31, 0x2E, 0x81, 0xFF, 0x38, 0xBD, 0xF8, 0xFF, 0xFB, 0xBF, 0x24, 0xFF]
        #expect(Array(bytes[0..<12]) == stops, "indigo, cyan, gold")
        #expect(Array(bytes[12..<24]) == Self.backdrop.dark + Self.backdrop.dark + Self.backdrop.dark)
        // The stored pixels are what is drawn.
        let stored = try #require(image.dataProvider?.data as Data?)
        #expect(Array(stored) == bytes)
    }

    @Test func previewOfAMapWithoutDepthIsAllBackdrop() throws {
        let unusable = DepthMap(width: 20, height: 12, inverseDepth: [Float](repeating: .nan, count: 240))
        let image = try #require(DepthReliefBuilder.renderPreviewCGImage(unusable, settings: DepthReliefSettings()))
        #expect(image.width == 20 && image.height == 12)
        let bytes = try Self.drawnRGBA(image)
        // The first square is dark; the last pixel lies in the third square of the second band.
        #expect(Array(bytes.prefix(4)) == Self.backdrop.dark && Array(bytes.suffix(4)) == Self.backdrop.light)
        #expect(DepthReliefBuilder.renderPreviewCGImage(DepthMap(width: 20, height: 12, inverseDepth: []),
                                                        settings: DepthReliefSettings()) == nil)
    }

    // MARK: Speed

    @Test func halfMegapixelMapStaysInteractive() throws {
        // Generous bounds for a loaded debug build: they catch an accidental quadratic, not a slow day.
        let map = Self.hemisphere(size: 512, radius: 200)
        var settings = DepthReliefSettings()
        var mesh = TriangleMesh.empty
        var field = NormalizedDepthField(width: 0, height: 0, values: [], mask: [])
        var image: CGImage?
        let clock = ContinuousClock()
        let build = try clock.measure {
            field = DepthReliefBuilder.normalize(map, settings: settings)
            mesh = try DepthReliefBuilder.buildMesh(map, settings: settings)
        }
        #expect(build < .seconds(1.5), "normalize + buildMesh took \(build)")
        let preview = clock.measure { image = DepthReliefBuilder.renderPreviewCGImage(map, settings: settings) }
        #expect(preview < .seconds(1), "preview took \(preview)")
        // The heaviest setting: widest blur, finest grid.
        settings.smoothing = 1
        settings.resolution = 224
        let heavy = try clock.measure { _ = try DepthReliefBuilder.buildMesh(map, settings: settings) }
        #expect(heavy < .seconds(3), "the heaviest build took \(heavy)")
        #expect(field.width == 512 && image?.width == 512)
        #expect(mesh.triangleCount > 60_000 && mesh.hasValidIndices)
    }
}

@Suite("Depth map binary coding")
struct DepthMapCodingTests {
    @Test func roundTripIsBitExact() throws {
        let awkward: [Float] = [
            0, -0.0, 1, -1, .infinity, -.infinity, .greatestFiniteMagnitude, .leastNonzeroMagnitude,
            .leastNormalMagnitude, .pi, 1.0 / 3,
            // Quiet NaN, negative NaN with a payload, signalling NaN.
            Float(bitPattern: 0x7FC0_0000), Float(bitPattern: 0xFFC1_2345), Float(bitPattern: 0x7FA0_0001),
        ]
        let map = DepthMap(width: 7, height: 2, inverseDepth: awkward)
        #expect(map.isValid)
        let decoded = try DepthMap.decode(map.encoded())
        #expect(decoded.width == 7 && decoded.height == 2)
        #expect(decoded.inverseDepth.map(\.bitPattern) == awkward.map(\.bitPattern),
                "NaN payloads and the sign of zero survive")

        // A full frame through the bulk path.
        var generator = DepthReliefBuilderTests.Generator(state: 42)
        let frame = DepthMap(width: 96, height: 54,
                             inverseDepth: (0..<(96 * 54)).map { _ in Float.random(in: 0..<25, using: &generator) })
        #expect(try DepthMap.decode(frame.encoded()) == frame)
    }

    @Test func byteLayoutIsMagicThenLittleEndianSizeThenFloats() {
        let data = DepthMap(width: 3, height: 258, inverseDepth: [Float](repeating: 1, count: 3 * 258)).encoded()
        #expect(data.count == 12 + 3 * 258 * 4)
        #expect(Array(data.prefix(4)) == [0x48, 0x44, 0x44, 0x31])
        #expect(String(decoding: data.prefix(4), as: UTF8.self) == "HDD1")
        #expect(Array(data[4..<8]) == [3, 0, 0, 0], "UInt32 width")
        #expect(Array(data[8..<12]) == [2, 1, 0, 0], "UInt32 height")
        #expect(Array(data[12..<16]) == [0, 0, 0x80, 0x3F], "1.0 as a little-endian Float32")
        #expect(Array(DepthMap(width: 1, height: 1, inverseDepth: [-2.5]).encoded()) ==
            [0x48, 0x44, 0x44, 0x31, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0x20, 0xC0])
        #expect(DepthMap.headerSize == 12)
    }

    @Test func malformedDataIsRejected() {
        let good = DepthMap(width: 4, height: 3, inverseDepth: (0..<12).map(Float.init)).encoded()
        func header(_ width: UInt32, _ height: UInt32, magic: String = "HDD1") -> Data {
            var data = Data(magic.utf8)
            for value in [width, height] { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
            return data
        }
        var badMagic = good
        badMagic[3] = 0x32
        #expect(throws: DepthMapError.badMagic) { try DepthMap.decode(badMagic) }
        #expect(throws: DepthMapError.badMagic) {
            try DepthMap.decode(header(4, 3, magic: "hdd1") + good.dropFirst(12))
        }

        // Truncated: not even a header, a header alone, a payload one byte short.
        #expect(throws: DepthMapError.sizeMismatch(expected: 12, actual: 0)) { try DepthMap.decode(Data()) }
        #expect(throws: DepthMapError.sizeMismatch(expected: 12, actual: 11)) { try DepthMap.decode(good.prefix(11)) }
        #expect(throws: DepthMapError.sizeMismatch(expected: 60, actual: 12)) { try DepthMap.decode(good.prefix(12)) }
        #expect(throws: DepthMapError.sizeMismatch(expected: 60, actual: 59)) { try DepthMap.decode(good.dropLast()) }
        // Oversized.
        #expect(throws: DepthMapError.sizeMismatch(expected: 60, actual: 61)) { try DepthMap.decode(good + [0]) }
        #expect(throws: DepthMapError.sizeMismatch(expected: 60, actual: 64)) {
            try DepthMap.decode(good + Data(count: 4))
        }

        // Dimensions: zero, beyond the limits, and a header built to overflow.
        #expect(throws: DepthMapError.invalidDimensions(width: 0, height: 3)) { try DepthMap.decode(header(0, 3)) }
        #expect(throws: DepthMapError.invalidDimensions(width: 4, height: 0)) { try DepthMap.decode(header(4, 0)) }
        #expect(throws: DepthMapError.invalidDimensions(width: 8193, height: 1)) {
            try DepthMap.decode(header(8193, 1) + Data(count: 8193 * 4))
        }
        #expect(throws: DepthMapError.invalidDimensions(width: 8192, height: 4096)) {
            try DepthMap.decode(header(8192, 4096))
        }
        #expect(throws: DepthMapError.invalidDimensions(width: 4_294_967_295, height: 4_294_967_295)) {
            try DepthMap.decode(header(.max, .max))
        }
        #expect(DepthMapError.badMagic.errorDescription?.contains("HDD1") == true)
    }

    @Test func decodesFromTheMiddleOfALargerBuffer() throws {
        // A slice keeps its parent's indices; decoding must not assume it starts at 0.
        let map = DepthMap(width: 2, height: 2, inverseDepth: [0.25, 0.5, 0.75, 1])
        let buffer = Data([9, 9, 9, 9, 9]) + map.encoded() + Data([7, 7])
        let slice = buffer[5..<(buffer.count - 2)]
        #expect(slice.startIndex == 5)
        #expect(try DepthMap.decode(slice) == map)
        #expect(throws: DepthMapError.badMagic) { try DepthMap.decode(buffer[4..<(buffer.count - 3)]) }
    }

    @Test func validityAndFiniteRange() {
        #expect(DepthMap(width: 2, height: 3, inverseDepth: [Float](repeating: 0, count: 6)).isValid)
        #expect(!DepthMap(width: 2, height: 3, inverseDepth: [Float](repeating: 0, count: 5)).isValid)
        #expect(!DepthMap(width: 2, height: 3, inverseDepth: [Float](repeating: 0, count: 7)).isValid)
        #expect(!DepthMap(width: 0, height: 0, inverseDepth: []).isValid)
        #expect(!DepthMap(width: -1, height: -6, inverseDepth: [Float](repeating: 0, count: 6)).isValid)
        // Dimensions whose product overflows are invalid, not a crash.
        #expect(!DepthMap(width: .max, height: 2, inverseDepth: []).isValid)
        #expect(!DepthMap(width: 1 << 40, height: 1 << 40, inverseDepth: []).isValid)

        let range = DepthMap(width: 5, height: 1, inverseDepth: [.nan, 4, -.infinity, -2.5, .infinity]).finiteRange
        #expect(range?.min == -2.5 && range?.max == 4)
        #expect(DepthMap(width: 2, height: 1, inverseDepth: [.nan, .infinity]).finiteRange == nil)
        #expect(DepthMap(width: 0, height: 0, inverseDepth: []).finiteRange == nil)
    }
}

@Suite("Depth cache store")
struct DepthCacheStoreTests {
    /// A store in its own temporary directory (not created yet); the caller removes `directory`.
    static func temporaryStore() -> DepthCacheStore {
        DepthCacheStore(directory: FileManager.default.temporaryDirectory
            .appending(path: "holodisc-depth-cache-\(UUID().uuidString)", directoryHint: .isDirectory))
    }

    static let depth = DepthMap(width: 3, height: 2, inverseDepth: [0.1, 0.2, 0.4, 0.8, 1.6, 3.2])
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
    static let epoch = Date(timeIntervalSince1970: 1_780_000_000)

    @Test func savedGenerationsListNewestFirstWithEverythingStored() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        #expect(store.entries().isEmpty, "a cache that does not exist yet is empty")

        let tuned = DepthReliefSettings(reliefDepth: 0.7, backgroundCutoff: 0.3, gamma: 1.2, smoothing: 0.1,
                                        resolution: 200, baseThickness: 0.05, edgeFeather: 0.2)
        let oldestID = UUID(), newestID = UUID()
        let oldest = try store.save(id: oldestID, sourcePNG: Self.png, depth: Self.depth, prompt: "a brass owl",
                                    settings: tuned, imageModel: "gemini-3.1-flash-image", depthModel: "small",
                                    createdAt: Self.epoch)
        let newest = try store.save(id: newestID, sourcePNG: Data([4, 5]), depth: Self.depth, prompt: "  ",
                                    settings: DepthReliefSettings(), sourceName: "IMG 0042 – café.heic",
                                    createdAt: Self.epoch.addingTimeInterval(90))
        let middle = try store.save(sourcePNG: Self.png, depth: Self.depth, prompt: "", settings: DepthReliefSettings(),
                                    createdAt: Self.epoch.addingTimeInterval(30.75))
        // meta.json keeps whole seconds, and `save` hands back the timestamp it stored.
        #expect(middle.createdAt == Self.epoch.addingTimeInterval(30))

        let entries = store.entries()
        #expect(entries.map(\.id) == [newest.id, middle.id, oldest.id])
        #expect(entries.map(\.createdAt) == [90, 30, 0].map { Self.epoch.addingTimeInterval($0) })
        #expect(entries.map(\.createdAt) == [newest, middle, oldest].map(\.createdAt))
        let listed = try #require(entries.last)
        #expect(listed.id == oldestID.uuidString && listed.prompt == "a brass owl" && listed.settings == tuned)
        #expect(listed.imageModel == "gemini-3.1-flash-image" && listed.depthModel == "small")
        #expect(listed.sourceName == nil)
        #expect(entries[0].imageModel == nil && entries[0].sourceName == "IMG 0042 – café.heic")
        #expect(entries[0].settings == DepthReliefSettings())
        #expect(entries.map(\.displayName) == ["IMG 0042 – café.heic", "Depth Hologram", "a brass owl"])

        // One folder per generation, named by its ID, holding exactly the three files.
        for (entry, saved) in zip(entries, [newest, middle, oldest]) {
            #expect(entry.directory.resolvingSymlinksInPath().path == saved.directory.resolvingSymlinksInPath().path)
            #expect(entry.directory.lastPathComponent == entry.id)
            #expect(entry.directory.deletingLastPathComponent().resolvingSymlinksInPath().path
                == store.directory.resolvingSymlinksInPath().path)
            #expect(entry.sourceImageURL.lastPathComponent == "source.png")
            #expect(entry.depthMapURL.lastPathComponent == "depth.bin")
            #expect(entry.sourceImageURL.deletingLastPathComponent().lastPathComponent == entry.id)
            #expect(entry.depthMapURL.deletingLastPathComponent().lastPathComponent == entry.id)
            #expect(try FileManager.default.contentsOfDirectory(atPath: entry.directory.path).sorted()
                == ["depth.bin", "meta.json", "source.png"])
            #expect(try store.loadDepth(entry) == Self.depth)
        }
        #expect(try Data(contentsOf: listed.sourceImageURL) == Self.png)
        #expect(try Data(contentsOf: entries[0].sourceImageURL) == Data([4, 5]))
        #expect(try Data(contentsOf: listed.depthMapURL) == Self.depth.encoded())
        // No staging folder is left behind.
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory.path).count == 3)
    }

    @Test func updatedSettingsPersist() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let asset = try store.save(sourcePNG: Self.png, depth: Self.depth, prompt: "glass koi",
                                   settings: DepthReliefSettings(), imageModel: "gemini-3-pro-image",
                                   depthModel: "small", createdAt: Self.epoch)
        let tuned = DepthReliefSettings(reliefDepth: 0.9, backgroundCutoff: 0.05, gamma: 0.6, smoothing: 0.8,
                                        resolution: 112, baseThickness: 0.01, edgeFeather: 0)
        let updated = try store.updateSettings(tuned, for: asset)
        #expect(updated.settings == tuned && updated.id == asset.id && updated.prompt == "glass koi")

        let listed = try #require(DepthCacheStore(directory: store.directory).entries().first)
        #expect(listed.settings == tuned)
        #expect(listed.prompt == "glass koi" && listed.createdAt == Self.epoch)
        #expect(listed.imageModel == "gemini-3-pro-image" && listed.depthModel == "small")
        #expect(try store.loadDepth(listed) == Self.depth)

        try store.remove(asset)
        #expect(throws: (any Error).self) { try store.updateSettings(tuned, for: asset) }
        #expect(throws: (any Error).self) { try store.loadDepth(asset) }
    }

    @Test func partialFoldersAndStrayFilesAreSkipped() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let fm = FileManager.default
        let good = try store.save(sourcePNG: Self.png, depth: Self.depth, prompt: "kept",
                                  settings: DepthReliefSettings(), createdAt: Self.epoch)
        let meta = try Data(contentsOf: good.directory.appending(path: "meta.json"))
        func folder(_ name: String, _ files: [String: Data]) throws {
            let url = store.directory.appending(path: name, directoryHint: .isDirectory)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            for (file, data) in files { try data.write(to: url.appending(path: file)) }
        }
        try folder("only-meta", ["meta.json": meta])
        try folder("no-depth", ["meta.json": meta, "source.png": Self.png])
        try folder("no-source", ["meta.json": meta, "depth.bin": Self.depth.encoded()])
        try folder("no-meta", ["source.png": Self.png, "depth.bin": Self.depth.encoded()])
        try folder("corrupt-meta", ["meta.json": Data("{ not json".utf8), "source.png": Self.png,
                                    "depth.bin": Self.depth.encoded()])
        try folder("empty", [:])
        // A generation still being written lives in a hidden staging folder.
        try folder(".tmp-\(UUID().uuidString)", ["meta.json": meta, "source.png": Self.png,
                                                 "depth.bin": Self.depth.encoded()])
        try Data("stray".utf8).write(to: store.directory.appending(path: "notes.txt"))
        try meta.write(to: store.directory.appending(path: "meta.json"))

        let entries = store.entries()
        #expect(entries.map(\.id) == [good.id] && entries.first?.prompt == "kept")
    }

    @Test func removeDeletesTheGeneration() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let settings = DepthReliefSettings()
        let kept = try store.save(sourcePNG: Self.png, depth: Self.depth, prompt: "kept", settings: settings)
        let gone = try store.save(sourcePNG: Self.png, depth: Self.depth, prompt: "gone", settings: settings)
        try store.remove(gone)
        #expect(store.entries().map(\.id) == [kept.id])
        #expect(!FileManager.default.fileExists(atPath: gone.directory.path))
        #expect(FileManager.default.fileExists(atPath: kept.depthMapURL.path))
        #expect(throws: (any Error).self) { try store.remove(gone) }
    }

    @Test func savingTheSameIDReplacesTheGeneration() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let id = UUID()
        try store.save(id: id, sourcePNG: Self.png, depth: Self.depth, prompt: "first", settings: DepthReliefSettings())
        let wider = DepthMap(width: 4, height: 1, inverseDepth: [1, 2, 3, 4])
        try store.save(id: id, sourcePNG: Data([1]), depth: wider, prompt: "second", settings: DepthReliefSettings())
        let entries = store.entries()
        #expect(entries.count == 1 && entries.first?.prompt == "second")
        #expect(try store.loadDepth(try #require(entries.first)) == wider)
        #expect(try Data(contentsOf: try #require(entries.first).sourceImageURL) == Data([1]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory.path) == [id.uuidString])
    }

    @Test func corruptDepthFileSurfacesAsAnError() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let asset = try store.save(sourcePNG: Self.png, depth: Self.depth, prompt: "", settings: DepthReliefSettings())
        try Self.depth.encoded().dropLast(3).write(to: asset.depthMapURL)
        #expect(throws: DepthMapError.sizeMismatch(expected: 36, actual: 33)) { try store.loadDepth(asset) }
        try Data("PNG?".utf8).write(to: asset.depthMapURL)
        #expect(throws: DepthMapError.self) { try store.loadDepth(asset) }
    }

    @Test func settingsDecodeWithMissingKeys() throws {
        let decoder = JSONDecoder()
        #expect(try decoder.decode(DepthReliefSettings.self, from: Data("{}".utf8)) == DepthReliefSettings())
        let partial = try decoder.decode(DepthReliefSettings.self,
                                         from: Data(#"{"gamma": 1.6, "resolution": 200, "futureKey": true}"#.utf8))
        var expected = DepthReliefSettings()
        expected.gamma = 1.6
        expected.resolution = 200
        #expect(partial == expected)
        let tuned = DepthReliefSettings(reliefDepth: 0.6, backgroundCutoff: 0.4, gamma: 1.1, smoothing: 0.9,
                                        resolution: 128, baseThickness: 0.07, edgeFeather: 0.3)
        #expect(try decoder.decode(DepthReliefSettings.self, from: JSONEncoder().encode(tuned)) == tuned)
        #expect(throws: DecodingError.self) {
            try decoder.decode(DepthReliefSettings.self, from: Data(#"{"gamma": "steep"}"#.utf8))
        }

        // A generation written before a setting existed still lists, with that setting at its default.
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let asset = try store.save(sourcePNG: Self.png, depth: Self.depth, prompt: "old", settings: tuned,
                                   createdAt: Self.epoch)
        let metaURL = asset.directory.appending(path: "meta.json")
        var meta = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: metaURL)) as? [String: Any])
        meta["settings"] = ["reliefDepth": 0.6]
        try JSONSerialization.data(withJSONObject: meta).write(to: metaURL)
        var old = DepthReliefSettings()
        old.reliefDepth = 0.6
        #expect(store.entries().map(\.settings) == [old])
    }

    @Test func clampedSettingsStayInTheirRanges() {
        let wild = DepthReliefSettings(reliefDepth: 5, backgroundCutoff: 0.99, gamma: 0.1, smoothing: -2, resolution: 3,
                                       baseThickness: 0, edgeFeather: 0.9)
        #expect(wild.clamped == DepthReliefSettings(reliefDepth: 1, backgroundCutoff: 0.85, gamma: 0.4, smoothing: 0,
                                                    resolution: 96, baseThickness: 0.005, edgeFeather: 0.4))
        #expect(DepthReliefSettings(resolution: 9000).clamped.resolution == 224)
        #expect(DepthReliefSettings().clamped == DepthReliefSettings(), "the defaults are in range")
        let inRange = DepthReliefSettings(reliefDepth: 0.08, backgroundCutoff: 0, gamma: 2, smoothing: 1,
                                          resolution: 224, baseThickness: 0.2, edgeFeather: 0)
        #expect(inRange.clamped == inRange)
    }
}

// MARK: - Gemini image generation

@Suite("Gemini image generation (mocked — zero live API calls)")
struct ImageGenClientTests {
    // MARK: Fixtures

    /// Not a real key: distinctive, so finding it (or its start) anywhere but the request header is a leak.
    static let key = "test-gemini-key-4c1f9a27e5b8"
    static let endpoint = "https://generativelanguage.googleapis.com/v1beta/models/"

    /// A real `width` × `height` picture drawn with CoreGraphics.
    static func picture(width: Int, height: Int) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.05, green: 0.05, blue: 0.08, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0.9, green: 0.6, blue: 0.2, alpha: 1)
        context.fill(CGRect(x: 1, y: 1, width: width / 2, height: height / 2))
        return try #require(context.makeImage())
    }

    static func png(width: Int = 8, height: Int = 6) throws -> Data {
        try #require(DepthImageIO.pngData(picture(width: width, height: height)))
    }

    static func jpeg(width: Int = 8, height: Int = 6) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try picture(width: width, height: height), nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// One camelCase `inlineData` part, as Gemini's REST API writes it.
    static func inline(_ image: Data, mimeType: String = "image/png", thought: Bool = false) -> String {
        let blob = #"{"mimeType":"\#(mimeType)","data":"\#(image.base64EncodedString())"}"#
        return thought ? #"{"inlineData":\#(blob),"thought":true}"# : #"{"inlineData":\#(blob)}"#
    }

    /// A complete `generateContent` answer whose single candidate holds `parts` (JSON objects).
    static func answer(_ parts: String...) -> Data {
        Data(#"""
        {"candidates":[{"content":{"parts":[\#(parts.joined(separator: ","))],"role":"model"},
        "finishReason":"STOP","index":0}],"usageMetadata":{"promptTokenCount":12,"totalTokenCount":1302},
        "modelVersion":"gemini-3.1-flash-image","responseId":"r-1"}
        """#.utf8)
    }

    /// A client whose every request is answered with `status` and `body`, plus the mock's ID.
    static func client(status: Int = 200, _ body: Data) -> (client: ImageGenClient, mock: String) {
        let (session, mock) = MockURLProtocol.session { _ in (status, body, ["Content-Type": "application/json"]) }
        return (ImageGenClient(session: session) { key }, mock)
    }

    /// The JSON object a logged request carried.
    static func sentJSON(_ request: URLRequest?) throws -> NSDictionary {
        let body = try #require(request?.httpBody)
        return try #require(JSONSerialization.jsonObject(with: body) as? NSDictionary)
    }

    /// The exact body `generate` must send for `prompt` and `aspectRatio`.
    static func expectedBody(prompt: String, aspectRatio: String) -> NSDictionary {
        ["contents": [["parts": [["text": prompt]]]],
         "generationConfig": ["responseModalities": ["IMAGE"], "imageConfig": ["aspectRatio": aspectRatio]]]
    }

    // MARK: Request and image

    @Test(arguments: [
        (ImageGenModel.fast, "gemini-3.1-flash-lite-image:generateContent"),
        (.balanced, "gemini-3.1-flash-image:generateContent"),
        (.pro, "gemini-3-pro-image:generateContent"),
    ])
    func sendsTheDocumentedRequestAndReturnsTheServedImage(model: ImageGenModel, path: String) async throws {
        let image = try Self.png()
        let (client, mock) = Self.client(Self.answer(Self.inline(image)))
        let result = try await client.generate(prompt: "a chrome koi sculpture", model: model)

        #expect(result == GeneratedImage(data: image, mimeType: "image/png", prompt: "a chrome koi sculpture",
                                         model: model))
        let decoded = try #require(DepthImageIO.cgImage(from: result.data))
        #expect(decoded.width == 8 && decoded.height == 6)

        let sent = MockURLProtocol.requests(mock)
        #expect(sent.count == 1)
        let request = try #require(sent.first)
        // The colon reaches the wire unescaped and there is no query string.
        #expect(request.url?.absoluteString == Self.endpoint + path)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == Self.key)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.timeoutInterval == 120)
        #expect(try Self.sentJSON(request) == Self.expectedBody(prompt: "a chrome koi sculpture", aspectRatio: "1:1"))
    }

    @Test func apiKeyTravelsOnlyInTheHeader() async throws {
        let outcomes: [(Int, Data)] = [
            (200, Self.answer(Self.inline(try Self.png()))),
            (200, Data(#"{"candidates":[]}"#.utf8)),
            (403, Data(#"{"error":{"code":403,"message":"Permission denied."}}"#.utf8)),
        ]
        for (status, body) in outcomes {
            let (session, mock) = MockURLProtocol.session { _ in (status, body, [:]) }
            // The white space around a pasted key is dropped.
            let client = ImageGenClient(session: session) { " \(Self.key)\n" }
            _ = try? await client.generate(prompt: "koi", model: .pro, aspectRatio: "3:4")

            let request = try #require(MockURLProtocol.requests(mock).first, "status \(status)")
            #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == Self.key)
            let url = try #require(request.url)
            #expect(url.query == nil && url.fragment == nil && url.user == nil && url.password == nil)
            #expect(!url.absoluteString.contains(Self.key))
            let carriers = (request.allHTTPHeaderFields ?? [:]).filter { $0.value.contains(Self.key) }.keys
            #expect(carriers.map { $0.lowercased() } == ["x-goog-api-key"])
            #expect(!String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains(Self.key))
        }
    }

    @Test func promptAndAspectRatioReachTheWireUnchanged() async throws {
        let image = try Self.png()
        let (client, mock) = Self.client(Self.answer(Self.inline(image)))
        // Sent exactly as given: quotes, backslashes, line breaks, emoji and the outer white space.
        let prompt = "  A \"quoted\" koi \\ with\nline breaks,\ttabs, emoji 🐟✨, 日本語 and </script>  "
        let custom = try await client.generate(prompt: prompt, model: .fast, aspectRatio: "16:9")
        let defaults = try await client.generate(prompt: "koi")
        #expect(custom.prompt == prompt && custom.model == .fast)
        #expect(defaults.model == .nanoBanana3)

        let sent = MockURLProtocol.requests(mock)
        #expect(sent.count == 2)
        #expect(try Self.sentJSON(sent.first) == Self.expectedBody(prompt: prompt, aspectRatio: "16:9"))
        #expect(sent.first?.url?.absoluteString == Self.endpoint + "gemini-3.1-flash-lite-image:generateContent")
        #expect(try Self.sentJSON(sent.last) == Self.expectedBody(prompt: "koi", aspectRatio: "1:1"))
        #expect(sent.last?.url?.absoluteString == Self.endpoint + "gemini-nano-banana-3:generateContent")
    }

    @Test func findsTheImageInALaterPartOrCandidate() async throws {
        let image = try Self.png()
        let other = try Self.png(width: 4, height: 4)
        let answers = [
            // After the model's text.
            Self.answer(#"{"text":"Here is your koi."}"#, Self.inline(image)),
            // The first of two images wins.
            Self.answer(Self.inline(image), Self.inline(other)),
            // In the second candidate; the first was refused, the third holds another image.
            Data(#"""
            {"candidates":[{"finishReason":"IMAGE_SAFETY"},{"content":{"parts":[\#(Self.inline(image))]},"index":1},
            {"content":{"parts":[\#(Self.inline(other))]},"index":2}]}
            """#.utf8),
            // Junk around it does not get in the way.
            Data(#"""
            {"candidates":[3,null,{"content":{"parts":[null,"x",{"inlineData":7},\#(Self.inline(image))]}}]}
            """#.utf8),
            // A prompt-feedback note does not veto an image that was delivered.
            Data(#"""
            {"promptFeedback":{"safetyRatings":[]},"candidates":[{"content":{"parts":[\#(Self.inline(image))]}}]}
            """#.utf8),
        ]
        for (index, answer) in answers.enumerated() {
            let (client, _) = Self.client(answer)
            let result = try await client.generate(prompt: "koi")
            #expect(result.data == image, "answer \(index)")
        }
    }

    @Test func thoughtPartsAreNeverTheAnswer() async throws {
        let draft = try Self.png(width: 4, height: 4)
        let final = try Self.png(width: 8, height: 6)
        let thoughtImage = Self.inline(draft, thought: true)
        let thoughtText = #"{"text":"Testing the composition.","thought":true}"#

        // Gemini 3 image models may list draft images before the final one, which carries a thought
        // signature but not the `thought` flag.
        let signed = String(Self.inline(final).dropLast()) + #","thoughtSignature":"c2lnbmF0dXJl"}"#
        let (client, _) = Self.client(Self.answer(thoughtText, thoughtImage, signed))
        #expect(try await client.generate(prompt: "koi").data == final)

        // A draft alone is not an image, and thought text is not the model's answer.
        let (draftOnly, _) = Self.client(Data(#"""
        {"candidates":[{"content":{"parts":[\#(thoughtText),\#(thoughtImage)]},"finishReason":"IMAGE_SAFETY"}]}
        """#.utf8))
        await #expect(throws: ImageGenError.blocked("IMAGE_SAFETY")) { try await draftOnly.generate(prompt: "koi") }
        let (thinkingOnly, _) = Self.client(Self.answer(thoughtText))
        await #expect(throws: ImageGenError.noImage("STOP")) { try await thinkingOnly.generate(prompt: "koi") }
    }

    @Test func acceptsSnakeCaseInlineDataAndDefaultsTheMimeType() async throws {
        let jpeg = try Self.jpeg()
        let encoded = jpeg.base64EncodedString()
        let (snake, _) = Self.client(Self.answer(#"{"inline_data":{"mime_type":"image/jpeg","data":"\#(encoded)"}}"#))
        let result = try await snake.generate(prompt: "koi", model: .pro)
        #expect(result == GeneratedImage(data: jpeg, mimeType: "image/jpeg", prompt: "koi", model: .pro))
        #expect(DepthImageIO.cgImage(from: result.data)?.width == 8)

        let untyped = [#"{"inlineData":{"data":"\#(encoded)"}}"#,
                       #"{"inline_data":{"mime_type":"","data":"\#(encoded)"}}"#]
        for part in untyped {
            let (client, _) = Self.client(Self.answer(part))
            #expect(try await client.generate(prompt: "koi").mimeType == "image/png", "\(part.prefix(40))")
        }

        // Base64 wrapped over several lines still decodes.
        let wrapped = jpeg.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
            .replacingOccurrences(of: "\n", with: "\\n")
        let (client, _) = Self.client(Self.answer(#"{"inlineData":{"mimeType":"image/jpeg","data":"\#(wrapped)"}}"#))
        #expect(try await client.generate(prompt: "koi").data == jpeg)
    }

    // MARK: Failures

    @Test(arguments: [
        (400, #"{"error":{"code":400,"message":"  Aspect ratio 7:1 is not supported.\n","status":"INVALID_ARGUMENT"}}"#,
         "Aspect ratio 7:1 is not supported."),
        (401, #"{"error":{"code":"authentication","message":"API key is missing, invalid, or expired."}}"#,
         "API key is missing, invalid, or expired."),
        (403, #"{"error":{"code":403,"message":"Your API key was reported as leaked.","status":"PERMISSION_DENIED"}}"#,
         "Your API key was reported as leaked."),
        (429, #"{"error":{"code":429,"message":"You exceeded your current quota.\n* Quota exceeded for metric: x\n"}}"#,
         "You exceeded your current quota. * Quota exceeded for metric: x"),
        (500, "<html><body><h1>Internal Server Error</h1></body></html>", ""),
        (503, "", ""),
        (404, #"{"error":"models/gemini-9 is not found"}"#, ""),
        (502, #"{"error":{"message":42}}"#, ""),
        (302, #"{"candidates":[]}"#, ""),
    ])
    func httpFailuresCarryTheStatusAndTheAPIMessage(status: Int, body: String, message: String) async throws {
        let (client, mock) = Self.client(status: status, Data(body.utf8))
        await #expect(throws: ImageGenError.http(status, message)) { try await client.generate(prompt: "koi") }
        #expect(MockURLProtocol.requests(mock).count == 1)
    }

    @Test func httpFailureWinsOverTheBodyAndLongMessagesAreCut() async throws {
        // A failed status is an error even when the body would parse as an image answer.
        let (withImage, _) = Self.client(status: 500, Self.answer(Self.inline(try Self.png())))
        await #expect(throws: ImageGenError.http(500, "")) { try await withImage.generate(prompt: "koi") }

        // 300 characters at most: a longer message is cut and ends in “…”, with no space left before it.
        let cuts = [
            (String(repeating: "q", count: 301), String(repeating: "q", count: 299) + "…"),
            ("abcd " + String(repeating: "abcde ", count: 60),
             "abcd " + String(repeating: "abcde ", count: 48) + "abcde…"),
        ]
        for (message, cut) in cuts {
            let (client, _) = Self.client(status: 429, Data(#"{"error":{"message":"\#(message)"}}"#.utf8))
            await #expect(throws: ImageGenError.http(429, cut)) { try await client.generate(prompt: "koi") }
        }
        // Exactly 300 characters (not bytes) fit.
        let exact = String(repeating: "é", count: 300)
        let (fits, _) = Self.client(status: 400, Data(#"{"error":{"message":"\#(exact)"}}"#.utf8))
        await #expect(throws: ImageGenError.http(400, exact)) { try await fits.generate(prompt: "koi") }
    }

    @Test(arguments: [
        // The prompt was refused: Gemini sends no candidates at all.
        (#"{"promptFeedback":{"blockReason":"PROHIBITED_CONTENT"},"usageMetadata":{"promptTokenCount":9}}"#,
         ImageGenError.blocked("PROHIBITED_CONTENT")),
        // Whatever the prompt's block reason is, it is the one reported.
        (#"{"promptFeedback":{"blockReason":"OTHER"},"candidates":[{"finishReason":"IMAGE_SAFETY"}]}"#,
         .blocked("OTHER")),
        // The image was refused.
        (#"{"candidates":[{"finishReason":"SAFETY","index":0}]}"#, .blocked("SAFETY")),
        (#"{"candidates":[{"content":{"parts":[]},"finishReason":"IMAGE_SAFETY"}]}"#, .blocked("IMAGE_SAFETY")),
        (#"{"candidates":[{"finishReason":"PROHIBITED_CONTENT"}]}"#, .blocked("PROHIBITED_CONTENT")),
        (#"{"candidates":[{"finishReason":"IMAGE_PROHIBITED_CONTENT"}]}"#, .blocked("IMAGE_PROHIBITED_CONTENT")),
        (#"{"candidates":[{"finishReason":"BLOCKLIST"}]}"#, .blocked("BLOCKLIST")),
        (#"{"candidates":[{"finishReason":"STOP"},{"finishReason":"SPII"}]}"#, .blocked("SPII")),
        // A refusal stays a refusal when the model also explains itself.
        (#"{"candidates":[{"content":{"parts":[{"text":"I can’t draw that."}]},"finishReason":"IMAGE_SAFETY"}]}"#,
         .blocked("IMAGE_SAFETY")),
        // Text instead of an image: the text is carried, as one line.
        (#"{"candidates":[{"content":{"parts":[{"text":"I can only draw fish."}]},"finishReason":"STOP"}]}"#,
         .noImage("I can only draw fish.")),
        (#"{"candidates":[{"content":{"parts":[{"text":" Which koi:\n"},{"text":"red or  gold?\n"}]}}]}"#,
         .noImage("Which koi: red or gold?")),
        // Of several candidates, the first one that says something is quoted.
        (#"""
        {"candidates":[{"finishReason":"STOP"},{"content":{"parts":[{"text":"First."}]}},
        {"content":{"parts":[{"text":"Second."}]}},{"index":3}]}
        """#, .noImage("First.")),
        // No text either: the finish reason is carried.
        (#"{"candidates":[{"finishReason":"NO_IMAGE"}]}"#, .noImage("NO_IMAGE")),
        (#"{"candidates":[{"content":{"parts":[{"text":"  "}]},"finishReason":"MAX_TOKENS"}]}"#,
         .noImage("MAX_TOKENS")),
        (#"{"candidates":[{"content":{"parts":[{"inlineData":{"data":""}}]},"finishReason":"OTHER"}]}"#,
         .noImage("OTHER")),
        // Nothing at all. Gemini omits an empty `candidates` list.
        (#"{"candidates":[]}"#, .noImage("")),
        (#"{"usageMetadata":{"totalTokenCount":3},"modelVersion":"gemini-3.1-flash-image"}"#, .noImage("")),
        // Fields of the wrong type are skipped, not trapped on.
        (#"{"candidates":{"content":1},"promptFeedback":"none"}"#, .noImage("")),
        (#"{"candidates":[7,"x",null,{"content":"none","finishReason":5},{"content":{"parts":{"text":"no"}}}]}"#,
         .noImage("")),
        (#"{"candidates":[{"content":{"parts":[null,3,{"inlineData":{"data":12}},{"text":"Only text."}]}}]}"#,
         .noImage("Only text.")),
        // A 2xx that is not the JSON object `generateContent` returns.
        ("<html>It works!</html>", .badResponse),
        ("", .badResponse),
        (#"["candidates"]"#, .badResponse),
        ("null", .badResponse),
        (#"{"candidates":[{"finishReason":"STOP"}"#, .badResponse),
    ])
    func answersWithoutAnImageBecomeTheMatchingError(body: String, expected: ImageGenError) async throws {
        let (client, mock) = Self.client(Data(body.utf8))
        await #expect(throws: expected) { try await client.generate(prompt: "koi") }
        #expect(MockURLProtocol.requests(mock).count == 1)
    }

    @Test(arguments: [
        "%%% this is not base64 %%%",
        "====",
        Data("plain text, not a picture".utf8).base64EncodedString(),
        Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00]).base64EncodedString(),
    ])
    func imageDataThatDoesNotDecodeIsRejected(encoded: String) async throws {
        let (client, _) = Self.client(Self.answer(#"{"inlineData":{"mimeType":"image/png","data":"\#(encoded)"}}"#))
        await #expect(throws: ImageGenError.undecodableImage) { try await client.generate(prompt: "koi") }
    }

    @Test(arguments: ["", "   ", "\n\t \n", ImageGenClient.buildPrompt(" \n", studioHologramFraming: true)])
    func blankPromptFailsBeforeTheKeyLookupAndTheNetwork(prompt: String) async throws {
        let lookups = Counter()
        let (session, mock) = MockURLProtocol.session { _ in (200, Data(), [:]) }
        let client = ImageGenClient(session: session) {
            _ = lookups.increment()
            return Self.key
        }
        await #expect(throws: ImageGenError.emptyPrompt) { try await client.generate(prompt: prompt) }
        #expect(lookups.value == 0)
        #expect(MockURLProtocol.requests(mock).isEmpty)
    }

    @Test func missingKeyFailsBeforeAnyRequest() async throws {
        let (session, mock) = MockURLProtocol.session { _ in (200, Data(), [:]) }
        let store = ImageGenCredentialStore(environment: [:], useLocalStore: false)
        let unconfigured = ImageGenClient(session: session) { try store.key() }
        await #expect(throws: ImageGenError.missingKey) { try await unconfigured.generate(prompt: "koi") }
        let blank = ImageGenClient(session: session) { " \n" }
        await #expect(throws: ImageGenError.missingKey) { try await blank.generate(prompt: "koi") }
        #expect(MockURLProtocol.requests(mock).isEmpty)
    }

    @Test func cancellingAnInFlightGenerationThrowsCancellationError() async throws {
        let (onTheWire, arrived) = AsyncStream<Void>.makeStream()
        let answerNow = DispatchSemaphore(value: 0)
        let (session, mock) = MockURLProtocol.session { _ in
            arrived.yield()
            // Holds the answer back until the test has cancelled. No timeout, so the outcome cannot depend
            // on how busy the machine is; the test always reaches `signal()` below.
            answerNow.wait()
            return (200, Data(#"{"candidates":[]}"#.utf8), [:])
        }
        let client = ImageGenClient(session: session) { Self.key }
        let generation = Task {
            // Ends the loop below even if the request is never sent.
            defer { arrived.finish() }
            return try await client.generate(prompt: "koi")
        }
        for await _ in onTheWire { break }
        generation.cancel()
        answerNow.signal()
        await #expect(throws: CancellationError.self) { try await generation.value }
        #expect(MockURLProtocol.requests(mock).count == 1)
    }

    @Test func cancelledTransfersAndTasksSurfaceAsCancellationError() async throws {
        // URLSession reports a cancelled transfer as `URLError.cancelled`.
        let (cancelledSession, _) = MockURLProtocol.session { _ in throw URLError(.cancelled) }
        let cancelledTransfer = ImageGenClient(session: cancelledSession) { Self.key }
        await #expect(throws: CancellationError.self) { try await cancelledTransfer.generate(prompt: "koi") }

        // A task that is already cancelled neither looks the key up nor sends anything.
        let lookups = Counter()
        let image = Self.answer(Self.inline(try Self.png()))
        let (session, mock) = MockURLProtocol.session { _ in (200, image, [:]) }
        let client = ImageGenClient(session: session) {
            _ = lookups.increment()
            return Self.key
        }
        let alreadyCancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.generate(prompt: "koi")
        }
        await #expect(throws: CancellationError.self) { try await alreadyCancelled.value }
        #expect(lookups.value == 0)

        // Cancelled while the key was being looked up: nothing is sent either.
        let slowKey = ImageGenClient(session: session) {
            withUnsafeCurrentTask { $0?.cancel() }
            return Self.key
        }
        let cancelledMeanwhile = Task { try await slowKey.generate(prompt: "koi") }
        await #expect(throws: CancellationError.self) { try await cancelledMeanwhile.value }
        #expect(MockURLProtocol.requests(mock).isEmpty)
    }

    /// Runs a task's jobs one at a time and calls `beforeJob` ahead of each, so a test can act at an
    /// exact point of the task's progress.
    @available(macOS 15.0, *)
    final class SteppingExecutor: TaskExecutor {
        private let queue = DispatchQueue(label: "holodisc.tests.image-gen.stepping-executor")
        private let beforeJob: @Sendable () -> Void

        init(beforeJob: @escaping @Sendable () -> Void) {
            self.beforeJob = beforeJob
        }

        func enqueue(_ job: consuming ExecutorJob) {
            let job = UnownedJob(job)
            queue.async {
                self.beforeJob()
                job.runSynchronously(on: self.asUnownedTaskExecutor())
            }
        }
    }

    @available(macOS 15.0, *)
    @Test func anImageThatArrivesAsTheTaskIsCancelledIsNotReturned() async throws {
        let image = Self.answer(Self.inline(try Self.png()))
        let answered = OSAllocatedUnfairLock(initialState: false)
        let generation = OSAllocatedUnfairLock<Task<GeneratedImage, any Error>?>(initialState: nil)
        let (session, mock) = MockURLProtocol.session { _ in
            answered.withLock { $0 = true }
            return (200, image, [:])
        }
        let client = ImageGenClient(session: session) { Self.key }
        // Cancels the generation at the moment it resumes with the whole answer in hand: too late for
        // URLSession to fail the transfer, so only `generate` itself can still honour the cancellation.
        let executor = SteppingExecutor {
            if answered.withLock({ $0 }) { generation.withLock { $0 }?.cancel() }
        }
        let (gate, open) = AsyncStream<Void>.makeStream()
        let task = Task(executorPreference: executor) {
            // Starts once `generation` holds this task.
            for await _ in gate { break }
            return try await client.generate(prompt: "koi")
        }
        generation.withLock { $0 = task }
        open.yield()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(MockURLProtocol.requests(mock).count == 1)
    }

    @Test func connectionFailuresSurfaceAsTheirURLError() async throws {
        let (session, _) = MockURLProtocol.session { _ in throw URLError(.notConnectedToInternet) }
        let client = ImageGenClient(session: session) { Self.key }
        let error = await #expect(throws: URLError.self) { try await client.generate(prompt: "koi") }
        #expect(error?.code == .notConnectedToInternet)
    }

    @Test func errorDescriptionsSayWhatHappenedAndWhatToDo() throws {
        #expect(ImageGenError.missingKey.errorDescription == "No Gemini API key. Add one in Settings (⌘,).")
        // A rejected key points at Settings (⌘,), including Gemini's 400 "API key not valid".
        let invalid = "API key not valid. Please pass a valid API key."
        for rejected in [ImageGenError.http(401, ""), .http(403, "Permission denied"), .http(400, invalid)] {
            let text = try #require(rejected.errorDescription)
            #expect(text.contains("rejected the API key") && text.hasSuffix("Check the key in Settings (⌘,)."))
        }
        #expect(ImageGenError.http(403, "Permission denied").errorDescription
            == "Gemini rejected the API key (403): Permission denied. Check the key in Settings (⌘,).")
        #expect(ImageGenError.http(400, "Aspect ratio 7:1 is not supported").errorDescription
            == "Gemini returned 400: Aspect ratio 7:1 is not supported.")
        let limited = try #require(ImageGenError.http(429, "Resource has been exhausted").errorDescription)
        #expect(limited.contains("quota") && limited.contains("rate limit") && limited.contains("try again"))
        #expect(ImageGenError.http(502, "").errorDescription == "Gemini returned 502.")
        #expect(ImageGenError.http(503, "The model is overloaded. Please try again later.").errorDescription
            == "Gemini returned 503: The model is overloaded. Please try again later.")
        #expect(ImageGenError.blocked("IMAGE_SAFETY").errorDescription
            == "Gemini’s safety filter blocked this request (image safety). Change the prompt and try again.")
        #expect(ImageGenError.blocked("").errorDescription
            == "Gemini’s safety filter blocked this request. Change the prompt and try again.")
        #expect(ImageGenError.noImage("I can only draw fish.").errorDescription
            == "Gemini answered without an image: I can only draw fish. Try again or rephrase the prompt.")
        #expect(ImageGenError.noImage("").errorDescription
            == "Gemini answered without an image. Try again or rephrase the prompt.")

        // Whatever the server text ends with, a description stays well-formed sentences.
        let errors: [ImageGenError] = [
            .missingKey, .emptyPrompt, .undecodableImage, .badResponse, .http(400, "Bad request"),
            .http(400, "Bad request."), .http(401, "No!"), .http(403, "Why?"), .http(429, "Slow down"), .http(500, ""),
            .blocked("SAFETY"), .blocked(""), .noImage("NO_IMAGE"), .noImage("The answer was cut…"), .noImage(""),
        ]
        for error in errors {
            let description = try #require(error.errorDescription)
            #expect(description.hasSuffix(".") && !description.contains("..") && !description.contains(" ."),
                    "\(description)")
        }
    }

    @Test func noErrorCarriesTheKeyEvenWhenGeminiQuotesIt() async throws {
        // Each answer quotes the key the request carried at `<KEY>`, the way Gemini's
        // “Consumer 'api_key:…' has been suspended” does.
        let filler = String(repeating: "x", count: 290)
        let answers: [(Int, String)] = [
            (403, #"{"error":{"message":"Permission denied: Consumer 'api_key:<KEY>' has been suspended."}}"#),
            // The 300-character cut would fall inside the key.
            (400, #"{"error":{"message":"\#(filler) <KEY>"}}"#),
            (429, #"{"error":{"message":"Quota exceeded for <KEY><KEY>"}}"#),
            (200, #"{"promptFeedback":{"blockReason":"<KEY>"}}"#),
            (200, #"{"candidates":[{"finishReason":"<KEY>"}]}"#),
            (200, #"{"candidates":[{"content":{"parts":[{"text":"Your key is <KEY>."}]}}]}"#),
            (200, #"{"candidates":[{"content":{"parts":[{"inlineData":{"data":"<KEY>"}}]}}]}"#),
            (200, "<KEY>"),
            (500, "<KEY>"),
        ]
        var failures: [any Error] = []
        for (status, template) in answers {
            let (session, _) = MockURLProtocol.session { request in
                let sent = request.value(forHTTPHeaderField: "x-goog-api-key") ?? ""
                return (status, Data(template.replacingOccurrences(of: "<KEY>", with: sent).utf8), [:])
            }
            let client = ImageGenClient(session: session) { Self.key }
            do {
                _ = try await client.generate(prompt: "koi")
                Issue.record("status \(status) must throw")
            } catch {
                failures.append(error)
            }
        }
        #expect(failures.count == answers.count)
        #expect(failures.first as? ImageGenError
            == .http(403, "Permission denied: Consumer 'api_key:[redacted]' has been suspended."))
        #expect(failures.dropFirst().first as? ImageGenError == .http(400, filler + " [redacte…"))
        for failure in failures {
            let description = try #require((failure as? any LocalizedError)?.errorDescription, "\(failure)")
            for text in [description, failure.localizedDescription, String(reflecting: failure)] {
                #expect(!text.contains(Self.key.prefix(8)), "\(text)")
            }
        }

        // A placeholder key is not a secret: striking it would only garble the message.
        let invalid = Data(#"{"error":{"message":"API key not valid."}}"#.utf8)
        let (session, _) = MockURLProtocol.session { _ in (400, invalid, [:]) }
        let placeholder = ImageGenClient(session: session) { "key" }
        await #expect(throws: ImageGenError.http(400, "API key not valid.")) {
            try await placeholder.generate(prompt: "koi")
        }
    }

    // MARK: Credentials

    @Test func credentialsResolveEnvironmentThenLocalStore() throws {
        let storeReads = Counter()
        let reader: @Sendable () -> String? = {
            _ = storeReads.increment()
            return " saved-key\n"
        }

        // The environment wins and local storage is not even read.
        let fromEnvironment = ImageGenCredentialStore(environment: ["GEMINI_API_KEY": "  env-key\n"],
                                                      storedKeyReader: reader)
        #expect(fromEnvironment.cachedSource == .missing)
        let environment = try fromEnvironment.resolve()
        #expect(environment.key == "env-key" && environment.source == .environment)
        #expect(fromEnvironment.cachedSource == .environment && storeReads.value == 0)

        // No environment value, or only white space: local Settings storage.
        for environment in [[:], ["GEMINI_API_KEY": " \n\t"], ["MESHY_API_KEY": "other-service"]] {
            let reads = storeReads.value
            let store = ImageGenCredentialStore(environment: environment, storedKeyReader: reader)
            let resolved = try store.resolve()
            #expect(resolved.key == "saved-key" && resolved.source == .saved, "\(environment)")
            // Cached for the session: asking again does not read storage again.
            #expect(try store.key() == "saved-key" && store.cachedSource == .saved)
            #expect(storeReads.value == reads + 1)
        }

        // Nothing anywhere, or local storage switched off.
        let readsBefore = storeReads.value
        for store in [
            ImageGenCredentialStore(environment: [:], storedKeyReader: { nil }),
            ImageGenCredentialStore(environment: [:], useLocalStore: false, storedKeyReader: reader),
            ImageGenCredentialStore(environment: [:], useLocalStore: false),
        ] {
            #expect(throws: ImageGenError.missingKey) { try store.resolve() }
            #expect(throws: ImageGenError.missingKey) { try store.key() }
            #expect(store.cachedSource == .missing)
        }
        #expect(storeReads.value == readsBefore)

        #expect(ImageGenCredentialSource.environment.label == "Environment (GEMINI_API_KEY)")
        #expect(ImageGenCredentialSource.saved.label == MeshyCredentialSource.saved.label)
        #expect(ImageGenCredentialSource.missing.label == MeshyCredentialSource.missing.label)
    }

    @Test func resolvedKeyIsCachedButAMissIsNot() throws {
        let reads = Counter()
        let store = ImageGenCredentialStore(environment: [:], storedKeyReader: {
            reads.increment() == 1 ? nil : "late-key"
        })
        // Nothing yet: the miss is not remembered, so a key added later is found.
        #expect(throws: ImageGenError.missingKey) { try store.resolve() }
        #expect(store.cachedSource == .missing && reads.value == 1)
        #expect(try store.key() == "late-key")
        #expect(store.cachedSource == .saved && reads.value == 2)
        // Once resolved, the session answers from memory.
        #expect(try store.resolve().key == "late-key")
        #expect(try store.key() == "late-key")
        #expect(reads.value == 2)
    }

    @Test func saveStoresTheTrimmedKeyAndForgetRemovesIt() throws {
        let item = OSAllocatedUnfairLock<String?>(initialState: nil)
        let refuse = OSAllocatedUnfairLock(initialState: false)
        let storage = ImageGenCredentialStore.Storage(
            read: { item.withLock { $0 } },
            write: { key in
                if refuse.withLock({ $0 }) { throw LocalSecretStoreError("permission denied") }
                item.withLock { $0 = key }
            },
            delete: { item.withLock { $0 = nil } })
        let store = ImageGenCredentialStore(environment: [:], storage: storage)

        #expect(throws: ImageGenError.missingKey) { try store.save(" \n ") }
        #expect(item.withLock { $0 } == nil && store.cachedSource == .missing)

        try store.save("  saved-key\n")
        #expect(item.withLock { $0 } == "saved-key")
        #expect(store.cachedSource == .saved)
        #expect(try store.key() == "saved-key")
        // The next launch reads it back.
        let relaunched = ImageGenCredentialStore(environment: [:], storage: storage)
        #expect(try relaunched.resolve().key == "saved-key" && relaunched.cachedSource == .saved)

        // A refused write changes nothing and says why.
        refuse.withLock { $0 = true }
        let refused = ImageGenStorageError(LocalSecretStoreError("permission denied").localizedDescription)
        #expect(throws: refused) { try store.save("new-key") }
        #expect(refused.errorDescription?.contains("permission denied") == true)
        #expect(try store.key() == "saved-key" && item.withLock { $0 } == "saved-key")

        store.forget()
        #expect(item.withLock { $0 } == nil)
        #expect(store.cachedSource == .missing)
        #expect(throws: ImageGenError.missingKey) { try store.resolve() }

        // A store kept away from disk still serves a saved key for the session.
        let memoryOnly = ImageGenCredentialStore(environment: [:], useLocalStore: false)
        try memoryOnly.save("session-key")
        #expect(try memoryOnly.key() == "session-key" && memoryOnly.cachedSource == .saved)
        memoryOnly.forget()
        #expect(throws: ImageGenError.missingKey) { try memoryOnly.key() }
    }

    @Test func aLookupNeverOverwritesWhatHappenedMeanwhile() throws {
        // Each reader below acts on its own store in mid-lookup, as another thread could.
        let current = OSAllocatedUnfairLock<ImageGenCredentialStore?>(initialState: nil)
        defer { current.withLock { $0 = nil } }

        // A lookup reads the old key while the user forgets or replaces it: the old key must not come back.
        let reads = Counter()
        let forgotten = ImageGenCredentialStore(environment: [:], storedKeyReader: {
            guard reads.increment() == 1 else { return nil }
            current.withLock { $0 }?.forget()
            return "stale-key"
        })
        current.withLock { $0 = forgotten }
        #expect(throws: ImageGenError.missingKey) { try forgotten.resolve() }
        #expect(forgotten.cachedSource == .missing && reads.value == 2)

        let replaced = ImageGenCredentialStore(environment: [:], storedKeyReader: {
            try? current.withLock { $0 }?.save("new-key")
            return "stale-key"
        })
        current.withLock { $0 = replaced }
        #expect(try replaced.resolve().key == "new-key")
        #expect(try replaced.key() == "new-key" && replaced.cachedSource == .saved)

        // A lookup that finds nothing does not wipe the key a second lookup cached meanwhile.
        let overlapping = Counter()
        let raced = ImageGenCredentialStore(environment: [:], storedKeyReader: {
            guard overlapping.increment() == 1 else { return "found-key" }
            _ = try? current.withLock { $0 }?.resolve()
            return nil
        })
        current.withLock { $0 = raced }
        #expect(throws: ImageGenError.missingKey) { try raced.resolve() }
        #expect(raced.cachedSource == .saved)
        #expect(try raced.key() == "found-key" && overlapping.value == 2)
    }

    // MARK: Prompt and models

    @Test func buildPromptAddsTheHologramFramingOnlyWhenAsked() {
        let framing = ImageGenClient.hologramFraming
        let raw = "  a chrome koi sculpture \n"
        #expect(ImageGenClient.buildPrompt(raw, studioHologramFraming: false) == "a chrome koi sculpture")
        let framed = ImageGenClient.buildPrompt(raw, studioHologramFraming: true)
        #expect(framed == "a chrome koi sculpture. " + framing)
        #expect(ImageGenClient.buildPrompt(raw, studioHologramFraming: true) == framed)
        // A prompt that already ends its sentence gets no second full stop.
        for ending in ["A koi.", "A koi!", "Koi?", "Koi…"] {
            #expect(ImageGenClient.buildPrompt(ending, studioHologramFraming: true) == ending + " " + framing)
        }

        // One sentence that asks for everything the depth relief needs.
        #expect(framing.hasSuffix(".") && !framing.dropLast().contains(".") && !framing.contains("\n"))
        for phrase in ["single isolated subject", "centered", "fully inside the frame", "margin",
                       "plain dark seamless studio background", "soft sculptural lighting", "form shading",
                       "no text, watermark, border or frame"] {
            #expect(framing.contains(phrase), "\(phrase)")
        }

        // Showing the built prompt and submitting it again does not frame it twice.
        #expect(ImageGenClient.buildPrompt(framed, studioHologramFraming: true) == framed)
        #expect(ImageGenClient.buildPrompt("\n \(framed)  ", studioHologramFraming: true) == framed)
        #expect(ImageGenClient.buildPrompt(framed, studioHologramFraming: false) == framed)
        let edited = framed + " Make it gold."
        #expect(ImageGenClient.buildPrompt(edited, studioHologramFraming: true) == edited)

        // Empty stays empty, so `generate` still answers `.emptyPrompt`.
        for blank in ["", "  \n\t "] {
            #expect(ImageGenClient.buildPrompt(blank, studioHologramFraming: true) == "")
            #expect(ImageGenClient.buildPrompt(blank, studioHologramFraming: false) == "")
        }
    }

    @Test func modelPickerOffersAllFourModelsAndDefaultsToNanoBanana3() throws {
        let labels = ["Nano Banana 3", "Fast · Flash Lite", "Balanced · Flash", "High Detail · Pro"]
        #expect(ImageGenModel.allCases.map(\.label) == labels)
        #expect(ImageGenModel.default == .nanoBanana3)
        #expect(Set(ImageGenModel.allCases.map(\.id)).count == 4)
        // Persisted as the bare model ID; an ID HoloDisc does not offer is refused, not replaced.
        let encoded = try JSONEncoder().encode([ImageGenModel.nanoBanana3, .pro])
        #expect(String(decoding: encoded, as: UTF8.self) == #"["gemini-nano-banana-3","gemini-3-pro-image"]"#)
        let stored = Data(#"["gemini-nano-banana-3","gemini-3.1-flash-lite-image","gemini-3.1-flash-image"]"#.utf8)
        #expect(try JSONDecoder().decode([ImageGenModel].self, from: stored) == [.nanoBanana3, .fast, .balanced])
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode([ImageGenModel].self, from: Data(#"["gemini-2.5-flash-image"]"#.utf8))
        }
    }
}

// MARK: - Depth Pro 2 engine

@Suite("Depth Pro 2 engine (mocked downloads + a tiny on-device model — offline)")
struct DepthPro2EngineTests {
    // MARK: Letterbox geometry

    @Test func letterboxMatchesTheReferenceRectangles() {
        // (source, target) → crop x, y, width, height
        let cases: [(source: (Int, Int), target: (Int, Int), crop: [Int])] = [
            ((1024, 1024), (896, 512), [192, 0, 512, 512]),   // 1:1, pillar-boxed
            ((1920, 1080), (896, 512), [0, 4, 896, 504]),     // 16:9, letter-boxed by four rows
            ((768, 1024), (896, 512), [256, 0, 384, 512]),    // 3:4
            ((4000, 500), (896, 512), [0, 200, 896, 112]),    // ultra-wide
            ((500, 4000), (896, 512), [416, 0, 64, 512]),     // ultra-tall
            ((320, 240), (896, 512), [106, 0, 683, 512]),     // smaller than the frame: upscaled, spare pixel right
            ((896, 512), (896, 512), [0, 0, 896, 512]),       // already the frame
            ((1000, 1000), (640, 360), [140, 0, 360, 360]),   // other model functions
            ((30, 10), (100, 50), [0, 8, 100, 33]),           // spare pixel at the bottom
            ((100_000, 1), (896, 512), [0, 255, 896, 1]),     // a sliver keeps one row
        ]
        for (source, target, crop) in cases {
            let layout = DepthPro2Engine.prepareLetterboxLayout(sourceWidth: source.0, sourceHeight: source.1,
                                                                targetWidth: target.0, targetHeight: target.1)
            #expect(Self.crop(layout) == crop, "\(source) in \(target)")
            #expect(layout.cropRect == CGRect(x: crop[0], y: crop[1], width: crop[2], height: crop[3]))
            let sizes: [Int] = [layout.sourceWidth, layout.sourceHeight, layout.targetWidth, layout.targetHeight]
            #expect(sizes == [source.0, source.1, target.0, target.1])
        }
        let square = DepthPro2Engine.prepareLetterboxLayout(sourceWidth: 1024, sourceHeight: 1024)
        #expect(square.scale == 0.5)
        #expect(square.targetWidth == DepthPro2Engine.inputWidth && square.targetHeight == DepthPro2Engine.inputHeight)
        let upscaled = DepthPro2Engine.prepareLetterboxLayout(sourceWidth: 320, sourceHeight: 240)
        #expect(abs(upscaled.scale - 512.0 / 240.0) < 1e-12)
    }

    @Test func letterboxStaysInsideTheFrameCentredAndInProportion() {
        let sides = [1, 2, 3, 7, 64, 100, 333, 511, 512, 513, 895, 896, 897, 1000, 1920, 4032, 9999]
        let targets = [(896, 512), (854, 480), (640, 360), (1280, 720), (17, 9), (1, 1)]
        var checked = 0
        for (targetWidth, targetHeight) in targets {
            for width in sides {
                for height in sides {
                    let layout = Self.layout(width, height, in: targetWidth, targetHeight)
                    let rightMargin = targetWidth - layout.cropX - layout.cropWidth
                    let bottomMargin = targetHeight - layout.cropY - layout.cropHeight
                    let inside = layout.cropX >= 0 && layout.cropY >= 0 && rightMargin >= 0 && bottomMargin >= 0
                        && layout.cropWidth >= 1 && layout.cropHeight >= 1
                    // Centred: the margins match, and an odd one leaves its spare pixel on the right / bottom.
                    let centred = (0...1).contains(rightMargin - layout.cropX)
                        && (0...1).contains(bottomMargin - layout.cropY)
                    // The image touches the frame on at least one axis and keeps its shape within a pixel.
                    let fits = layout.cropWidth == targetWidth || layout.cropHeight == targetHeight
                    let ideal = (Double(width) * layout.scale, Double(height) * layout.scale)
                    let proportional = abs(Double(layout.cropWidth) - ideal.0) <= 1
                        && abs(Double(layout.cropHeight) - ideal.1) <= 1
                    if !(inside && centred && fits && proportional) {
                        Issue.record("\(width) × \(height) in \(targetWidth) × \(targetHeight): \(layout)")
                    }
                    checked += 1
                }
            }
        }
        #expect(checked == sides.count * sides.count * targets.count)
    }

    @Test func letterboxSurvivesDegenerateSizes() {
        for (width, height) in [(0, 0), (0, 100), (100, 0), (-5, 10), (10, -5), (Int.min, Int.min)] {
            let layout = DepthPro2Engine.prepareLetterboxLayout(sourceWidth: width, sourceHeight: height)
            #expect(Self.crop(layout) == [447, 255, 1, 1], "\(width) × \(height)")
            #expect(layout.scale == 0)
        }
        // A frame without area is treated as one pixel, a preposterous one does not overflow.
        for (width, height) in [(0, 0), (-3, 512), (896, -1)] {
            let layout = DepthPro2Engine.prepareLetterboxLayout(sourceWidth: 640, sourceHeight: 480, targetWidth: width,
                                                                targetHeight: height)
            #expect(layout.targetWidth >= 1 && layout.targetHeight >= 1)
            #expect(layout.cropWidth >= 1 && layout.cropWidth <= layout.targetWidth)
            #expect(layout.cropHeight >= 1 && layout.cropHeight <= layout.targetHeight)
        }
        let huge = Self.layout(1, 1, in: .max, .max)
        #expect(huge.cropWidth == .max && huge.cropHeight == .max && huge.cropX == 0 && huge.cropY == 0)
        let giant = DepthPro2Engine.prepareLetterboxLayout(sourceWidth: .max, sourceHeight: .max)
        #expect(Self.crop(giant) == [192, 0, 512, 512])
    }

    // MARK: Preprocessing

    @Test func renderInputPlanesPillarBoxesASquareImageUpright() throws {
        let image = Self.quadrants(width: 64, height: 64)
        let layout = DepthPro2Engine.prepareLetterboxLayout(sourceWidth: 64, sourceHeight: 64)
        let planes = try #require(DepthPro2Engine.renderInputPlanes(image, layout: layout))
        #expect(planes.count == 3 * 896 * 512)
        #expect(planes.allSatisfy { (0...1).contains($0) })
        // Upright, R then G then B: the quadrants land where they are in the image, inside x 192…703.
        #expect(Self.rgb(planes, layout, x: 192 + 128, y: 128) == [1, 0, 0])
        #expect(Self.rgb(planes, layout, x: 192 + 384, y: 128) == [0, 1, 0])
        #expect(Self.rgb(planes, layout, x: 192 + 128, y: 384) == [0, 0, 1])
        #expect(Self.rgb(planes, layout, x: 192 + 384, y: 384) == [1, 1, 1])
        // The image reaches the very edge of its rectangle, undimmed by the backdrop.
        #expect(Self.rgb(planes, layout, x: 192, y: 0) == [1, 0, 0])
        #expect(Self.rgb(planes, layout, x: 703, y: 0) == [0, 1, 0])
        #expect(Self.rgb(planes, layout, x: 192, y: 511) == [0, 0, 1])
        #expect(Self.rgb(planes, layout, x: 703, y: 511) == [1, 1, 1])
        // The pillars repeat the nearest image column instead of showing a bar.
        #expect(Self.rgb(planes, layout, x: 0, y: 100) == [1, 0, 0])
        #expect(Self.rgb(planes, layout, x: 895, y: 100) == [0, 1, 0])
        #expect(Self.rgb(planes, layout, x: 0, y: 400) == [0, 0, 1])
        #expect(planes == Self.edgeExtended(planes, layout))
    }

    @Test func renderInputPlanesLetterBoxesAWideImage() throws {
        let image = Self.quadrants(width: 128, height: 64)
        let layout = DepthPro2Engine.prepareLetterboxLayout(sourceWidth: 128, sourceHeight: 64)
        #expect(Self.crop(layout) == [0, 32, 896, 448])
        let planes = try #require(DepthPro2Engine.renderInputPlanes(image, layout: layout))
        #expect(planes.allSatisfy { (0...1).contains($0) })
        #expect(Self.rgb(planes, layout, x: 224, y: 32 + 112) == [1, 0, 0])
        #expect(Self.rgb(planes, layout, x: 672, y: 32 + 112) == [0, 1, 0])
        #expect(Self.rgb(planes, layout, x: 224, y: 32 + 336) == [0, 0, 1])
        #expect(Self.rgb(planes, layout, x: 672, y: 32 + 336) == [1, 1, 1])
        // The bars above and below repeat the first and last image row.
        #expect(Self.rgb(planes, layout, x: 224, y: 0) == [1, 0, 0])
        #expect(Self.rgb(planes, layout, x: 672, y: 0) == [0, 1, 0])
        #expect(Self.rgb(planes, layout, x: 224, y: 511) == [0, 0, 1])
        #expect(Self.rgb(planes, layout, x: 672, y: 511) == [1, 1, 1])
        #expect(planes == Self.edgeExtended(planes, layout))
    }

    @Test func renderInputPlanesPlacesAnOddMarginExactly() throws {
        // 33 rows in a frame of 50: 8 rows of padding above, 9 below.
        let wide = Self.quadrants(width: 30, height: 10)
        let rows = Self.layout(30, 10, in: 100, 50)
        #expect(Self.crop(rows) == [0, 8, 100, 33])
        let letterboxed = try #require(DepthPro2Engine.renderInputPlanes(wide, layout: rows))
        #expect(Self.rgb(letterboxed, rows, x: 10, y: 8) == [1, 0, 0])
        #expect(Self.rgb(letterboxed, rows, x: 90, y: 8) == [0, 1, 0])
        #expect(Self.rgb(letterboxed, rows, x: 10, y: 40) == [0, 0, 1])
        #expect(Self.rgb(letterboxed, rows, x: 90, y: 40) == [1, 1, 1])
        #expect(Self.rgb(letterboxed, rows, x: 10, y: 0) == [1, 0, 0])
        #expect(Self.rgb(letterboxed, rows, x: 90, y: 49) == [1, 1, 1])
        #expect(letterboxed == Self.edgeExtended(letterboxed, rows))

        // 33 columns in a frame of 50: 8 columns of padding on the left, 9 on the right.
        let tall = Self.quadrants(width: 10, height: 30)
        let columns = Self.layout(10, 30, in: 50, 100)
        #expect(Self.crop(columns) == [8, 0, 33, 100])
        let pillarboxed = try #require(DepthPro2Engine.renderInputPlanes(tall, layout: columns))
        #expect(Self.rgb(pillarboxed, columns, x: 8, y: 10) == [1, 0, 0])
        #expect(Self.rgb(pillarboxed, columns, x: 40, y: 10) == [0, 1, 0])
        #expect(Self.rgb(pillarboxed, columns, x: 8, y: 90) == [0, 0, 1])
        #expect(Self.rgb(pillarboxed, columns, x: 40, y: 90) == [1, 1, 1])
        #expect(Self.rgb(pillarboxed, columns, x: 0, y: 10) == [1, 0, 0])
        #expect(Self.rgb(pillarboxed, columns, x: 49, y: 90) == [1, 1, 1])
        #expect(pillarboxed == Self.edgeExtended(pillarboxed, columns))
    }

    @Test func renderInputPlanesResamplesInsteadOfPickingPixels() throws {
        // Enlarged sixteen times, black next to white blends through greys in between.
        let step = Self.image(width: 4, height: 2) { x, _ in x < 2 ? (0, 0, 0, 255) : (255, 255, 255, 255) }
        let enlarged = Self.layout(4, 2, in: 64, 32)
        let blend = try #require(DepthPro2Engine.renderInputPlanes(step, layout: enlarged))
        let middleRow = (0..<64).map { blend[16 * 64 + $0] }
        #expect(middleRow.first == 0 && middleRow.last == 1)
        #expect(middleRow.contains { $0 > 0.2 && $0 < 0.8 }, "\(middleRow)")

        // Reduced to a quarter, a one-pixel checkerboard averages out instead of leaving black and white dots.
        let checkerboard = Self.image(width: 256, height: 128) { x, y in
            (x + y).isMultiple(of: 2) ? (0, 0, 0, 255) : (255, 255, 255, 255)
        }
        let reduced = Self.layout(256, 128, in: 64, 32)
        let grey = try #require(DepthPro2Engine.renderInputPlanes(checkerboard, layout: reduced))
        #expect(grey.allSatisfy { $0 > 0.2 && $0 < 0.8 }, "\(grey.min() ?? -1) … \(grey.max() ?? -1)")
    }

    @Test func renderInputPlanesPutsTransparencyOnTheBackdrop() throws {
        // Opaque white on the left, fully transparent on the right; the frame has the image's shape.
        let image = Self.image(width: 64, height: 32) { x, _ in x < 32 ? (255, 255, 255, 255) : (255, 255, 255, 0) }
        let layout = Self.layout(64, 32, in: 128, 64)
        #expect(layout.cropRect == CGRect(x: 0, y: 0, width: 128, height: 64))
        let planes = try #require(DepthPro2Engine.renderInputPlanes(image, layout: layout))
        let backdrop = Float(DepthPro2Engine.backdropLevel) / 255
        #expect(backdrop > 0 && backdrop < 0.25)
        #expect(Self.rgb(planes, layout, x: 20, y: 32) == [1, 1, 1])
        #expect(Self.rgb(planes, layout, x: 108, y: 32) == [backdrop, backdrop, backdrop])
        #expect(Self.rgb(planes, layout, x: 127, y: 0) == [backdrop, backdrop, backdrop])
    }

    @Test func renderInputPlanesRejectsLayoutsItCannotDraw() {
        let image = Self.quadrants(width: 8, height: 8)
        var layout = Self.layout(8, 8, in: 32, 16)
        #expect(DepthPro2Engine.renderInputPlanes(image, layout: layout)?.count == 3 * 32 * 16)
        layout.cropX = 20   // 20 + 16 > 32: the image would leave the frame
        #expect(DepthPro2Engine.renderInputPlanes(image, layout: layout) == nil)
        for (width, height) in [(0, 16), (32, 0), (-4, 16), (DepthMap.maxDimension + 1, 16), (Int.max, Int.max)] {
            let broken = LetterboxLayout(sourceWidth: 8, sourceHeight: 8, targetWidth: width, targetHeight: height,
                                         cropX: 0, cropY: 0, cropWidth: 1, cropHeight: 1, scale: 1)
            #expect(DepthPro2Engine.renderInputPlanes(image, layout: broken) == nil, "\(width) × \(height)")
        }
    }

    // MARK: Crop-back

    @Test func cropDepthCutsTheLetterboxRectangleOutOfTheFrame() {
        // A full 896 × 512 frame whose every value names its own position.
        let frame = (0..<(896 * 512)).map { (index: Int) -> Float in
            let row = index / 896, column = index % 896
            return Float(row * 1000 + column)
        }
        // source → width, height and the values at the top-left, top-right, bottom-left, bottom-right
        let cases: [(source: (Int, Int), size: (Int, Int), corners: [Float])] = [
            ((1024, 1024), (512, 512), [192, 703, 511_192, 511_703]),
            ((1920, 1080), (896, 504), [4000, 4895, 507_000, 507_895]),
            ((768, 1024), (384, 512), [256, 639, 511_256, 511_639]),
            ((896, 512), (896, 512), [0, 895, 511_000, 511_895]),
        ]
        for (source, size, corners) in cases {
            let layout = DepthPro2Engine.prepareLetterboxLayout(sourceWidth: source.0, sourceHeight: source.1)
            let map = DepthPro2Engine.cropDepth(frame, layout: layout)
            #expect(map.width == size.0 && map.height == size.1 && map.isValid, "\(source)")
            guard map.isValid else { continue }
            let last = map.inverseDepth.count - 1
            #expect([map.inverseDepth[0], map.inverseDepth[map.width - 1], map.inverseDepth[last - (map.width - 1)],
                     map.inverseDepth[last]] == corners, "\(source)")
            // Round trip: every sample is the frame value under it.
            let expected = (0..<(map.width * map.height)).map { (index: Int) -> Float in
                let row = index / map.width + layout.cropY, column = index % map.width + layout.cropX
                return Float(row * 1000 + column)
            }
            #expect(map.inverseDepth == expected, "\(source)")
        }
    }

    @Test func cropDepthRefusesAFrameOfTheWrongSize() {
        let layout = Self.layout(100, 100, in: 8, 4)
        let cropped = DepthPro2Engine.cropDepth((0..<32).map(Float.init), layout: layout)
        #expect(cropped.width == 4 && cropped.height == 4)
        #expect(cropped.inverseDepth == [2, 3, 4, 5, 10, 11, 12, 13, 18, 19, 20, 21, 26, 27, 28, 29])
        for count in [0, 31, 33] {
            let map = DepthPro2Engine.cropDepth([Float](repeating: 1, count: count), layout: layout)
            #expect(!map.isValid && map.inverseDepth.isEmpty, "\(count) samples")
        }
        var outside = layout
        outside.cropY = 3
        #expect(!DepthPro2Engine.cropDepth([Float](repeating: 1, count: 32), layout: outside).isValid)
    }

    // MARK: Variants

    @Test func variantsDescribeThePublishedPackages() throws {
        #expect(DepthPro2Variant.allCases == [.small, .base, .large])
        #expect(DepthPro2Variant.allCases.map(\.id) == [
            "DepthAnythingV2SmallF16P6", "DepthAnythingV2SmallF16", "DepthAnythingV2SmallF32",
        ])
        #expect(DepthPro2Variant.allCases.map(\.packageName) == [
            "DepthAnythingV2SmallF16P6.mlpackage",
            "DepthAnythingV2SmallF16.mlpackage",
            "DepthAnythingV2SmallF32.mlpackage",
        ])
        #expect(DepthPro2Variant.allCases.map(\.shortLabel) == ["P6", "FP16", "FP32"])
        #expect(DepthPro2Variant.allCases.map(\.label) == ["Compact (6-bit)", "Balanced (FP16)", "Full (FP32)"])
        #expect(DepthPro2Variant.allCases.map(\.approximateDownloadMB) == [19, 50, 99])
        #expect(DepthPro2Variant.allCases.map(\.sizeLabel) == ["P6 · 19 MB", "FP16 · 50 MB", "FP32 · 99 MB"])
        // Manifest.json + model.mlmodel + weight.bin, as measured on Hugging Face.
        #expect(DepthPro2Variant.small.expectedBytes == 617 + 416_488 + 18_621_888)
        #expect(DepthPro2Variant.base.expectedBytes == 617 + 399_433 + 49_419_072)
        #expect(DepthPro2Variant.large.expectedBytes == 617 + 366_829 + 98_821_504)
        #expect(DepthPro2Variant.large.expectedBytes == 99_188_950)

        #expect(DepthPro2Variant.base.remoteFiles.map(\.path)
            == ["Manifest.json", "Data/com.apple.CoreML/model.mlmodel", "Data/com.apple.CoreML/weights/weight.bin"])
        let root = DepthPro2Variant.repositoryURL.absoluteString
        #expect(DepthPro2Variant.base.remoteFiles.map(\.url.absoluteString) == [
            "\(root)/DepthAnythingV2SmallF16.mlpackage/Manifest.json",
            "\(root)/DepthAnythingV2SmallF16.mlpackage/Data/com.apple.CoreML/model.mlmodel",
            "\(root)/DepthAnythingV2SmallF16.mlpackage/Data/com.apple.CoreML/weights/weight.bin",
        ])
        for variant in DepthPro2Variant.allCases {
            #expect(variant.remoteFiles.count == 3)
            let folder = "\(root)/\(variant.packageName)/"
            #expect(variant.remoteFiles.allSatisfy { $0.url.absoluteString.hasPrefix(folder) })
            #expect(variant.fileBytes.count == 3 && variant.fileBytes.reduce(0, +) == variant.expectedBytes)
        }
        // The raw value is what a saved project stores; legacy IDs still resolve cleanly.
        #expect(try JSONEncoder().encode([DepthPro2Variant.large]) == Data(#"["DepthAnythingV2SmallF32"]"#.utf8))
        #expect(try JSONDecoder().decode([DepthPro2Variant].self, from: Data(#"["DepthAnythingV2SmallF16P6"]"#.utf8)) == [.small])
        #expect(DepthPro2Variant.resolve("depthpro2-s_w4") == .small)
        #expect(DepthPro2Variant.resolve("depthpro2-b_w4") == .base)
        #expect(DepthPro2Variant.resolve("depthpro2-l_w4") == .large)
    }

    @Test func modelsAreStoredByVariantName() {
        let directory = Self.scratchDirectory("paths")
        let engine = DepthPro2Engine(modelsDirectory: directory, session: .shared)
        #expect(engine.modelsDirectory == directory)
        #expect(engine.packageURL(for: .base).path == directory.appending(path: "DepthAnythingV2SmallF16.mlpackage").path)
        #expect(engine.compiledModelURL(for: .base).path == directory.appending(path: "DepthAnythingV2SmallF16.mlmodelc").path)
        #expect(Set(DepthPro2Variant.allCases.map { engine.compiledModelURL(for: $0).lastPathComponent })
            == ["DepthAnythingV2SmallF16P6.mlmodelc", "DepthAnythingV2SmallF16.mlmodelc", "DepthAnythingV2SmallF32.mlmodelc"])
        let frame = "\(DepthPro2Engine.inputWidth)x\(DepthPro2Engine.inputHeight)"
        #expect(frame == "896x512" && DepthPro2Engine.preferredFunctionName == "res_\(frame)")
    }

    @Test func errorsNameWhatWentWrong() {
        #expect(DepthPro2Error.http(404, "weight.bin").errorDescription
            == "Could not download Depth Anything V2. Hugging Face returned 404 for weight.bin.")
        #expect(DepthPro2Error.download("The network connection was lost.").errorDescription
            == "Could not download Depth Anything V2. The network connection was lost.")
        let notReady = DepthPro2Error.modelNotReady(.base).errorDescription
        #expect(notReady?.contains("Depth Anything V2 FP16 is not downloaded yet") == true)
        #expect(DepthPro2Error.unsupportedOS.errorDescription?.contains("macOS 15") == true)
        for (error, detail) in [(DepthPro2Error.compile("spec unreadable"), "spec unreadable"),
                                (.badModel("inputs: image"), "inputs: image"),
                                (.inference("out of memory"), "out of memory")] {
            #expect(error.errorDescription?.contains(detail) == true)
        }
        #expect(DepthPro2Error.badImage.errorDescription?.isEmpty == false)
        #expect(DepthPro2Error.http(404, "a") != .http(500, "a"))
        #expect(DepthPro2Error.modelNotReady(.small) != .modelNotReady(.base))
    }

    // MARK: Download progress

    @Test func downloadProgressIsCumulativeAcrossTheThreeFiles() {
        var tally = DepthPro2Engine.DownloadTally(listedSizes: DepthPro2Variant.small.fileBytes)
        let total = Double(617 + 416_488 + 18_621_888)
        #expect(tally.fraction == 0)
        #expect(tally.fraction(index: 0, received: 300, expected: 617) == 300 / total)
        tally.complete(0, bytes: 617)
        #expect(tally.fraction == 617 / total)
        #expect(tally.fraction(index: 1, received: 0, expected: 0) == 617 / total)
        #expect(tally.fraction(index: 1, received: 208_244, expected: 416_488) == (617 + 208_244) / total)
        tally.complete(1, bytes: 416_488)
        // No size from the server: the listed one stands in.
        #expect(tally.fraction(index: 2, received: 9_310_944, expected: -1) == (617 + 416_488 + 9_310_944) / total)
        #expect(tally.fraction(index: 2, received: 18_621_888, expected: 18_621_888) == 1)
        tally.complete(2, bytes: 18_621_888)
        #expect(tally.fraction == 1)
    }

    @Test func downloadProgressFollowsTheSizesTheServerReports() {
        // The published files changed size: the server's numbers win, file by file.
        var tally = DepthPro2Engine.DownloadTally(listedSizes: [100, 200, 700])
        #expect(tally.fraction(index: 0, received: 50, expected: 400) == 50.0 / 1300)
        tally.complete(0, bytes: 400)
        #expect(tally.fraction == 400.0 / 1300)
        // Unknown size and more bytes than listed: the file is at least as large as what arrived.
        #expect(tally.fraction(index: 1, received: 500, expected: -1) == 900.0 / 1600)
        tally.complete(1, bytes: 600)
        tally.complete(2, bytes: 1000)
        #expect(tally.fraction == 1)
        // Hostile numbers neither trap nor leave 0…1.
        let wild = DepthPro2Engine.DownloadTally(listedSizes: [.max, -5, .max])
        for (received, expected) in [(Int64.max, Int64.max), (.min, .min), (.max, -1), (5, .max)] {
            #expect((0...1).contains(wild.fraction(index: 0, received: received, expected: expected)))
            #expect((0...1).contains(wild.fraction(index: 9, received: received, expected: expected)))
        }
        #expect(DepthPro2Engine.DownloadTally(listedSizes: []).fraction == 0)
    }

    @Test func downloadProgressReachesEveryCallerInOrderAndNeverGoesBackwards() {
        let progress = DepthPro2Engine.DownloadProgress(variant: .base)
        let early = OSAllocatedUnfairLock(initialState: [Double]())
        let late = OSAllocatedUnfairLock(initialState: [String]())
        let first = UUID(), second = UUID()
        progress.add(first) { fraction, _ in early.withLock { $0.append(fraction) } }
        #expect(early.withLock { $0 }.isEmpty)
        // A repeat, a step back and a value that is not a number change nothing.
        for fraction: Double in [0, 0.25, 0.25, 0.1, .nan, 0.5] { progress.report(fraction) }
        #expect(early.withLock { $0 } == [0, 0.25, 0.5])
        // A caller that joins late starts with the latest value.
        progress.add(second) { fraction, status in late.withLock { $0.append("\(fraction) \(status)") } }
        #expect(late.withLock { $0 } == ["0.5 Downloading Depth Anything V2 FP16 · 25 / 50 MB"])
        // One that left hears nothing more, and nobody is told more than "all of it".
        progress.remove(first)
        for fraction: Double in [0.75, 7, 1, -.infinity] { progress.report(fraction) }
        #expect(early.withLock { $0 } == [0, 0.25, 0.5])
        #expect(late.withLock { $0 } == ["0.5 Downloading Depth Anything V2 FP16 · 25 / 50 MB",
                                        "0.75 Downloading Depth Anything V2 FP16 · 38 / 50 MB",
                                        "1.0 Downloading Depth Anything V2 FP16 · 50 / 50 MB"])
    }

    @Test func downloadStatusCountsMegabytesOfTheListedSize() {
        #expect(DepthPro2Engine.downloadStatus(.small, fraction: 0.45) == "Downloading Depth Anything V2 P6 · 9 / 19 MB")
        #expect(DepthPro2Engine.downloadStatus(.small, fraction: 0) == "Downloading Depth Anything V2 P6 · 0 / 19 MB")
        #expect(DepthPro2Engine.downloadStatus(.base, fraction: 0.5) == "Downloading Depth Anything V2 FP16 · 25 / 50 MB")
        #expect(DepthPro2Engine.downloadStatus(.large, fraction: 1) == "Downloading Depth Anything V2 FP32 · 99 / 99 MB")
        #expect(DepthPro2Engine.downloadStatus(.large, fraction: 7) == "Downloading Depth Anything V2 FP32 · 99 / 99 MB")
        #expect(DepthPro2Engine.downloadStatus(.small, fraction: -1) == "Downloading Depth Anything V2 P6 · 0 / 19 MB")
        #expect(DepthPro2Engine.downloadStatus(.small, fraction: .nan) == "Downloading Depth Anything V2 P6 · 0 / 19 MB")
    }

    // MARK: Download

    @Test func downloadStagesTheThreeFilesAndSwapsThePackageIntoPlace() async throws {
        let directory = Self.scratchDirectory("download")
        defer { try? FileManager.default.removeItem(at: directory) }
        let package = FakePackage()
        let (session, id) = MockURLProtocol.session { package.respond(to: $0) }
        let engine = DepthPro2Engine(modelsDirectory: directory, session: session)
        // A package left by an earlier download is replaced, not merged with.
        let old = engine.packageURL(for: .small).appending(path: "Data")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: old.appending(path: "stale.bin"))

        let reports = OSAllocatedUnfairLock(initialState: [(fraction: Double, status: String)]())
        let url = try await engine.download(.small) { fraction, status in
            reports.withLock { $0.append((fraction, status)) }
        }

        #expect(url == engine.packageURL(for: .small))
        #expect(Self.contents(of: directory) == Self.packageLayout)
        let data = url.appending(path: "Data/com.apple.CoreML")
        #expect(try Data(contentsOf: url.appending(path: "Manifest.json")) == package.manifest)
        #expect(try Data(contentsOf: data.appending(path: "model.mlmodel")) == package.model)
        #expect(try Data(contentsOf: data.appending(path: "weights/weight.bin")) == package.weights)
        #expect(!engine.isReady(.small))

        let root = "\(DepthPro2Variant.repositoryURL.absoluteString)/DepthAnythingV2SmallF16P6.mlpackage"
        #expect(MockURLProtocol.requests(id).map { $0.url?.absoluteString } == [
            "\(root)/Manifest.json", "\(root)/Data/com.apple.CoreML/model.mlmodel",
            "\(root)/Data/com.apple.CoreML/weights/weight.bin",
        ])
        #expect(MockURLProtocol.requests(id).allSatisfy { $0.httpMethod == "GET" })

        // Cumulative against the listed sizes, with each arrived file counted at its real size.
        let fractions = reports.withLock { $0.map(\.fraction) }
        let manifest = Double(package.manifest.count), model = Double(package.model.count)
        #expect(fractions.first == 0 && fractions.last == 1)
        #expect(zip(fractions, fractions.dropFirst()).allSatisfy { $0 < $1 }, "\(fractions)")
        #expect(fractions.contains(manifest / (manifest + 416_488 + 18_621_888)))
        #expect(fractions.contains((manifest + model) / (manifest + model + 18_621_888)))
        #expect(reports.withLock { $0.first?.status } == "Downloading Depth Anything V2 P6 · 0 / 19 MB")
        #expect(reports.withLock { $0.last?.status } == "Downloading Depth Anything V2 P6 · 19 / 19 MB")
    }

    @Test func aMissingFileFailsWithItsStatusAndLeavesNothingBehind() async throws {
        let directory = Self.scratchDirectory("http")
        defer { try? FileManager.default.removeItem(at: directory) }
        let package = FakePackage()
        let (session, id) = MockURLProtocol.session { request in
            guard request.url?.lastPathComponent != "model.mlmodel" else { return (404, Data("Not Found".utf8), [:]) }
            return package.respond(to: request)
        }
        let engine = DepthPro2Engine(modelsDirectory: directory, session: session)
        await #expect(throws: DepthPro2Error.http(404, "model.mlmodel")) { try await engine.download(.small) }
        #expect(Self.contents(of: directory).isEmpty)
        // It stopped at the failing file.
        #expect(MockURLProtocol.requests(id).map { $0.url?.lastPathComponent } == ["Manifest.json", "model.mlmodel"])

        // A package that was already there survives a failed download untouched.
        let kept = engine.packageURL(for: .small).appending(path: "Manifest.json")
        try FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: kept)
        await #expect(throws: DepthPro2Error.http(404, "model.mlmodel")) { try await engine.download(.small) }
        #expect(Self.contents(of: directory) == ["DepthAnythingV2SmallF16P6.mlpackage", "DepthAnythingV2SmallF16P6.mlpackage/Manifest.json"])
        #expect(try Data(contentsOf: kept) == Data("{}".utf8))
    }

    @Test(arguments: Damage.allCases)
    func aDamagedDownloadIsRejectedAndLeavesNothingBehind(_ damage: Damage) async throws {
        let directory = Self.scratchDirectory("damage-\(damage.rawValue)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var package = FakePackage()
        switch damage {
        case .manifestIsNotJSON: package.manifest = Data("<html>Too Many Requests</html>".utf8)
        case .manifestIsNotAnObject: package.manifest = Data("[1, 2, 3]".utf8)
        case .modelIsEmpty: package.model = Data()
        case .weightsAreTruncated, .offline: break
        }
        let served = package
        let (session, id) = MockURLProtocol.session { request in
            let (status, body, headers) = served.respond(to: request)
            guard request.url?.lastPathComponent == "weight.bin" else { return (status, body, headers) }
            switch damage {
            case .weightsAreTruncated: return (status, body, ["Content-Length": "\(body.count + 500)"])
            case .offline: throw URLError(.notConnectedToInternet, userInfo: [NSLocalizedDescriptionKey: damage.detail])
            default: return (status, body, headers)
            }
        }
        let engine = DepthPro2Engine(modelsDirectory: directory, session: session)
        let error = await #expect(throws: DepthPro2Error.self) { try await engine.download(.small) }
        guard case .download(let detail) = error else {
            Issue.record("expected .download, got \(String(describing: error))")
            return
        }
        #expect(detail.contains(damage.detail), "\(detail)")
        #expect(Self.contents(of: directory).isEmpty)
        #expect(MockURLProtocol.requests(id).count == damage.requests)
    }

    @Test func cancellingADownloadStopsTheTransferAndLeavesNothingBehind() async throws {
        let directory = Self.scratchDirectory("cancel")
        defer { try? FileManager.default.removeItem(at: directory) }
        let package = FakePackage()
        // The second file hangs until the test lets it go, like a slow transfer.
        let gate = Gate()
        defer { gate.open() }
        let (session, id) = MockURLProtocol.session { request in
            if request.url?.lastPathComponent == "model.mlmodel" { gate.pass() }
            return package.respond(to: request)
        }
        let engine = DepthPro2Engine(modelsDirectory: directory, session: session)
        let download = Task { try await engine.download(.small) }
        try await Self.wait { gate.isHolding }
        #expect(MockURLProtocol.requests(id).count == 2)
        #expect(Self.contents(of: directory).contains { $0.hasPrefix(".staging-") })

        download.cancel()
        await #expect(throws: CancellationError.self) { try await download.value }
        // The call returned while the server still held the file back, and the staging folder is gone already.
        #expect(gate.isHolding)
        #expect(Self.contents(of: directory).isEmpty)
        gate.open()

        // A task that is cancelled before it starts does not reach the network.
        let late = Task { () -> URL in
            try? await Task.sleep(for: .seconds(30))
            return try await engine.download(.small)
        }
        late.cancel()
        await #expect(throws: CancellationError.self) { try await late.value }
        #expect(MockURLProtocol.requests(id).count == 2)
    }

    @Test func overlappingDownloadsShareOneTransferAndItsProgress() async throws {
        let directory = Self.scratchDirectory("shared")
        defer { try? FileManager.default.removeItem(at: directory) }
        let package = FakePackage()
        let gate = Gate()
        defer { gate.open() }
        let (session, id) = MockURLProtocol.session { request in
            if request.url?.lastPathComponent == "Manifest.json" { gate.pass() }
            return package.respond(to: request)
        }
        let engine = DepthPro2Engine(modelsDirectory: directory, session: session)
        let first = OSAllocatedUnfairLock(initialState: [Double]())
        let second = OSAllocatedUnfairLock(initialState: [Double]())
        async let one = engine.download(.small) { fraction, _ in first.withLock { $0.append(fraction) } }
        async let two = engine.download(.small) { fraction, _ in second.withLock { $0.append(fraction) } }
        // Each caller is attached once it has seen the opening report.
        try await Self.wait { first.withLock { !$0.isEmpty } && second.withLock { !$0.isEmpty } }
        gate.open()
        let urls = try await [one, two]

        #expect(urls == [engine.packageURL(for: .small), engine.packageURL(for: .small)])
        #expect(MockURLProtocol.requests(id).count == 3)
        #expect(Self.contents(of: directory) == Self.packageLayout)
        for fractions in [first.withLock { $0 }, second.withLock { $0 }] {
            #expect(fractions.first == 0 && fractions.last == 1 && fractions.count == 4, "\(fractions)")
            #expect(zip(fractions, fractions.dropFirst()).allSatisfy { $0 < $1 }, "\(fractions)")
        }
    }

    @Test func aCancelledCallerLeavesTheSharedDownloadRunning() async throws {
        let directory = Self.scratchDirectory("leave")
        defer { try? FileManager.default.removeItem(at: directory) }
        let package = FakePackage()
        let gate = Gate()
        defer { gate.open() }
        let (session, id) = MockURLProtocol.session { request in
            if request.url?.lastPathComponent == "model.mlmodel" { gate.pass() }
            return package.respond(to: request)
        }
        let engine = DepthPro2Engine(modelsDirectory: directory, session: session)
        let impatient = Task { try await engine.download(.small) }
        try await Self.wait { gate.isHolding }
        // A caller that joins late is told where the download stands right away.
        let seen = OSAllocatedUnfairLock(initialState: [Double]())
        let patient = Task {
            try await engine.download(.small) { fraction, _ in seen.withLock { $0.append(fraction) } }
        }
        try await Self.wait { seen.withLock { !$0.isEmpty } }
        let manifest = Double(package.manifest.count)
        #expect(seen.withLock { $0 } == [manifest / (manifest + 416_488 + 18_621_888)])

        impatient.cancel()
        await #expect(throws: CancellationError.self) { try await impatient.value }
        // It left while the server still held the file back, and took nothing with it.
        #expect(gate.isHolding && MockURLProtocol.requests(id).count == 2)
        #expect(Self.contents(of: directory).contains { $0.hasPrefix(".staging-") })

        gate.open()
        #expect(try await patient.value == engine.packageURL(for: .small))
        #expect(MockURLProtocol.requests(id).count == 3)
        #expect(Self.contents(of: directory) == Self.packageLayout)
        #expect(seen.withLock { $0.last } == 1)
    }

    @Test func aDownloadSweepsStagingFoldersACrashLeftBehind() async throws {
        let directory = Self.scratchDirectory("sweep")
        defer { try? FileManager.default.removeItem(at: directory) }
        let fm = FileManager.default
        let crashed = directory.appending(path: ".staging-crashed"), live = directory.appending(path: ".staging-live")
        let unrelated = directory.appending(path: "notes")
        for folder in [crashed, live, unrelated] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: folder.appending(path: "weight.bin"))
        }
        // Two days old: no download runs that long. The other one may belong to a second copy of the app.
        let old = Date(timeIntervalSinceNow: -2 * 24 * 60 * 60)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: crashed.path)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: unrelated.path)

        let package = FakePackage()
        let (session, _) = MockURLProtocol.session { package.respond(to: $0) }
        try await DepthPro2Engine(modelsDirectory: directory, session: session).download(.small)
        #expect(Self.contents(of: directory)
            == [".staging-live", ".staging-live/weight.bin"] + Self.packageLayout + ["notes", "notes/weight.bin"])
    }

    // MARK: Compile, prepare, remove

    @Test func aFreshEngineHasNothingReady() async throws {
        let directory = Self.scratchDirectory("fresh")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (session, id) = MockURLProtocol.session { _ in (500, Data(), [:]) }
        let engine = DepthPro2Engine(modelsDirectory: directory, session: session)
        for variant in DepthPro2Variant.allCases {
            #expect(!engine.isReady(variant))
            await #expect(throws: DepthPro2Error.modelNotReady(variant)) { try await engine.compile(variant) }
            try await engine.remove(variant)
        }
        if DepthPro2Engine.isSupported {
            let image = Self.quadrants(width: 8, height: 8)
            await #expect(throws: DepthPro2Error.modelNotReady(.small)) { try await engine.estimateDepth(of: image) }
            await #expect(throws: DepthPro2Error.modelNotReady(.large)) {
                try await engine.estimateDepth(of: image, variant: .large)
            }
        }
        #expect(await engine.lastInference == nil)
        await engine.unload()
        // None of that touched the network or the disk.
        #expect(MockURLProtocol.requests(id).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func removeDeletesThePackageAndTheCompiledModelOfOneVariant() async throws {
        let directory = Self.scratchDirectory("remove")
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = DepthPro2Engine(modelsDirectory: directory, session: .shared)
        let models = [engine.packageURL(for: .small), engine.compiledModelURL(for: .small),
                      engine.compiledModelURL(for: .base)]
        for weights in models.map({ $0.appending(path: "weights") }) {
            try FileManager.default.createDirectory(at: weights, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: weights.appending(path: "weight.bin"))
        }
        #expect(engine.isReady(.small) && engine.isReady(.base) && !engine.isReady(.large))
        try await engine.remove(.small)
        #expect(!engine.isReady(.small) && engine.isReady(.base))
        #expect(Self.contents(of: directory) == ["DepthAnythingV2SmallF16.mlmodelc", "DepthAnythingV2SmallF16.mlmodelc/weights",
                                                "DepthAnythingV2SmallF16.mlmodelc/weights/weight.bin"])
        try await engine.remove(.small)
        // A plain file with the model's name is not a compiled model.
        try Data("x".utf8).write(to: directory.appending(path: "DepthAnythingV2SmallF32.mlmodelc"))
        #expect(!engine.isReady(.large))
    }

    @Test func removeCancelsADownloadInFlight() async throws {
        let directory = Self.scratchDirectory("remove-busy")
        defer { try? FileManager.default.removeItem(at: directory) }
        let package = FakePackage()
        let gate = Gate()
        defer { gate.open() }
        let (session, id) = MockURLProtocol.session { request in
            if request.url?.lastPathComponent == "model.mlmodel" { gate.pass() }
            return package.respond(to: request)
        }
        let engine = DepthPro2Engine(modelsDirectory: directory, session: session)
        let download = Task { try await engine.download(.small) }
        try await Self.wait { gate.isHolding }
        try await engine.remove(.small)
        await #expect(throws: CancellationError.self) { try await download.value }
        // The transfer was stopped, not waited for, and it cleaned up after itself.
        #expect(gate.isHolding && MockURLProtocol.requests(id).count == 2)
        #expect(Self.contents(of: directory).isEmpty)
        gate.open()
        // The engine is not stuck on the cancelled download.
        try await engine.download(.small)
        #expect(Self.contents(of: directory) == Self.packageLayout)
    }

    @Test func aDownloadAskedForRightAfterRemoveRunsOnItsOwn() async throws {
        let directory = Self.scratchDirectory("remove-retry")
        defer { try? FileManager.default.removeItem(at: directory) }
        let package = FakePackage()
        let gate = Gate()
        defer { gate.open() }
        let (session, id) = MockURLProtocol.session { request in
            if request.url?.lastPathComponent == "model.mlmodel" { gate.pass() }
            return package.respond(to: request)
        }
        let engine = DepthPro2Engine(modelsDirectory: directory, session: session)
        let first = Task { try await engine.download(.small) }
        try await Self.wait { gate.isHolding }
        try await engine.remove(.small)
        // The cancelled download may still be winding down: the new one waits for that instead of joining it.
        let second = Task { try await engine.download(.small) }
        await #expect(throws: CancellationError.self) { try await first.value }
        gate.open()
        #expect(try await second.value == engine.packageURL(for: .small))
        #expect(Self.contents(of: directory) == Self.packageLayout)
        #expect(MockURLProtocol.requests(id).count == 5)
    }

    @Test func aPackageCoreMLRejectsIsDeletedAndDownloadedAgain() async throws {
        let directory = Self.scratchDirectory("corrupt")
        defer { try? FileManager.default.removeItem(at: directory) }
        let package = FakePackage()   // its model file is not a Core ML specification
        let (session, id) = MockURLProtocol.session { package.respond(to: $0) }
        let engine = DepthPro2Engine(modelsDirectory: directory, session: session)
        try await engine.download(.small)
        let error = await #expect(throws: DepthPro2Error.self) { try await engine.compile(.small) }
        guard case .compile(let detail) = error else {
            Issue.record("expected .compile, got \(String(describing: error))")
            return
        }
        #expect(!detail.isEmpty)
        #expect(Self.contents(of: directory).isEmpty)
        #expect(!engine.isReady(.small))
        await #expect(throws: DepthPro2Error.modelNotReady(.small)) { try await engine.compile(.small) }

        guard DepthPro2Engine.isSupported else { return }
        // With the package gone, `prepare` starts over from the download.
        let again = await #expect(throws: DepthPro2Error.self) { try await engine.prepare(.small) }
        #expect(again == error)
        #expect(MockURLProtocol.requests(id).count == 6)
        #expect(Self.contents(of: directory).isEmpty)
    }

    @Test func onDeviceDepthNeedsAppleSilicon() {
        // Depth Anything V2 (Core ML) runs only on Apple silicon with macOS 15+.
        // Intel Macs (x86_64, including Rosetta 2) use cloud BYOK depth instead.
        #if arch(x86_64)
        #expect(!DepthPro2Engine.isSupported)
        #else
        if #available(macOS 15.0, *) {
            #expect(DepthPro2Engine.isSupported)
        } else {
            #expect(!DepthPro2Engine.isSupported)
        }
        #endif
    }

    // MARK: Inference with a tiny model

    @Test(.enabled(if: DepthPro2Engine.isSupported))
    func prepareCompilesTheModelAndEstimateDepthRunsIt() async throws {
        let directory = Self.scratchDirectory("tiny")
        defer { try? FileManager.default.removeItem(at: directory) }
        // frame [1, 3, 32, 64] Float32 → inverse_depth [1, 32, 64]: not 896 × 512, no named function, no state.
        let package = FakePackage(model: Self.tinyModel())
        let (session, id) = MockURLProtocol.session { package.respond(to: $0) }
        let engine = DepthPro2Engine(modelsDirectory: directory, session: session)
        let reports = OSAllocatedUnfairLock(initialState: [(fraction: Double, status: String)]())
        let compiled = try await engine.prepare(.small) { fraction, status in
            reports.withLock { $0.append((fraction, status)) }
        }
        #expect(compiled == engine.compiledModelURL(for: .small) && engine.isReady(.small))
        // The package is gone once it is compiled, and so is every staging folder.
        let files = Self.contents(of: directory)
        #expect(files.first == "DepthAnythingV2SmallF16P6.mlmodelc")
        #expect(files.allSatisfy { $0.hasPrefix("DepthAnythingV2SmallF16P6.mlmodelc") })
        #expect(reports.withLock { $0.map(\.fraction) }.last == 1)
        #expect(reports.withLock { $0.last?.status } == "Preparing Depth Anything V2 P6 for this Mac…")
        #expect(reports.withLock { $0.dropLast().last?.status } == "Downloading Depth Anything V2 P6 · 19 / 19 MB")
        // Ready means ready: no second download, no progress.
        let quiet = Counter()
        try await engine.prepare(.small) { _, _ in _ = quiet.increment() }
        #expect(MockURLProtocol.requests(id).count == 3 && quiet.value == 0)

        // Quadrants whose mean colour tells them apart: ⅓ top-left, ⅔ top-right, 0 bottom-left, 1 bottom-right.
        let image = Self.image(width: 48, height: 48) { x, y in
            switch (x < 24, y < 24) {
            case (true, true): (255, 0, 0, 255)
            case (false, true): (255, 255, 0, 255)
            case (true, false): (0, 0, 0, 255)
            case (false, false): (255, 255, 255, 255)
            }
        }
        let depth = try await engine.estimateDepth(of: image)
        // The square image sits in the middle 32 columns of the model's 64 × 32 frame and comes back alone.
        #expect(depth.width == 32 && depth.height == 32 && depth.isValid)
        func sample(_ x: Int, _ y: Int) -> Float { depth.inverseDepth[y * 32 + x] }
        #expect(abs(sample(8, 8) - 1.0 / 3) < 1e-4 && abs(sample(24, 8) - 2.0 / 3) < 1e-4)
        #expect(abs(sample(8, 24)) < 1e-4 && abs(sample(24, 24) - 1) < 1e-4)
        // Exactly the model's output for the letterboxed frame: the mean of its three planes.
        let layout = Self.layout(48, 48, in: 64, 32)
        let planes = try #require(DepthPro2Engine.renderInputPlanes(image, layout: layout))
        let planeSize = 64 * 32
        let mean: [Float] = (0..<planeSize).map { index in
            let red = planes[index]
            let green = planes[planeSize + index]
            let blue = planes[2 * planeSize + index]
            return (red + green + blue) / 3
        }
        let expected = DepthPro2Engine.cropDepth(mean, layout: layout)
        #expect(zip(depth.inverseDepth, expected.inverseDepth).allSatisfy { abs($0 - $1) < 1e-5 })

        let cold = try #require(await engine.lastInference)
        #expect(cold.variant == .small && cold.functionName == nil)
        #expect(cold.inputWidth == 64 && cold.inputHeight == 32 && cold.outputWidth == 32 && cold.outputHeight == 32)
        #expect(cold.modelLoadSeconds > 0 && cold.inferenceSeconds > 0)
        // The model stays loaded for the next image…
        let wide = try await engine.estimateDepth(of: Self.quadrants(width: 128, height: 64), variant: .small)
        #expect(wide.width == 64 && wide.height == 32)
        let warm = try #require(await engine.lastInference)
        #expect(warm.modelLoadSeconds == 0 && warm.outputWidth == 64 && warm.outputHeight == 32)
        // …until it is unloaded.
        await engine.unload()
        #expect(try await engine.estimateDepth(of: image) == depth)
        #expect(try #require(await engine.lastInference).modelLoadSeconds > 0)

        try await engine.remove(.small)
        #expect(!engine.isReady(.small) && Self.contents(of: directory).isEmpty)
        await #expect(throws: DepthPro2Error.modelNotReady(.small)) { try await engine.estimateDepth(of: image) }
    }

    @Test(.enabled(if: DepthPro2Engine.isSupported))
    func estimateDepthSpeaksTheModelsElementTypes() async throws {
        // Depth Pro 2 itself is Float16 in and out; an export may use Float32, and outputs may be Double.
        let combinations = [(Self.float16, Self.float16), (Self.float16, Self.double), (Self.float32, Self.double)]
        let image = Self.quadrants(width: 96, height: 48)
        var results: [DepthMap] = []
        for (inputType, outputType) in combinations {
            let directory = Self.scratchDirectory("types")
            defer { try? FileManager.default.removeItem(at: directory) }
            let package = FakePackage(model: Self.tinyModel(inputType: inputType, outputType: outputType))
            let (session, _) = MockURLProtocol.session { package.respond(to: $0) }
            let engine = DepthPro2Engine(modelsDirectory: directory, session: session)
            try await engine.prepare(.base)
            let depth = try await engine.estimateDepth(of: image, variant: .base)
            #expect(depth.width == 64 && depth.height == 32 && depth.isValid)
            // Red, green and blue each average to ⅓, white to 1.
            #expect(abs(depth.inverseDepth[8 * 64 + 16] - 1.0 / 3) < 1e-3)
            #expect(abs(depth.inverseDepth[24 * 64 + 48] - 1) < 1e-3)
            results.append(depth)
        }
        #expect(results.count == 3)
        #expect(zip(results[0].inverseDepth, results[2].inverseDepth).allSatisfy { abs($0 - $1) < 2e-3 })
    }

    @Test(.enabled(if: DepthPro2Engine.isSupported))
    func estimateDepthRefusesAModelWithOtherInputsOrOutputs() async throws {
        let image = Self.quadrants(width: 16, height: 16)
        let models = [
            Self.tinyModel(input: "image", output: "depth"),
            Self.tinyModel(output: "depth"),
            Self.tinyModel(frameShape: [3, 32, 64], axes: [0], depthShape: [32, 64]),
            Self.tinyModel(axes: [1, 2], depthShape: [1, 64]),   // a depth map that is not the size of the frame
        ]
        let found = [
            "inputs: image Float32 [1, 3, 32, 64]; outputs: depth Float32 [1, 32, 64]",
            "inputs: frame Float32 [1, 3, 32, 64]; outputs: depth Float32 [1, 32, 64]",
            "inputs: frame Float32 [3, 32, 64]; outputs: inverse_depth Float32 [32, 64]",
            "inverse_depth is 64 × 1 for a 64 × 32 frame",
        ]
        for (model, found) in zip(models, found) {
            let directory = Self.scratchDirectory("bad-model")
            defer { try? FileManager.default.removeItem(at: directory) }
            let package = FakePackage(model: model)
            let (session, _) = MockURLProtocol.session { package.respond(to: $0) }
            let engine = DepthPro2Engine(modelsDirectory: directory, session: session)
            try await engine.prepare(.small)
            await #expect(throws: DepthPro2Error.badModel(found)) { try await engine.estimateDepth(of: image) }
            #expect(await engine.lastInference == nil)
            // The files stay for the user to delete; asking again gives the same answer.
            #expect(engine.isReady(.small))
            await #expect(throws: DepthPro2Error.badModel(found)) { try await engine.estimateDepth(of: image) }
        }
    }

    @Test(.enabled(if: DepthPro2Engine.isSupported))
    func estimateDepthReadsEveryDepthShape() async throws {
        // [H, W] and [1, 1, H, W] are the same map as [1, H, W].
        let image = Self.quadrants(width: 64, height: 32)
        var results: [DepthMap] = []
        let outputs: [(axes: [UInt64], keepDimensions: Bool, shape: [UInt64])] = [
            ([1], false, [1, 32, 64]), ([0, 1], false, [32, 64]), ([1], true, [1, 1, 32, 64]),
        ]
        for output in outputs {
            let directory = Self.scratchDirectory("shapes")
            defer { try? FileManager.default.removeItem(at: directory) }
            let model = Self.tinyModel(axes: output.axes, keepDimensions: output.keepDimensions,
                                       depthShape: output.shape)
            let package = FakePackage(model: model)
            let (session, _) = MockURLProtocol.session { package.respond(to: $0) }
            let engine = DepthPro2Engine(modelsDirectory: directory, session: session)
            try await engine.prepare(.large)
            results.append(try await engine.estimateDepth(of: image, variant: .large))
        }
        #expect(results[0].width == 64 && results[0].height == 32 && results[0].isValid)
        #expect(results[1] == results[0] && results[2] == results[0])
    }

    @Test(.enabled(if: DepthPro2Engine.isSupported))
    func overlappingPreparesDownloadAndCompileOnce() async throws {
        let directory = Self.scratchDirectory("prepare-twice")
        defer { try? FileManager.default.removeItem(at: directory) }
        let package = FakePackage(model: Self.tinyModel())
        let gate = Gate()
        defer { gate.open() }
        let (session, id) = MockURLProtocol.session { request in
            if request.url?.lastPathComponent == "Manifest.json" { gate.pass() }
            return package.respond(to: request)
        }
        let engine = DepthPro2Engine(modelsDirectory: directory, session: session)
        let first = Counter(), second = Counter()
        async let one = engine.prepare(.small) { _, _ in _ = first.increment() }
        async let two = engine.prepare(.small) { _, _ in _ = second.increment() }
        try await Self.wait { first.value > 0 && second.value > 0 }
        gate.open()
        let urls = try await [one, two]
        #expect(urls == [engine.compiledModelURL(for: .small), engine.compiledModelURL(for: .small)])
        #expect(MockURLProtocol.requests(id).count == 3)
        #expect(engine.isReady(.small))
        #expect(Self.contents(of: directory).allSatisfy { $0.hasPrefix("DepthAnythingV2SmallF16P6.mlmodelc") })
    }

    @Test(.enabled(if: DepthPro2Engine.isSupported))
    func prepareCompilesADownloadedPackageWithoutDownloadingItAgain() async throws {
        let directory = Self.scratchDirectory("prepare-package")
        defer { try? FileManager.default.removeItem(at: directory) }
        let package = FakePackage(model: Self.tinyModel())
        let (session, id) = MockURLProtocol.session { package.respond(to: $0) }
        let engine = DepthPro2Engine(modelsDirectory: directory, session: session)
        try await engine.download(.base)
        let reports = OSAllocatedUnfairLock(initialState: [String]())
        let compiled = try await engine.prepare(.base) { fraction, status in
            reports.withLock { $0.append("\(fraction) \(status)") }
        }
        #expect(compiled == engine.compiledModelURL(for: .base) && engine.isReady(.base))
        #expect(MockURLProtocol.requests(id).count == 3)
        #expect(reports.withLock { $0 } == ["1.0 Preparing Depth Anything V2 FP16 for this Mac…"])
        #expect(Self.contents(of: directory).allSatisfy { $0.hasPrefix("DepthAnythingV2SmallF16.mlmodelc") })
    }

    @Test(.enabled(if: DepthPro2Engine.isSupported))
    func enginesCompilingTheSameVariantSideBySideGetWholeModels() async throws {
        // Core ML compiles every package of this name into the same temporary folder, under the same name
        // as soon as it is free again: an engine must leave that path alone once it has taken its model.
        let package = FakePackage(model: Self.tinyModel())
        let image = Self.quadrants(width: 64, height: 32)
        for _ in 0..<3 {
            let maps = try await withThrowingTaskGroup(of: DepthMap.self) { group in
                for _ in 0..<8 {
                    group.addTask {
                        let directory = Self.scratchDirectory("side-by-side")
                        defer { try? FileManager.default.removeItem(at: directory) }
                        let (session, _) = MockURLProtocol.session { package.respond(to: $0) }
                        let engine = DepthPro2Engine(modelsDirectory: directory, session: session)
                        try await engine.prepare(.large)
                        return try await engine.estimateDepth(of: image, variant: .large)
                    }
                }
                var maps: [DepthMap] = []
                for try await map in group { maps.append(map) }
                return maps
            }
            #expect(maps.count == 8 && maps.allSatisfy { $0.isValid && $0 == maps[0] })
        }
    }

    @Test(.enabled(if: DepthPro2Engine.isSupported))
    func aCancelledPrepareDiscardsTheCompile() async throws {
        let directory = Self.scratchDirectory("cancel-compiling")
        defer { try? FileManager.default.removeItem(at: directory) }
        let package = FakePackage(model: Self.tinyModel())
        let (session, id) = MockURLProtocol.session { package.respond(to: $0) }
        let engine = DepthPro2Engine(modelsDirectory: directory, session: session)
        // `prepare` announces the compile right before it starts it.
        let compiling = Counter()
        let prepare = Task {
            try await engine.prepare(.small) { _, status in
                if status.hasPrefix("Preparing") { _ = compiling.increment() }
            }
        }
        try await Self.wait { compiling.value > 0 }
        prepare.cancel()
        switch await prepare.result {
        case .success:
            // The compile was over before the cancellation arrived.
            #expect(engine.isReady(.small))
        case .failure(let error):
            // Core ML cannot stop a compile, but once the call has returned nothing is running any more
            // and nothing came of it: the package is as it was, to be compiled another time.
            #expect(error is CancellationError)
            #expect(Self.contents(of: directory) == Self.packageLayout)
            try await engine.prepare(.small)
            #expect(engine.isReady(.small) && MockURLProtocol.requests(id).count == 3)
        }
    }

    @Test(.enabled(if: DepthPro2Engine.isSupported))
    func removeWinsOverACompileInFlight() async throws {
        let directory = Self.scratchDirectory("remove-compiling")
        defer { try? FileManager.default.removeItem(at: directory) }
        let package = FakePackage(model: Self.tinyModel())
        let (session, _) = MockURLProtocol.session { package.respond(to: $0) }
        let engine = DepthPro2Engine(modelsDirectory: directory, session: session)
        // `prepare` announces the compile right before it starts it.
        let compiling = Counter()
        let prepare = Task {
            try await engine.prepare(.small) { _, status in
                if status.hasPrefix("Preparing") { _ = compiling.increment() }
            }
        }
        try await Self.wait { compiling.value > 0 }
        try await engine.remove(.small)
        // Whether the compile was about to start, running or just over: once both calls have ended, nothing is
        // left, and a `prepare` that was cut short says that it was cancelled.
        if case .failure(let error) = await prepare.result { #expect(error is CancellationError, "\(error)") }
        #expect(!engine.isReady(.small))
        #expect(Self.contents(of: directory).isEmpty)
    }

    @Test(.enabled(if: DepthPro2Engine.isSupported))
    func compileReplacesTheModelOnDiskAndTheOneInMemory() async throws {
        let directory = Self.scratchDirectory("recompile")
        defer { try? FileManager.default.removeItem(at: directory) }
        let served = OSAllocatedUnfairLock(initialState: FakePackage(model: Self.tinyModel()))
        let (session, _) = MockURLProtocol.session { request in served.withLock { $0 }.respond(to: request) }
        let engine = DepthPro2Engine(modelsDirectory: directory, session: session)
        try await engine.prepare(.small)
        let image = Self.quadrants(width: 64, height: 32)
        let first = try await engine.estimateDepth(of: image)
        #expect(first.width == 64 && first.height == 32)

        // The same variant again, now a model with a 32 × 16 frame.
        served.withLock { $0.model = Self.tinyModel(frameShape: [1, 3, 16, 32], depthShape: [1, 16, 32]) }
        try await engine.download(.small)
        #expect(try await engine.compile(.small) == engine.compiledModelURL(for: .small))
        let second = try await engine.estimateDepth(of: image)
        #expect(second.width == 32 && second.height == 16 && second.isValid)
        let report = try #require(await engine.lastInference)
        #expect(report.inputWidth == 32 && report.inputHeight == 16 && report.modelLoadSeconds > 0)
        #expect(Self.contents(of: directory).allSatisfy { $0.hasPrefix("DepthAnythingV2SmallF16P6.mlmodelc") })
    }

    #if arch(arm64)
    @Test func readFrameAcceptsTheDepthShapesAndElementTypes() throws {
        let expected = (0..<12).map { Float($0) * 0.25 }
        for (shape, type) in [([1, 3, 4], .float16), ([3, 4], .float32), ([1, 1, 3, 4], .double), ([1, 3, 4], .float32)]
            as [([NSNumber], MLMultiArrayDataType)] {
            let array = try MLMultiArray(shape: shape, dataType: type)
            for index in 0..<12 { array[index] = NSNumber(value: Double(index) * 0.25) }
            let frame = try DepthPro2Engine.readFrame(array)
            #expect(frame.width == 4 && frame.height == 3 && frame.values == expected, "\(shape)")
        }
        // A batch of two, a plain vector and integers are not a depth map.
        for (shape, type, found) in [([2, 3, 4], .float32, "inverse_depth is Float32 [2, 3, 4]"),
                                     ([12], .float32, "inverse_depth is Float32 [12]"),
                                     ([1, 3, 4], .int32, "inverse_depth is Int32 [1, 3, 4]")]
            as [([NSNumber], MLMultiArrayDataType, String)] {
            let array = try MLMultiArray(shape: shape, dataType: type)
            #expect(throws: DepthPro2Error.badModel(found)) { try DepthPro2Engine.readFrame(array) }
        }
    }

    @Test func multiArraysAreReadAndWrittenThroughTheirStrides() throws {
        guard #available(macOS 15.0, *) else { return }
        // Rows padded from 4 to 7 cells and cells two apart, as an output backed by a pixel buffer can be.
        let depth = MLMultiArray(shape: [1, 3, 4], dataType: .float16, strides: [42, 14, 2])
        depth.withUnsafeMutableBytes { raw, _ in
            raw.withMemoryRebound(to: Float16.self) { cells in
                for index in cells.indices { cells[index] = -1 }
            }
        }
        for y in 0..<3 {
            for x in 0..<4 { depth[[0, y, x] as [NSNumber]] = NSNumber(value: Double(y) + Double(x) / 8) }
        }
        let frame = try DepthPro2Engine.readFrame(depth)
        #expect(frame.width == 4 && frame.height == 3)
        #expect(frame.values == [0, 0.125, 0.25, 0.375, 1, 1.125, 1.25, 1.375, 2, 2.125, 2.25, 2.375])

        // Planar RGB lands at [0, channel, y, x], in the array's own element type.
        let planes = (0..<(3 * 2 * 4)).map { Float($0) / 32 }
        let contiguous = try MLMultiArray(shape: [1, 3, 2, 4], dataType: .float32)
        let padded = MLMultiArray(shape: [1, 3, 2, 4], dataType: .float16, strides: [60, 20, 10, 2])
        for input in [contiguous, padded] {
            #expect(DepthPro2Engine.store(planes, in: input, width: 4, height: 2))
            var stored: [Float] = []
            for channel in 0..<3 {
                for y in 0..<2 {
                    for x in 0..<4 { stored.append(input[[0, channel, y, x] as [NSNumber]].floatValue) }
                }
            }
            #expect(stored == planes)
        }
        // A frame that is not the array's shape is refused instead of written out of bounds.
        #expect(!DepthPro2Engine.store(planes, in: contiguous, width: 2, height: 4))
        #expect(!DepthPro2Engine.store(Array(planes.dropLast()), in: contiguous, width: 4, height: 2))
        let integers = try MLMultiArray(shape: [1, 3, 2, 4], dataType: .int32)
        #expect(!DepthPro2Engine.store(planes, in: integers, width: 4, height: 2))
    }
    #endif

    // MARK: Real model (manual)

    /// Mac mini only, run by hand with `HOLODISC_DEPTHPRO2_SMOKE=1` (and `HOLODISC_SUPPORT_DIR` pointing at
    /// a throw-away folder): downloads the real 51 MB S package from Hugging Face through the engine,
    /// compiles it and runs it twice. The compiled model stays in place afterwards.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOLODISC_DEPTHPRO2_SMOKE"] == "1"))
    func realDepthPro2SmallDownloadsCompilesAndEstimatesDepth() async throws {
        let engine = DepthPro2Engine()
        try await engine.remove(.small)
        #expect(!engine.isReady(.small))

        let reports = OSAllocatedUnfairLock(initialState: [(fraction: Double, status: String)]())
        var started = ContinuousClock.now
        let package = try await engine.download(.small) { fraction, status in
            reports.withLock { $0.append((fraction, status)) }
        }
        let downloadSeconds = (ContinuousClock.now - started) / .seconds(1)
        let downloaded = DepthPro2Variant.small.remoteFiles.reduce(0) { sum, file in
            sum + ((try? package.appending(path: file.path).resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        #expect(Int64(downloaded) == DepthPro2Variant.small.expectedBytes)
        // The start, one value per finished file, and live values at least once a second in between.
        let reported = reports.withLock { $0.map(\.fraction) }
        #expect(reported.first == 0 && reported.last == 1)
        #expect(reported.count >= 4 + Int(downloadSeconds), "\(reported.count) reports in \(downloadSeconds) s")
        #expect(zip(reported, reported.dropFirst()).allSatisfy { $0 < $1 })
        #expect(reports.withLock { $0.last?.status } == "Downloading Depth Anything V2 P6 · 19 / 19 MB")

        started = .now
        let compiled = try await engine.compile(.small)
        let compileSeconds = (ContinuousClock.now - started) / .seconds(1)
        #expect(compiled == engine.compiledModelURL(for: .small) && engine.isReady(.small))
        #expect(!FileManager.default.fileExists(atPath: package.path))

        // A lit sphere on grey: its centre is the nearest point of the picture.
        let sphere = Self.image(width: 512, height: 512) { x, y in
            let dx = (Double(x) - 256) / 200, dy = (Double(y) - 256) / 200
            let inside = dx * dx + dy * dy < 1
            let normal = inside ? (1 - dx * dx - dy * dy).squareRoot() : 0
            let light = inside ? min(1, max(0, 0.15 + 0.85 * (0.5 * normal - 0.35 * dx - 0.5 * dy))) : 0.5
            return (UInt8(light * 255), UInt8(light * 0.9 * 255), UInt8(light * 0.8 * 255), 255)
        }
        let cold = try await engine.estimateDepth(of: sphere, variant: .small)
        let coldReport = try #require(await engine.lastInference)
        let warm = try await engine.estimateDepth(of: sphere, variant: .small)
        let warmReport = try #require(await engine.lastInference)

        for depth in [cold, warm] {
            #expect(depth.width == 512 && depth.height == 512 && depth.isValid)
            #expect(depth.inverseDepth.allSatisfy { $0.isFinite })
            let range = try #require(depth.finiteRange)
            #expect(range.max > range.min && range.min > 0)
            let centre = depth.inverseDepth[256 * 512 + 256]
            for (x, y) in [(8, 8), (503, 8), (8, 503), (503, 503)] {
                #expect(centre > depth.inverseDepth[y * 512 + x], "centre \(centre) vs corner (\(x), \(y))")
            }
        }
        #expect(coldReport.functionName == DepthPro2Engine.preferredFunctionName)
        #expect(coldReport.inputWidth == 896 && coldReport.inputHeight == 512)
        #expect(coldReport.outputWidth == 512 && coldReport.outputHeight == 512)
        #expect(coldReport.modelLoadSeconds > 0 && warmReport.modelLoadSeconds == 0)

        let range = try #require(warm.finiteRange)
        print(String(format: "DEPTHPRO2_SMOKE download=%.2fs (%.1f MB, %ld progress reports) compile=%.2fs load=%.2fs "
                        + "cold=%.0fms warm=%.0fms function=%@ input=%ldx%ld output=%ldx%ld inverseDepth=%.4f…%.4f",
                     downloadSeconds, Double(downloaded) / 1_000_000, reported.count, compileSeconds,
                     coldReport.modelLoadSeconds, coldReport.inferenceSeconds * 1000,
                     warmReport.inferenceSeconds * 1000, coldReport.functionName ?? "default",
                     coldReport.inputWidth, coldReport.inputHeight, warm.width, warm.height, range.min, range.max))
    }

    // MARK: Fixtures

    /// Ways a download can go wrong without an HTTP error.
    enum Damage: String, CaseIterable, Sendable {
        case manifestIsNotJSON, manifestIsNotAnObject, modelIsEmpty, weightsAreTruncated, offline

        /// What the error detail must mention.
        var detail: String {
            switch self {
            case .manifestIsNotJSON, .manifestIsNotAnObject: "Manifest.json arrived damaged"
            case .modelIsEmpty: "model.mlmodel arrived empty"
            case .weightsAreTruncated: "weight.bin arrived incomplete (3000 of 3500 bytes)"
            case .offline: "The Internet connection appears to be offline."
            }
        }

        /// Requests made before the download gives up.
        var requests: Int { self == .modelIsEmpty ? 2 : 3 }
    }

    /// Holds a mock response back until the test opens the gate, which then stays open. The mock
    /// serves every session on one thread, so a test keeps its gate shut for milliseconds only.
    final class Gate: Sendable {
        private let semaphore = DispatchSemaphore(value: 0)
        private let held = OSAllocatedUnfairLock(initialState: 0)

        /// A response is being held back right now.
        var isHolding: Bool { held.withLock { $0 > 0 } }

        /// Called by the mock server: returns once the gate is open (ten seconds at the latest).
        func pass() {
            held.withLock { $0 += 1 }
            _ = semaphore.wait(timeout: .now() + 10)
            semaphore.signal()
            held.withLock { $0 -= 1 }
        }

        func open() {
            semaphore.signal()
        }
    }

    /// Stand-ins for the three files Hugging Face serves.
    struct FakePackage: Sendable {
        var manifest = Data(DepthPro2EngineTests.manifest.utf8)
        var model = Data("not a Core ML specification".utf8)
        var weights = Data((0..<3000).map { UInt8(truncatingIfNeeded: $0 &* 31) })

        /// The mock server's answer: the file with its `Content-Length`, or 404.
        func respond(to request: URLRequest) -> (Int, Data, [String: String]) {
            let body: Data
            switch request.url?.lastPathComponent {
            case "Manifest.json": body = manifest
            case "model.mlmodel": body = model
            case "weight.bin": body = weights
            default: return (404, Data(), [:])
            }
            return (200, body, ["Content-Length": "\(body.count)"])
        }
    }

    /// The manifest Core ML writes into every `.mlpackage`.
    static let manifest = """
        {
            "fileFormatVersion": "1.0.0",
            "itemInfoEntries": {
                "90121726-D2FC-413A-913D-DA6798794FFA": {
                    "author": "com.apple.CoreML",
                    "description": "CoreML Model Weights",
                    "name": "weights",
                    "path": "com.apple.CoreML/weights"
                },
                "98E23084-0B5E-400B-8443-EE184D723F87": {
                    "author": "com.apple.CoreML",
                    "description": "CoreML Model Specification",
                    "name": "model.mlmodel",
                    "path": "com.apple.CoreML/model.mlmodel"
                }
            },
            "rootModelIdentifier": "98E23084-0B5E-400B-8443-EE184D723F87"
        }
        """

    /// What a downloaded P6 package looks like on disk.
    static let packageLayout = [
        "DepthAnythingV2SmallF16P6.mlpackage",
        "DepthAnythingV2SmallF16P6.mlpackage/Data",
        "DepthAnythingV2SmallF16P6.mlpackage/Data/com.apple.CoreML",
        "DepthAnythingV2SmallF16P6.mlpackage/Data/com.apple.CoreML/model.mlmodel",
        "DepthAnythingV2SmallF16P6.mlpackage/Data/com.apple.CoreML/weights",
        "DepthAnythingV2SmallF16P6.mlpackage/Data/com.apple.CoreML/weights/weight.bin",
        "DepthAnythingV2SmallF16P6.mlpackage/Manifest.json",
    ]

    // `ArrayFeatureType.ArrayDataType` values of the Core ML model format.
    static let float16: UInt64 = 65_552, float32: UInt64 = 65_568, double: UInt64 = 65_600

    /// A Core ML model specification with a single neural-network layer, `reduceMean`: by default
    /// `inverse_depth` `[1, 32, 64]` is the mean of the three colour planes of `frame` `[1, 3, 32, 64]`.
    /// It compiles and runs in milliseconds and, unlike Depth Pro 2, has no named function and no state.
    static func tinyModel(input: String = "frame", output: String = "inverse_depth", inputType: UInt64 = float32,
                          outputType: UInt64 = float32, frameShape: [UInt64] = [1, 3, 32, 64], axes: [UInt64] = [1],
                          keepDimensions: Bool = false, depthShape: [UInt64] = [1, 32, 64]) -> Data {
        // Protocol-buffer wire format: a varint key (field number, wire type), then a varint or a
        // length-prefixed payload.
        func varint(_ value: UInt64) -> [UInt8] {
            var rest = value, bytes: [UInt8] = []
            repeat {
                bytes.append(UInt8(rest & 0x7F) | (rest > 0x7F ? 0x80 : 0))
                rest >>= 7
            } while rest != 0
            return bytes
        }
        func number(_ field: UInt64, _ value: UInt64) -> [UInt8] { varint(field << 3) + varint(value) }
        func message(_ field: UInt64, _ payload: [UInt8]) -> [UInt8] {
            varint(field << 3 | 2) + varint(UInt64(payload.count)) + payload
        }
        // FeatureDescription { name = 1, type = 3 { multiArrayType = 5 { shape = 1, dataType = 2 } } }
        func feature(_ name: String, _ shape: [UInt64], _ type: UInt64) -> [UInt8] {
            message(1, Array(name.utf8)) + message(3, message(5, message(1, shape.flatMap(varint)) + number(2, type)))
        }
        // NeuralNetworkLayer { name = 1, input = 2, output = 3, reduceMean = 1280 { axes = 1, keepDims = 2 } }
        let layer = message(1, Array("mean".utf8)) + message(2, Array(input.utf8)) + message(3, Array(output.utf8))
            + message(1280, message(1, axes.flatMap(varint)) + number(2, keepDimensions ? 1 : 0))
        // Model { specificationVersion = 1, description = 2 { input = 1, output = 10 },
        //         neuralNetwork = 500 { layers = 1, arrayInputShapeMapping = 5 (exact) } }
        let inputs = message(1, feature(input, frameShape, inputType))
        let outputs = message(10, feature(output, depthShape, outputType))
        return Data(number(1, 7) + message(2, inputs + outputs) + message(500, message(1, layer) + number(5, 1)))
    }

    static func scratchDirectory(_ topic: String) -> URL {
        FileManager.default.temporaryDirectory.appending(path: "holodisc-depthpro2-\(topic)-\(UUID().uuidString)")
    }

    /// Everything below `directory`, hidden entries included, as sorted relative paths.
    static func contents(of directory: URL) -> [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    /// Wait for something another task does; fails the test instead of hanging when it never happens.
    static func wait(_ condition: @Sendable () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while !condition() {
            try #require(ContinuousClock.now < deadline, "condition not reached in time")
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    /// An sRGB image from straight-alpha RGBA bytes. Row 0 of the buffer is the top row by definition,
    /// so the orientation checks do not lean on any drawing convention.
    static func image(width: Int, height: Int, pixel: (_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8, UInt8)) -> CGImage {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (red, green, blue, alpha) = pixel(x, y)
                bytes += [red, green, blue, alpha]
            }
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false,
                       intent: .defaultIntent)!
    }

    /// Red top-left, green top-right, blue bottom-left, white bottom-right.
    static func quadrants(width: Int, height: Int) -> CGImage {
        image(width: width, height: height) { x, y in
            switch (x < width / 2, y < height / 2) {
            case (true, true): (255, 0, 0, 255)
            case (false, true): (0, 255, 0, 255)
            case (true, false): (0, 0, 255, 255)
            case (false, false): (255, 255, 255, 255)
            }
        }
    }

    /// `prepareLetterboxLayout` for a source in a frame (896 × 512 unless given).
    static func layout(_ sourceWidth: Int, _ sourceHeight: Int, in targetWidth: Int = 896,
                       _ targetHeight: Int = 512) -> LetterboxLayout {
        DepthPro2Engine.prepareLetterboxLayout(sourceWidth: sourceWidth, sourceHeight: sourceHeight,
                                               targetWidth: targetWidth, targetHeight: targetHeight)
    }

    /// The crop rectangle as x, y, width, height.
    static func crop(_ layout: LetterboxLayout) -> [Int] {
        [layout.cropX, layout.cropY, layout.cropWidth, layout.cropHeight]
    }

    /// The red, green and blue samples of one pixel of a planar frame.
    static func rgb(_ planes: [Float], _ layout: LetterboxLayout, x: Int, y: Int) -> [Float] {
        let plane = layout.targetWidth * layout.targetHeight, index = y * layout.targetWidth + x
        return [planes[index], planes[plane + index], planes[2 * plane + index]]
    }

    /// The frame as it must look when everything outside the crop rectangle repeats the nearest pixel of it.
    static func edgeExtended(_ planes: [Float], _ layout: LetterboxLayout) -> [Float] {
        let width = layout.targetWidth, height = layout.targetHeight
        let columns = (0..<width).map { min(max($0, layout.cropX), layout.cropX + layout.cropWidth - 1) }
        var extended = planes
        for channel in 0..<3 {
            for y in 0..<height {
                let row = channel * width * height + y * width
                let nearest = min(max(y, layout.cropY), layout.cropY + layout.cropHeight - 1)
                let source = channel * width * height + nearest * width
                for x in 0..<width { extended[row + x] = planes[source + columns[x]] }
            }
        }
        return extended
    }
}
