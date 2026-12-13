import Foundation
import simd

/// Indexed triangle mesh. Model/design meshes are normalised into the
/// [-1, 1] cube; text and placed meshes use millimetres.
///
/// Disc frame: the disc lies in the XY plane centred at the origin, +Z points
/// up out of the label side toward the viewer. Local layer frame before
/// placement: +X reads left → right, +Y is "up" (radially outward on the
/// disc), +Z is extrusion height.
public struct TriangleMesh: Sendable, Hashable {
    public var positions: [SIMD3<Float>]
    public var normals: [SIMD3<Float>]
    public var indices: [UInt32]

    public init(positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], indices: [UInt32] = []) {
        self.positions = positions
        self.indices = indices
        self.normals = normals.count == positions.count ? normals : []
        if self.normals.isEmpty && !positions.isEmpty { recalculateNormals() }
    }

    public static let empty = TriangleMesh()

    public var triangleCount: Int { indices.count / 3 }
    public var isEmpty: Bool { indices.isEmpty }

    /// Fast deterministic 64-bit FNV-1a digest over all positions and indices in 64-bit
    /// chunks so any interior vertex or index edit invalidates `PlacedMeshCache` cleanly.
    var contentDigest: UInt64 {
        var h: UInt64 = 14_695_981_039_346_656_037
        @inline(__always) func mix(_ v: UInt64) {
            h ^= v
            h &*= 1_099_511_628_211
        }
        mix(UInt64(bitPattern: Int64(positions.count)))
        mix(UInt64(bitPattern: Int64(indices.count)))
        mix(UInt64(bitPattern: Int64(normals.count)))
        positions.withUnsafeBufferPointer { buf in
            for i in 0..<buf.count {
                let p = buf[i]
                mix(UInt64(p.x.bitPattern) ^ (UInt64(p.y.bitPattern) << 32))
                mix(UInt64(p.z.bitPattern))
            }
        }
        indices.withUnsafeBytes { raw in
            let words = raw.count / 8
            if let base = raw.baseAddress {
                for w in 0..<words {
                    mix(base.loadUnaligned(fromByteOffset: w * 8, as: UInt64.self))
                }
                if raw.count % 8 >= 4 {
                    mix(UInt64(base.loadUnaligned(fromByteOffset: words * 8, as: UInt32.self)))
                }
            }
        }
        return h
    }

    public var bounds: (min: SIMD3<Float>, max: SIMD3<Float>) {
        guard var lo = positions.first else { return (.zero, .zero) }
        var hi = lo
        for p in positions {
            lo = simd_min(lo, p)
            hi = simd_max(hi, p)
        }
        return (lo, hi)
    }

    /// Area-weighted smooth vertex normals.
    public mutating func recalculateNormals() {
        var acc = [SIMD3<Float>](repeating: .zero, count: positions.count)
        var t = 0
        while t + 2 < indices.count {
            let a = Int(indices[t]), b = Int(indices[t + 1]), c = Int(indices[t + 2])
            let n = simd_cross(positions[b] - positions[a], positions[c] - positions[a])
            acc[a] += n
            acc[b] += n
            acc[c] += n
            t += 3
        }
        normals = acc.map { n in
            let l = simd_length(n)
            return l > 1e-12 ? n / l : SIMD3(0, 0, 1)
        }
    }

    /// Centre on the bounding box and scale uniformly so the largest extent
    /// spans [-1, 1].
    public func normalized() -> TriangleMesh {
        guard !positions.isEmpty else { return self }
        let (lo, hi) = bounds
        let center = (lo + hi) * 0.5
        let extent = hi - lo
        let half = max(extent.x, extent.y, extent.z) * 0.5
        let s: Float = half > 1e-12 ? 1 / half : 1
        var out = self
        out.positions = positions.map { ($0 - center) * s }
        return out
    }

    public func transformed(_ matrix: simd_float4x4) -> TriangleMesh {
        var out = self
        out.positions = positions.map { p in
            let v = matrix * SIMD4(p, 1)
            return SIMD3(v.x, v.y, v.z) / (v.w == 0 ? 1 : v.w)
        }
        // Mirroring transforms flip the winding.
        let det = simd_determinant(matrix)
        if det < 0 {
            var t = 0
            while t + 2 < out.indices.count {
                out.indices.swapAt(t + 1, t + 2)
                t += 3
            }
        }
        if normals.count == positions.count {
            // Preserve custom/baked camera-space normals (e.g. from Nano Banana 3 normal maps) by
            // rotating them with the orthogonalized upper-3x3 basis of `matrix` instead of overwriting
            // them with noisy flat height-field cross products.
            let c0 = SIMD3(matrix.columns.0.x, matrix.columns.0.y, matrix.columns.0.z)
            let c1 = SIMD3(matrix.columns.1.x, matrix.columns.1.y, matrix.columns.1.z)
            let c2 = SIMD3(matrix.columns.2.x, matrix.columns.2.y, matrix.columns.2.z)
            let l0 = simd_length(c0), l1 = simd_length(c1), l2 = simd_length(c2)
            if l0 > 1e-8 && l1 > 1e-8 && l2 > 1e-8 {
                let u0 = c0 / l0, u1 = c1 / l1, u2 = c2 / l2
                // Normalized basis columns already carry the reflection sign for negative-determinant
                // transforms (orthogonal reflection Q satisfies Q^{-T} = Q, never -Q).
                out.normals = normals.map { n in
                    let r = u0 * n.x + u1 * n.y + u2 * n.z
                    let l = simd_length(r)
                    return l > 1e-8 ? r / l : SIMD3(0, 0, 1)
                }
            } else {
                out.recalculateNormals()
            }
        } else {
            out.recalculateNormals()
        }
        return out
    }

    /// Scale, rotate about +Z and translate.
    public func affine(scale: SIMD3<Float> = SIMD3(repeating: 1), rotationZDeg: Float = 0,
                       translation: SIMD3<Float> = .zero) -> TriangleMesh {
        transformed(simd_float4x4.translation(translation) * simd_float4x4.rotationZ(rotationZDeg * .pi / 180)
            * simd_float4x4.scale(scale))
    }

    /// Mirror across the local YZ plane (x → -x), swapping each triangle's
    /// winding so outward normals and watertightness are preserved.
    public func mirroredX() -> TriangleMesh {
        var out = self
        out.positions = positions.map { SIMD3(-$0.x, $0.y, $0.z) }
        var t = 0
        while t + 2 < out.indices.count {
            out.indices.swapAt(t + 1, t + 2)
            t += 3
        }
        if normals.count == positions.count {
            out.normals = normals.map { SIMD3(-$0.x, $0.y, $0.z) }
        } else {
            out.recalculateNormals()
        }
        return out
    }

    /// Rotates a normalized mesh by Euler angles (Yaw / Pitch / Roll), discards triangles whose
    /// centroid lies outside `crop`, compacts vertices, and re-normalizes into `[-1, 1]^3`.
    /// Intrinsic Z (roll) * X (pitch) * Y (yaw) 3x3 rotation matching `MultiviewProjector` layer orientation.
    public static func eulerRotationMatrix(yawDeg: Double, pitchDeg: Double, rollDeg: Double) -> simd_float3x3 {
        let yr = Float(yawDeg * .pi / 180.0)
        let pr = Float(pitchDeg * .pi / 180.0)
        let rr = Float(rollDeg * .pi / 180.0)
        let cy = cos(yr), sy = sin(yr)
        let cp = cos(pr), sp = sin(pr)
        let cr = cos(rr), sr = sin(rr)

        let rotY = simd_float3x3(columns: (
            SIMD3(cy, 0, -sy),
            SIMD3(0, 1, 0),
            SIMD3(sy, 0, cy)
        ))
        let rotX = simd_float3x3(columns: (
            SIMD3(1, 0, 0),
            SIMD3(0, cp, sp),
            SIMD3(0, -sp, cp)
        ))
        let rotZ = simd_float3x3(columns: (
            SIMD3(cr, sr, 0),
            SIMD3(-sr, cr, 0),
            SIMD3(0, 0, 1)
        ))
        return rotZ * rotX * rotY
    }

    /// 4x4 homogeneous version of `eulerRotationMatrix(yawDeg:pitchDeg:rollDeg:)`.
    public static func eulerRotation4x4(yawDeg: Double, pitchDeg: Double, rollDeg: Double) -> simd_float4x4 {
        simd_float4x4.rotationZ(Float(rollDeg * .pi / 180))
            * simd_float4x4.rotationX(Float(pitchDeg * .pi / 180))
            * simd_float4x4.rotationY(Float(yawDeg * .pi / 180))
    }

    public func cropped(
        yawDeg: Double = 0,
        pitchDeg: Double = 0,
        rollDeg: Double = 0,
        crop: SplatCropBox,
        masks: [SplatPrepMaskOp] = []
    ) -> TriangleMesh {
        guard !positions.isEmpty, !indices.isEmpty else { return self }
        let base = normalized()
        let hasRot = abs(yawDeg) > 1e-4 || abs(pitchDeg) > 1e-4 || abs(rollDeg) > 1e-4
        let rot = hasRot
            ? TriangleMesh.eulerRotationMatrix(yawDeg: yawDeg, pitchDeg: pitchDeg, rollDeg: rollDeg)
            : matrix_identity_float3x3
        let rotPos = hasRot ? base.positions.map { rot * $0 } : base.positions
        let hasNorms = base.normals.count == base.positions.count
        let rotNorms = hasNorms ? (hasRot ? base.normals.map { simd_normalize(rot * $0) } : base.normals) : []

        let compiledMasks = SplatPrepMaskOp.compile(masks)
        if crop.isFull && compiledMasks.isEmpty {
            return TriangleMesh(positions: rotPos, normals: rotNorms, indices: base.indices).normalized()
        }

        var remap = [Int32](repeating: -1, count: rotPos.count)
        var newPos: [SIMD3<Float>] = []
        var newNorms: [SIMD3<Float>] = []
        var newIdx: [UInt32] = []
        newPos.reserveCapacity(rotPos.count)
        if hasNorms { newNorms.reserveCapacity(rotPos.count) }
        newIdx.reserveCapacity(base.indices.count)

        func emitVertex(_ oldIdx: Int) -> UInt32 {
            let mapped = remap[oldIdx]
            if mapped >= 0 { return UInt32(mapped) }
            let next = Int32(newPos.count)
            remap[oldIdx] = next
            newPos.append(rotPos[oldIdx])
            if hasNorms { newNorms.append(rotNorms[oldIdx]) }
            return UInt32(next)
        }

        var t = 0
        while t + 2 < base.indices.count {
            let ia = Int(base.indices[t]), ib = Int(base.indices[t + 1]), ic = Int(base.indices[t + 2])
            let centroid = (rotPos[ia] + rotPos[ib] + rotPos[ic]) * (1.0 / 3.0)
            if crop.contains(centroid) && SplatPrepMaskOp.keeps(centroid, compiled: compiledMasks) {
                newIdx.append(emitVertex(ia))
                newIdx.append(emitVertex(ib))
                newIdx.append(emitVertex(ic))
            }
            t += 3
        }
        guard !newIdx.isEmpty else { return .empty }
        return TriangleMesh(positions: newPos, normals: newNorms, indices: newIdx).normalized()
    }

    public mutating func append(_ other: TriangleMesh) {
        guard !other.positions.isEmpty else { return }
        let base = UInt32(positions.count)
        positions.append(contentsOf: other.positions)
        if other.normals.count == other.positions.count {
            normals.append(contentsOf: other.normals)
        } else {
            normals.append(contentsOf: repeatElement(SIMD3<Float>(0, 0, 1), count: other.positions.count))
        }
        indices.reserveCapacity(indices.count + other.indices.count)
        for idx in other.indices {
            indices.append(idx &+ base)
        }
    }

    public static func merged(_ meshes: [TriangleMesh]) -> TriangleMesh {
        var totalPos = 0
        var totalIdx = 0
        for m in meshes {
            totalPos += m.positions.count
            totalIdx += m.indices.count
        }
        guard totalPos > 0 else { return .empty }
        var out = TriangleMesh()
        out.positions.reserveCapacity(totalPos)
        out.normals.reserveCapacity(totalPos)
        out.indices.reserveCapacity(totalIdx)
        for m in meshes where !m.positions.isEmpty {
            let base = UInt32(out.positions.count)
            out.positions.append(contentsOf: m.positions)
            if m.normals.count == m.positions.count {
                out.normals.append(contentsOf: m.normals)
            } else {
                out.normals.append(contentsOf: repeatElement(SIMD3<Float>(0, 0, 1), count: m.positions.count))
            }
            for idx in m.indices {
                out.indices.append(idx &+ base)
            }
        }
        return out
    }

    /// Expands one or more pre-bent canonical templates (placed at `angleDeg == 0`) into
    /// rigidly Z-rotated copies in a single pre-allocated buffer pass — avoiding per-copy
    /// Euler transforms, trig arc bending, normal recalculation, and array reallocations.
    public static func instancedAboutZ(
        templates: [TriangleMesh],
        instances: [(templateIndex: Int, angleDeg: Double)]
    ) -> TriangleMesh {
        var totalPos = 0
        var totalIdx = 0
        for inst in instances {
            let m = templates[inst.templateIndex]
            totalPos += m.positions.count
            totalIdx += m.indices.count
        }
        guard totalPos > 0 else { return .empty }

        let positions = [SIMD3<Float>](unsafeUninitializedCapacity: totalPos) { buf, count in
            var write = 0
            for inst in instances {
                let src = templates[inst.templateIndex].positions
                let n = src.count
                guard n > 0 else { continue }
                let rad = inst.angleDeg * (.pi / 180.0)
                let c = Float(cos(rad))
                let s = Float(sin(rad))
                if abs(s) < 1e-7 && c > 0 {
                    src.withUnsafeBufferPointer { sp in
                        for i in 0..<n { buf[write + i] = sp[i] }
                    }
                } else {
                    src.withUnsafeBufferPointer { sp in
                        for i in 0..<n {
                            let p = sp[i]
                            buf[write + i] = SIMD3(p.x * c - p.y * s, p.x * s + p.y * c, p.z)
                        }
                    }
                }
                write += n
            }
            count = write
        }

        let normals = [SIMD3<Float>](unsafeUninitializedCapacity: totalPos) { buf, count in
            var write = 0
            for inst in instances {
                let tmpl = templates[inst.templateIndex]
                let n = tmpl.positions.count
                guard n > 0 else { continue }
                let hasNormals = tmpl.normals.count == n
                let rad = inst.angleDeg * (.pi / 180.0)
                let c = Float(cos(rad))
                let s = Float(sin(rad))
                if !hasNormals {
                    for i in 0..<n { buf[write + i] = SIMD3(0, 0, 1) }
                } else if abs(s) < 1e-7 && c > 0 {
                    tmpl.normals.withUnsafeBufferPointer { sp in
                        for i in 0..<n { buf[write + i] = sp[i] }
                    }
                } else {
                    tmpl.normals.withUnsafeBufferPointer { sp in
                        for i in 0..<n {
                            let v = sp[i]
                            buf[write + i] = SIMD3(v.x * c - v.y * s, v.x * s + v.y * c, v.z)
                        }
                    }
                }
                write += n
            }
            count = write
        }

        let indices = [UInt32](unsafeUninitializedCapacity: totalIdx) { buf, count in
            var write = 0
            var base: UInt32 = 0
            for inst in instances {
                let tmpl = templates[inst.templateIndex]
                let m = tmpl.indices.count
                if m > 0 {
                    tmpl.indices.withUnsafeBufferPointer { sp in
                        for i in 0..<m { buf[write + i] = sp[i] &+ base }
                    }
                    write += m
                }
                base &+= UInt32(tmpl.positions.count)
            }
            count = write
        }

        // Keep positions mutable only if needed; silence unused var lint cleanly.
        _ = positions.count
        return TriangleMesh(positions: positions, normals: normals, indices: indices)
    }

    /// Every undirected edge is shared by exactly two triangles.
    public var isWatertight: Bool {
        var edges: [UInt64: Int] = [:]
        var t = 0
        while t + 2 < indices.count {
            for k in 0..<3 {
                let a = indices[t + k], b = indices[t + (k + 1) % 3]
                let key = a < b ? UInt64(a) << 32 | UInt64(b) : UInt64(b) << 32 | UInt64(a)
                edges[key, default: 0] += 1
            }
            t += 3
        }
        return !edges.isEmpty && edges.values.allSatisfy { $0 == 2 }
    }

    /// Indices are in range and no triangle is degenerate by index.
    public var hasValidIndices: Bool {
        guard indices.count % 3 == 0 else { return false }
        let n = UInt32(positions.count)
        var t = 0
        while t + 2 < indices.count {
            let a = indices[t], b = indices[t + 1], c = indices[t + 2]
            if a >= n || b >= n || c >= n || a == b || b == c || a == c { return false }
            t += 3
        }
        return true
    }

    /// Merge vertices closer than `epsilon` (STL triangle soups).
    public func welded(epsilon: Float = 1e-5) -> TriangleMesh {
        var map: [SIMD3<Int32>: UInt32] = [:]
        var positionsOut: [SIMD3<Float>] = []
        var remap = [UInt32](repeating: 0, count: positions.count)
        for (i, p) in positions.enumerated() {
            let key = SIMD3<Int32>(Int32((p.x / epsilon).rounded()), Int32((p.y / epsilon).rounded()),
                                   Int32((p.z / epsilon).rounded()))
            if let existing = map[key] {
                remap[i] = existing
            } else {
                let id = UInt32(positionsOut.count)
                map[key] = id
                positionsOut.append(p)
                remap[i] = id
            }
        }
        var indicesOut: [UInt32] = []
        indicesOut.reserveCapacity(indices.count)
        var t = 0
        while t + 2 < indices.count {
            let a = remap[Int(indices[t])], b = remap[Int(indices[t + 1])], c = remap[Int(indices[t + 2])]
            if a != b && b != c && a != c { indicesOut.append(contentsOf: [a, b, c]) }
            t += 3
        }
        return TriangleMesh(positions: positionsOut, indices: indicesOut)
    }

    /// Clip the mesh in XY to the closed annulus `r ∈ [innerRadius, outerRadius]`
    /// (typically `[BD.innerRadiusMm, BD.outerRadiusMm]` = `24…58 mm`).
    ///
    /// Triangles strictly inside the annulus are kept untouched; triangles strictly
    /// inside the center hole (`r ≤ innerRadius`) or outside `r ≥ outerRadius` are
    /// dropped. Coarse triangles straddling either circle are adaptively subdivided
    /// along their longest XY edge down to `maxBoundaryEdge` mm, then clipped with
    /// exact circle-segment intersections (`p0 + t*(p1 - p0)`) interpolating both
    /// Z relief and smooth vertex normals.
    public func clippedToAnnulus(innerRadius: Float, outerRadius: Float, maxBoundaryEdge: Float = 2.0) -> TriangleMesh {
        guard !isEmpty, outerRadius > innerRadius, innerRadius >= 0 else { return .empty }
        let srcNormals: [SIMD3<Float>]
        if normals.count == positions.count {
            srcNormals = normals
        } else {
            var copy = self
            copy.recalculateNormals()
            srcNormals = copy.normals
        }

        let rMin = Double(innerRadius)
        let rMax = Double(outerRadius)
        let rMinSq = rMin * rMin
        let rMaxSq = rMax * rMax
        let maxEdgeSq = Double(max(0.25, maxBoundaryEdge)) * Double(max(0.25, maxBoundaryEdge))

        struct ClipVertex {
            var pos: SIMD3<Float>
            var norm: SIMD3<Float>
            /// Original vertex index (`>= 0`) for untouched vertices, `-1` for newly interpolated ones.
            var origIndex: Int32
        }

        @inline(__always)
        func radiusSqXY(_ v: ClipVertex) -> Double {
            let x = Double(v.pos.x), y = Double(v.pos.y)
            return x * x + y * y
        }

        @inline(__always)
        func segDistSqToOrigin(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
            let d = b - a
            let lenSq = simd_length_squared(d)
            let t = lenSq > 1e-18 ? min(1.0, max(0.0, -simd_dot(a, d) / lenSq)) : 0.0
            let q = a + d * t
            return simd_length_squared(q)
        }

        /// Exact minimum squared distance in XY from `(0, 0)` to triangle `(a, b, c)`.
        func triMinDistSqToOrigin(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> Double {
            let d0 = a.x * b.y - a.y * b.x
            let d1 = b.x * c.y - b.y * c.x
            let d2 = c.x * a.y - c.y * a.x
            if abs(d0 + d1 + d2) > 1e-12,
               (d0 >= 0 && d1 >= 0 && d2 >= 0) || (d0 <= 0 && d1 <= 0 && d2 <= 0) {
                return 0.0
            }
            return min(segDistSqToOrigin(a, b), min(segDistSqToOrigin(b, c), segDistSqToOrigin(c, a)))
        }

        func midpoint(_ a: ClipVertex, _ b: ClipVertex) -> ClipVertex {
            let p = (a.pos + b.pos) * 0.5
            let nRaw = (a.norm + b.norm) * 0.5
            let nLen = simd_length(nRaw)
            let n = nLen > 1e-8 ? nRaw / nLen : SIMD3<Float>(0, 0, 1)
            return ClipVertex(pos: p, norm: n, origIndex: -1)
        }

        func intersectCircle(_ a: ClipVertex, _ b: ClipVertex, radius: Double, isOuter: Bool) -> ClipVertex {
            let ax = Double(a.pos.x), ay = Double(a.pos.y)
            let bx = Double(b.pos.x), by = Double(b.pos.y)
            let dx = bx - ax, dy = by - ay
            let qa = dx * dx + dy * dy
            let qb = ax * dx + ay * dy
            let qc = ax * ax + ay * ay - radius * radius
            let disc = max(0.0, qb * qb - qa * qc)
            let t: Double
            if qa > 1e-18 {
                let s = disc.squareRoot()
                let t1 = (-qb - s) / qa
                let t2 = (-qb + s) / qa
                let valid1 = t1 >= -1e-7 && t1 <= 1.0 + 1e-7
                let valid2 = t2 >= -1e-7 && t2 <= 1.0 + 1e-7
                if valid1 && !valid2 {
                    t = min(1.0, max(0.0, t1))
                } else if valid2 && !valid1 {
                    t = min(1.0, max(0.0, t2))
                } else if valid1 && valid2 {
                    t = min(1.0, max(0.0, abs(t1 - 0.5) <= abs(t2 - 0.5) ? t1 : t2))
                } else {
                    let ra = (ax * ax + ay * ay).squareRoot()
                    let rb = (bx * bx + by * by).squareRoot()
                    t = abs(ra - radius) <= abs(rb - radius) ? 0.0 : 1.0
                }
            } else {
                t = 0.5
            }
            var qx = ax + dx * t
            var qy = ay + dy * t
            let qLen = (qx * qx + qy * qy).squareRoot()
            if qLen > 1e-12 {
                // Nudge 1e-4 mm inward from the boundary circle so Float conversion never falls outside [rMin, rMax].
                let target = isOuter ? (radius - 1e-4) : (radius + 1e-4)
                let scale = target / qLen
                qx *= scale
                qy *= scale
            }
            let tf = Float(t)
            let qz = a.pos.z + tf * (b.pos.z - a.pos.z)
            let nRaw = a.norm + tf * (b.norm - a.norm)
            let nLen = simd_length(nRaw)
            let norm = nLen > 1e-8 ? nRaw / nLen : SIMD3<Float>(0, 0, 1)
            return ClipVertex(pos: SIMD3(Float(qx), Float(qy), qz), norm: norm, origIndex: -1)
        }

        func clipAgainstCircle(_ tri: (ClipVertex, ClipVertex, ClipVertex), radius: Double,
                               keepInside: Bool) -> [(ClipVertex, ClipVertex, ClipVertex)] {
            let rSq = radius * radius
            func kept(_ v: ClipVertex) -> Bool {
                let d2 = radiusSqXY(v)
                return keepInside ? (d2 <= rSq) : (d2 >= rSq)
            }
            let (v0, v1, v2) = tri
            let k0 = kept(v0), k1 = kept(v1), k2 = kept(v2)
            let count = (k0 ? 1 : 0) + (k1 ? 1 : 0) + (k2 ? 1 : 0)
            if count == 3 { return [tri] }
            if count == 0 { return [] }
            if count == 1 {
                let (a, b, c): (ClipVertex, ClipVertex, ClipVertex)
                if k0 { (a, b, c) = (v0, v1, v2) }
                else if k1 { (a, b, c) = (v1, v2, v0) }
                else { (a, b, c) = (v2, v0, v1) }
                let ab = intersectCircle(a, b, radius: radius, isOuter: keepInside)
                let ac = intersectCircle(a, c, radius: radius, isOuter: keepInside)
                return [(a, ab, ac)]
            } else {
                let (a, b, c): (ClipVertex, ClipVertex, ClipVertex)
                if !k2 { (a, b, c) = (v0, v1, v2) }
                else if !k0 { (a, b, c) = (v1, v2, v0) }
                else { (a, b, c) = (v2, v0, v1) }
                let bc = intersectCircle(b, c, radius: radius, isOuter: keepInside)
                let ca = intersectCircle(c, a, radius: radius, isOuter: keepInside)
                return [(a, b, bc), (a, bc, ca)]
            }
        }

        var outPositions: [SIMD3<Float>] = []
        var outNormals: [SIMD3<Float>] = []
        var outIndices: [UInt32] = []
        outPositions.reserveCapacity(positions.count)
        outNormals.reserveCapacity(positions.count)
        outIndices.reserveCapacity(indices.count)
        var origRemap = [Int32](repeating: -1, count: positions.count)

        @inline(__always)
        func emitVertex(_ v: ClipVertex) -> UInt32 {
            if v.origIndex >= 0 {
                let idx = Int(v.origIndex)
                if origRemap[idx] >= 0 { return UInt32(origRemap[idx]) }
                let id = UInt32(outPositions.count)
                origRemap[idx] = Int32(id)
                outPositions.append(v.pos)
                outNormals.append(v.norm)
                return id
            }
            let id = UInt32(outPositions.count)
            outPositions.append(v.pos)
            outNormals.append(v.norm)
            return id
        }

        @inline(__always)
        func emitTriangle(_ a: ClipVertex, _ b: ClipVertex, _ c: ClipVertex) {
            let areaSq = simd_length_squared(simd_cross(b.pos - a.pos, c.pos - a.pos))
            guard areaSq > 1e-12 else { return }
            let ia = emitVertex(a), ib = emitVertex(b), ic = emitVertex(c)
            guard ia != ib && ib != ic && ia != ic else { return }
            outIndices.append(ia)
            outIndices.append(ib)
            outIndices.append(ic)
        }

        var stack: [(ClipVertex, ClipVertex, ClipVertex, Int)] = []
        stack.reserveCapacity(32)

        var t = 0
        while t + 2 < indices.count {
            let i0 = Int(indices[t]), i1 = Int(indices[t + 1]), i2 = Int(indices[t + 2])
            t += 3
            let v0 = ClipVertex(pos: positions[i0], norm: srcNormals[i0], origIndex: Int32(i0))
            let v1 = ClipVertex(pos: positions[i1], norm: srcNormals[i1], origIndex: Int32(i1))
            let v2 = ClipVertex(pos: positions[i2], norm: srcNormals[i2], origIndex: Int32(i2))

            // Quick AABB reject outside the outer circle.
            let minX = min(v0.pos.x, min(v1.pos.x, v2.pos.x))
            let maxX = max(v0.pos.x, max(v1.pos.x, v2.pos.x))
            let minY = min(v0.pos.y, min(v1.pos.y, v2.pos.y))
            let maxY = max(v0.pos.y, max(v1.pos.y, v2.pos.y))
            if minX > outerRadius || maxX < -outerRadius || minY > outerRadius || maxY < -outerRadius { continue }

            // Quick convex reject inside the inner hole.
            let r0Sq = radiusSqXY(v0), r1Sq = radiusSqXY(v1), r2Sq = radiusSqXY(v2)
            let maxDistSq = max(r0Sq, max(r1Sq, r2Sq))
            if maxDistSq <= rMinSq { continue }

            stack.removeAll(keepingCapacity: true)
            stack.append((v0, v1, v2, 0))

            while let (a, b, c, depth) = stack.popLast() {
                let raSq = radiusSqXY(a), rbSq = radiusSqXY(b), rcSq = radiusSqXY(c)
                let maxSq = max(raSq, max(rbSq, rcSq))
                if maxSq <= rMinSq { continue }

                let a2 = SIMD2<Double>(Double(a.pos.x), Double(a.pos.y))
                let b2 = SIMD2<Double>(Double(b.pos.x), Double(b.pos.y))
                let c2 = SIMD2<Double>(Double(c.pos.x), Double(c.pos.y))
                let minSq = triMinDistSqToOrigin(a2, b2, c2)
                if minSq >= rMaxSq { continue }

                // Completely inside the closed annulus [rMin, rMax]: emit untouched.
                if minSq >= rMinSq && maxSq <= rMaxSq {
                    emitTriangle(a, b, c)
                    continue
                }

                // Straddles inner and/or outer boundary: adaptively subdivide coarse triangles.
                let eAB = simd_length_squared(b2 - a2)
                let eBC = simd_length_squared(c2 - b2)
                let eCA = simd_length_squared(a2 - c2)
                let longestSq = max(eAB, max(eBC, eCA))
                if longestSq > maxEdgeSq && depth < 14 {
                    if eAB >= eBC && eAB >= eCA {
                        let m = midpoint(a, b)
                        stack.append((a, m, c, depth + 1))
                        stack.append((m, b, c, depth + 1))
                    } else if eBC >= eCA {
                        let m = midpoint(b, c)
                        stack.append((a, b, m, depth + 1))
                        stack.append((a, m, c, depth + 1))
                    } else {
                        let m = midpoint(c, a)
                        stack.append((a, b, m, depth + 1))
                        stack.append((m, b, c, depth + 1))
                    }
                    continue
                }

                // Exact circle-segment clipping against outer circle then inner hole circle.
                for outerTri in clipAgainstCircle((a, b, c), radius: rMax, keepInside: true) {
                    for finalTri in clipAgainstCircle(outerTri, radius: rMin, keepInside: false) {
                        emitTriangle(finalTri.0, finalTri.1, finalTri.2)
                    }
                }
            }
        }

        return TriangleMesh(positions: outPositions, normals: outNormals, indices: outIndices)
    }
}

