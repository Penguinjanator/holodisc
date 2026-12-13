import AppKit
import CoreGraphics
import Foundation
import ImageIO
import simd

/// Grayscale + alpha raster of 2-D artwork (row 0 at the top).
public struct DesignBitmap: Sendable, Hashable {
    public var width: Int
    public var height: Int
    /// Luminance 0 (black) … 255 (white), un-premultiplied.
    public var luminance: [UInt8]
    public var alpha: [UInt8]

    public init(width: Int, height: Int, luminance: [UInt8], alpha: [UInt8]) {
        self.width = width
        self.height = height
        self.luminance = luminance
        self.alpha = alpha
    }

    @inline(__always)
    func ink(_ x: Int, _ y: Int, invert: Bool) -> Float {
        let i = y * width + x
        let a = Float(alpha[i]) / 255
        let l = Float(luminance[i]) / 255
        return (invert ? l : 1 - l) * a
    }

    /// Fast deterministic 64-bit FNV-1a content digest over every pixel in 64-bit chunks
    /// so any interior pixel edit invalidates `PlacedMeshCache` with zero blind spots.
    var contentDigest: UInt64 {
        var h: UInt64 = 14_695_981_039_346_656_037
        @inline(__always) func mix(_ v: UInt64) {
            h ^= v
            h &*= 1_099_511_628_211
        }
        @inline(__always) func mixBytes(_ bytes: [UInt8]) {
            bytes.withUnsafeBytes { raw in
                let words = raw.count / 8
                let base = raw.baseAddress
                if let base {
                    for w in 0..<words {
                        mix(base.loadUnaligned(fromByteOffset: w * 8, as: UInt64.self))
                    }
                    var tail: UInt64 = 0
                    for i in (words * 8)..<raw.count {
                        tail = (tail << 8) | UInt64(raw[i])
                    }
                    if raw.count % 8 != 0 { mix(tail) }
                }
            }
        }
        mix(UInt64(bitPattern: Int64(width)))
        mix(UInt64(bitPattern: Int64(height)))
        mix(UInt64(bitPattern: Int64(luminance.count)))
        mix(UInt64(bitPattern: Int64(alpha.count)))
        mixBytes(luminance)
        mixBytes(alpha)
        return h
    }
}

public struct ReliefSettings: Sendable, Hashable, Codable {
    /// Ink threshold 0…1 (higher keeps only the darkest strokes).
    public var threshold: Double = 0.5
    /// Raise light areas instead of dark ink.
    public var invert: Bool = false
    /// Relief height relative to the unit half-width.
    public var reliefHeight: Double = 0.22
    /// Base plate thickness relative to the unit half-width.
    public var baseThickness: Double = 0.03
    /// Grid cells along the long side.
    public var resolution: Int = 96
    /// Soft edge of the threshold (contrast); 0 = hard binary.
    public var softness: Double = 0.06

    public init(threshold: Double = 0.5, invert: Bool = false, reliefHeight: Double = 0.22,
                baseThickness: Double = 0.03, resolution: Int = 96, softness: Double = 0.06) {
        self.threshold = threshold
        self.invert = invert
        self.reliefHeight = reliefHeight
        self.baseThickness = baseThickness
        self.resolution = resolution
        self.softness = softness
    }
}

public enum DesignImportError: Error, LocalizedError {
    case unsupportedExtension(String)
    case unreadable(String)
    case empty

    public var errorDescription: String? {
        switch self {
        case .unsupportedExtension(let ext): "Unsupported artwork type “.\(ext)”."
        case .unreadable(let name): "Could not read artwork “\(name)”."
        case .empty: "The artwork has no visible ink at this threshold."
        }
    }
}

