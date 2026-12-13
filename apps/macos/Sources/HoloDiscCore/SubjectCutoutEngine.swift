import AppKit
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Vision
import simd

/// Which background-removal backend produced the foreground cutout.
public enum SubjectCutoutBackend: String, Sendable, Hashable {
    case nativeAlpha
    case solidBackdrop
    case appleVision
}

/// Recommended 3D conversion path for a cut-out image.
public enum Image3DConversionMode: String, Sendable, Hashable {
    /// Crisp 2D logo / SVG / icon / flat graphic -> chamfered beveled 3D solid extrusion.
    case extrude3D
    /// Continuous-tone photograph -> depth-map / normal-guided 3D sculptural relief.
    case photoDepth
}

/// Cut-out foreground RGBA buffer + metadata ready for beveled 3D silhouette extrusion
/// or depth relief conversion.
public struct SubjectCutoutResult: Sendable {
    public var width: Int
    public var height: Int
    /// Straight RGBA bytes (`width * height * 4`).
    public var rgba: [UInt8]
    public var backend: SubjectCutoutBackend
    public var recommendedMode: Image3DConversionMode

    public init(width: Int, height: Int, rgba: [UInt8],
                backend: SubjectCutoutBackend, recommendedMode: Image3DConversionMode) {
        self.width = width
        self.height = height
        self.rgba = rgba
        self.backend = backend
        self.recommendedMode = recommendedMode
    }

    /// Converts the cut-out RGBA buffer into a `DesignBitmap` (luminance + alpha).
    public var designBitmap: DesignBitmap {
        let count = width * height
        var lum = [UInt8](repeating: 0, count: count)
        var alpha = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            let o = i * 4
            let a = rgba[o + 3]
            alpha[i] = a
            if a > 0 {
                let l = 0.2126 * Double(rgba[o]) + 0.7152 * Double(rgba[o + 1]) + 0.0722 * Double(rgba[o + 2])
                lum[i] = UInt8(min(255, max(0, Int(l.rounded()))))
            }
        }
        return DesignBitmap(width: width, height: height, luminance: lum, alpha: alpha)
    }
}

/// Automatic background removal + 2D silhouette beveled 3D extrusion for macOS HoloDisc.
/// Mirrors `apps/holodisc/desktop/src/lib/backgroundCutout.ts` 1:1:
/// 1. Native transparent PNG/SVG passthrough (`0 ms`)
/// 2. Uniform solid-backdrop border-seeded BFS cutout with anti-aliased fringe (`< 10 ms`)
/// 3. macOS 14+ Apple Vision `VNGenerateForegroundInstanceMaskRequest` Neural Engine cutout
public enum SubjectCutoutEngine {
    public static func cutOut(url: URL, maxDimension: Int = 768, forceNeural: Bool = false) throws -> SubjectCutoutResult {
        let isSVG = url.pathExtension.lowercased() == "svg"
        guard let cg = loadCGImage(url: url, maxDimension: maxDimension) else {
            throw DesignImportError.unreadable(url.lastPathComponent)
        }
        return try cutOut(cgImage: cg, isSVG: isSVG, maxDimension: maxDimension, forceNeural: forceNeural)
    }