// MARK: - Matrices

public extension simd_float4x4 {
    static func translation(_ t: SIMD3<Float>) -> simd_float4x4 {
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4(t, 1)
        return m
    }

    static func scale(_ s: SIMD3<Float>) -> simd_float4x4 {
        simd_float4x4(diagonal: SIMD4(s, 1))
    }

    static func rotationZ(_ radians: Float) -> simd_float4x4 {
        let c = cos(radians), s = sin(radians)
        return simd_float4x4(columns: (SIMD4(c, s, 0, 0), SIMD4(-s, c, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, 0, 0, 1)))
    }

    static func rotationX(_ radians: Float) -> simd_float4x4 {
        let c = cos(radians), s = sin(radians)
        return simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, c, s, 0), SIMD4(0, -s, c, 0), SIMD4(0, 0, 0, 1)))
    }

    static func rotationY(_ radians: Float) -> simd_float4x4 {
        let c = cos(radians), s = sin(radians)
        return simd_float4x4(columns: (SIMD4(c, 0, -s, 0), SIMD4(0, 1, 0, 0), SIMD4(s, 0, c, 0), SIMD4(0, 0, 0, 1)))
    }

    static func perspective(fovyRadians: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let y = 1 / tan(fovyRadians * 0.5)
        let x = y / aspect
        let z = far / (near - far)
        return simd_float4x4(columns: (SIMD4(x, 0, 0, 0), SIMD4(0, y, 0, 0), SIMD4(0, 0, z, -1),
                                       SIMD4(0, 0, z * near, 0)))
    }

    static func lookAt(eye: SIMD3<Float>, center: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
        let f = simd_normalize(center - eye)
        let s = simd_normalize(simd_cross(f, up))
        let u = simd_cross(s, f)
        return simd_float4x4(columns: (
            SIMD4(s.x, u.x, -f.x, 0),
            SIMD4(s.y, u.y, -f.y, 0),
            SIMD4(s.z, u.z, -f.z, 0),
            SIMD4(-simd_dot(s, eye), -simd_dot(u, eye), simd_dot(f, eye), 1)
        ))
    }
}

