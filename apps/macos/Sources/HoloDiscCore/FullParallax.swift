import Foundation
import simd

/// Perspective target at the disc plane. See §12 of https://cartelet0423.github.io/BD_Full_Parallax/.
/// This simulation is independent of the one-axis stereo burn path.
public enum FullParallax {
    public static let distance = 530.0
    public static let size = 400

    public static func project(_ p: SIMD3<Float>, tangent: SIMD2<Double>) -> SIMD3<Double>? {
        let z = Double(p.z)
        guard z < distance else { return nil }
        let w = 1 / (1 - z / distance)
        let x = (Double(p.x) - z * tangent.x) * w
        let y = (Double(p.y) - z * tangent.y) * w
        guard x.isFinite, y.isFinite, w.isFinite else { return nil }
        return SIMD3(x, y, w)
    }

    public static func render(_ meshes: [TriangleMesh], horizontal: Int, vertical: Int) -> [UInt8] {
        let tangent = SIMD2(tan(Double(horizontal) * .pi / 180), tan(Double(vertical) * .pi / 180))
        let scale = Double(size) / 120
        let mid = Double(size - 1) / 2
        var depth = [Double](repeating: 0, count: size * size)
        var pixels = [UInt8](repeating: 0, count: size * size)
        for i in pixels.indices {
            let radius = hypot(Double(i % size) - mid, Double(i / size) - mid) / scale
            if (24...58).contains(radius) { pixels[i] = 18 }
        }
        let light = SIMD3<Float>(-0.36, 0.48, 0.8)
        for mesh in meshes where !mesh.isEmpty {
            let screen = mesh.positions.map { p -> SIMD3<Double>? in
                guard let q = project(p, tangent: tangent) else { return nil }
                return SIMD3(mid + q.x * scale, mid - q.y * scale, q.z)
            }
            let ids = mesh.indices
            for i in stride(from: 0, to: ids.count - 2, by: 3) {
                if i % 3072 == 0 && Task.isCancelled { return [] }
                let ia = Int(ids[i]), ib = Int(ids[i+1]), ic = Int(ids[i+2])
                guard let a = screen[ia], let b = screen[ib], let c = screen[ic] else { continue }
                let ab = b - a, ac = c - a
                let det = ab.x * ac.y - ab.y * ac.x
                guard abs(det) > 1e-12 else { continue }
                let left = max(0, ceil(min(a.x, b.x, c.x)))
                let top = max(0, ceil(min(a.y, b.y, c.y)))
                let right = min(Double(size - 1), floor(max(a.x, b.x, c.x)))
                let bottom = min(Double(size - 1), floor(max(a.y, b.y, c.y)))
                guard left <= right, top <= bottom else { continue }
                let p = mesh.positions[ia]
                let normal = simd_cross(mesh.positions[ib] - p, mesh.positions[ic] - p)
                let intensity = abs(simd_dot(simd_normalize(normal), light))
                guard intensity.isFinite else { continue }
                let value = UInt8(clamping: Int((35 + 215 * intensity).rounded()))
                for row in Int(top)...Int(bottom) {
                    let dy = Double(row) - a.y
                    for col in Int(left)...Int(right) {
                        let j = row * size + col
                        if pixels[j] == 0 { continue }
                        let dx = Double(col) - a.x
                        let u = (dx * ac.y - dy * ac.x) / det
                        let v = (ab.x * dy - ab.y * dx) / det
                        guard u >= -1e-7, v >= -1e-7, u + v <= 1.0000001 else { continue }
                        let w = a.z + u * ab.z + v * ac.z
                        if w > depth[j] {
                            pixels[j] = value
                            depth[j] = w
                        }
                    }
                }
            }
        }
        return pixels
    }
}