    public static func cutOut(cgImage: CGImage, isSVG: Bool = false, maxDimension: Int = 768,
                              forceNeural: Bool = false) throws -> SubjectCutoutResult {
        let (w, h, rgba) = rasterizeRGBA(cgImage, maxDimension: maxDimension)

        // 1. Native transparency (SVGs & transparent PNGs)
        if !forceNeural && (isSVG || borderTransparencyRatio(rgba, w: w, h: h) >= 0.18) {
            let (cw, ch, cropped) = cropToForeground(rgba, w: w, h: h)
            let mode = classifyGraphicVsPhoto(cropped, w: cw, h: ch, isSVG: isSVG)
            return SubjectCutoutResult(width: cw, height: ch, rgba: cropped,
                                       backend: .nativeAlpha, recommendedMode: mode)
        }

        // 2. Uniform solid backdrop (logos, icons, graphics on solid white/black/color background)
        let backdrop = analyzeBorderBackdrop(rgba, w: w, h: h)
        if !forceNeural && backdrop.isSolid {
            let cut = removeSolidBackdrop(rgba, w: w, h: h, bg: backdrop.rgb, tolerance: 36)
            let (cw, ch, cropped) = cropToForeground(cut, w: w, h: h)
            let mode = classifyGraphicVsPhoto(cropped, w: cw, h: ch, isSVG: false)
            return SubjectCutoutResult(width: cw, height: ch, rgba: cropped,
                                       backend: .solidBackdrop, recommendedMode: mode)
        }

        // 3. Apple Vision Neural Engine foreground subject mask (macOS 14+)
        if #available(macOS 14.0, *),
           let masked = visionSubjectMask(cgImage: cgImage, targetW: w, targetH: h, sourceRGBA: rgba) {
            let (cw, ch, cropped) = cropToForeground(masked, w: w, h: h)
            let mode = classifyGraphicVsPhoto(cropped, w: cw, h: ch, isSVG: false)
            return SubjectCutoutResult(width: cw, height: ch, rgba: cropped,
                                       backend: .appleVision, recommendedMode: mode)
        }

        // Graceful fallback
        let cut = removeSolidBackdrop(rgba, w: w, h: h, bg: backdrop.rgb, tolerance: 42)
        let (cw, ch, cropped) = cropToForeground(cut, w: w, h: h)
        let mode = classifyGraphicVsPhoto(cropped, w: cw, h: ch, isSVG: false)
        return SubjectCutoutResult(width: cw, height: ch, rgba: cropped,
                                   backend: .solidBackdrop, recommendedMode: mode)
    }