// MARK: - Procedural starter meshes

public enum StarterModel: String, Sendable, Codable, CaseIterable, Identifiable {
    case star, crystal, torus
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .star: "Star"
        case .crystal: "Crystal"
        case .torus: "Torus"
        }
    }

    public var mesh: TriangleMesh {
        switch self {
        case .star: ProceduralMeshes.star()
        case .crystal: ProceduralMeshes.crystal()
        case .torus: ProceduralMeshes.torus()
        }
    }
}

public enum ProceduralMeshes {
    /// Five-pointed bevelled star lying in the XY plane (front apex +Z).
    public static func star(points: Int = 5, outer: Float = 1, inner: Float = 0.42, rim: Float = 0.12,
                            peak: Float = 0.34) -> TriangleMesh {
        var pos: [SIMD3<Float>] = [SIMD3(0, 0, peak), SIMD3(0, 0, -peak)]
        var idx: [UInt32] = []
        let n = points * 2
        for z in [rim, -rim] {
            for i in 0..<n {
                let a = Float.pi / 2 + Float(i) * .pi / Float(points)
                let r = i % 2 == 0 ? outer : inner
                pos.append(SIMD3(r * cos(a), r * sin(a), z))
            }
        }
        for i in 0..<n {
            let j = (i + 1) % n
            let fi = UInt32(2 + i), fj = UInt32(2 + j), bi = UInt32(2 + n + i), bj = UInt32(2 + n + j)
            idx += [0, fi, fj, 1, bj, bi, fi, bi, bj, fi, bj, fj]
        }
        return TriangleMesh(positions: pos, indices: idx).normalized()
    }

