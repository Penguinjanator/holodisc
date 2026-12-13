#if HOLODISC_MONOREPO_FORMAT
import Foundation
import HoloDiscCore
import HoloDiscFormat
import Testing

@Suite("HoloDiscFormat Cross-Compatibility with HoloDiscCore.ProjectStore")
struct HoloDiscFormatRoundTripTests {
    @Test("HoloDiscGiftBuilder + HoloDiscBundleCodec loads cleanly via ProjectStore.load(from:)")
    func wishboxExportLoadsIntoHoloDiscStudioProjectStore() throws {
        let width = 32
        let height = 32
        let count = width * height
        var luminance = [UInt8](repeating: 0, count: count)
        var alpha = [UInt8](repeating: 0, count: count)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                luminance[i] = UInt8((x * 7 + y * 5) % 256)
                alpha[i] = (x + y).isMultiple(of: 2) ? 255 : 180
            }
        }

        let bitmap = HoloDiscBitmap(width: width, height: height, luminance: luminance, alpha: alpha)
        let bundleDoc = HoloDiscGiftBuilder.makeDocument(
            title: "Solar Gift",
            authorName: "Cosmo",
            note: "Etched optically.",
            bitmap: bitmap
        )

        let dir = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-format-roundtrip-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let packageURL = dir.appending(path: "\(HoloDiscBundleCodec.slug(bundleDoc.title)).holodisc", directoryHint: .isDirectory)
        try HoloDiscBundleCodec.write(bundleDoc, to: packageURL)

        let loaded = try ProjectStore.load(from: packageURL)
        let project = loaded.project

        #expect(project.title == "Solar Gift")
        #expect(project.layers.count == 3)

        guard case .design2D(let decodedBitmap, let relief) = project.layers[0].content else {
            Issue.record("Expected layer 0 to be .design2D")
            return
        }
        #expect(decodedBitmap.width == width)
        #expect(decodedBitmap.height == height)
        #expect(decodedBitmap.luminance == luminance)
        #expect(decodedBitmap.alpha == alpha)
        #expect(relief.invert == true)
        #expect(project.layers[0].fillMode == .cover)

        guard case .curvedText3D(let topText) = project.layers[1].content else {
            Issue.record("Expected layer 1 to be .curvedText3D title")
            return
        }
        #expect(topText.text == "Solar Gift")
        #expect(!topText.flipForBottomArc)

        guard case .curvedText3D(let fromText) = project.layers[2].content else {
            Issue.record("Expected layer 2 to be .curvedText3D author")
            return
        }
        #expect(fromText.text == "FROM COSMO")
        #expect(fromText.flipForBottomArc)
    }
}
#endif