/// Native ImageIO / CoreGraphics / AppKit importer that turns 2-D artwork
/// into an embossed 3-D triangle relief.
public enum DesignReliefImporter {
    public static let supportedExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "webp", "pdf", "svg"]

    public static func canImport(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    // MARK: Loading

    public static func loadBitmap(_ url: URL, maxDimension: Int = 512) throws -> DesignBitmap {
        let ext = url.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else { throw DesignImportError.unsupportedExtension(ext) }
        if ext == "pdf", let doc = CGPDFDocument(url as CFURL), let page = doc.page(at: 1) {
            return rasterizePDF(page, maxDimension: maxDimension)
        }
        if ext != "svg", let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let image = thumbnail(source, maxDimension: maxDimension) {
            return rasterize(image, maxDimension: maxDimension)
        }
        // SVG (and anything ImageIO declines) goes through NSImage.
        if let image = NSImage(contentsOf: url), let cg = cgImage(from: image, maxDimension: maxDimension) {
            return rasterize(cg, maxDimension: maxDimension)
        }
        throw DesignImportError.unreadable(url.lastPathComponent)
    }

    public static func loadBitmap(data: Data, maxDimension: Int = 512) throws -> DesignBitmap {
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let image = thumbnail(source, maxDimension: maxDimension) {
            return rasterize(image, maxDimension: maxDimension)
        }
        if looksLikePDF(data), let provider = CGDataProvider(data: data as CFData),
           let doc = CGPDFDocument(provider), let page = doc.page(at: 1) {
            return rasterizePDF(page, maxDimension: maxDimension)
        }
        if let image = NSImage(data: data), let cg = cgImage(from: image, maxDimension: maxDimension) {
            return rasterize(cg, maxDimension: maxDimension)
        }
        throw DesignImportError.unreadable("data")
    }

    /// A PDF carries its `%PDF-` header within the first 1024 bytes (ISO 32000-1 §7.5.2).
    /// Only such data goes to CGPDFDocument: the x86_64 CoreGraphics parser can crash on
    /// non-PDF input (for example inline SVG) instead of returning nil.
    static func looksLikePDF(_ data: Data) -> Bool {
        let head = data.prefix(1024)
        return head.range(of: Data("%PDF-".utf8)) != nil
    }

    private static func thumbnail(_ source: CGImageSource, maxDimension: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func cgImage(from image: NSImage, maxDimension: Int) -> CGImage? {
        var size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = CGFloat(maxDimension) / max(size.width, size.height)
        size = CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
        var rect = CGRect(origin: .zero, size: size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    private static func rasterizePDF(_ page: CGPDFPage, maxDimension: Int) -> DesignBitmap {
        let box = page.getBoxRect(.cropBox)
        let scale = CGFloat(maxDimension) / max(box.width, box.height, 1)
        let w = max(1, Int(box.width * scale)), h = max(1, Int(box.height * scale))
        return draw(width: w, height: h) { ctx in
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -box.minX, y: -box.minY)
            ctx.drawPDFPage(page)
        }
    }

    /// Rasterise any CGImage into luminance + alpha planes.
    public static func rasterize(_ image: CGImage, maxDimension: Int = 512) -> DesignBitmap {
        let scale = min(1, Double(maxDimension) / Double(max(image.width, image.height, 1)))
        let w = max(1, Int(Double(image.width) * scale)), h = max(1, Int(Double(image.height) * scale))
        return draw(width: w, height: h) { ctx in
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
    }

    private static func draw(width w: Int, height h: Int, _ body: (CGContext) -> Void) -> DesignBitmap {
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        rgba.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            body(ctx)
        }
        var lum = [UInt8](repeating: 255, count: w * h)
        var alpha = [UInt8](repeating: 0, count: w * h)
        // CGContext memory is top-row-first for this bitmap layout.
        for i in 0..<(w * h) {
            let a = Double(rgba[i * 4 + 3])
            alpha[i] = UInt8(a)
            guard a > 0 else { continue }
            let r = Double(rgba[i * 4]) / a, g = Double(rgba[i * 4 + 1]) / a, b = Double(rgba[i * 4 + 2]) / a
            lum[i] = UInt8(min(255, max(0, (0.2126 * r + 0.7152 * g + 0.0722 * b) * 255)))
        }
        return DesignBitmap(width: w, height: h, luminance: lum, alpha: alpha)
    }

    // MARK: Relief

    /// Height field sampled on a (gw+1)×(gh+1) vertex grid, values 0…1.
    public static func heightField(_ bitmap: DesignBitmap, settings: ReliefSettings) -> (gw: Int, gh: Int, h: [Float]) {
        let res = min(1024, max(8, settings.resolution))
        let aspect = Double(bitmap.width) / Double(max(bitmap.height, 1))
        let gw = aspect >= 1 ? res : max(2, Int((Double(res) * aspect).rounded()))
        let gh = aspect >= 1 ? max(2, Int((Double(res) / aspect).rounded())) : res
        let t = Float(settings.threshold)
        let soft = Float(max(settings.softness, 1e-4))
        var heights = [Float](repeating: 0, count: (gw + 1) * (gh + 1))
        for j in 0...gh {
            for i in 0...gw {
                // Box-filter the pixels around this vertex.
                let cx = Double(i) / Double(gw) * Double(bitmap.width - 1)
                let cy = Double(j) / Double(gh) * Double(bitmap.height - 1)
                let rx = max(0.5, Double(bitmap.width) / Double(gw) * 0.5)
                let ry = max(0.5, Double(bitmap.height) / Double(gh) * 0.5)
                let x0 = max(0, Int(cx - rx)), x1 = min(bitmap.width - 1, Int(cx + rx))
                let y0 = max(0, Int(cy - ry)), y1 = min(bitmap.height - 1, Int(cy + ry))
                var sum: Float = 0
                var n: Float = 0
                for y in y0...y1 {
                    for x in x0...x1 {
                        sum += bitmap.ink(x, y, invert: settings.invert)
                        n += 1
                    }
                }
                let ink = sum / max(n, 1)
                let e = min(1, max(0, (ink - (t - soft)) / (2 * soft)))
                heights[j * (gw + 1) + i] = e * e * (3 - 2 * e)
            }
        }
        return (gw, gh, heights)
    }

    /// Embossed relief: raised top surface, flat bottom and side walls along
    /// the ink silhouette. x/y span [-1, 1] on the long side, z ≥ 0.
    public static func reliefMesh(_ bitmap: DesignBitmap, settings: ReliefSettings = ReliefSettings(),
                                  bendOntoDisc: DiscArcPlacement? = nil, sizeMm: Double? = nil) throws -> TriangleMesh {
        let (gw, gh, heights) = heightField(bitmap, settings: settings)
        let sx = Float(gw) / Float(max(gw, gh)), sy = Float(gh) / Float(max(gw, gh))
        let base = Float(settings.baseThickness), relief = Float(settings.reliefHeight)
        func hAt(_ i: Int, _ j: Int) -> Float { heights[j * (gw + 1) + i] }
        func included(_ i: Int, _ j: Int) -> Bool {
            guard i >= 0, j >= 0, i < gw, j < gh else { return false }
            return (hAt(i, j) + hAt(i + 1, j) + hAt(i, j + 1) + hAt(i + 1, j + 1)) * 0.25 > 0.02
        }
        var positions: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        var topIndex = [Int32](repeating: -1, count: (gw + 1) * (gh + 1))
        var bottomIndex = [Int32](repeating: -1, count: (gw + 1) * (gh + 1))
        func xy(_ i: Int, _ j: Int) -> SIMD2<Float> {
            SIMD2((Float(i) / Float(gw) * 2 - 1) * sx, (1 - Float(j) / Float(gh) * 2) * sy)
        }
        func top(_ i: Int, _ j: Int) -> UInt32 {
            let k = j * (gw + 1) + i
            if topIndex[k] < 0 {
                topIndex[k] = Int32(positions.count)
                positions.append(SIMD3(xy(i, j), base + relief * hAt(i, j)))
            }
            return UInt32(topIndex[k])
        }
        func bottom(_ i: Int, _ j: Int) -> UInt32 {
            let k = j * (gw + 1) + i
            if bottomIndex[k] < 0 {
                bottomIndex[k] = Int32(positions.count)
                positions.append(SIMD3(xy(i, j), 0))
            }
            return UInt32(bottomIndex[k])
        }
        for j in 0..<gh {
            for i in 0..<gw where included(i, j) {
                // Corners: TL (i,j), TR (i+1,j), BR (i+1,j+1), BL (i,j+1) — CCW from +Z is BL, BR, TR, TL.
                let corners = [(i, j + 1), (i + 1, j + 1), (i + 1, j), (i, j)]
                let t = corners.map { top($0.0, $0.1) }
                let b = corners.map { bottom($0.0, $0.1) }
                indices += [t[0], t[1], t[2], t[0], t[2], t[3]]
                indices += [b[0], b[2], b[1], b[0], b[3], b[2]]
                // Walls on silhouette edges (CCW edge P→Q has its outside on the right).
                let neighbours = [(i, j + 1), (i + 1, j), (i, j - 1), (i - 1, j)]
                for e in 0..<4 where !included(neighbours[e].0, neighbours[e].1) {
                    let p = e, q = (e + 1) % 4
                    indices += [b[p], b[q], t[q], b[p], t[q], t[p]]
                }
            }
        }
        guard !indices.isEmpty else { throw DesignImportError.empty }
        var mesh = TriangleMesh(positions: positions, indices: indices)
        if let sizeMm {
            mesh = mesh.affine(scale: SIMD3(repeating: Float(sizeMm)))
        }
        if let bendOntoDisc {
            mesh = bendMeshOntoDiscArc(mesh, placement: bendOntoDisc)
        }
        return mesh
    }
}