    /// Faceted gem: table apex, crown, girdle and pavilion point (Y up).
    public static func crystal(facets: Int = 8) -> TriangleMesh {
        var pos: [SIMD3<Float>] = [SIMD3(0, 0.62, 0), SIMD3(0, -1.15, 0)]
        var idx: [UInt32] = []
        for i in 0..<facets {
            let a = Float(i) / Float(facets) * 2 * .pi
            pos.append(SIMD3(0.55 * cos(a), 0.38, 0.55 * sin(a)))
        }
        for i in 0..<facets {
            let a = (Float(i) + 0.5) / Float(facets) * 2 * .pi
            pos.append(SIMD3(0.92 * cos(a), 0.05, 0.92 * sin(a)))
        }
        for i in 0..<facets {
            let j = (i + 1) % facets
            let ci = UInt32(2 + i), cj = UInt32(2 + j)
            let gi = UInt32(2 + facets + i), gPrev = UInt32(2 + facets + (i + facets - 1) % facets)
            idx += [0, cj, ci, ci, cj, gi, ci, gi, gPrev, 1, gPrev, gi]
        }
        return TriangleMesh(positions: pos, indices: idx).normalized()
    }

    /// Twisted torus with an elliptical cross-section rotating along the ring.
    public static func torus(segments: Int = 72, sides: Int = 18, major: Float = 1, minor: Float = 0.38,
                             twist: Float = 2) -> TriangleMesh {
        var pos: [SIMD3<Float>] = []
        var idx: [UInt32] = []
        for i in 0..<segments {
            let u = Float(i) / Float(segments) * 2 * .pi
            let rot = twist * u / 2
            for j in 0..<sides {
                let v = Float(j) / Float(sides) * 2 * .pi
                let ex = minor * cos(v), ey = minor * 0.55 * sin(v)
                let lx = ex * cos(rot) - ey * sin(rot)
                let ly = ex * sin(rot) + ey * cos(rot)
                let r = major + lx
                pos.append(SIMD3(r * cos(u), r * sin(u), ly))
            }
        }
        for i in 0..<segments {
            let i2 = (i + 1) % segments
            for j in 0..<sides {
                let j2 = (j + 1) % sides
                let a = UInt32(i * sides + j), b = UInt32(i2 * sides + j)
                let c = UInt32(i2 * sides + j2), d = UInt32(i * sides + j2)
                idx += [a, b, d, b, c, d]
            }
        }
        return TriangleMesh(positions: pos, indices: idx).normalized()
    }
}