    /// Extrudes a cut-out 2D RGBA silhouette into a watertight, chamfered beveled 3D solid mesh
    /// (`z ∈ [-thickness/2, +thickness/2]`) with smooth beveled edge normals for dramatic GGX
    /// specular glints in 3D stereo holograms.
    public static func extrudeSilhouetteMesh(
        _ cutout: SubjectCutoutResult,
        thickness: Double = 0.28,
        bevel: Double = 0,
        resolution: Int = 176,
        alphaThreshold: Double = 0.35
    ) throws -> TriangleMesh {
        let width = cutout.width, height = cutout.height
        let rgba = cutout.rgba
        let aspect = Double(width) / Double(max(1, height))
        let res = min(240, max(48, resolution))
        let gw = aspect >= 1 ? res : max(24, Int((Double(res) * aspect).rounded()))
        let gh = aspect >= 1 ? max(24, Int((Double(res) / aspect).rounded())) : res

        var mask = [UInt8](repeating: 0, count: gw * gh)
        var dist = [Float](repeating: 0, count: gw * gh)
        let cutoff = Int((min(0.95, max(0.05, alphaThreshold)) * 255.0).rounded())
        var litCount = 0

        for gy in 0..<gh {
            let sy0 = Int(Double(gy) / Double(gh) * Double(height))
            let sy1 = min(height - 1, max(sy0, Int(Double(gy + 1) / Double(gh) * Double(height)) - 1))
            for gx in 0..<gw {
                let sx0 = Int(Double(gx) / Double(gw) * Double(width))
                let sx1 = min(width - 1, max(sx0, Int(Double(gx + 1) / Double(gw) * Double(width)) - 1))
                var sumA = 0
                var cnt = 0
                for sy in sy0...sy1 {
                    for sx in sx0...sx1 {
                        sumA += Int(rgba[(sy * width + sx) * 4 + 3])
                        cnt += 1
                    }
                }
                if sumA / max(1, cnt) >= cutoff {
                    let i = gy * gw + gx
                    mask[i] = 1
                    dist[i] = 9999
                    litCount += 1
                }
            }
        }
        guard litCount > 0 else { throw DesignImportError.empty }

        // 2-pass Chamfer distance transform inside silhouette
        for gy in 0..<gh {
            for gx in 0..<gw {
                let i = gy * gw + gx
                guard mask[i] != 0 else { continue }
                var d = dist[i]
                if gx == 0 || gy == 0 || gx == gw - 1 || gy == gh - 1 {
                    d = 0.5
                } else if mask[i - 1] == 0 || mask[i - gw] == 0 {
                    d = 0.5
                } else {
                    d = min(d, min(dist[i - 1] + 1, min(dist[i - gw] + 1, dist[i - gw - 1] + 1.4142)))
                }
                dist[i] = d
            }
        }
        for gy in stride(from: gh - 1, through: 0, by: -1) {
            for gx in stride(from: gw - 1, through: 0, by: -1) {
                let i = gy * gw + gx
                guard mask[i] != 0 else { continue }
                var d = dist[i]
                if gx < gw - 1 && gy < gh - 1 {
                    if mask[i + 1] == 0 || mask[i + gw] == 0 {
                        d = min(d, 0.5)
                    } else {
                        d = min(d, min(dist[i + 1] + 1, min(dist[i + gw] + 1, dist[i + gw + 1] + 1.4142)))
                    }
                }
                dist[i] = d
            }
        }

        let vxN = gw + 1, vyN = gh + 1
        let halfX = Float(aspect >= 1 ? 1.0 : aspect)
        let halfY = Float(aspect >= 1 ? 1.0 / aspect : 1.0)
        let halfT = Float(max(0.04, thickness * 0.5))
        let bevelCells = Float(max(1.2, (bevel / (2.0 * Double(max(halfX, halfY)))) * Double(res)))
        let bevelRise: Float = bevel <= 0 ? 0 : min(halfT * 0.72, Float(max(0.015, bevel * 1.15)))
        let wallHalfT = max(0.01, halfT - bevelRise)

        var zTop = [Float](repeating: 0, count: vxN * vyN)
        for vy in 0..<vyN {
            for vx in 0..<vxN {
                var sumD: Float = 0
                var cnt: Float = 0
                for dy in -1...0 {
                    let cy = vy + dy
                    guard cy >= 0 && cy < gh else { continue }
                    for dx in -1...0 {
                        let cx = vx + dx
                        guard cx >= 0 && cx < gw else { continue }
                        if mask[cy * gw + cx] != 0 {
                            sumD += dist[cy * gw + cx]
                            cnt += 1
                        }
                    }
                }
                if cnt > 0 {
                    let u = min(1, max(0, (sumD / cnt) / bevelCells))
                    let crown = sqrt(max(0, 1 - (1 - u) * (1 - u)))
                    zTop[vy * vxN + vx] = wallHalfT + bevelRise * crown
                }
            }
        }

        var positions: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        var topIdx = [Int32](repeating: -1, count: vxN * vyN)
        var botIdx = [Int32](repeating: -1, count: vxN * vyN)

        func getTop(_ vx: Int, _ vy: Int) -> UInt32 {
            let k = vy * vxN + vx
            if topIdx[k] >= 0 { return UInt32(topIdx[k]) }
            let id = UInt32(positions.count)
            topIdx[k] = Int32(id)
            let px = (Float(vx) / Float(gw) * 2 - 1) * halfX
            let py = (1 - Float(vy) / Float(gh) * 2) * halfY
            positions.append(SIMD3(px, py, zTop[k]))
            return id
        }
        func getBot(_ vx: Int, _ vy: Int) -> UInt32 {
            let k = vy * vxN + vx
            if botIdx[k] >= 0 { return UInt32(botIdx[k]) }
            let id = UInt32(positions.count)
            botIdx[k] = Int32(id)
            let px = (Float(vx) / Float(gw) * 2 - 1) * halfX
            let py = (1 - Float(vy) / Float(gh) * 2) * halfY
            positions.append(SIMD3(px, py, -zTop[k]))
            return id
        }

        for gy in 0..<gh {
            for gx in 0..<gw where mask[gy * gw + gx] != 0 {
                let tBL = getTop(gx, gy + 1), tBR = getTop(gx + 1, gy + 1)
                let tTR = getTop(gx + 1, gy), tTL = getTop(gx, gy)
                let bBL = getBot(gx, gy + 1), bBR = getBot(gx + 1, gy + 1)
                let bTR = getBot(gx + 1, gy), bTL = getBot(gx, gy)

                indices += [tBL, tBR, tTR, tBL, tTR, tTL]
                indices += [bBL, bTR, bBR, bBL, bTL, bTR]

                if gy == gh - 1 || mask[(gy + 1) * gw + gx] == 0 {
                    indices += [bBL, bBR, tBR, bBL, tBR, tBL]
                }
                if gx == gw - 1 || mask[gy * gw + gx + 1] == 0 {
                    indices += [bBR, bTR, tTR, bBR, tTR, tBR]
                }
                if gy == 0 || mask[(gy - 1) * gw + gx] == 0 {
                    indices += [bTR, bTL, tTL, bTR, tTL, tTR]
                }
                if gx == 0 || mask[gy * gw + gx - 1] == 0 {
                    indices += [bTL, bBL, tBL, bTL, tBL, tTL]
                }
            }
        }

        guard !indices.isEmpty else { throw DesignImportError.empty }
        return TriangleMesh(positions: positions, indices: indices).normalized()
    }

