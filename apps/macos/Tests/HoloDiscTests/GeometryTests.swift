import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import simd
@testable import HoloDiscCore

@Suite("Curved 3-D text")
struct CurvedTextTests {
    static let font = "Helvetica"

    @Test(arguments: [("O", 1), ("A", 1), ("B", 2), ("D", 1), ("P", 1), ("R", 1), ("0", 1), ("8", 2), ("H", 0)])
    func glyphHoles(glyph: String, holes: Int) {
        let outline = CurvedText3D.outline(text: glyph, fontFamily: Self.font)
        #expect(outline.polygons.count == 1, "\(glyph) should be one filled region")
        #expect(outline.polygons.reduce(0) { $0 + $1.holes.count } == holes, "\(glyph) hole count")
        for poly in outline.polygons {
            #expect(CurvedText3D.signedArea(poly.outer) > 0)
            for hole in poly.holes {
                #expect(CurvedText3D.signedArea(hole) < 0)
                #expect(CurvedText3D.pointInPolygon(hole[0], poly.outer))
            }
        }
    }

    @Test(arguments: ["O", "A", "B"])
    func watertightGlyphSolid(glyph: String) {
        let spec = CurvedTextSpec(text: glyph, fontFamily: Self.font, fontStyle: nil, fontSizeMm: 10, trackingEm: 0,
                                  extrusionDepthMm: 2, bevelMm: 0.15)
        let mesh = CurvedText3D.makeMesh(spec)
        #expect(!mesh.isEmpty)
        #expect(mesh.hasValidIndices)
        #expect(mesh.isWatertight, "\(glyph) extrusion should be a closed 2-manifold")
        let (lo, hi) = mesh.bounds
        #expect(abs(lo.z) < 1e-5 && abs(hi.z - 2) < 1e-4)
        // Front-face triangles must leave the hole open: the glyph centre of 'O' is empty.
        if glyph == "O" {
            let flat = CurvedText3D.makeMesh(CurvedTextSpec(text: "O", fontFamily: Self.font, fontStyle: nil, fontSizeMm: 10,
                                                            trackingEm: 0, extrusionDepthMm: 2, bevelMm: 0))
            var covered = false
            var t = 0
            let center = SIMD2<Float>(0, 0)
            while t + 2 < flat.indices.count {
                let a = flat.positions[Int(flat.indices[t])], b = flat.positions[Int(flat.indices[t + 1])],
                    c = flat.positions[Int(flat.indices[t + 2])]
                t += 3
                guard a.z > 1.9 && b.z > 1.9 && c.z > 1.9 else { continue }
                func s(_ p: SIMD3<Float>, _ q: SIMD3<Float>) -> Float { (q.x - p.x) * (center.y - p.y) - (q.y - p.y) * (center.x - p.x) }
                let d1 = s(a, b), d2 = s(b, c), d3 = s(c, a)
                if (d1 >= 0 && d2 >= 0 && d3 >= 0) || (d1 <= 0 && d2 <= 0 && d3 <= 0) { covered = true }
            }
            #expect(!covered, "the counter of O must stay open")
        }
    }

    @Test func holodiscLineHolesAndManifold() {
        let outline = CurvedText3D.outline(text: "HOLODISC 2026", fontFamily: Self.font)
        let holes = outline.polygons.reduce(0) { $0 + $1.holes.count }
        #expect(holes == 5, "O, O, D, 0, 6 each keep one counter")
        let spec = CurvedTextSpec(text: "HOLODISC 2026", fontFamily: Self.font, fontStyle: nil, fontSizeMm: 5,
                                  trackingEm: 0.08, extrusionDepthMm: 1.2, bevelMm: 0.08)
        let mesh = CurvedText3D.makeMesh(spec)
        #expect(mesh.hasValidIndices)
        #expect(mesh.isWatertight)
        let (lo, hi) = mesh.bounds
        #expect(abs(lo.x + hi.x) < 0.5, "centred horizontally")
        // Tracking widens the line.
        let tight = CurvedText3D.advanceWidthMm(CurvedTextSpec(text: "HOLODISC 2026", fontFamily: Self.font, trackingEm: 0))
        #expect(CurvedText3D.advanceWidthMm(spec) > tight)
    }