// MARK: - Disc-arc placement

/// How a local layer mesh is wrapped onto the disc.
public struct DiscArcPlacement: Sendable, Hashable {
    /// Radius (mm) that local y = 0 maps onto.
    public var radiusMm: Double
    /// Polar angle (deg, CCW from +X) of the local origin.
    public var centerAngleDeg: Double
    /// 0 = flat tangent placement, 1 = fully wrapped around the circle.
    public var curveStrength: Double
    /// Bottom-arc text: reads left → right with glyphs pointing at the hub.
    public var flipForBottomArc: Bool
    /// Optional tangential stretch so the local x-extent spans this angle.
    public var arcSpanDeg: Double?

    public init(radiusMm: Double, centerAngleDeg: Double, curveStrength: Double = 1, flipForBottomArc: Bool = false,
                arcSpanDeg: Double? = nil) {
        self.radiusMm = radiusMm
        self.centerAngleDeg = centerAngleDeg
        self.curveStrength = curveStrength
        self.flipForBottomArc = flipForBottomArc
        self.arcSpanDeg = arcSpanDeg
    }
}

/// Wrap a local mesh (mm; +X tangential reading direction, +Y radial up, +Z
/// height) around the disc. With `curveStrength` 1 every vertex with local y
/// lands exactly at radius `R + y` (or `R − y` for the flipped bottom arc).
public func bendMeshOntoDiscArc(_ mesh: TriangleMesh, placement: DiscArcPlacement) -> TriangleMesh {
    let R = max(placement.radiusMm, 1e-3)
    let a0 = placement.centerAngleDeg * .pi / 180
    let s = min(1, max(0, placement.curveStrength))
    let flip = placement.flipForBottomArc
    var xScale = 1.0
    if let span = placement.arcSpanDeg, !mesh.positions.isEmpty {
        let (lo, hi) = mesh.bounds
        let width = Double(hi.x - lo.x)
        if width > 1e-6 { xScale = (span * .pi / 180 * R) / width }
    }
    // Radial and tangential unit vectors at the anchor.
    let rHat = SIMD2(cos(a0), sin(a0))
    // Reading direction: clockwise on the top arc, counter-clockwise when flipped.
    let readDir = flip ? SIMD2(-sin(a0), cos(a0)) : SIMD2(sin(a0), -cos(a0))
    let upDir = flip ? -rHat : rHat
    var out = mesh
    let count = mesh.positions.count
    let invR = 1.0 / R
    let oneMinusS = 1.0 - s
    out.positions = [SIMD3<Float>](unsafeUninitializedCapacity: count) { buf, written in
        mesh.positions.withUnsafeBufferPointer { sp in
            if s <= 1e-9 {
                for i in 0..<count {
                    let p = sp[i]
                    let x = Double(p.x) * xScale
                    let y = Double(p.y)
                    let q = rHat * R + readDir * x + upDir * y
                    buf[i] = SIMD3(Float(q.x), Float(q.y), p.z)
                }
            } else if s >= 1.0 - 1e-9 {
                for i in 0..<count {
                    let p = sp[i]
                    let x = Double(p.x) * xScale
                    let y = Double(p.y)
                    let theta = flip ? a0 + x * invR : a0 - x * invR
                    let r = flip ? R - y : R + y
                    buf[i] = SIMD3(Float(cos(theta) * r), Float(sin(theta) * r), p.z)
                }
            } else {
                for i in 0..<count {
                    let p = sp[i]
                    let x = Double(p.x) * xScale
                    let y = Double(p.y)
                    let flat = rHat * R + readDir * x + upDir * y
                    let theta = flip ? a0 + x * invR : a0 - x * invR
                    let r = flip ? R - y : R + y
                    let arc = SIMD2(cos(theta), sin(theta)) * r
                    let q = flat * oneMinusS + arc * s
                    buf[i] = SIMD3(Float(q.x), Float(q.y), p.z)
                }
            }
        }
        written = count
    }
    out.recalculateNormals()
    return out
}