    // MARK: - Private helpers

    private static func loadCGImage(url: URL, maxDimension: Int) -> CGImage? {
        let ext = url.pathExtension.lowercased()
        if ext != "svg", let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, maxDimension),
                kCGImageSourceCreateThumbnailWithTransform: true,
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(src, 0, nil) {
                return cg
            }
        }
        if let nsImg = NSImage(contentsOf: url) {
            var size = nsImg.size
            guard size.width > 0 && size.height > 0 else { return nil }
            let scale = CGFloat(maxDimension) / max(size.width, size.height)
            size = CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
            var rect = CGRect(origin: .zero, size: size)
            return nsImg.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }
        return nil
    }

    private static func rasterizeRGBA(_ image: CGImage, maxDimension: Int) -> (Int, Int, [UInt8]) {
        let scale = min(1.0, Double(maxDimension) / Double(max(image.width, image.height, 1)))
        let w = max(1, Int((Double(image.width) * scale).rounded()))
        let h = max(1, Int((Double(image.height) * scale).rounded()))
        var premul = [UInt8](repeating: 0, count: w * h * 4)
        premul.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        // Un-premultiply to straight RGBA
        var out = premul
        for i in 0..<(w * h) {
            let o = i * 4
            let a = Int(premul[o + 3])
            if a > 0 && a < 255 {
                out[o] = UInt8(min(255, Int(premul[o]) * 255 / a))
                out[o + 1] = UInt8(min(255, Int(premul[o + 1]) * 255 / a))
                out[o + 2] = UInt8(min(255, Int(premul[o + 2]) * 255 / a))
            }
        }
        return (w, h, out)
    }

    private static func borderTransparencyRatio(_ rgba: [UInt8], w: Int, h: Int) -> Double {
        var transparent = 0, total = 0
        for x in 0..<w {
            total += 2
            if rgba[x * 4 + 3] < 235 { transparent += 1 }
            if rgba[((h - 1) * w + x) * 4 + 3] < 235 { transparent += 1 }
        }
        for y in 1..<max(1, h - 1) {
            total += 2
            if rgba[(y * w) * 4 + 3] < 235 { transparent += 1 }
            if rgba[(y * w + (w - 1)) * 4 + 3] < 235 { transparent += 1 }
        }
        return total > 0 ? Double(transparent) / Double(total) : 0
    }

    private static func analyzeBorderBackdrop(_ rgba: [UInt8], w: Int, h: Int) -> (isSolid: Bool, rgb: (Int, Int, Int)) {
        var rs: [Int] = [], gs: [Int] = [], bs: [Int] = []
        let stepX = max(1, w / 48), stepY = max(1, h / 48)
        func sample(_ x: Int, _ y: Int) {
            let o = (y * w + x) * 4
            if rgba[o + 3] > 200 {
                rs.append(Int(rgba[o])); gs.append(Int(rgba[o + 1])); bs.append(Int(rgba[o + 2]))
            }
        }
        for x in stride(from: 0, to: w, by: stepX) { sample(x, 0); sample(x, h - 1) }
        for y in stride(from: 0, to: h, by: stepY) { sample(0, y); sample(w - 1, y) }
        guard rs.count >= 8 else { return (false, (0, 0, 0)) }
        let sR = rs.sorted(), sG = gs.sorted(), sB = bs.sorted()
        let mid = rs.count / 2
        let bg = (sR[mid], sG[mid], sB[mid])
        var near = 0
        for i in 0..<rs.count {
            let dr = Double(rs[i] - bg.0), dg = Double(gs[i] - bg.1), db = Double(bs[i] - bg.2)
            if sqrt(dr * dr + dg * dg + db * db) <= 28 { near += 1 }
        }
        return (Double(near) / Double(rs.count) >= 0.84, bg)
    }

    private static func removeSolidBackdrop(_ src: [UInt8], w: Int, h: Int, bg: (Int, Int, Int), tolerance: Double) -> [UInt8] {
        var out = src
        let count = w * h
        var visited = [UInt8](repeating: 0, count: count)
        var isBg = [UInt8](repeating: 0, count: count)
        var queue = [Int](repeating: 0, count: count)
        var head = 0, tail = 0

        @inline(__always) func dist(_ idx: Int) -> Double {
            let o = idx * 4
            let dr = Double(Int(src[o]) - bg.0)
            let dg = Double(Int(src[o + 1]) - bg.1)
            let db = Double(Int(src[o + 2]) - bg.2)
            return sqrt(dr * dr + dg * dg + db * db)
        }
        func seed(_ x: Int, _ y: Int) {
            let idx = y * w + x
            guard visited[idx] == 0 else { return }
            if src[idx * 4 + 3] < 20 || dist(idx) <= tolerance {
                visited[idx] = 1; isBg[idx] = 1; queue[tail] = idx; tail += 1
            }
        }
        for x in 0..<w { seed(x, 0); seed(x, h - 1) }
        for y in 1..<max(1, h - 1) { seed(0, y); seed(w - 1, y) }

        while head < tail {
            let cur = queue[head]; head += 1
            let cx = cur % w, cy = cur / w
            let nbrs = [cx > 0 ? cur - 1 : -1, cx < w - 1 ? cur + 1 : -1,
                        cy > 0 ? cur - w : -1, cy < h - 1 ? cur + w : -1]
            for ni in nbrs where ni >= 0 && visited[ni] == 0 {
                if src[ni * 4 + 3] < 20 || dist(ni) <= tolerance {
                    visited[ni] = 1; isBg[ni] = 1; queue[tail] = ni; tail += 1
                }
            }
        }

        let featherTol = tolerance * 1.9
        for i in 0..<count {
            if isBg[i] != 0 {
                out[i * 4 + 3] = 0
            } else {
                let cx = i % w, cy = i / w
                let touches = (cx > 0 && isBg[i - 1] != 0) || (cx < w - 1 && isBg[i + 1] != 0)
                    || (cy > 0 && isBg[i - w] != 0) || (cy < h - 1 && isBg[i + w] != 0)
                if touches {
                    let d = dist(i)
                    if d < featherTol {
                        let ramp = min(1, max(0, (d - tolerance * 0.75) / (featherTol - tolerance * 0.75)))
                        out[i * 4 + 3] = UInt8((Double(out[i * 4 + 3]) * ramp).rounded())
                    }
                }
            }
        }
        return out
    }

    @available(macOS 14.0, *)
    private static func visionSubjectMask(cgImage: CGImage, targetW: Int, targetH: Int, sourceRGBA: [UInt8]) -> [UInt8]? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            guard let obs = request.results?.first else { return nil }
            let maskBuffer = try obs.generateScaledMaskForImage(forInstances: obs.allInstances, from: handler)
            let ciMask = CIImage(cvPixelBuffer: maskBuffer)
            let ciContext = CIContext(options: [.useSoftwareRenderer: false])
            guard let maskCG = ciContext.createCGImage(ciMask, from: ciMask.extent) else { return nil }
            let (_, _, maskRGBA) = rasterizeRGBA(maskCG, maxDimension: max(targetW, targetH))
            let mw = maskCG.width > 0 ? max(1, Int((Double(maskCG.width) * min(1.0, Double(max(targetW, targetH)) / Double(max(maskCG.width, maskCG.height)))).rounded())) : targetW
            let mh = maskCG.height > 0 ? max(1, Int((Double(maskCG.height) * min(1.0, Double(max(targetW, targetH)) / Double(max(maskCG.width, maskCG.height)))).rounded())) : targetH
            var out = sourceRGBA
            for y in 0..<targetH {
                let my = min(mh - 1, Int((Double(y) / Double(max(1, targetH - 1)) * Double(mh - 1)).rounded()))
                for x in 0..<targetW {
                    let mx = min(mw - 1, Int((Double(x) / Double(max(1, targetW - 1)) * Double(mw - 1)).rounded()))
                    let mo = (my * mw + mx) * 4
                    let mVal = mo < maskRGBA.count ? Int(maskRGBA[mo]) : 255
                    let o = (y * targetW + x) * 4
                    out[o + 3] = UInt8((Int(out[o + 3]) * mVal) / 255)
                }
            }
            return out
        } catch {
            return nil
        }
    }

    private static func cropToForeground(_ rgba: [UInt8], w: Int, h: Int) -> (Int, Int, [UInt8]) {
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w {
                if rgba[(y * w + x) * 4 + 3] >= 28 {
                    if x < minX { minX = x }; if x > maxX { maxX = x }
                    if y < minY { minY = y }; if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX && maxY >= minY else { return (w, h, rgba) }
        let fgW = maxX - minX + 1, fgH = maxY - minY + 1
        let pad = max(4, Int((Double(max(fgW, fgH)) * 0.06).rounded()))
        let outW = fgW + pad * 2, outH = fgH + pad * 2
        var out = [UInt8](repeating: 0, count: outW * outH * 4)
        for y in 0..<fgH {
            let srcStart = ((minY + y) * w + minX) * 4
            let dstStart = ((y + pad) * outW + pad) * 4
            out.replaceSubrange(dstStart..<(dstStart + fgW * 4), with: rgba[srcStart..<(srcStart + fgW * 4)])
        }
        return (outW, outH, out)
    }

    private static func classifyGraphicVsPhoto(_ rgba: [UInt8], w: Int, h: Int, isSVG: Bool) -> Image3DConversionMode {
        if isSVG { return .extrude3D }
        var buckets = Set<Int>()
        var fgPixels = 0, smoothGrad = 0
        let strideStep = max(1, max(w, h) / 96)
        for y in stride(from: strideStep, to: max(strideStep, h - strideStep), by: strideStep) {
            for x in stride(from: strideStep, to: max(strideStep, w - strideStep), by: strideStep) {
                let o = (y * w + x) * 4
                guard rgba[o + 3] >= 200 else { continue }
                fgPixels += 1
                buckets.insert(((Int(rgba[o]) >> 4) << 8) | ((Int(rgba[o + 1]) >> 4) << 4) | (Int(rgba[o + 2]) >> 4))
                let oR = (y * w + x + strideStep) * 4
                if rgba[oR + 3] >= 200 {
                    let diff = abs(Int(rgba[o]) - Int(rgba[oR]))
                        + abs(Int(rgba[o + 1]) - Int(rgba[oR + 1]))
                        + abs(Int(rgba[o + 2]) - Int(rgba[oR + 2]))
                    if diff >= 5 && diff <= 48 { smoothGrad += 1 }
                }
            }
        }
        guard fgPixels >= 16 else { return .extrude3D }
        return (buckets.count <= 42 || Double(smoothGrad) / Double(fgPixels) < 0.16) ? .extrude3D : .photoDepth
    }
}