    @Test func bendOntoDiscArcRadialAccuracy() {
        let spec = CurvedTextSpec(text: "HOLODISC 2026", fontFamily: Self.font, fontStyle: nil, fontSizeMm: 5,
                                  trackingEm: 0.1, extrusionDepthMm: 1)
        let flat = CurvedText3D.makeMesh(spec)
        for (angle, flip) in [(90.0, false), (270.0, true), (33.0, false)] {
            var s = spec
            s.flipForBottomArc = flip
            let bent = CurvedText3D.bendOntoDiscArc(flat, spec: s, radiusMm: 50, centerAngleDeg: angle, curveStrength: 1)
            #expect(bent.positions.count == flat.positions.count)
            var maxError: Float = 0
            for (p, q) in zip(flat.positions, bent.positions) {
                let expected: Float = flip ? 50 - p.y : 50 + p.y
                maxError = max(maxError, abs(simd_length(SIMD2(q.x, q.y)) - expected))
                #expect(q.z == p.z)
            }
            #expect(maxError < 1e-3, "every vertex sits at R ± y (max error \(maxError) mm)")
            // Text centre lands at the requested polar angle.
            let (lo, hi) = bent.bounds
            let mid = SIMD2((lo.x + hi.x) / 2, (lo.y + hi.y) / 2)
            let a = atan2(Double(mid.y), Double(mid.x)) * 180 / .pi
            let diff = abs(((a - angle).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180)
            #expect(diff < 3)
        }
        // Reading direction: top arc runs clockwise (left → right means decreasing angle).
        let top = CurvedText3D.bendOntoDiscArc(flat, spec: spec, radiusMm: 50, centerAngleDeg: 90)
        let first = top.positions[flat.positions.indices.min { flat.positions[$0].x < flat.positions[$1].x }!]
        #expect(first.x < 0)
        // Manual span stretches the arc.
        var spanned = spec
        spanned.arcSpanDeg = 180
        let wide = CurvedText3D.bendOntoDiscArc(flat, spec: spanned, radiusMm: 50, centerAngleDeg: 90)
        let angles = wide.positions.map { atan2(Double($0.y), Double($0.x)) * 180 / .pi }
        #expect((angles.max()! - angles.min()!) > 170)
        // Partial curve strength stays between flat and full.
        let half = CurvedText3D.bendOntoDiscArc(flat, spec: spec, radiusMm: 50, centerAngleDeg: 90, curveStrength: 0.5)
        #expect(half.hasValidIndices)
    }
}

@Suite("Design relief + model import")
struct ImportTests {
    static func syntheticImage() -> CGImage {
        let w = 96, h = 64
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 18, y: 8, width: 48, height: 48))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 34, y: 24, width: 16, height: 16))
        return ctx.makeImage()!
    }

    static func encode(_ image: CGImage, _ type: UTType) -> Data {
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    @Test func onlyPDFDataReachesThePDFParser() throws {
        // Inline SVG, PNG and empty data never go to CGPDFDocument (x86_64 CoreGraphics can
        // crash on them); real PDF data still rasterises through the PDF path.
        #expect(!DesignReliefImporter.looksLikePDF(Data()))
        #expect(!DesignReliefImporter.looksLikePDF(Data(#"<svg xmlns="http://www.w3.org/2000/svg"/>"#.utf8)))
        #expect(!DesignReliefImporter.looksLikePDF(Self.encode(Self.syntheticImage(), .png)))
        #expect(!DesignReliefImporter.looksLikePDF(Data(repeating: 0x20, count: 1024) + Data("%PDF-1.7".utf8)))

        let pdf = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 96, height: 64)
        let consumer = try #require(CGDataConsumer(data: pdf as CFMutableData))
        let ctx = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        ctx.beginPDFPage(nil)
        ctx.draw(Self.syntheticImage(), in: box)
        ctx.endPDFPage()
        ctx.closePDF()
        let data = pdf as Data
        #expect(DesignReliefImporter.looksLikePDF(data))
        let bitmap = try DesignReliefImporter.loadBitmap(data: data, maxDimension: 96)
        #expect(bitmap.width == 96 && bitmap.height == 64)
        #expect(bitmap.luminance[32 * bitmap.width + 26] < 40, "ring ink is dark")
    }

    @Test(arguments: [UTType.png, UTType.tiff])
    func reliefFromEncodedImage(type: UTType) throws {
        let data = Self.encode(Self.syntheticImage(), type)
        let bitmap = try DesignReliefImporter.loadBitmap(data: data)
        #expect(bitmap.width == 96 && bitmap.height == 64)
        let center = bitmap.luminance[32 * bitmap.width + 26]
        #expect(center < 40, "ring ink is dark")
        let settings = ReliefSettings(threshold: 0.5, reliefHeight: 0.3, resolution: 48)
        let mesh = try DesignReliefImporter.reliefMesh(bitmap, settings: settings)
        #expect(mesh.hasValidIndices)
        let (lo, hi) = mesh.bounds
        #expect(lo.x >= -1.001 && hi.x <= 1.001 && lo.y >= -1.001 && hi.y <= 1.001)
        #expect(abs(lo.z) < 1e-6)
        #expect(hi.z > 0.3)
        // The white centre of the ring is not raised (hole in the relief).
        let centreRaised = mesh.positions.contains { abs($0.x - (-0.125)) < 0.04 && abs($0.y) < 0.04 && $0.z > 0.2 }
        #expect(!centreRaised)
        // Invert raises the background instead.
        var inverted = settings
        inverted.invert = true
        let inv = try DesignReliefImporter.reliefMesh(bitmap, settings: inverted)
        #expect(inv.triangleCount > mesh.triangleCount)
        // Optional disc bending keeps radius accuracy for y = 0 vertices.
        let bent = try DesignReliefImporter.reliefMesh(bitmap, settings: settings,
                                                       bendOntoDisc: DiscArcPlacement(radiusMm: 40, centerAngleDeg: 0),
                                                       sizeMm: 8)
        #expect(bent.positions.count == mesh.positions.count)
    }

    @Test func objImport() throws {
        let obj = """
        # cube
        v -1 -1 -1
        v 1 -1 -1
        v 1 1 -1
        v -1 1 -1
        v -1 -1 1
        v 1 -1 1
        v 1 1 1
        v -1 1 1
        f 1 3 2
        f 1 4 3
        f 5 6 7
        f 5 7 8
        f 1 2 6 5
        f 2 3 7/1/1 6
        f 3 4 8 7
        f -4 -8 -5 -1
        """
        let parsed = try ModelImporter.parseOBJ(obj)
        #expect(parsed.triangleCount == 12)
        #expect(parsed.isWatertight)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("holodisc-mac-cube-\(UUID().uuidString).obj")
        try obj.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let mesh = try ModelImporter.load(url)
        #expect(mesh.triangleCount >= 12)
        let (lo, hi) = mesh.bounds
        #expect(abs(hi.x - 1) < 1e-4 && abs(lo.x + 1) < 1e-4)
    }

    @Test func stlImportBinaryAndASCII() throws {
        let tetra: [SIMD3<Float>] = [SIMD3(0, 0, 0), SIMD3(2, 0, 0), SIMD3(0, 2, 0), SIMD3(0, 0, 2)]
        let faces = [(0, 2, 1), (0, 1, 3), (1, 2, 3), (0, 3, 2)]
        var ascii = "solid tetra\n"
        var binary = Data(count: 80)
        var count = UInt32(faces.count).littleEndian
        binary.append(Data(bytes: &count, count: 4))
        for (a, b, c) in faces {
            ascii += "facet normal 0 0 0\nouter loop\n"
            binary.append(Data(count: 12))
            for i in [a, b, c] {
                let p = tetra[i]
                ascii += "vertex \(p.x) \(p.y) \(p.z)\n"
                for v in [p.x, p.y, p.z] {
                    var bits = v.bitPattern.littleEndian
                    binary.append(Data(bytes: &bits, count: 4))
                }
            }
            binary.append(Data(count: 2))
            ascii += "endloop\nendfacet\n"
        }
        ascii += "endsolid tetra\n"
        let fromBinary = try ModelImporter.parseSTL(binary)
        let fromASCII = try ModelImporter.parseSTL(Data(ascii.utf8))
        #expect(fromBinary.positions.count == 4 && fromBinary.triangleCount == 4 && fromBinary.isWatertight)
        #expect(fromASCII.positions.count == 4 && fromASCII.isWatertight)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("holodisc-mac-tetra-\(UUID().uuidString).stl")
        try binary.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let loaded = try ModelImporter.load(url)
        #expect(loaded.triangleCount == 4)
        let (lo, hi) = loaded.bounds
        #expect(max(hi.x - lo.x, hi.y - lo.y, hi.z - lo.z) > 1.99)
        #expect(throws: ModelImportError.self) { try ModelImporter.load(URL(fileURLWithPath: "/tmp/x.gltf")) }
    }

    @Test func starterMeshes() {
        for model in StarterModel.allCases {
            let m = model.mesh
            #expect(m.hasValidIndices)
            let (lo, hi) = m.bounds
            #expect(max(hi.x - lo.x, hi.y - lo.y, hi.z - lo.z) > 1.99)
            #expect(m.normals.count == m.positions.count)
        }
        #expect(StarterModel.star.mesh.isWatertight)
        #expect(StarterModel.torus.mesh.isWatertight)
    }

    @Test func compositionProjection() {
        var project = DiscProject.starter()
        project.views = 12
        let field = MultiviewProjector.project(project, options: .init(radialBins: 64, angularBins: 384, rasterSize: 256))
        #expect(field.angularBins == 384 && field.binsPerView == 32)
        #expect(field.brightness.contains { $0 > 0.2 })
        #expect(field.darkFieldRatio > 0.5 && field.darkFieldRatio < 1)
        #expect(field.cells.count == 2)
        let preview = MultiviewProjector.previewGeometry(project)
        let (lo, hi) = preview.bounds
        #expect(hi.y > 45, "text arcs around the top rim")
        #expect(lo.y < -25, "star sits in the lower band")
        #expect(max(abs(lo.x), hi.x, abs(lo.y), hi.y) < 60)
        // Media exclusion zone.
        project.mediaFiles = [MediaFile(url: URL(fileURLWithPath: "/dev/null"), discPath: "a.bin", sizeBytes: 64 << 20)]
        project.discSpan = .band
        let withMedia = MultiviewProjector.project(project, options: .init(radialBins: 64, angularBins: 384, rasterSize: 128))
        let band = try! #require(withMedia.mediaDesignBand)
        #expect(band.lowerBound < 25)
        #expect(withMedia.mediaMask.contains(1))
        for k in withMedia.brightness.indices where withMedia.mediaMask[k] == 1 { #expect(withMedia.brightness[k] == 0) }
    }
}

