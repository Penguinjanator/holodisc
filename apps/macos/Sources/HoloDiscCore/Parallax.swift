import Foundation

extension DiscProject {
    /// Place the front at the disc plane, where adjacent carriers produce no
    /// lateral displacement. This is a one-time adjustment of Float Depth.
    public func focusingFrontFace(_ source: DiscLayer) -> DiscLayer {
        guard discFormat == .bdr25, renderStyle == .stereoParallax3D,
              stereoViewPreset == .continuousFullBand8, animation.mode == .static3D,
              source.isVisible, case .model3D(let mesh) = source.content, !mesh.isEmpty else { return source }
        var layer = source
        layer.zOffsetMm = 0
        let placed = layer.placedSingle(local: mesh)
        guard !placed.isEmpty else { return source }
        let front = Double(placed.bounds.max.z)
        guard front.isFinite else { return source }
        // Keep focused values inside both the inspector and portable v1 ranges.
        layer.zOffsetMm = max(-30, min(DiscLayer.zOffsetRange.upperBound, -front))
        return abs(layer.zOffsetMm - source.zOffsetMm) < 1e-6 ? source : layer
    }

    /// Fit a new model after orientation and placement. Never refit a decoded project.
    public func fittingParallax(_ source: DiscLayer) -> DiscLayer {
        guard discFormat == .bdr25, renderStyle == .stereoParallax3D, animation.mode == .static3D,
              case .model3D(let mesh) = source.content, !mesh.isEmpty else { return source }
        var layer = source
        layer.depthScale = 1
        let placed = layer.placedSingle(local: mesh)
        guard !placed.isEmpty else { return source }
        let bounds = placed.bounds
        let span = Double(bounds.max.z - bounds.min.z)
        guard span.isFinite, span > 0.001 else { return source }
        let target = layer.fillMode == .cover ? 10.0 : min(10, layer.scale)
        layer.depthScale = min(DiscLayer.depthScaleRange.upperBound,
                               max(DiscLayer.depthScaleRange.lowerBound, target / span))
        return layer
    }
}

/// For direct full-band coding only. Each carrier corresponds to a single projected view.
public struct ParallaxReport: Sendable, Hashable {
    public let active: Int
    public let travel: Double
    public let changed: Double
    public let depth: Double
    public var warning: Bool { active < 8 || travel < 3 || depth > 12 || changed < 0.01 }

    public var summary: String {
        let prefix = "\(active) of 8 views active · " + String(format: "%.1f mm estimated movement.", travel)
        if active < 8 { return prefix + " Some views are dim. Try Neutral color." }
        if depth > 12 { return prefix + " Reduce depth so the edges are sharp." }
        if warning { return prefix + " Weak parallax. Add depth or rotate the model to see its sides." }
        return prefix
    }

    static func measure(ids: [UInt16], weights: [[Float]], depths: [[Float]], media: [UInt8]) -> Self {
        var energy = [Double](repeating: 0, count: 8)
        var bins = [Int](repeating: 0, count: 2001)
        var samples = 0, changed = 0, union = 0
        for i in ids.indices where ids[i] != 0 && media[i] == 0 {
            let row = weights[Int(ids[i])]
            let left = row[0] > 0, right = row[7] > 0
            if left || right { union += 1 }
            if left != right { changed += 1 }
            for v in 0..<8 where row[v] > 0 {
                let z = depths[v][i]
                guard z.isFinite, abs(z) <= 100 else { continue }
                energy[v] += Double(row[v])
                bins[Int((z * 10).rounded()) + 1000] += 1
                samples += 1
            }
        }
        // Exclude the faintest half percent of depth samples at either end.
        func percentile(_ q: Double) -> Double {
            var count = 0
            for i in bins.indices {
                count += bins[i]
                if Double(count) >= Double(samples) * q { return Double(i) / 10 }
            }
            return 0
        }
        let peak = energy.max() ?? 0
        let depth = percentile(0.995) - percentile(0.005)
        let angles = StereoViewPreset.continuousFullBand8.viewAnglesDeg
        let slope = (tan(angles[7] * .pi / 180) - tan(angles[0] * .pi / 180)) * MultiviewProjector.stereoParallaxGain
        return Self(active: energy.filter { $0 > peak * 0.05 }.count, travel: depth * slope,
                    changed: Double(changed) / Double(max(1, union)), depth: depth)
    }
}