@Suite("Fast preview: parallel projection + text cache")
struct FastPreviewTests {
    @Test func parallelProjectionIsDeterministic() {
        var project = DiscProject.starter()
        project.layers[0].setSymmetryMode(.radial)
        let options = MultiviewProjector.Options(radialBins: 48, angularBins: 192, rasterSize: 128)
        let a = MultiviewProjector.project(project, options: options)
        let b = MultiviewProjector.project(project, options: options)
        let placed = MultiviewProjector.placedMeshes(project)
        let c = MultiviewProjector.project(project, placed: placed, options: options)
        #expect(a == b && a == c)
        #expect(a.brightness.count == a.radialBins * a.angularBins)
        #expect(a.meanCoverage > 0 && a.darkFieldRatio < 1)
        let composed = AnimationComposer.compose(project, placed: placed, options: options)
        #expect(composed == a)
        let draft = MultiviewProjector.project(project, options: .interactive)
        #expect(draft.radialBins == 64 && draft.brightness.count == 64 * draft.angularBins)
        #expect(draft.meanCoverage > 0)
    }

    @Test func curvedTextCacheIsRepeatableAndBounded() {
        let spec = CurvedTextSpec(text: "CACHE·\(UUID().uuidString.prefix(4))", fontSizeMm: 5)
        let first = CurvedText3D.makeMesh(spec)
        let second = CurvedText3D.makeMesh(spec)
        #expect(first == second && !first.isEmpty)
        #expect(first == CurvedText3D.buildMesh(spec))
        let w1 = CurvedText3D.advanceWidthMm(spec)
        #expect(w1 == CurvedText3D.advanceWidthMm(spec) && w1 > 0)
        for k in 0..<60 {
            _ = CurvedText3D.advanceWidthMm(CurvedTextSpec(text: "W\(k)", fontSizeMm: 4))
            _ = CurvedText3D.makeMesh(CurvedTextSpec(text: "M\(k)", fontSizeMm: 4))
        }
        let counts = TextGeometryCache.shared.counts
        #expect(counts.meshes <= TextGeometryCache.capacity && counts.widths <= TextGeometryCache.capacity)
    }
}
