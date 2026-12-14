import Foundation
import Testing
@testable import HoloDiscCore

// MARK: - Fixtures

/// A scratch folder of its own for one test; `remove()` it in a `defer`.
private struct StoreScratch {
    let dir: URL

    init(_ topic: String) throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "holodisc-\(topic)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: dir)
    }

    /// `<dir>/<name>.holodisc`; nothing is created.
    func package(_ name: String = "Disc") -> URL {
        dir.appending(path: "\(name).holodisc")
    }

    /// A store whose data lives in this folder.
    var store: ProjectStore {
        ProjectStore(baseDirectory: dir.appending(path: "Support", directoryHint: .isDirectory))
    }
}

/// SplitMix64: the same "random" projects on every run.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private enum Sample {
    /// 2026-12-08T09:15:30Z — whole seconds, which is what `project.json` keeps.
    static let savedAt = Date(timeIntervalSince1970: 1_796_721_330)

    /// Two triangles on four vertices, with hand-set normals that recalculation would not give.
    static let quad = TriangleMesh(
        positions: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(1, 1, 0.5), SIMD3(0, 1, -2)],
        normals: [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, -1), SIMD3(0.5, 0.5, 0)],
        indices: [0, 1, 2, 0, 2, 3])

    static func bitmap(_ width: Int, _ height: Int, seed: Int) -> DesignBitmap {
        let count = width * height
        return DesignBitmap(width: width, height: height,
                            luminance: (0..<count).map { UInt8(truncatingIfNeeded: $0 * 7 + seed) },
                            alpha: (0..<count).map { UInt8(truncatingIfNeeded: 255 - $0 * 3 - seed) })
    }

    /// Every field off its default. Layers: 0 star mesh, 1 bitmap, 2 curved text on the bottom arc,
    /// 3 radial array, 4 kaleidoscope. The flipbook is bound to layer 1; both media files exist in `dir`.
    static func richProject(mediaIn dir: URL) throws -> DiscProject {
        let folder = dir.appending(path: "Media files", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clip = folder.appending(path: "clip one.mov")
        let song = folder.appending(path: "Ünïcødé ✨ 日本語.flac")
        try Data(repeating: 0x5A, count: 1234).write(to: clip)
        try Data("not really audio".utf8).write(to: song)

        let star = DiscLayer(name: "Star", content: .model3D(ProceduralMeshes.star()), radiusMm: 40, angleDeg: 270,
                             scale: 11, depthScale: 0.6)
        let relief = ReliefSettings(threshold: 0.42, invert: true, reliefHeight: 0.31, baseThickness: 0.05,
                                    resolution: 128, softness: 0.11)
        let art = DiscLayer(name: "Cover art", content: .design2D(bitmap(7, 5, seed: 3), relief), radiusMm: 33.5,
                            angleDeg: 181.25, scale: 14.5, rotationDeg: -12.5, depthScale: 0.1 + 0.2,
                            curveAroundDisc: true, curveStrength: 0.35, isVisible: false, carrierPeriodUm: 1.07)
        let spec = CurvedTextSpec(text: "SIDE B · 2026", fontFamily: "Avenir Next", fontStyle: "Heavy", fontSizeMm: 4.4,
                                  trackingEm: 0.15, extrusionDepthMm: 2.1, bevelMm: 0.2, arcSpanDeg: 140,
                                  flipForBottomArc: true)
        let text = DiscLayer(name: "Rim text", content: .curvedText3D(spec), radiusMm: 52, angleDeg: 270, scale: 1,
                             curveAroundDisc: true, curveStrength: 0.9, carrierPeriodUm: 1.02)
        let ring = DiscLayer(name: "Crystal ring", content: .model3D(ProceduralMeshes.crystal()), radiusMm: 46,
                             scale: 4, repeatCount: 5)
        let torus = ProceduralMeshes.torus(segments: 12, sides: 6)
        let kaleidoscope = DiscLayer(name: "Kaleidoscope", content: .model3D(torus), radiusMm: 28, scale: 6,
                                     repeatCount: 8, symmetryMode: .kaleidoscope)

        let media = try MediaFile.collect(clip, under: "Video")
            + [MediaFile(url: song, discPath: "Audio/B-sides/01.flac", sizeBytes: 16)]
        var project = DiscProject(title: "MIDNIGHT MIXTAPE", layers: [star, art, text, ring, kaleidoscope],
                                  mediaFiles: media, mediaPosition: .outer, views: 24, lightElevationDeg: 41.5,
                                  lightAzimuthDeg: 137.25, discSpan: .halfDisc, renderStyle: .stereoParallax3D,
                                  mediaPreset: .ritekHTL, spiralShearTrimDeg: 18.5, trimUnusedOuterMargin: true)
        project.animation.mode = .tiltFlipbook
        project.animation.preset = .wave
        project.animation.frameCount = 3
        project.animation.illuminant = .phoneLED
        project.animation.flipbook = Flipbook(name: "Loop", frames: (1...3).map { bitmap(4, 3, seed: $0 * 40) },
                                              layerID: art.id)
        return project
    }

    /// Small and quick: layers 0 mesh, 1 bitmap, 2 text; a two-frame flipbook; one media file that
    /// need not exist. Four asset files.
    static func compactProject() -> DiscProject {
        let design = DiscLayer(name: "Design", content: .design2D(bitmap(3, 2, seed: 1), ReliefSettings()))
        let layers = [DiscLayer(name: "Model", content: .model3D(quad)), design,
                      DiscLayer(name: "Text", content: .curvedText3D(CurvedTextSpec(text: "HELLO")))]
        let clip = URL(filePath: "/Volumes/Clips/intro.mov", directoryHint: .notDirectory)
        var project = DiscProject(layers: layers,
                                  mediaFiles: [MediaFile(url: clip, discPath: "Video/intro.mov", sizeBytes: 123)])
        project.animation.flipbook = Flipbook(name: "Loop", frames: [bitmap(2, 2, seed: 5), bitmap(2, 2, seed: 6)],
                                              layerID: design.id)
        return project
    }

    /// A text layer put into exactly this symmetry state, including the ones the initialiser normalises
    /// away but the editor can reach (a mirror that still carries a copy count, a radial array of one).
    static func layer(mode: SymmetryMode, count: Int) -> DiscLayer {
        let name = "\(mode.rawValue) × \(count)"
        var layer = DiscLayer(name: name, content: .curvedText3D(CurvedTextSpec(text: name)))
        layer.symmetryMode = .none
        layer.repeatCount = count
        layer.symmetryMode = mode
        return layer
    }

    /// Any project at all: every number, string, option and blob drawn from `seed`.
    static func randomProject(seed: UInt64) -> DiscProject {
        var rng = SeededGenerator(state: seed)
        let alphabet = Array("aZ9 _-./\\\"'{}[]:,#?%\n\tüé✨日本·“”")
        func pick<T>(_ values: [T]) -> T { values[Int.random(in: values.indices, using: &rng)] }
        func flip() -> Bool { Bool.random(using: &rng) }
        func string() -> String { String((0..<Int.random(in: 0...12, using: &rng)).map { _ in pick(alphabet) }) }
        func bytes(_ count: Int) -> [UInt8] { (0..<count).map { _ in UInt8.random(in: 0...255, using: &rng) } }
        func double() -> Double {
            while true {
                let value = Double(bitPattern: rng.next())
                if value.isFinite { return value }
            }
        }
        func float() -> Float {
            while true {
                let value = Float(bitPattern: UInt32(truncatingIfNeeded: rng.next()))
                if value.isFinite { return value }
            }
        }
        func uuid() -> UUID {
            var raw = UUID().uuid
            let random = bytes(16)
            withUnsafeMutableBytes(of: &raw) { $0.copyBytes(from: random) }
            return UUID(uuid: raw)
        }
        func bitmap() -> DesignBitmap {
            let width = Int.random(in: 1...9, using: &rng), height = Int.random(in: 1...9, using: &rng)
            return DesignBitmap(width: width, height: height, luminance: bytes(width * height),
                                alpha: bytes(width * height))
        }
        func vectors(_ count: Int) -> [SIMD3<Float>] { (0..<count).map { _ in SIMD3(float(), float(), float()) } }
        func mesh() -> TriangleMesh {
            let vertices = Int.random(in: 0...24, using: &rng)
            let corners = vertices == 0 ? 0 : 3 * Int.random(in: 0...30, using: &rng)
            let indices = (0..<corners).map { _ in UInt32.random(in: 0..<UInt32(vertices), using: &rng) }
            return TriangleMesh(positions: vectors(vertices), normals: vectors(vertices), indices: indices)
        }
        func layer() -> DiscLayer {
            let content: LayerContent
            switch Int.random(in: 0..<3, using: &rng) {
            case 0:
                content = .model3D(mesh())
            case 1:
                let relief = ReliefSettings(threshold: double(), invert: flip(), reliefHeight: double(),
                                            baseThickness: double(), resolution: Int(truncatingIfNeeded: rng.next()),
                                            softness: double())
                content = .design2D(bitmap(), relief)
            default:
                content = .curvedText3D(CurvedTextSpec(
                    text: string(), fontFamily: string(), fontStyle: flip() ? string() : nil, fontSizeMm: double(),
                    trackingEm: double(), extrusionDepthMm: double(), bevelMm: double(),
                    arcSpanDeg: flip() ? double() : nil, flipForBottomArc: flip()))
            }
            var layer = DiscLayer(id: uuid(), name: string(), content: content, radiusMm: double(), angleDeg: double(),
                                  scale: double(), rotationDeg: double(), yaw3DDeg: double(), pitch3DDeg: double(),
                                  roll3DDeg: double(), depthScale: double(), curveAroundDisc: flip(),
                                  curveStrength: double(), isVisible: flip(), carrierPeriodUm: double())
            layer.symmetryMode = .none
            layer.repeatCount = Int.random(in: DiscLayer.repeatRange, using: &rng)
            layer.symmetryMode = pick(SymmetryMode.allCases)
            return layer
        }
        func media() -> MediaFile {
            let depth = Int.random(in: 0...3, using: &rng)
            let path = "/" + (0...depth).map { _ in "f" + string() }.joined(separator: "/")
            return MediaFile(id: uuid(), url: URL(filePath: path, directoryHint: .notDirectory), discPath: string(),
                             sizeBytes: Int64(truncatingIfNeeded: rng.next()))
        }
        var project = DiscProject(
            title: string(), layers: (0..<Int.random(in: 0...5, using: &rng)).map { _ in layer() },
            mediaFiles: (0..<Int.random(in: 0...3, using: &rng)).map { _ in media() },
            mediaPosition: flip() ? .inner : .outer, views: Int(truncatingIfNeeded: rng.next()),
            lightElevationDeg: double(), lightAzimuthDeg: double(), discSpan: pick(DiscSpan.allCases),
            renderStyle: pick(HologramRenderStyle.allCases), mediaPreset: pick(BluRayMediaPreset.allCases),
            spiralShearTrimDeg: double(), trimUnusedOuterMargin: flip())
        project.animation.mode = pick([DiscAnimationMode.static3D, .tiltFlipbook, .turntable])
        project.animation.preset = flip() ? pick(MotionPreset.allCases) : nil
        project.animation.frameCount = Int(truncatingIfNeeded: rng.next())
        project.animation.illuminant = pick(Illuminant.allCases)
        if flip() {
            let frames = (0..<Int.random(in: 0...4, using: &rng)).map { _ in bitmap() }
            project.animation.flipbook = Flipbook(name: string(), frames: frames, layerID: uuid())
        }
        return project
    }
}

/// Looks at packages, and damages them, behind the store's back.
private enum Package {
    static func json(of package: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: package.appending(path: "project.json"))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// Rewrites `project.json` after `change` edited its parsed form.
    static func edit(_ package: URL, _ change: (inout [String: Any]) throws -> Void) throws {
        var object = try json(of: package)
        try change(&object)
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            .write(to: package.appending(path: "project.json"))
    }

    static func editLayer(_ index: Int, of package: URL, _ change: (inout [String: Any]) -> Void) throws {
        try edit(package) { json in
            var layers = try #require(json["layers"] as? [[String: Any]])
            change(&layers[index])
            json["layers"] = layers
        }
    }

    static func editAnimation(of package: URL, _ change: (inout [String: Any]) -> Void) throws {
        try edit(package) { json in
            var animation = try #require(json["animation"] as? [String: Any])
            change(&animation)
            json["animation"] = animation
        }
    }

    /// Swaps one piece of `project.json` text for another, which must already be valid JSON text.
    static func replace(_ old: String, with new: String, inProjectFileOf package: URL) throws {
        let file = package.appending(path: "project.json")
        let text = try String(contentsOf: file, encoding: .utf8)
        try #require(text.contains(old), "project.json has no \(old) to replace")
        try Data(text.replacingOccurrences(of: old, with: new).utf8).write(to: file)
    }

    /// Every file below `root` by its relative path.
    static func files(in root: URL) throws -> [String: Data] {
        var files: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
            let url = root.appending(path: path)
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                files[path] = try Data(contentsOf: url)
            }
        }
        return files
    }

    /// Names directly inside `directory`, hidden ones included, sorted.
    static func names(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }

    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    static func modified(_ url: URL) throws -> Date? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }

    static func setModified(_ date: Date, of url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    /// Empty folders named `<name>.holodisc`, which is all the recent-projects list looks at.
    static func makeEmpty(_ names: [String], in directory: URL) throws -> [URL] {
        try names.map { name in
            let url = directory.appending(path: "\(name).holodisc")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
    }
}

private extension DiscLayer {
    var storedMesh: TriangleMesh? {
        if case .model3D(let mesh) = content { mesh } else { nil }
    }

    var storedBitmap: DesignBitmap? {
        if case .design2D(let bitmap, _) = content { bitmap } else { nil }
    }

    var meshReference: String { "assets/mesh-\(id.uuidString).bin" }
    var bitmapReference: String { "assets/bitmap-\(id.uuidString).bin" }
}

/// The reason of the `.corrupt` error about `file` that `body` throws; nil, and an issue, for anything else.
private func corruptReason(in file: String, sourceLocation: SourceLocation = #_sourceLocation,
                           _ body: () throws -> Void) -> String? {
    do {
        try body()
        Issue.record("Nothing was thrown; expected .corrupt for “\(file)”.", sourceLocation: sourceLocation)
    } catch {
        if case ProjectStoreError.corrupt(let found, let reason) = error, found == file { return reason }
        Issue.record("Expected .corrupt for “\(file)”, but got \(error).", sourceLocation: sourceLocation)
    }
    return nil
}

/// The message of the `.writeFailed` error that `body` throws; nil, and an issue, for anything else.
private func writeFailure(sourceLocation: SourceLocation = #_sourceLocation, _ body: () throws -> Void) -> String? {
    do {
        try body()
        Issue.record("Nothing was thrown; expected .writeFailed.", sourceLocation: sourceLocation)
    } catch {
        if case ProjectStoreError.writeFailed(let message) = error { return message }
        Issue.record("Expected .writeFailed, but got \(error).", sourceLocation: sourceLocation)
    }
    return nil
}

// MARK: - Round trip

@Suite("ProjectStore: a saved project comes back exactly")
struct ProjectStoreRoundTripTests {
    @Test func groupArrayPreservesLocalSymmetryAndRoundTrips() throws {
        let scratch = try StoreScratch("group-array")
        defer { scratch.remove() }
        let first = DiscLayer(name: "Pair", content: .model3D(Sample.quad),
                              radiusMm: 35, angleDeg: 20, rotationDeg: 12, symmetryMode: .mirrorX)
        let second = DiscLayer(name: "Accent", content: .model3D(Sample.quad),
                               radiusMm: 44, angleDeg: 32, rotationDeg: -5)
        let cover = DiscLayer(name: "Background", content: .model3D(Sample.quad), fillMode: .cover)
        let original = DiscProject(layers: [first, second, cover])
        var project = original
        let single = project.groupLayers([first.id])
        let withCover = project.groupLayers([first.id, cover.id])
        #expect(!single && !withCover)
        #expect(project == original)
        let grouped = project.groupLayers([first.id, second.id])
        #expect(grouped)
        let id = try #require(project.layers[0].group?.id)
        let before = MultiviewProjector.PlacedMeshIdentity(project.layers[0])
        project.updateGroup(id, repeatCount: 4, spacing: 0.5)
        let pair = project.layers[0]
        let accent = project.layers[1]
        #expect(pair.group == accent.group)
        #expect(pair.arrayAnglesDeg == [20, 160, 65, 205, 110, 250, 155, 295])
        #expect(accent.arrayAnglesDeg == [32, 77, 122, 167])
        #expect(pair.symmetryInstances[3].mirrorLocalX)
        #expect(pair.symmetryInstances[3].rotationDeg == -12)
        #expect(pair.placedMesh().indices.count == first.placedMesh().indices.count * 4)
        #expect(before != MultiviewProjector.PlacedMeshIdentity(pair))
        #expect(project.layers[2] == cover)
        try ProjectStore.save(project, to: scratch.package())
        var loaded = try ProjectStore.load(from: scratch.package()).project
        #expect(loaded == project)
        loaded.ungroup(id)
        #expect(loaded == original)
        project.layers.remove(at: 1)
        project.normalizeGroups()
        #expect(project.layers == [first, cover])
    }

    @Test func groupArrayDeduplicatesOverlappingLocalCopies() {
        var layer = DiscLayer(name: "Dots", content: .model3D(Sample.quad),
                              angleDeg: 0, repeatCount: 2, symmetryMode: .radial)
        layer.group = LayerGroup(repeatCount: 4)
        #expect(layer.arrayAnglesDeg == [0, 180, 90, 270])
        let bounded = LayerGroup(repeatCount: Int.max, spacing: -2)
        #expect(bounded.repeatCount == 16)
        #expect(bounded.spacing == 0.15)
    }

    @Test func richProjectComesBackExactly() throws {
        let scratch = try StoreScratch("roundtrip")
        defer { scratch.remove() }
        let project = try Sample.richProject(mediaIn: scratch.dir)
        let url = scratch.package("Midnight Mixtape")

        try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)
        let document = try ProjectStore.load(from: url)

        #expect(document.project == project)
        #expect(document.savedAt == Sample.savedAt)
        #expect(document.schemaVersion == 1)
        // Piece by piece as well, so that a failure names what was lost.
        let loaded = document.project
        #expect(loaded.layers.map(\.id) == project.layers.map(\.id))
        for (back, original) in zip(loaded.layers, project.layers) {
            #expect(back == original, "layer “\(original.name)”")
        }
        #expect(loaded.layers[3].symmetryMode == .radial)
        #expect(loaded.layers[3].repeatCount == 5)
        #expect(loaded.layers[4].symmetryMode == .kaleidoscope)
        #expect(loaded.layers[4].repeatCount == 8)
        #expect(loaded.layers[2].textSpec?.flipForBottomArc == true)
        #expect(loaded.layers[2].textSpec?.arcSpanDeg == 140)
        #expect(loaded.animation == project.animation)
        #expect(loaded.animation.flipbook?.frames.count == 3)
        #expect(loaded.animation.flipbook?.layerID == project.layers[1].id)
        #expect(loaded.mediaFiles == project.mediaFiles)
        #expect(loaded.mediaFiles.map(\.sizeBytes) == [1234, 16])
        #expect(loaded.mediaFiles.allSatisfy { Package.exists($0.url) })
        #expect(loaded.discSpan == .halfDisc)
        #expect(loaded.renderStyle == .stereoParallax3D)
        #expect(loaded.mediaPreset == .ritekHTL)
        #expect(loaded.spiralShearTrimDeg == 18.5)
        #expect(loaded.trimUnusedOuterMargin == true)
        #expect(loaded.mediaPosition == .outer)
        #expect(loaded.views == 24)
        #expect(loaded.lightElevationDeg == 41.5)
        #expect(loaded.lightAzimuthDeg == 137.25)
    }

    @Test func packageHoldsProjectJSONAndOneFilePerAsset() throws {
        let scratch = try StoreScratch("layout")
        defer { scratch.remove() }
        let project = try Sample.richProject(mediaIn: scratch.dir)
        let url = scratch.package()
        try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)

        #expect(try Package.names(in: url) == ["assets", "project.json"])
        let meshLayers = [project.layers[0], project.layers[3], project.layers[4]]
        let art = project.layers[1]
        let frames = try #require(project.animation.flipbook?.frames)
        let expected = meshLayers.map(\.meshReference) + [art.bitmapReference]
            + frames.indices.map { "assets/flipbook-\($0).bin" }
        // Nothing else is in the package: the media files stay where they are.
        #expect(try Package.files(in: url).keys.sorted() == (expected + ["project.json"]).sorted())

        for layer in meshLayers {
            let mesh = try #require(layer.storedMesh)
            #expect(try Data(contentsOf: url.appending(path: layer.meshReference)) == ProjectStore.encodeMesh(mesh))
        }
        let bitmap = try #require(art.storedBitmap)
        #expect(try Data(contentsOf: url.appending(path: art.bitmapReference)) == ProjectStore.encodeBitmap(bitmap))
        for (index, frame) in frames.enumerated() {
            let file = url.appending(path: "assets/flipbook-\(index).bin")
            #expect(try Data(contentsOf: file) == ProjectStore.encodeBitmap(frame))
        }
        #expect(try Data(contentsOf: project.mediaFiles[0].url) == Data(repeating: 0x5A, count: 1234))
    }

    @Test func projectJSONFollowsTheDocumentedShape() throws {
        let scratch = try StoreScratch("json")
        defer { scratch.remove() }
        let project = try Sample.richProject(mediaIn: scratch.dir)
        let url = scratch.package()
        try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)
        let json = try Package.json(of: url)

        let keys: Set = ["schemaVersion", "savedAt", "title", "views", "lightElevationDeg", "lightAzimuthDeg",
                         "mediaPosition", "discSpan", "renderStyle", "mediaPreset", "spiralShearTrimDeg",
                         "trimUnusedOuterMargin", "stereoProjectionMode", "layers", "animation", "media"]
        #expect(Set(json.keys) == keys)
        #expect(json["schemaVersion"] as? Int == 1)
        let stamp = try #require(json["savedAt"] as? String)
        #expect(stamp == "2026-12-08T09:15:30Z")
        #expect(ISO8601DateFormatter().date(from: stamp) == Sample.savedAt)
        #expect(json["title"] as? String == "MIDNIGHT MIXTAPE")
        #expect(json["views"] as? Int == 24)
        #expect(json["lightElevationDeg"] as? Double == 41.5)
        #expect(json["lightAzimuthDeg"] as? Double == 137.25)
        #expect(json["mediaPosition"] as? String == "outer")
        #expect(json["discSpan"] as? String == "halfDisc")
        #expect(json["renderStyle"] as? String == "stereoParallax3D")
        #expect(json["mediaPreset"] as? String == "ritekHTL")
        #expect(json["spiralShearTrimDeg"] as? Double == 18.5)
        #expect(json["trimUnusedOuterMargin"] as? Bool == true)

        let layers = try #require(json["layers"] as? [[String: Any]])
        #expect(layers.map { $0["kind"] as? String } == ["model3D", "design2D", "curvedText3D", "model3D", "model3D"])
        #expect(layers.map { $0["id"] as? String } == project.layers.map(\.id.uuidString))
        #expect(layers.map { $0["name"] as? String } == project.layers.map(\.name))
        #expect(layers.map { $0["symmetryMode"] as? String } == ["none", "none", "none", "radial", "kaleidoscope"])
        #expect(layers.map { $0["repeatCount"] as? Int } == [1, 1, 1, 5, 8])
        #expect(layers.map { $0["radiusMm"] as? Double } == [40, 33.5, 52, 46, 28])
        #expect(layers.map { $0["isVisible"] as? Bool } == [true, false, true, true, true])
        #expect(layers.map { $0["curveAroundDisc"] as? Bool } == [false, true, true, false, false])
        #expect(layers[0]["mesh"] as? String == project.layers[0].meshReference)
        #expect(layers[0]["depthScale"] as? Double == 0.6)
        #expect(layers[0]["carrierPeriodUm"] as? Double == 1.19)
        #expect(layers[1]["bitmap"] as? String == project.layers[1].bitmapReference)
        let relief = try #require(layers[1]["relief"] as? [String: Any])
        let reliefKeys: Set = ["threshold", "invert", "reliefHeight", "baseThickness", "resolution", "softness"]
        #expect(Set(relief.keys) == reliefKeys)
        #expect(relief["threshold"] as? Double == 0.42)
        #expect(relief["resolution"] as? Int == 128)
        let text = try #require(layers[2]["text"] as? [String: Any])
        #expect(text["text"] as? String == "SIDE B · 2026")
        #expect(text["fontFamily"] as? String == "Avenir Next")
        #expect(text["arcSpanDeg"] as? Double == 140)
        #expect(text["flipForBottomArc"] as? Bool == true)
        // Each layer carries only its own kind of content, and that by reference.
        #expect(layers.map { $0["mesh"] != nil } == [true, false, false, true, true])
        #expect(layers.map { $0["bitmap"] != nil } == [false, true, false, false, false])
        #expect(layers.map { $0["relief"] != nil } == [false, true, false, false, false])
        #expect(layers.map { $0["text"] != nil } == [false, false, true, false, false])

        let animation = try #require(json["animation"] as? [String: Any])
        #expect(animation["mode"] as? String == "tiltFlipbook")
        #expect(animation["preset"] as? String == "wave")
        #expect(animation["frameCount"] as? Int == 3)
        #expect(animation["illuminant"] as? String == "phoneLED")
        let flipbook = try #require(animation["flipbook"] as? [String: Any])
        #expect(flipbook["name"] as? String == "Loop")
        #expect(flipbook["layerID"] as? String == project.layers[1].id.uuidString)
        #expect(flipbook["frames"] as? [String] == (0..<3).map { "assets/flipbook-\($0).bin" })

        let media = try #require(json["media"] as? [[String: Any]])
        #expect(media.map { $0["id"] as? String } == project.mediaFiles.map(\.id.uuidString))
        #expect(media.map { $0["url"] as? String } == project.mediaFiles.map(\.url.absoluteString))
        #expect(media.map { $0["discPath"] as? String } == ["Video/clip one.mov", "Audio/B-sides/01.flac"])
        #expect(media.map { $0["sizeBytes"] as? Int } == [1234, 16])

        // Readable in an editor: one key per line in sorted order, references and URLs unescaped.
        let source = try String(contentsOf: url.appending(path: "project.json"), encoding: .utf8)
        let positions = try keys.sorted().map { key in
            try #require(source.range(of: "\n  \"\(key)\" : ")?.lowerBound, "top-level “\(key)” on a line of its own")
        }
        #expect(positions == positions.sorted())
        #expect(source.contains("\"\(project.layers[0].meshReference)\""))
        #expect(!source.contains("\\/"))
    }

    @Test func everyFieldIsStoredOnItsOwn() throws {
        let scratch = try StoreScratch("fields")
        defer { scratch.remove() }
        let url = scratch.package()
        let base = Sample.compactProject()

        /// Changes one thing, saves, and expects exactly that back: a field the store dropped would
        /// come back as its default.
        func stored(_ field: String, sourceLocation: SourceLocation = #_sourceLocation,
                    _ change: (inout DiscProject) -> Void) throws {
            var project = base
            change(&project)
            #expect(project != base, "“\(field)”: the edit has to change the project", sourceLocation: sourceLocation)
            try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)
            let loaded = try ProjectStore.load(from: url).project
            #expect(loaded == project, "“\(field)” did not survive", sourceLocation: sourceLocation)
        }
        func mesh(_ project: inout DiscProject, _ change: (inout TriangleMesh) -> Void) {
            guard case .model3D(var mesh) = project.layers[0].content else { return }
            change(&mesh)
            project.layers[0].content = .model3D(mesh)
        }
        func design(_ project: inout DiscProject, _ change: (inout DesignBitmap, inout ReliefSettings) -> Void) {
            guard case .design2D(var bitmap, var relief) = project.layers[1].content else { return }
            change(&bitmap, &relief)
            project.layers[1].content = .design2D(bitmap, relief)
        }
        func text(_ project: inout DiscProject, _ change: (inout CurvedTextSpec) -> Void) {
            guard case .curvedText3D(var spec) = project.layers[2].content else { return }
            change(&spec)
            project.layers[2].content = .curvedText3D(spec)
        }

        try stored("title") { $0.title = "B-SIDES" }
        try stored("views") { $0.views = 31 }
        try stored("lightElevationDeg") { $0.lightElevationDeg = 12.75 }
        try stored("lightAzimuthDeg") { $0.lightAzimuthDeg = 301.5 }
        try stored("mediaPosition") { $0.mediaPosition = .outer }
        try stored("discSpan") { $0.discSpan = .quickRing }
        try stored("renderStyle") { $0.renderStyle = .stereoParallax3D }
        try stored("mediaPreset") { $0.mediaPreset = .verbatimMKM }
        try stored("spiralShearTrimDeg") { $0.spiralShearTrimDeg = 20 }
        try stored("trimUnusedOuterMargin") { $0.trimUnusedOuterMargin = true }
        try stored("stereoViewPreset") { $0.stereoViewPreset = .ultraBrightPair }
        try stored("stereoProjectionMode") { $0.stereoProjectionMode = .sectorUpright(sectorCount: 6) }

        try stored("animation.mode") { $0.animation.mode = .turntable }
        try stored("animation.preset") { $0.animation.preset = .orbit }
        try stored("animation.preset = nil") { $0.animation.preset = nil }
        try stored("animation.frameCount") { $0.animation.frameCount = 9 }
        try stored("animation.illuminant") { $0.animation.illuminant = .narrowband532 }
        try stored("flipbook.name") { $0.animation.flipbook?.name = "Blink" }
        try stored("flipbook.layerID") { $0.animation.flipbook?.layerID = UUID() }
        try stored("flipbook frame pixels") { $0.animation.flipbook?.frames[1].luminance[0] ^= 0xFF }
        try stored("flipbook frame order") { $0.animation.flipbook?.frames.swapAt(0, 1) }
        try stored("flipbook frame added") { $0.animation.flipbook?.frames.append(Sample.bitmap(5, 1, seed: 77)) }
        try stored("flipbook without frames") { $0.animation.flipbook?.frames = [] }
        try stored("flipbook removed") { $0.animation.flipbook = nil }

        try stored("layer.id") { $0.layers[0].id = UUID() }
        try stored("layer.name") { $0.layers[0].name = "Renamed “model”" }
        try stored("layer.radiusMm") { $0.layers[0].radiusMm = 17.125 }
        try stored("layer.angleDeg") { $0.layers[0].angleDeg = 33.3 }
        try stored("layer.scale") { $0.layers[0].scale = 2.5 }
        try stored("layer.rotationDeg") { $0.layers[0].rotationDeg = -45 }
        try stored("layer.yaw3DDeg") { $0.layers[0].yaw3DDeg = 60 }
        try stored("layer.pitch3DDeg") { $0.layers[0].pitch3DDeg = 22 }
        try stored("layer.roll3DDeg") { $0.layers[0].roll3DDeg = -15 }
        try stored("layer.depthScale") { $0.layers[0].depthScale = 0.1 + 0.2 }
        try stored("layer.zOffsetMm") { $0.layers[0].zOffsetMm = -14.0 }
        try stored("layer.curveAroundDisc") { $0.layers[0].curveAroundDisc = true }
        try stored("layer.curveStrength") { $0.layers[0].curveStrength = 0.25 }
        try stored("layer.isVisible") { $0.layers[0].isVisible = false }
        try stored("layer.carrierPeriodUm") { $0.layers[0].carrierPeriodUm = 0.98 }
        try stored("layer.repeatCount") { $0.layers[0].repeatCount = 7 }
        try stored("layer.symmetryMode") { $0.layers[0].symmetryMode = .quad }
        try stored("layer.symmetrySpacing") { $0.layers[0].symmetrySpacing = 0.65 }
        try stored("layer.fillMode") { $0.layers[0].fillMode = .cover }
        try stored("layer.coverZoom") { $0.layers[0].coverZoom = 1.75 }
        try stored("layer.coverOffsetXMm") { $0.layers[0].coverOffsetXMm = 12.5 }
        try stored("layer.coverOffsetYMm") { $0.layers[0].coverOffsetYMm = -8.25 }
        try stored("layer order") { $0.layers.swapAt(0, 2) }
        try stored("layer removed") { $0.layers.removeFirst() }
        try stored("layer duplicated") { $0.layers.append($0.layers[0]) }

        try stored("mesh position") { mesh(&$0) { $0.positions[2].z = -7.5 } }
        try stored("mesh normal") { mesh(&$0) { $0.normals[0] = SIMD3(0, 0.6, 0.8) } }
        try stored("mesh winding") { mesh(&$0) { $0.indices.swapAt(1, 2) } }
        try stored("mesh replaced") { mesh(&$0) { $0 = ProceduralMeshes.crystal() } }
        try stored("bitmap luminance") { design(&$0) { bitmap, _ in bitmap.luminance[5] ^= 0xFF } }
        try stored("bitmap alpha") { design(&$0) { bitmap, _ in bitmap.alpha[0] ^= 0xFF } }
        try stored("bitmap size") { design(&$0) { bitmap, _ in (bitmap.width, bitmap.height) = (2, 3) } }
        try stored("relief.threshold") { design(&$0) { _, relief in relief.threshold = 0.81 } }
        try stored("relief.invert") { design(&$0) { _, relief in relief.invert = true } }
        try stored("relief.reliefHeight") { design(&$0) { _, relief in relief.reliefHeight = 0.4 } }
        try stored("relief.baseThickness") { design(&$0) { _, relief in relief.baseThickness = 0.07 } }
        try stored("relief.resolution") { design(&$0) { _, relief in relief.resolution = 200 } }
        try stored("relief.softness") { design(&$0) { _, relief in relief.softness = 0 } }
        try stored("text.text") { text(&$0) { $0.text = "GOODBYE · “2026”" } }
        try stored("text.fontFamily") { text(&$0) { $0.fontFamily = "Futura" } }
        try stored("text.fontStyle") { text(&$0) { $0.fontStyle = "Condensed ExtraBold" } }
        try stored("text.fontStyle = nil") { text(&$0) { $0.fontStyle = nil } }
        try stored("text.fontSizeMm") { text(&$0) { $0.fontSizeMm = 7.25 } }
        try stored("text.trackingEm") { text(&$0) { $0.trackingEm = -0.02 } }
        try stored("text.extrusionDepthMm") { text(&$0) { $0.extrusionDepthMm = 3 } }
        try stored("text.bevelMm") { text(&$0) { $0.bevelMm = 0 } }
        try stored("text.arcSpanDeg") { text(&$0) { $0.arcSpanDeg = 212.5 } }
        try stored("text.flipForBottomArc") { text(&$0) { $0.flipForBottomArc = true } }

        try stored("media.id") { $0.mediaFiles[0].id = UUID() }
        try stored("media.url") { $0.mediaFiles[0].url = URL(filePath: "/Volumes/Other/b.mov") }
        try stored("media.discPath") { $0.mediaFiles[0].discPath = "Clips/Deep Folder/b.mov" }
        try stored("media.sizeBytes") { $0.mediaFiles[0].sizeBytes = 7_000_000_000 }
        try stored("media added") { $0.mediaFiles.append($0.mediaFiles[0]) }
        try stored("media removed") { $0.mediaFiles = [] }
    }

    /// A tripwire: a property added to the model is lost on every save until the store learns to write it.
    @Test func theModelHasNoPropertyTheStoreDoesNotKnow() {
        func properties(_ value: Any) -> [String] { Mirror(reflecting: value).children.compactMap(\.label).sorted() }
        let project = Sample.compactProject()
        let advice: Comment = "store the new property in project.json or its asset file, then update this list"

        #expect(properties(project) == ["animation", "discSpan", "layers", "lightAzimuthDeg", "lightElevationDeg",
                                        "mediaFiles", "mediaPosition", "mediaPreset", "renderStyle",
                                        "spiralShearTrimDeg", "stereoProjectionMode", "stereoViewPreset", "tileGrid", "title",
                                        "trimUnusedOuterMargin", "views"],
                advice)
        #expect(properties(project.layers[0]) == ["angleDeg", "carrierPeriodUm", "content", "coverOffsetXMm",
                                                  "coverOffsetYMm", "coverZoom",
                                                  "curveAroundDisc", "curveStrength", "depthScale", "fillMode", "group", "id",
                                                  "isVisible", "name", "pitch3DDeg", "radiusMm", "repeatCount",
                                                  "roll3DDeg", "rotationDeg", "scale", "spectralTint", "stereoViewMask",
                                                  "symmetryMode", "symmetrySpacing", "yaw3DDeg", "zOffsetMm"], advice)
        #expect(properties(project.animation) == ["flipbook", "frameCount", "illuminant", "mode", "preset"], advice)
        #expect(properties(Flipbook(name: "", frames: [], layerID: UUID())) == ["frames", "layerID", "name"], advice)
        #expect(properties(project.mediaFiles[0]) == ["discPath", "id", "sizeBytes", "url"], advice)
        #expect(properties(Sample.quad) == ["indices", "normals", "positions"], advice)
        #expect(properties(Sample.bitmap(1, 1, seed: 0)) == ["alpha", "height", "luminance", "width"], advice)
    }

    @Test func everySymmetryStateComesBack() throws {
        let scratch = try StoreScratch("symmetry")
        defer { scratch.remove() }
        var layers: [DiscLayer] = []
        for mode in SymmetryMode.allCases {
            for count in DiscLayer.repeatRange {
                let layer = Sample.layer(mode: mode, count: count)
                try #require(layer.symmetryMode == mode && layer.repeatCount == count, "fixture: \(layer.name)")
                layers.append(layer)
            }
        }
        #expect(layers.count == 72)
        let project = DiscProject(title: "SYMMETRY", layers: layers)
        let url = scratch.package()
        try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)

        let loaded = try ProjectStore.load(from: url).project
        for (back, original) in zip(loaded.layers, layers) {
            #expect(back.symmetryMode == original.symmetryMode && back.repeatCount == original.repeatCount,
                    "\(original.name) came back as \(back.symmetryMode.rawValue) × \(back.repeatCount)")
        }
        #expect(loaded == project)
    }

    @Test func copyCountsFromAHandEditedFileStayInRange() throws {
        let scratch = try StoreScratch("counts")
        defer { scratch.remove() }
        let url = scratch.package()
        let layers = [Sample.layer(mode: .radial, count: 6), Sample.layer(mode: .none, count: 1),
                      Sample.layer(mode: .kaleidoscope, count: 4), Sample.layer(mode: .mirrorX, count: 1)]
        try ProjectStore.save(DiscProject(layers: layers), to: url)
        for (index, count) in [1_000_000, -4, Int.max, 0].enumerated() {
            try Package.editLayer(index, of: url) { $0["repeatCount"] = count }
        }

        // No layer can have these counts, so the layer's own initialiser decides what they become.
        let loaded = try ProjectStore.load(from: url).project.layers
        #expect(loaded.map(\.repeatCount) == [12, 1, 8, 1])
        #expect(loaded.map(\.symmetryMode) == [.radial, .none, .kaleidoscope, .mirrorX])
    }

    @Test func legacyLayerIDsImportAndRoundTripAsStableUUIDs() throws {
        let scratch = try StoreScratch("legacy-layer-id")
        defer { scratch.remove() }
        let url = scratch.package()
        let layers = [Sample.layer(mode: .radial, count: 6), Sample.layer(mode: .none, count: 1)]
        try ProjectStore.save(DiscProject(layers: layers), to: url)
        try Package.editLayer(0, of: url) { $0["id"] = "layer-spokes" }

        let imported = try ProjectStore.load(from: url).project
        let importedIDs = imported.layers.map(\.id)
        #expect(importedIDs[0].uuid.6 >> 4 == 8)
        #expect(importedIDs[0].uuid.8 & 0xC0 == 0x80)
        #expect(importedIDs[0] != importedIDs[1])
        #expect(importedIDs[1] == layers[1].id)
        #expect(try ProjectStore.load(from: url).project.layers.map(\.id) == importedIDs)

        let resavedURL = scratch.package("Resaved")
        try ProjectStore.save(imported, to: resavedURL)
        #expect(try ProjectStore.load(from: resavedURL).project.layers.map(\.id) == importedIDs)
    }

    @Test func discSpanIsStoredUnderStableKeys() throws {
        let scratch = try StoreScratch("span")
        defer { scratch.remove() }
        let url = scratch.package()
        let keys: [(DiscSpan, String)] = [(.lab, "lab"), (.band, "band"), (.track, "track"), (.autoFit, "autoFit"),
                                          (.quickRing, "quickRing"), (.halfDisc, "halfDisc"), (.full, "full")]
        #expect(keys.map(\.0) == DiscSpan.allCases)
        for (span, key) in keys {
            try ProjectStore.save(DiscProject(discSpan: span), to: url)
            #expect(try Package.json(of: url)["discSpan"] as? String == key)
            #expect(try ProjectStore.load(from: url).project.discSpan == span)
        }
        // A file written by hand with one of the keys reads back as that span.
        for (span, key) in keys {
            try Package.edit(url) { $0["discSpan"] = key }
            #expect(try ProjectStore.load(from: url).project.discSpan == span)
        }
    }

    @Test func everyOptionValueComesBack() throws {
        let scratch = try StoreScratch("options")
        defer { scratch.remove() }
        let url = scratch.package()
        func check(_ change: (inout DiscProject) -> Void, sourceLocation: SourceLocation = #_sourceLocation) throws {
            var project = DiscProject()
            change(&project)
            try ProjectStore.save(project, to: url)
            #expect(try ProjectStore.load(from: url).project == project, sourceLocation: sourceLocation)
        }
        for position in [MediaPosition.inner, .outer] { try check { $0.mediaPosition = position } }
        for style in HologramRenderStyle.allCases { try check { $0.renderStyle = style } }
        for preset in BluRayMediaPreset.allCases { try check { $0.mediaPreset = preset } }
        for shear in [-45.0, -12.5, 0.0, 20.0, 45.0] { try check { $0.spiralShearTrimDeg = shear } }
        for trim in [false, true] { try check { $0.trimUnusedOuterMargin = trim } }
        for mode in [DiscAnimationMode.static3D, .tiltFlipbook, .turntable] { try check { $0.animation.mode = mode } }
        for preset in MotionPreset.allCases { try check { $0.animation.preset = preset } }
        for illuminant in Illuminant.allCases { try check { $0.animation.illuminant = illuminant } }
    }

    @Test func awkwardValuesComeBackExactly() throws {
        let scratch = try StoreScratch("awkward")
        defer { scratch.remove() }
        let url = scratch.package()
        let numbers: [Double] = [0, -0.0, 0.1 + 0.2, 1 / 3, -1e-300, .leastNonzeroMagnitude, .greatestFiniteMagnitude,
                                 -.greatestFiniteMagnitude, .pi, 1e21, 123_456_789.123_456_79, .infinity, -.infinity]
        let texts = ["", " ", "“Quotes” \"and\" \\ back/slash", "line\nbreak\ttab", "nul\u{0}inside", "🎛️ 日本語 é",
                     "../../etc/passwd", "</script>", "\u{FEFF}bom", "e\u{301} vs \u{E9}"]
        var project = DiscProject(title: texts[2], mediaPosition: .outer, views: .max, lightElevationDeg: -0.0,
                                  lightAzimuthDeg: 0.1 + 0.2)
        for (index, number) in numbers.enumerated() {
            let name = texts[index % texts.count]
            let spec = CurvedTextSpec(text: name, fontFamily: name, fontStyle: name, fontSizeMm: number,
                                      trackingEm: -number, extrusionDepthMm: number, bevelMm: number,
                                      arcSpanDeg: number)
            project.layers.append(DiscLayer(name: name, content: .curvedText3D(spec), radiusMm: number,
                                            angleDeg: -number, scale: number, rotationDeg: number, depthScale: number,
                                            curveStrength: number, carrierPeriodUm: number))
        }
        project.layers.append(DiscLayer(name: "Nothing", content: .model3D(.empty)))
        project.animation.frameCount = .min
        let clip = URL(filePath: "/Volumes/My Disk/Clips/été #1 (50%) ?.mov")
        project.mediaFiles = [
            MediaFile(url: clip, discPath: texts[5], sizeBytes: .max),
            MediaFile(url: URL(filePath: "/a/b.c/日本語 ✨.wav"), discPath: "", sizeBytes: 0),
            MediaFile(url: URL(filePath: "/x.mov"), discPath: texts[3], sizeBytes: -1),
        ]

        try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)
        let loaded = try ProjectStore.load(from: url).project

        #expect(loaded == project)
        // `==` cannot tell -0 from 0, so compare the bits too.
        #expect(loaded.layers.map(\.radiusMm.bitPattern) == project.layers.map(\.radiusMm.bitPattern))
        #expect(loaded.layers.map(\.angleDeg.bitPattern) == project.layers.map(\.angleDeg.bitPattern))
        #expect(loaded.lightElevationDeg.sign == .minus)
        #expect(loaded.mediaFiles.map(\.url.path) == project.mediaFiles.map(\.url.path))
        #expect(loaded.mediaFiles[0].url.path == "/Volumes/My Disk/Clips/été #1 (50%) ?.mov")
        #expect(loaded.layers.last?.storedMesh == TriangleMesh.empty)
    }

    @Test func aNumberThatIsNotANumberDoesNotStopTheSave() throws {
        let scratch = try StoreScratch("nan")
        defer { scratch.remove() }
        var project = Sample.compactProject()
        project.lightAzimuthDeg = .nan
        project.layers[0].rotationDeg = .nan
        let url = scratch.package()

        try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)
        var loaded = try ProjectStore.load(from: url).project

        #expect(loaded.lightAzimuthDeg.isNaN)
        #expect(loaded.layers[0].rotationDeg.isNaN)
        // Everything else is as it was.
        loaded.lightAzimuthDeg = 1
        loaded.layers[0].rotationDeg = 1
        project.lightAzimuthDeg = 1
        project.layers[0].rotationDeg = 1
        #expect(loaded == project)
    }

    @Test func layersThatShareAnIDKeepTheirOwnData() throws {
        let scratch = try StoreScratch("twins")
        defer { scratch.remove() }
        let id = UUID()
        let project = DiscProject(layers: [
            DiscLayer(id: id, name: "First", content: .model3D(Sample.quad)),
            DiscLayer(id: id, name: "Second", content: .model3D(ProceduralMeshes.crystal())),
            DiscLayer(id: id, name: "Third", content: .design2D(Sample.bitmap(2, 2, seed: 1), ReliefSettings())),
            DiscLayer(id: id, name: "Fourth", content: .design2D(Sample.bitmap(3, 1, seed: 2), ReliefSettings())),
        ])
        let url = scratch.package()
        try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)

        #expect(try ProjectStore.load(from: url).project == project)
        #expect(try Package.names(in: url.appending(path: "assets")) == [
            "bitmap-\(id.uuidString)-2.bin", "bitmap-\(id.uuidString).bin",
            "mesh-\(id.uuidString)-2.bin", "mesh-\(id.uuidString).bin",
        ])
    }

    @Test func theStarterProjectComesBackExactly() throws {
        let scratch = try StoreScratch("starter")
        defer { scratch.remove() }
        var project = DiscProject.starter()
        project.discSpan = .full
        let url = scratch.package()
        try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)
        #expect(try ProjectStore.load(from: url).project == project)
    }

    @Test func mediaFilesNeedNotExist() throws {
        let scratch = try StoreScratch("media")
        defer { scratch.remove() }
        let project = try Sample.richProject(mediaIn: scratch.dir)
        let url = scratch.package()
        try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)
        try FileManager.default.removeItem(at: scratch.dir.appending(path: "Media files"))

        #expect(try ProjectStore.load(from: url).project.mediaFiles == project.mediaFiles)
    }

    @Test func anyProjectComesBackExactly() throws {
        let scratch = try StoreScratch("random")
        defer { scratch.remove() }
        let url = scratch.package()
        var layerCount = 0
        for seed in UInt64(1)...24 {
            let project = Sample.randomProject(seed: seed)
            layerCount += project.layers.count
            try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)
            #expect(try ProjectStore.load(from: url).project == project, "seed \(seed)")
        }
        #expect(layerCount > 24, "the generator has to produce layers for this to mean anything")
    }

    @Test func savedAtIsKeptToTheSecond() throws {
        let scratch = try StoreScratch("savedat")
        defer { scratch.remove() }
        let url = scratch.package()
        try ProjectStore.save(DiscProject(), to: url, savedAt: Sample.savedAt.addingTimeInterval(0.75))
        #expect(try ProjectStore.load(from: url).savedAt == Sample.savedAt)

        // Left out, it is the moment of the save.
        let before = Date()
        try ProjectStore.save(DiscProject(), to: url)
        let savedAt = try ProjectStore.load(from: url).savedAt
        #expect(savedAt >= before.addingTimeInterval(-1) && savedAt <= Date())
    }

    // MARK: Tolerant reading

    @Test func aMinimalProjectFileTakesTheDefaults() throws {
        let scratch = try StoreScratch("minimal")
        defer { scratch.remove() }
        let url = scratch.package()
        let file = url.appending(path: "project.json")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data(#"{ "schemaVersion": 1, "title": "BARE", "layers": [] }"#.utf8).write(to: file)
        let written = Date(timeIntervalSince1970: 1_700_000_000)
        try Package.setModified(written, of: file)

        let document = try ProjectStore.load(from: url)
        #expect(document.project == DiscProject(title: "BARE"))
        #expect(document.schemaVersion == 1)
        #expect(document.savedAt == written, "without “savedAt” a project is dated by its file")
    }

    @Test func desktopNarrowbandProjectsUseEightViewsAndThirtyTwoCarriers() throws {
        let scratch = try StoreScratch("desktop-narrowband")
        defer { scratch.remove() }
        let url = scratch.package()
        let box = DiscLayer(name: "Box", content: .model3D(ShapeLibrary.cube()))
        try ProjectStore.save(DiscProject(layers: [box], renderStyle: .stereoParallax3D), to: url)
        for name in ["narrowband532", "narrowband8"] {
            try Package.edit(url) {
                $0["stereoViewPreset"] = name
                $0["animation"] = nil
            }
            let project = try ProjectStore.load(from: url).project
            #expect(project.stereoViewPreset == .narrowband8)
            #expect(project.animation.illuminant == .narrowband532)
            #expect(project.viewingInstruction.contains("532 nm"))
            let field = AnimationComposer.compose(project, options: .init(radialBins: 16, angularBins: 128, rasterSize: 96))
            let animation = try #require(field.animation)
            #expect(field.views == 8)
            #expect(animation.frameCount == 8)
            #expect(animation.carriers.count == 32)
            #expect(animation.illuminant == .narrowband532)

            let saved = scratch.package(name)
            try ProjectStore.save(project, to: saved)
            let json = try Package.json(of: saved)
            #expect(json["stereoViewPreset"] as? String == "narrowband8")
            #expect(try ProjectStore.load(from: saved).project == project)
        }

        try Package.edit(url) { $0["animation"] = ["mode": "static3D"] }
        #expect(try ProjectStore.load(from: url).project.animation.illuminant == .narrowband532)
        for light in [Illuminant.whiteFlashlight, .phoneLED] {
            try Package.editAnimation(of: url) { $0["illuminant"] = light.rawValue }
            #expect(try ProjectStore.load(from: url).project.animation.illuminant == light)
        }
    }

    @Test func unknownKeysAreIgnored() throws {
        let scratch = try StoreScratch("unknown-keys")
        defer { scratch.remove() }
        let project = Sample.compactProject()
        let url = scratch.package()
        try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)
        try Package.edit(url) { json in
            json["futureSetting"] = ["nested": [1, 2, 3]]
            var media = try #require(json["media"] as? [[String: Any]])
            media[0]["bookmark"] = "abc"
            json["media"] = media
        }
        for index in project.layers.indices {
            try Package.editLayer(index, of: url) { $0["futureLayerSetting"] = true }
        }
        try Package.editAnimation(of: url) { $0["speed"] = 2 }

        let document = try ProjectStore.load(from: url)
        #expect(document.project == project)
        #expect(document.savedAt == Sample.savedAt)
    }

    @Test func optionsThisVersionDoesNotKnowFallBackToTheDefault() throws {
        let scratch = try StoreScratch("unknown-options")
        defer { scratch.remove() }
        var project = Sample.compactProject()
        project.mediaPosition = .outer
        project.discSpan = .full
        project.renderStyle = .stereoParallax3D
        project.mediaPreset = .standard
        project.spiralShearTrimDeg = 20
        project.trimUnusedOuterMargin = true
        project.views = 30
        project.lightElevationDeg = 10
        project.lightAzimuthDeg = 20
        project.animation.mode = .turntable
        project.animation.illuminant = .narrowband532
        project.animation.preset = .orbit
        let url = scratch.package()
        try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)
        let defaults = DiscProject()

        try Package.edit(url) { json in
            for key in ["mediaPosition", "discSpan", "renderStyle", "mediaPreset"] { json[key] = "fromTheFuture" }
        }
        try Package.editAnimation(of: url) { animation in
            for key in ["mode", "illuminant", "preset"] { animation[key] = "fromTheFuture" }
        }
        var expected = project
        expected.mediaPosition = defaults.mediaPosition
        expected.discSpan = defaults.discSpan
        expected.renderStyle = defaults.renderStyle
        expected.mediaPreset = defaults.mediaPreset
        expected.animation.mode = defaults.animation.mode
        expected.animation.illuminant = defaults.animation.illuminant
        expected.animation.preset = defaults.animation.preset
        #expect(try ProjectStore.load(from: url).project == expected)

        // Legacy "deepParallax" from earlier packages resolves to `.sculpted3D`.
        try Package.edit(url) { $0["renderStyle"] = "deepParallax" }
        #expect(try ProjectStore.load(from: url).project.renderStyle == .sculpted3D)

        // The same goes for a file that leaves the optional settings out altogether.
        try Package.edit(url) { json in
            for key in ["mediaPosition", "discSpan", "renderStyle", "mediaPreset", "spiralShearTrimDeg",
                        "trimUnusedOuterMargin", "views", "lightElevationDeg",
                        "lightAzimuthDeg", "animation", "media"] { json[key] = nil }
        }
        #expect(try ProjectStore.load(from: url).project == DiscProject(title: project.title, layers: project.layers))
    }

    @Test func noMotionPresetIsNotTheSameAsAnUnrecordedOne() throws {
        let scratch = try StoreScratch("preset")
        defer { scratch.remove() }
        var project = DiscProject()
        project.animation.preset = nil
        let url = scratch.package()
        try ProjectStore.save(project, to: url)

        let animation = try #require(try Package.json(of: url)["animation"] as? [String: Any])
        #expect(animation["preset"] is NSNull)
        #expect(try ProjectStore.load(from: url).project.animation.preset == nil)

        try Package.editAnimation(of: url) { $0["preset"] = nil }
        #expect(try ProjectStore.load(from: url).project.animation.preset == DiscAnimation().preset)
    }

    @Test func savedAtIsReadInAnyISO8601FormAndNeverFatal() throws {
        let scratch = try StoreScratch("savedat-forms")
        defer { scratch.remove() }
        let url = scratch.package()
        try ProjectStore.save(DiscProject(), to: url)
        for stamp in ["2026-12-08T09:15:30Z", "2026-12-08T10:15:30+01:00", "2026-12-08T09:15:30.000Z"] {
            try Package.edit(url) { $0["savedAt"] = stamp }
            #expect(try ProjectStore.load(from: url).savedAt == Sample.savedAt, "\(stamp)")
        }
        let written = Date(timeIntervalSince1970: 1_700_000_000)
        let unreadable: [Any] = ["yesterday", 12_345, NSNull()]
        for value in unreadable {
            try Package.edit(url) { $0["savedAt"] = value }
            try Package.setModified(written, of: url.appending(path: "project.json"))
            #expect(try ProjectStore.load(from: url).savedAt == written, "\(value)")
        }
    }
}

// MARK: - Codecs

@Suite("ProjectStore: HDM1 and HDB1 asset files")
struct ProjectStoreCodecTests {
    /// Little-endian bytes, written out by hand here rather than by the store.
    private static func words(_ values: [UInt32]) -> [UInt8] {
        values.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8 & 0xFF), UInt8($0 >> 16 & 0xFF), UInt8($0 >> 24)] }
    }

    private static func floats(_ values: [Float]) -> [UInt8] {
        words(values.map(\.bitPattern))
    }

    private static func meshHeader(_ vertices: UInt32, _ indices: UInt32) -> Data {
        Data(Array("HDM1".utf8) + words([vertices, indices]))
    }

    private static func bitmapHeader(_ width: UInt32, _ height: UInt32) -> Data {
        Data(Array("HDB1".utf8) + words([width, height]))
    }

    @Test func meshLayoutIsMagicCountsThenLittleEndianArrays() throws {
        let expected = Array("HDM1".utf8) + Self.words([4, 6])
            + Self.floats([0, 0, 0, 1, 0, 0, 1, 1, 0.5, 0, 1, -2])
            + Self.floats([1, 0, 0, 0, 1, 0, 0, 0, -1, 0.5, 0.5, 0])
            + Self.words([0, 1, 2, 0, 2, 3])
        let data = ProjectStore.encodeMesh(Sample.quad)

        #expect(Array(data) == expected)
        #expect(data.count == 12 + 4 * 24 + 6 * 4)
        // The same against literal bytes: counts, then 1.0 = 3F800000 and -2.0 = C0000000 low byte first.
        #expect(Array(data[0..<12]) == [0x48, 0x44, 0x4D, 0x31, 4, 0, 0, 0, 6, 0, 0, 0])
        #expect(Array(data[24..<28]) == [0x00, 0x00, 0x80, 0x3F])
        #expect(Array(data[56..<60]) == [0x00, 0x00, 0x00, 0xC0])
        #expect(Array(data[(data.count - 4)...]) == [3, 0, 0, 0])
        #expect(try ProjectStore.decodeMesh(data) == Sample.quad)

        // Counts and indices are full 32-bit words.
        let positions = (0..<258).map { SIMD3<Float>(Float($0), 0, 0) }
        let wide = ProjectStore.encodeMesh(TriangleMesh(positions: positions, normals: positions, indices: [0, 1, 257]))
        #expect(Array(wide[4..<12]) == [0x02, 0x01, 0, 0, 3, 0, 0, 0])
        #expect(Array(wide[(wide.count - 4)...]) == [0x01, 0x01, 0, 0])
        #expect(wide.count == 12 + 258 * 24 + 3 * 4)
    }

    @Test func bitmapLayoutIsMagicSizeThenLuminanceThenAlpha() throws {
        let bitmap = DesignBitmap(width: 3, height: 2, luminance: [1, 2, 3, 4, 5, 6], alpha: [7, 8, 9, 10, 11, 12])
        let data = ProjectStore.encodeBitmap(bitmap)

        #expect(Array(data) == [0x48, 0x44, 0x42, 0x31, 3, 0, 0, 0, 2, 0, 0, 0,
                                1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12])
        #expect(data.count == 12 + 2 * 3 * 2)
        #expect(try ProjectStore.decodeBitmap(data) == bitmap)

        let wide = Sample.bitmap(300, 2, seed: 9)
        let encoded = ProjectStore.encodeBitmap(wide)
        #expect(Array(encoded[4..<12]) == [0x2C, 0x01, 0, 0, 2, 0, 0, 0])
        #expect(encoded.count == 12 + 2 * 300 * 2)
        #expect(try ProjectStore.decodeBitmap(encoded) == wide)
    }

    @Test func storedNormalsAreKeptNotRecomputed() throws {
        var recomputed = Sample.quad
        recomputed.recalculateNormals()
        try #require(recomputed.normals != Sample.quad.normals)

        let decoded = try ProjectStore.decodeMesh(ProjectStore.encodeMesh(Sample.quad))
        #expect(decoded.normals == Sample.quad.normals)
    }

    @Test func normalsThatDoNotMatchTheVerticesAreRecomputedBeforeEncoding() throws {
        for keep in [0, 3, 40] {
            var mesh = ProceduralMeshes.crystal()
            var expected = mesh
            expected.recalculateNormals()
            mesh.normals = Array((mesh.normals + mesh.normals).prefix(keep))
            try #require(mesh.normals.count != mesh.positions.count)

            let data = ProjectStore.encodeMesh(mesh)
            #expect(data.count == 12 + mesh.positions.count * 24 + mesh.indices.count * 4)
            let decoded = try ProjectStore.decodeMesh(data)
            #expect(decoded.positions == mesh.positions)
            #expect(decoded.indices == mesh.indices)
            #expect(decoded.normals == expected.normals, "\(keep) normals for \(mesh.positions.count) vertices")
        }
    }

    @Test func floatsSurviveBitForBit() throws {
        let finite: [Float] = [-0.0, .leastNonzeroMagnitude, .greatestFiniteMagnitude, -.greatestFiniteMagnitude,
                               .pi, 1e-20, -.leastNormalMagnitude, 16_777_216, 0.1]
        let anything: [Float] = [.nan, .infinity, -.infinity, Float(bitPattern: 0x7FC0_1234), -0.0, 1, 2, 3, 4]
        func vectors(_ values: [Float]) -> [SIMD3<Float>] {
            stride(from: 0, to: values.count, by: 3).map { SIMD3(values[$0], values[$0 + 1], values[$0 + 2]) }
        }
        func bits(_ vectors: [SIMD3<Float>]) -> [UInt32] {
            vectors.flatMap { [$0.x.bitPattern, $0.y.bitPattern, $0.z.bitPattern] }
        }
        let mesh = TriangleMesh(positions: vectors(finite), normals: vectors(anything), indices: [2, 1, 0])

        let decoded = try ProjectStore.decodeMesh(ProjectStore.encodeMesh(mesh))

        #expect(bits(decoded.positions) == finite.map(\.bitPattern))
        #expect(bits(decoded.normals) == anything.map(\.bitPattern))
        #expect(decoded.indices == [2, 1, 0])
    }

    @Test func anEmptyMeshIsAHeaderAndNothingElse() throws {
        let data = ProjectStore.encodeMesh(.empty)
        #expect(Array(data) == Array("HDM1".utf8) + [UInt8](repeating: 0, count: 8))
        #expect(try ProjectStore.decodeMesh(data) == TriangleMesh.empty)
        // Vertices without triangles are a mesh too.
        let loose = TriangleMesh(positions: [SIMD3(1, 2, 3)], normals: [SIMD3(0, 0, 1)], indices: [])
        #expect(try ProjectStore.decodeMesh(ProjectStore.encodeMesh(loose)) == loose)
    }

    @Test func decodingReadsASliceFromItsOwnStart() throws {
        let prefix = Data([0xAA, 0xBB, 0xCC])
        let mesh = (prefix + ProjectStore.encodeMesh(Sample.quad)).dropFirst(3)
        try #require(mesh.startIndex == 3)
        #expect(try ProjectStore.decodeMesh(mesh) == Sample.quad)

        let bitmap = Sample.bitmap(5, 4, seed: 2)
        let slice = (prefix + ProjectStore.encodeBitmap(bitmap) + prefix).dropFirst(3).dropLast(3)
        try #require(slice.startIndex == 3)
        #expect(try ProjectStore.decodeBitmap(slice) == bitmap)
    }

    @Test func damagedMeshDataIsRefusedWithAReason() {
        let good = ProjectStore.encodeMesh(Sample.quad)
        var indexOutOfRange = good
        indexOutOfRange.replaceSubrange((good.count - 4)..., with: Self.words([4]))
        var notANumber = good
        notANumber.replaceSubrange(16..<20, with: Self.floats([.nan]))
        var infinite = good
        infinite.replaceSubrange(52..<56, with: Self.floats([-.infinity]))
        let cases: [(String, Data, String)] = [
            ("no data", Data(), "0 bytes long, too short for its “HDM1” header"),
            ("header cut short", good.prefix(11), "11 bytes long, too short"),
            ("a bitmap", ProjectStore.encodeBitmap(Sample.bitmap(4, 4, seed: 1)), "starts with “HDB1”, not “HDM1”"),
            ("lower-case magic", Data("hdm1".utf8) + good.dropFirst(4), "starts with “hdm1”, not “HDM1”"),
            ("binary magic", Data([0, 1, 2, 0xFF]) + good.dropFirst(4), "does not start with “HDM1”"),
            ("one byte short", good.dropLast(), "truncated: 131 bytes, but its header promises 132"),
            ("header only", good.prefix(12), "truncated: 12 bytes, but its header promises 132 for 4 vertices and 6"),
            ("one byte extra", good + Data([0]), "too long: 133 bytes, but its header promises 132"),
            ("index out of range", indexOutOfRange, "index 5 points at vertex 4, beyond the vertex count of 4"),
            ("indices without vertices", Self.meshHeader(0, 3) + Data(count: 12), "beyond the vertex count of 0"),
            ("index count not a multiple of 3", Self.meshHeader(3, 4) + Data(count: 3 * 24 + 4 * 4),
             "index count of 4 is not a whole number of triangles"),
            ("position that is not a number", notANumber, "vertex 0 has a position that is not a finite number"),
            ("infinite position", infinite, "vertex 3 has a position that is not a finite number"),
            ("huge counts", Self.meshHeader(.max, .max), "truncated: 12 bytes, but its header promises 120259084272"),
            ("huge vertex count", Self.meshHeader(.max, 0) + Data(count: 96), "header promises 103079215092"),
            ("huge index count", Self.meshHeader(4, 0xFFFF_FFFD) + Data(count: 96), "header promises 17179869280"),
        ]
        for (name, data, expected) in cases {
            let reason = corruptReason(in: "assets/mesh-test.bin") {
                _ = try ProjectStore.decodeMesh(data, file: "assets/mesh-test.bin")
            }
            #expect(reason?.contains(expected) == true, "\(name): \(reason ?? "no reason")")
        }
        // Without a name the error speaks of “mesh”.
        #expect(corruptReason(in: "mesh") { _ = try ProjectStore.decodeMesh(Data()) } != nil)
    }

    @Test func damagedBitmapDataIsRefusedWithAReason() {
        let good = ProjectStore.encodeBitmap(Sample.bitmap(3, 2, seed: 4))
        let cases: [(String, Data, String)] = [
            ("no data", Data(), "0 bytes long, too short for its “HDB1” header"),
            ("a mesh", ProjectStore.encodeMesh(Sample.quad), "starts with “HDM1”, not “HDB1”"),
            ("binary magic", Data([0x89, 0x50, 0x4E, 0x47]) + good.dropFirst(4), "does not start with “HDB1”"),
            ("no width", Self.bitmapHeader(0, 2) + Data(count: 12), "0 × 2 pixels is not valid"),
            ("no height", Self.bitmapHeader(3, 0), "3 × 0 pixels is not valid"),
            ("too wide", Self.bitmapHeader(16_385, 1) + Data(count: 2 * 16_385), "16385 × 1 pixels is not valid"),
            ("huge size", Self.bitmapHeader(.max, .max), "4294967295 × 4294967295 pixels is not valid"),
            ("largest size without the pixels", Self.bitmapHeader(16_384, 16_384),
             "truncated: 12 bytes, but its header promises 536870924 for a 16384 × 16384 image"),
            ("one byte short", good.dropLast(), "truncated: 23 bytes, but its header promises 24 for a 3 × 2 image"),
            ("alpha missing", good.prefix(18), "truncated: 18 bytes"),
            ("one byte extra", good + Data([0xFF]), "too long: 25 bytes, but its header promises 24"),
        ]
        for (name, data, expected) in cases {
            let reason = corruptReason(in: "assets/flipbook-0.bin") {
                _ = try ProjectStore.decodeBitmap(data, file: "assets/flipbook-0.bin")
            }
            #expect(reason?.contains(expected) == true, "\(name): \(reason ?? "no reason")")
        }
        #expect(corruptReason(in: "bitmap") { _ = try ProjectStore.decodeBitmap(Data()) } != nil)
    }

    @Test func aHostileHeaderIsRefusedAtOnce() {
        let hostile = [Self.meshHeader(.max, .max), Self.meshHeader(.max, 0), Self.meshHeader(0x1000_0000, 3),
                       Self.bitmapHeader(.max, .max), Self.bitmapHeader(16_384, 16_384)].map { $0 + Data(count: 64) }
        let elapsed = ContinuousClock().measure {
            for _ in 0..<100 {
                for data in hostile {
                    #expect(throws: ProjectStoreError.self) { try ProjectStore.decodeMesh(data) }
                    #expect(throws: ProjectStoreError.self) { try ProjectStore.decodeBitmap(data) }
                }
            }
        }
        // A thousand refusals. Reading twelve bytes is all one may take: setting aside the memory
        // these headers ask for, even once, would take longer than this.
        #expect(elapsed < .seconds(1), "took \(elapsed)")
    }

    @Test func aMeshThatCannotBeStoredStillEncodesWithoutTrapping() {
        var mesh = Sample.quad
        mesh.indices[5] = 9
        mesh.normals = []

        let data = ProjectStore.encodeMesh(mesh)
        #expect(data.count == 132)
        let reason = corruptReason(in: "mesh") { _ = try ProjectStore.decodeMesh(data) }
        #expect(reason?.contains("index 5 points at vertex 9") == true)
    }
}

// MARK: - Damaged packages

@Suite("ProjectStore: damaged and foreign packages are refused")
struct ProjectStoreCorruptionTests {
    /// A saved `Sample.compactProject()`.
    private func savedPackage(in scratch: StoreScratch) throws -> (url: URL, project: DiscProject) {
        let project = Sample.compactProject()
        let url = scratch.package()
        try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)
        return (url, project)
    }

    private func writeProjectFile(_ text: String, in scratch: StoreScratch) throws -> URL {
        let url = scratch.package()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url.appending(path: "project.json"))
        return url
    }

    @Test func whatIsNotAPackageFolderIsNotAProject() throws {
        let scratch = try StoreScratch("not-a-project")
        defer { scratch.remove() }
        let (package, _) = try savedPackage(in: scratch)

        let missing = scratch.package("Missing")
        #expect(throws: ProjectStoreError.notAProject("Missing.holodisc")) { try ProjectStore.load(from: missing) }

        let plainFile = scratch.package("Plain file")
        try Data("PK\u{3}\u{4}".utf8).write(to: plainFile)
        #expect(throws: ProjectStoreError.notAProject("Plain file.holodisc")) { try ProjectStore.load(from: plainFile) }

        // A complete package under another name is not one either.
        for name in ["Disc.folder", "Disc", "Disc.holodisc.bak"] {
            let renamed = scratch.dir.appending(path: name)
            try FileManager.default.copyItem(at: package, to: renamed)
            #expect(throws: ProjectStoreError.notAProject(name)) { try ProjectStore.load(from: renamed) }
        }
        let remote = try #require(URL(string: "https://example.com/Disc.holodisc"))
        #expect(throws: ProjectStoreError.notAProject("Disc.holodisc")) { try ProjectStore.load(from: remote) }

        // The extension may be in any case, and the URL may or may not end in a slash.
        let shouting = scratch.dir.appending(path: "LOUD.HOLODISC")
        try FileManager.default.copyItem(at: package, to: shouting)
        #expect(try ProjectStore.load(from: shouting).savedAt == Sample.savedAt)
        let slashed = URL(filePath: package.path, directoryHint: .isDirectory)
        #expect(try ProjectStore.load(from: slashed).savedAt == Sample.savedAt)
    }

    @Test func aPackageWithoutProjectJSONIsIncomplete() throws {
        let scratch = try StoreScratch("no-json")
        defer { scratch.remove() }
        let (url, _) = try savedPackage(in: scratch)
        try FileManager.default.removeItem(at: url.appending(path: "project.json"))
        #expect(throws: ProjectStoreError.missingFile("project.json")) { try ProjectStore.load(from: url) }

        let empty = scratch.package("Empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        #expect(throws: ProjectStoreError.missingFile("project.json")) { try ProjectStore.load(from: empty) }
    }

    @Test func aProjectFileThatIsNotAProjectIsCorrupt() throws {
        let scratch = try StoreScratch("bad-json")
        defer { scratch.remove() }
        let cases: [(String, String)] = [
            ("", "not valid JSON"),
            ("{ \"schemaVersion\": 1, \"title\": \"CUT OFF", "not valid JSON"),
            ("not json at all", "not valid JSON"),
            ("\u{FFFD}\u{0}\u{1}", "not valid JSON"),
            ("[]", "does not describe a project"),
            ("null", "does not describe a project"),
            ("42", "does not describe a project"),
            (#"{ "title": "T", "layers": [] }"#, "“schemaVersion” is missing"),
            (#"{ "schemaVersion": 1, "layers": [] }"#, "“title” is missing"),
            (#"{ "schemaVersion": 1, "title": "T" }"#, "“layers” is missing"),
            (#"{ "schemaVersion": "1", "title": "T", "layers": [] }"#, "“schemaVersion” is not valid"),
            (#"{ "schemaVersion": 1.5, "title": "T", "layers": [] }"#, "a number in it is too large or is not a whole"),
            (#"{ "schemaVersion": 1, "title": "T", "layers": [], "views": 1e30 }"#, "a number in it is too large"),
            (#"{ "schemaVersion": 0, "title": "T", "layers": [] }"#, "“schemaVersion” is not valid"),
            (#"{ "schemaVersion": -3, "title": "T", "layers": [] }"#, "“schemaVersion” is not valid"),
            (#"{ "schemaVersion": 1, "title": 7, "layers": [] }"#, "“title” is not valid"),
            (#"{ "schemaVersion": 1, "title": "T", "layers": {} }"#, "“layers” is not valid"),
            (#"{ "schemaVersion": 1, "title": "T", "layers": [], "views": "many" }"#, "“views” is not valid"),
            (#"{ "schemaVersion": 1, "title": "T", "layers": [], "views": 16.5 }"#, "is not a whole number"),
            (#"{ "schemaVersion": 1, "title": "T", "layers": [], "discSpan": 3 }"#, "“discSpan” is not valid"),
            (#"{ "schemaVersion": 1, "title": "T", "layers": [], "media": [{ "id": "x" }] }"#, "“media[0]"),
            (#"{ "schemaVersion": 1, "title": "T", "layers": [{ "name": "L" }] }"#, "“layers[0].id” is missing"),
        ]
        for (text, expected) in cases {
            let url = try writeProjectFile(text, in: scratch)
            let reason = corruptReason(in: "project.json") { _ = try ProjectStore.load(from: url) }
            #expect(reason?.contains(expected) == true, "\(text) → \(reason ?? "no reason")")
        }
    }

    @Test func layerFieldsAreNamedWhenTheyAreWrong() throws {
        let scratch = try StoreScratch("bad-layer")
        defer { scratch.remove() }
        let (url, project) = try savedPackage(in: scratch)
        let pristine = try Data(contentsOf: url.appending(path: "project.json"))
        let cases: [(Int, String, Any?, String)] = [
            (0, "radiusMm", nil, "“layers[0].radiusMm” is missing"),
            (1, "isVisible", "yes", "“layers[1].isVisible” is not valid"),
            (2, "id", "", "“layers[2].id” is not valid"),
            (2, "id", " \t\n", "“layers[2].id” is not valid"),
            (0, "symmetryMode", "spiral", "“layers[0].symmetryMode” is not valid"),
            (1, "repeatCount", 2.5, "a number in it is too large or is not a whole number"),
            (1, "repeatCount", "two", "“layers[1].repeatCount” is not valid"),
            (1, "relief", ["threshold": 0.5], "“layers[1].relief."),
            (2, "text", ["fontFamily": "Futura"], "“layers[2].text.text” is missing"),
            (0, "mesh", 12, "“layers[0].mesh” is not valid"),
        ]
        for (index, key, value, expected) in cases {
            try pristine.write(to: url.appending(path: "project.json"))
            try Package.editLayer(index, of: url) { $0[key] = value }
            let reason = corruptReason(in: "project.json") { _ = try ProjectStore.load(from: url) }
            #expect(reason?.contains(expected) == true, "\(key) → \(reason ?? "no reason")")
        }
        try pristine.write(to: url.appending(path: "project.json"))
        #expect(try ProjectStore.load(from: url).project == project)
    }

    @Test func aNewerSchemaIsNamedNotGuessedAt() throws {
        let scratch = try StoreScratch("schema")
        defer { scratch.remove() }
        let (url, _) = try savedPackage(in: scratch)
        try Package.edit(url) { $0["schemaVersion"] = 2 }
        #expect(throws: ProjectStoreError.unsupportedSchema(2)) { try ProjectStore.load(from: url) }

        // Whatever else a later version writes, the answer is the version, not a complaint about a field.
        let future = try writeProjectFile(#"{ "schemaVersion": 7, "document": { "name": "T" } }"#, in: scratch)
        #expect(throws: ProjectStoreError.unsupportedSchema(7)) { try ProjectStore.load(from: future) }
    }

    @Test func anUnknownLayerKindIsCorrupt() throws {
        let scratch = try StoreScratch("kind")
        defer { scratch.remove() }
        let (url, _) = try savedPackage(in: scratch)
        try Package.editLayer(1, of: url) { $0["kind"] = "particles4D" }

        let reason = corruptReason(in: "project.json") { _ = try ProjectStore.load(from: url) }
        #expect(reason == "layer 2 (“Design”) has the unknown kind “particles4D”")
    }

    @Test func aLayerWithoutItsContentIsCorrupt() throws {
        let scratch = try StoreScratch("content")
        defer { scratch.remove() }
        let (url, _) = try savedPackage(in: scratch)
        let pristine = try Data(contentsOf: url.appending(path: "project.json"))
        let cases = [(0, "mesh", "layer 1 (“Model”) has no “mesh”"),
                     (1, "bitmap", "layer 2 (“Design”) needs both “bitmap” and “relief”"),
                     (1, "relief", "layer 2 (“Design”) needs both “bitmap” and “relief”"),
                     (2, "text", "layer 3 (“Text”) has no “text”")]
        for (index, key, expected) in cases {
            try pristine.write(to: url.appending(path: "project.json"))
            try Package.editLayer(index, of: url) { $0[key] = nil }
            #expect(corruptReason(in: "project.json") { _ = try ProjectStore.load(from: url) } == expected)
        }
        // A kind that does not match the content it comes with is missing its own.
        try pristine.write(to: url.appending(path: "project.json"))
        try Package.editLayer(0, of: url) { $0["kind"] = "curvedText3D" }
        let reason = corruptReason(in: "project.json") { _ = try ProjectStore.load(from: url) }
        #expect(reason == "layer 1 (“Model”) has no “text”")
    }

    @Test func aMissingAssetStopsTheWholeLoad() throws {
        let scratch = try StoreScratch("missing-asset")
        defer { scratch.remove() }
        let (url, project) = try savedPackage(in: scratch)
        let hidden = scratch.dir.appending(path: "hidden")
        let references = [project.layers[0].meshReference, project.layers[1].bitmapReference, "assets/flipbook-1.bin"]
        // One at a time: every other piece is fine, and still nothing comes back.
        for reference in references {
            try FileManager.default.moveItem(at: url.appending(path: reference), to: hidden)
            #expect(throws: ProjectStoreError.missingFile(reference)) { try ProjectStore.load(from: url) }
            try FileManager.default.moveItem(at: hidden, to: url.appending(path: reference))
        }
        #expect(try ProjectStore.load(from: url).project == project)

        try FileManager.default.removeItem(at: url.appending(path: "assets"))
        #expect(throws: ProjectStoreError.missingFile(references[0])) { try ProjectStore.load(from: url) }
    }

    @Test func aDamagedAssetStopsTheWholeLoad() throws {
        let scratch = try StoreScratch("damaged-asset")
        defer { scratch.remove() }
        let (url, project) = try savedPackage(in: scratch)
        let mesh = project.layers[0].meshReference, bitmap = project.layers[1].bitmapReference
        let goodMesh = try Data(contentsOf: url.appending(path: mesh))
        let goodBitmap = try Data(contentsOf: url.appending(path: bitmap))
        var badIndex = goodMesh
        badIndex[goodMesh.count - 4] = 200
        var fiveIndices = goodMesh.dropLast(4)
        fiveIndices[8] = 5
        var hugeCounts = goodMesh
        hugeCounts.replaceSubrange(4..<12, with: [UInt8](repeating: 0xFF, count: 8))
        let cases: [(String, String, Data, String)] = [
            ("wrong magic", mesh, Data("OBJ1".utf8) + goodMesh.dropFirst(4), "starts with “OBJ1”, not “HDM1”"),
            ("truncated mesh", mesh, goodMesh.dropLast(7), "truncated"),
            ("empty mesh file", mesh, Data(), "too short"),
            ("trailing garbage", mesh, goodMesh + Data("garbage".utf8), "too long"),
            ("index out of range", mesh, badIndex, "points at vertex 200"),
            ("index count not a multiple of 3", mesh, fiveIndices, "index count of 5 is not a whole number"),
            ("huge header counts", mesh, hugeCounts, "truncated"),
            ("a bitmap where the mesh should be", mesh, goodBitmap, "starts with “HDB1”, not “HDM1”"),
            ("truncated bitmap", bitmap, goodBitmap.dropLast(), "truncated"),
            ("a mesh where the bitmap should be", bitmap, goodMesh, "starts with “HDM1”, not “HDB1”"),
            ("flipbook frame with trailing garbage", "assets/flipbook-0.bin", goodBitmap + Data([1]), "too long"),
            ("flipbook frame without a size", "assets/flipbook-1.bin", Data("HDB1".utf8) + Data(count: 8),
             "0 × 0 pixels is not valid"),
        ]
        for (name, reference, data, expected) in cases {
            let file = url.appending(path: reference)
            let original = try Data(contentsOf: file)
            try data.write(to: file)
            let reason = corruptReason(in: reference) { _ = try ProjectStore.load(from: url) }
            #expect(reason?.contains(expected) == true, "\(name): \(reason ?? "no reason")")
            try original.write(to: file)
        }
        #expect(try ProjectStore.load(from: url).project == project)
    }

    @Test func nonFiniteModelNormalsStopTheLoadWithoutChangingThePackage() throws {
        let scratch = try StoreScratch("bad-normals")
        defer { scratch.remove() }
        let (url, project) = try savedPackage(in: scratch)
        let reference = project.layers[0].meshReference
        for (axis, value) in [Float.nan, .infinity, -.infinity].enumerated() {
            var mesh = Sample.quad
            mesh.normals[2][axis] = value
            try ProjectStore.encodeMesh(mesh).write(to: url.appending(path: reference))
            let before = try Package.files(in: url)
            let reason = corruptReason(in: reference) { _ = try ProjectStore.load(from: url) }
            #expect(reason == "vertex 2 has a normal that is not a finite number")
            #expect(try Package.files(in: url) == before)
        }
    }

    @Test func assetReferencesMayOnlyNameFilesInsideAssets() throws {
        let scratch = try StoreScratch("traversal")
        defer { scratch.remove() }
        let (url, project) = try savedPackage(in: scratch)
        let genuine = project.layers[0].meshReference
        let name = String(genuine.dropFirst("assets/".count))
        let projectFile = url.appending(path: "project.json")
        let pristine = try Data(contentsOf: projectFile)
        // Perfectly good mesh files wherever a reference could try to reach: only the reference is wrong.
        let mesh = try Data(contentsOf: url.appending(path: genuine))
        let outside = scratch.dir.appending(path: "outside.bin")
        try mesh.write(to: outside)
        try mesh.write(to: url.appending(path: "top.bin"))
        let subfolder = url.appending(path: "assets/sub", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
        try mesh.write(to: subfolder.appending(path: "inner.bin"))

        // As they stand in the JSON text.
        let references = [
            "../outside.bin", "assets/../../outside.bin", "assets/../assets/\(name)", outside.path,
            outside.absoluteString, "top.bin", "./\(genuine)", "assets/sub/inner.bin", "assets/./\(name)",
            "assets//\(name)", "/\(genuine)", "Assets/\(name)", "assets\\\\\(name)", "assets/\(name)/", "assets/",
            "assets/.", "assets/..", "assets", "", "assets/\(name)\\u0000.png",
        ]
        for reference in references {
            try pristine.write(to: projectFile)
            try Package.replace("\"\(genuine)\"", with: "\"\(reference)\"", inProjectFileOf: url)
            let reason = corruptReason(in: "project.json") { _ = try ProjectStore.load(from: url) }
            #expect(reason?.hasSuffix("is not a file inside “assets/”") == true, "\(reference) → \(reason ?? "loaded")")
        }
        // The flipbook's frames are held to the same rule.
        try pristine.write(to: projectFile)
        try Package.replace("\"assets/flipbook-1.bin\"", with: "\"../outside.bin\"", inProjectFileOf: url)
        let frame = corruptReason(in: "project.json") { _ = try ProjectStore.load(from: url) }
        #expect(frame == "“../outside.bin” is not a file inside “assets/”")

        // A plain name inside assets/ is fine, whatever it is called.
        try pristine.write(to: projectFile)
        try FileManager.default.copyItem(at: outside, to: url.appending(path: "assets/any name ✨.mesh"))
        try Package.replace("\"\(genuine)\"", with: "\"assets/any name ✨.mesh\"", inProjectFileOf: url)
        #expect(try ProjectStore.load(from: url).project == project)
    }

    @Test(.timeLimit(.minutes(1)))
    func assetsThatAreNotPlainFilesAreRefused() throws {
        let scratch = try StoreScratch("links")
        defer { scratch.remove() }
        let (url, project) = try savedPackage(in: scratch)
        let fm = FileManager.default
        let reference = project.layers[0].meshReference
        let file = url.appending(path: reference)
        let outside = scratch.dir.appending(path: "outside.bin")
        try fm.moveItem(at: file, to: outside)

        // A link to a perfectly good mesh outside the package.
        try fm.createSymbolicLink(at: file, withDestinationURL: outside)
        let linked = corruptReason(in: reference) { _ = try ProjectStore.load(from: url) }
        #expect(linked == "it is not a regular file inside the project")
        try fm.removeItem(at: file)

        // A folder, and a pipe that would never deliver a byte.
        try fm.createDirectory(at: file, withIntermediateDirectories: false)
        #expect(corruptReason(in: reference) { _ = try ProjectStore.load(from: url) } != nil)
        try fm.removeItem(at: file)
        try #require(mkfifo(file.path, 0o600) == 0)
        #expect(corruptReason(in: reference) { _ = try ProjectStore.load(from: url) } != nil)
        try fm.removeItem(at: file)

        // The whole assets folder linked to one somewhere else.
        try fm.moveItem(at: outside, to: file)
        let elsewhere = scratch.dir.appending(path: "elsewhere", directoryHint: .isDirectory)
        try fm.moveItem(at: url.appending(path: "assets"), to: elsewhere)
        try fm.createSymbolicLink(at: url.appending(path: "assets"), withDestinationURL: elsewhere)
        #expect(corruptReason(in: reference) { _ = try ProjectStore.load(from: url) } != nil)

        // Put back, the package is whole again.
        try fm.removeItem(at: url.appending(path: "assets"))
        try fm.moveItem(at: elsewhere, to: url.appending(path: "assets"))
        #expect(try ProjectStore.load(from: url).project == project)
    }

    @Test func errorsSayWhatIsWrongInPlainWords() {
        let messages: [(ProjectStoreError, String)] = [
            (.notAProject("Notes.txt"), "“Notes.txt” can’t be found or is not a HoloDisc project."),
            (.missingFile("assets/mesh-1.bin"), "This project is incomplete: “assets/mesh-1.bin” is missing."),
            (.unsupportedSchema(3), "This project was saved by a newer version of HoloDisc (format 3). "
                + "Update HoloDisc to open it."),
            (.corrupt(file: "project.json", reason: "it is not valid JSON"),
             "“project.json” in this project is damaged: it is not valid JSON."),
            (.writeFailed("The project couldn’t be saved. The disk is full."),
             "The project couldn’t be saved. The disk is full."),
        ]
        for (error, message) in messages {
            #expect(error.errorDescription == message)
            #expect(error.localizedDescription == message)
        }
        #expect(ProjectStoreError.corrupt(file: "a", reason: "b") != .corrupt(file: "a", reason: "c"))
    }
}

// MARK: - Atomic save

@Suite("ProjectStore: a save replaces the package whole or not at all")
struct ProjectStoreAtomicSaveTests {
    @Test func savingAgainWithFewerLayersLeavesNoStaleFiles() throws {
        let scratch = try StoreScratch("fewer")
        defer { scratch.remove() }
        let url = scratch.package()
        var project = Sample.compactProject()
        try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)
        let design = project.layers[1]
        #expect(try Package.names(in: url.appending(path: "assets")).count == 4)

        project.layers.removeFirst()
        project.animation.flipbook?.frames.removeLast()
        try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)

        let expected = ["bitmap-\(design.id.uuidString).bin", "flipbook-0.bin"]
        #expect(try Package.names(in: url.appending(path: "assets")) == expected)
        #expect(try Package.names(in: url) == ["assets", "project.json"])
        #expect(try Package.names(in: scratch.dir) == ["Disc.holodisc"], "no .tmp-* sibling is left")
        #expect(try ProjectStore.load(from: url).project == project)

        // Down to nothing but settings: no file of the old project is left over.
        try ProjectStore.save(DiscProject(title: "EMPTY"), to: url, savedAt: Sample.savedAt)
        #expect(try Package.files(in: url).keys.sorted() == ["project.json"])
        #expect(try Package.names(in: scratch.dir) == ["Disc.holodisc"])
    }

    @Test func aFailedSaveLeavesThePreviousPackageByteForByte() throws {
        let scratch = try StoreScratch("failed")
        defer { scratch.remove() }
        let url = scratch.package()
        let old = Sample.compactProject()
        try ProjectStore.save(old, to: url, savedAt: Sample.savedAt)
        let before = try Package.files(in: url)

        var new = try Sample.richProject(mediaIn: scratch.dir.appending(path: "media"))
        new.layers.append(old.layers[0])
        var staged: URL?
        let message = writeFailure {
            try ProjectStore.save(new, to: url, savedAt: Sample.savedAt.addingTimeInterval(60)) { staging in
                staged = staging
                // Everything is written by now — next to the target, which is still the old project.
                #expect(try ProjectStore.load(from: staging).project == new)
                #expect(try ProjectStore.load(from: url).project == old)
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }

        #expect(message == "The project couldn’t be saved. The disk is full.")
        let staging = try #require(staged)
        #expect(staging.lastPathComponent.hasPrefix(".tmp-"))
        #expect(staging.pathExtension == "holodisc")
        #expect(staging.deletingLastPathComponent().standardizedFileURL.path == scratch.dir.standardizedFileURL.path)
        #expect(!Package.exists(staging))
        #expect(try Package.names(in: scratch.dir) == ["Disc.holodisc", "media"], "no staging folder is left")
        #expect(try Package.files(in: url) == before)
        let document = try ProjectStore.load(from: url)
        #expect(document.project == old)
        #expect(document.savedAt == Sample.savedAt)
    }

    @Test func aFailedFirstSaveLeavesNothingBehind() throws {
        let scratch = try StoreScratch("failed-first")
        defer { scratch.remove() }
        struct Interrupted: Error {}
        var reached = false

        let message = writeFailure {
            try ProjectStore.save(Sample.compactProject(), to: scratch.package(), savedAt: Sample.savedAt) { _ in
                reached = true
                throw Interrupted()
            }
        }

        #expect(reached)
        #expect(message?.hasPrefix("The project couldn’t be saved. ") == true)
        #expect(try Package.names(in: scratch.dir).isEmpty)
    }

    @Test func unchangedAssetsAreCarriedOverNotWrittenAgain() throws {
        let scratch = try StoreScratch("reuse")
        defer { scratch.remove() }
        let url = scratch.package()
        var project = Sample.compactProject()
        let mesh = project.layers[0].meshReference
        let unchanged = [project.layers[1].bitmapReference, "assets/flipbook-0.bin", "assets/flipbook-1.bin"]

        let first = try ProjectStore.save(project, to: url, savedAt: Sample.savedAt, beforeCommit: { _ in })
        #expect(first == ProjectStore.SaveSummary(reusedAssets: 0, writtenAssets: 4))
        // Age the files, so that one written again shows by its date.
        let old = Date(timeIntervalSince1970: 1_000_000_000)
        for reference in unchanged + [mesh] { try Package.setModified(old, of: url.appending(path: reference)) }
        let before = try Package.files(in: url)

        project.layers[0].content = .model3D(ProceduralMeshes.crystal())
        project.title = "EDITED"
        let second = try ProjectStore.save(project, to: url, savedAt: Sample.savedAt, beforeCommit: { _ in })

        #expect(second == ProjectStore.SaveSummary(reusedAssets: 3, writtenAssets: 1))
        let after = try Package.files(in: url)
        for reference in unchanged {
            #expect(after[reference] == before[reference], "\(reference) has the same content")
            #expect(try Package.modified(url.appending(path: reference)) == old, "\(reference) was not written again")
        }
        #expect(after[mesh] == ProjectStore.encodeMesh(ProceduralMeshes.crystal()))
        #expect(try Package.modified(url.appending(path: mesh)) != old)
        #expect(try ProjectStore.load(from: url).project == project)

        // Nothing changed at all: nothing is written but project.json.
        let third = try ProjectStore.save(project, to: url, savedAt: Sample.savedAt, beforeCommit: { _ in })
        #expect(third == ProjectStore.SaveSummary(reusedAssets: 4, writtenAssets: 0))
        #expect(try Package.files(in: url) == after)
    }

    @Test func anAssetIsCarriedOverOnlyWhenItsBytesAreTheSame() throws {
        let scratch = try StoreScratch("reuse-bytes")
        defer { scratch.remove() }
        let url = scratch.package()
        let project = Sample.compactProject()
        try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)
        // The file on disk rots — same name, same length — and the next save must not keep it.
        let file = url.appending(path: project.layers[1].bitmapReference)
        var rotten = try Data(contentsOf: file)
        rotten[rotten.count - 1] ^= 0xFF
        try rotten.write(to: file)
        try #require(try ProjectStore.load(from: url).project != project)

        let summary = try ProjectStore.save(project, to: url, savedAt: Sample.savedAt, beforeCommit: { _ in })

        #expect(summary == ProjectStore.SaveSummary(reusedAssets: 3, writtenAssets: 1))
        #expect(try ProjectStore.load(from: url).project == project)
    }

    @Test func onlyHolodiscPackagesAreEverReplaced() throws {
        let scratch = try StoreScratch("targets")
        defer { scratch.remove() }
        let folder = scratch.dir.appending(path: "Documents")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("keep me".utf8).write(to: folder.appending(path: "notes.txt"))
        let project = Sample.compactProject()

        for target in [folder, scratch.dir.appending(path: "Disc.txt"), scratch.dir.appending(path: "Disc")] {
            let message = writeFailure { try ProjectStore.save(project, to: target) }
            let name = target.lastPathComponent
            #expect(message == "The project couldn’t be saved. “\(name)” is not a “.holodisc” project file.")
        }
        let remote = try #require(URL(string: "https://example.com/Disc.holodisc"))
        let refused = writeFailure { try ProjectStore.save(project, to: remote) }
        #expect(refused == "The project couldn’t be saved. “\(remote.absoluteString)” is not a place on a disk.")
        // A link called .holodisc that leads to an ordinary folder is no way around that.
        let stray = scratch.package("Stray")
        try FileManager.default.createSymbolicLink(at: stray, withDestinationURL: folder)
        let linked = writeFailure { try ProjectStore.save(project, to: stray) }
        #expect(linked == "The project couldn’t be saved. “Stray.holodisc” is a link to “Documents”, "
            + "which is not a project file.")

        #expect(try Package.names(in: scratch.dir) == ["Documents", "Stray.holodisc"])
        #expect(try Package.files(in: folder) == ["notes.txt": Data("keep me".utf8)])
    }

    @Test func aLinkToAPackageThatIsGoneIsRefusedInPlainWords() throws {
        let scratch = try StoreScratch("dangling")
        defer { scratch.remove() }
        let fm = FileManager.default
        let absolute = scratch.package("Absolute"), relative = scratch.package("Relative")
        try fm.createSymbolicLink(at: absolute, withDestinationURL: scratch.package("Gone"))
        try fm.createSymbolicLink(atPath: relative.path, withDestinationPath: "Also gone.holodisc")

        for link in [absolute, relative] {
            let name = link.lastPathComponent
            let message = writeFailure { try ProjectStore.save(Sample.compactProject(), to: link) }
            #expect(message == "The project couldn’t be saved. “\(name)” is a link to a project that can’t be found.")
            #expect(throws: ProjectStoreError.notAProject(name)) { try ProjectStore.load(from: link) }
        }
        // Nothing was written next to the links, and they are still links.
        #expect(try Package.names(in: scratch.dir) == ["Absolute.holodisc", "Relative.holodisc"])
        #expect(try fm.destinationOfSymbolicLink(atPath: relative.path) == "Also gone.holodisc")
    }

    @Test func aSaveTheDiskRefusesLeavesNothingBehind() throws {
        let scratch = try StoreScratch("refused")
        defer { scratch.remove() }
        let fm = FileManager.default
        let project = Sample.compactProject()

        // Staged in full, and then the name the package should get is longer than a disk allows.
        let tooLong = writeFailure {
            try ProjectStore.save(project, to: scratch.package(String(repeating: "n", count: 300)))
        }
        #expect(tooLong?.hasPrefix("The project couldn’t be saved. ") == true)
        #expect(tooLong?.contains(".tmp-") == false, "the message must not name the staging folder: \(tooLong ?? "")")
        #expect(try Package.names(in: scratch.dir).isEmpty)

        // A folder that may not be written to, with a package in it and without.
        let locked = scratch.dir.appending(path: "Locked", directoryHint: .isDirectory)
        try fm.createDirectory(at: locked, withIntermediateDirectories: true)
        try ProjectStore.save(project, to: locked.appending(path: "Disc.holodisc"), savedAt: Sample.savedAt)
        let before = try Package.files(in: locked)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        // The superuser may write anywhere, so there would be nothing to refuse.
        guard getuid() != 0 else { return }
        for name in ["Disc.holodisc", "New.holodisc"] {
            let message = writeFailure { try ProjectStore.save(project, to: locked.appending(path: name)) }
            #expect(message == "The project couldn’t be saved. You don’t have permission to save in that folder.")
        }
        #expect(try Package.files(in: locked) == before)
        #expect(try Package.names(in: locked) == ["Disc.holodisc"])
    }

    @Test func savingThroughALinkUpdatesThePackageItPointsTo() throws {
        let scratch = try StoreScratch("link")
        defer { scratch.remove() }
        let real = scratch.package("Real"), link = scratch.package("Link")
        let first = Sample.compactProject()
        var second = first
        second.title = "SECOND"
        try ProjectStore.save(first, to: real, savedAt: Sample.savedAt)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        #expect(try ProjectStore.load(from: link).project == first)

        try ProjectStore.save(second, to: link, savedAt: Sample.savedAt)

        #expect(try ProjectStore.load(from: real).project == second)
        #expect(try ProjectStore.load(from: link).project == second)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == real.path)
        #expect(try Package.names(in: scratch.dir) == ["Link.holodisc", "Real.holodisc"])
    }

    @Test func aSaveThatCannotStartIsAWriteFailure() throws {
        let scratch = try StoreScratch("blocked")
        defer { scratch.remove() }
        let file = scratch.dir.appending(path: "plain.txt")
        try Data("plain".utf8).write(to: file)

        let message = writeFailure {
            try ProjectStore.save(Sample.compactProject(), to: file.appending(path: "Sub/Disc.holodisc"))
        }
        #expect(message?.hasPrefix("The project couldn’t be saved. ") == true)
        #expect(message?.contains(".tmp-") == false, "the message must not name the staging folder: \(message ?? "")")
        #expect(try Package.names(in: scratch.dir) == ["plain.txt"])
        #expect(try Data(contentsOf: file) == Data("plain".utf8))
    }

    @Test func modelNormalsAreCheckedAfterRecalculationAndBeforeReplacement() throws {
        let scratch = try StoreScratch("save-normals")
        defer { scratch.remove() }
        let url = scratch.package()
        var project = Sample.compactProject()
        var mesh = Sample.quad
        mesh.normals.removeLast()
        project.layers[0].content = .model3D(mesh)
        try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)
        mesh.recalculateNormals()
        #expect(try ProjectStore.load(from: url).project.layers[0].storedMesh == mesh)
        let before = try Package.files(in: url)

        // The second mesh has finite positions, but the cross product overflows during recalculation.
        var overflow = Sample.quad
        overflow.positions[1].x = .greatestFiniteMagnitude
        overflow.positions[2] = SIMD3(0, 2, 0)
        overflow.indices = [0, 1, 2]
        overflow.normals = []
        mesh.normals[0].z = .infinity
        for invalid in [mesh, overflow] {
            project.layers[0].content = .model3D(invalid)
            let message = writeFailure { try ProjectStore.save(project, to: url) }
            #expect(message?.contains("vertex 0 has a normal that is not a finite number") == true)
            #expect(try Package.files(in: url) == before)
        }
    }

    @Test func whatCouldNotBeReadBackIsNotSaved() throws {
        let scratch = try StoreScratch("unstorable")
        defer { scratch.remove() }
        let url = scratch.package()
        let good = Sample.compactProject()
        try ProjectStore.save(good, to: url, savedAt: Sample.savedAt)
        let before = try Package.files(in: url)

        var badIndex = Sample.quad
        badIndex.indices[5] = 4
        var notANumber = Sample.quad
        notANumber.positions[1].y = .nan
        var looseIndex = Sample.quad
        looseIndex.indices.removeLast()
        let shortPlane = DesignBitmap(width: 3, height: 2, luminance: [1, 2, 3], alpha: [1, 2, 3, 4, 5, 6])
        let noPixels = DesignBitmap(width: 0, height: 0, luminance: [], alpha: [])
        let tooWide = DesignBitmap(width: 20_000, height: 1, luminance: [], alpha: [])
        func changed(_ change: (inout DiscProject) -> Void) -> DiscProject {
            var project = good
            change(&project)
            return project
        }
        let cases: [(DiscProject, String)] = [
            (changed { $0.layers[0].content = .model3D(badIndex) },
             "Layer “Model” has damaged data: index 5 points at vertex 4, beyond the vertex count of 4."),
            (changed { $0.layers[0].content = .model3D(notANumber) },
             "Layer “Model” has damaged data: vertex 1 has a position that is not a finite number."),
            (changed { $0.layers[0].content = .model3D(looseIndex) },
             "Layer “Model” has damaged data: an index count of 5 is not a whole number of triangles."),
            (changed { $0.layers[1].content = .design2D(shortPlane, ReliefSettings()) },
             "Layer “Design” has damaged data: its pixel data does not match its 3 × 2 size."),
            (changed { $0.layers[1].content = .design2D(noPixels, ReliefSettings()) },
             "Layer “Design” has damaged data: an image size of 0 × 0 pixels is not valid (1 to 16384 per side)."),
            (changed { $0.layers[1].content = .design2D(tooWide, ReliefSettings()) },
             "Layer “Design” has damaged data: an image size of 20000 × 1 pixels is not valid (1 to 16384 per side)."),
            (changed { $0.animation.flipbook?.frames[1] = shortPlane },
             "Animation frame 2 has damaged data: its pixel data does not match its 3 × 2 size."),
        ]
        for (project, expected) in cases {
            let message = writeFailure { try ProjectStore.save(project, to: url) }
            #expect(message == "The project couldn’t be saved. \(expected) Remove it or import it again.")
        }
        #expect(try Package.files(in: url) == before)
        #expect(try Package.names(in: scratch.dir) == ["Disc.holodisc"])
        #expect(try ProjectStore.load(from: url).project == good)
    }

    @Test func aPlainFileAtTheTargetGivesWayToThePackage() throws {
        let scratch = try StoreScratch("over-file")
        defer { scratch.remove() }
        let url = scratch.package()
        try Data("PK\u{3}\u{4} an old export".utf8).write(to: url)
        let project = Sample.compactProject()

        try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)

        #expect(try ProjectStore.load(from: url).project == project)
        #expect(try Package.names(in: scratch.dir) == ["Disc.holodisc"])
    }

    @Test func savingCreatesMissingFoldersAndCopesWithAnyName() throws {
        let scratch = try StoreScratch("names")
        defer { scratch.remove() }
        let project = Sample.compactProject()
        let folder = scratch.dir.appending(path: "Mes disques ✨/Été 2026")
        let names = ["Ünï cødé 日本語.holodisc", "100% #1?.HoloDisc", "trailing dot..holodisc", ".hidden.holodisc"]
        for name in names {
            let url = folder.appending(path: name)
            try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)
            try ProjectStore.save(project, to: url, savedAt: Sample.savedAt)
            #expect(try ProjectStore.load(from: url).project == project, "\(name)")
        }
        #expect(try Package.names(in: folder).count == names.count, "one package each and no staging folder")
    }

    @Test func savesFromSeveralThreadsNeitherFailNorTearThePackage() async throws {
        let scratch = try StoreScratch("threads")
        defer { scratch.remove() }
        let projects = (0..<8).map { number in
            var project = Sample.compactProject()
            project.title = "WRITER \(number)"
            project.layers.removeFirst(number % 3)
            return project
        }
        // A new package every round: the first save of a package is where two writers can collide.
        let rounds = 24
        for round in 0..<rounds {
            let url = scratch.package("Disc \(round)")
            try await withThrowingTaskGroup(of: Void.self) { group in
                for project in projects {
                    group.addTask { try ProjectStore.save(project, to: url, savedAt: Sample.savedAt) }
                }
                try await group.waitForAll()
            }
            // No writer failed, and what is on disk is one writer's project from end to end.
            #expect(projects.contains(try ProjectStore.load(from: url).project), "round \(round)")
        }
        let names = try Package.names(in: scratch.dir)
        #expect(names.count == rounds && names.allSatisfy { $0.hasPrefix("Disc ") }, "no staging folder is left")
    }

    @Test func aSaveThatLosesItsNameAtTheLastMomentFailsCleanly() throws {
        let scratch = try StoreScratch("taken")
        defer { scratch.remove() }
        let url = scratch.package()

        // Staging is done, and then something else appears under the package's name before the swap.
        let message = writeFailure {
            try ProjectStore.save(Sample.compactProject(), to: url, savedAt: Sample.savedAt) { _ in
                try FileManager.default.createSymbolicLink(at: url, withDestinationURL: scratch.package("Gone"))
            }
        }

        #expect(message?.hasPrefix("The project couldn’t be saved. ") == true)
        // The message is about the package the user named, not the hidden folder it was staged in.
        #expect(message?.contains("“Disc.holodisc”") == true, "\(message ?? "")")
        #expect(message?.contains(".tmp-") == false, "\(message ?? "")")
        #expect(try Package.names(in: scratch.dir) == ["Disc.holodisc"], "only what took the name is there")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: url.path) == scratch.package("Gone").path)
    }
}

// MARK: - Write coordinator

@Suite("ProjectStore: the write coordinator keeps the newest snapshot")
struct ProjectStoreWriteCoordinatorTests {
    private static func snapshot(_ revision: UInt64) -> DiscProject {
        var project = Sample.compactProject()
        project.title = "REVISION \(revision)"
        return project
    }

    private static func title(at url: URL) throws -> String {
        try ProjectStore.load(from: url).project.title
    }

    @Test func aStaleRevisionIsSkippedAndTheNewerContentStays() throws {
        let scratch = try StoreScratch("stale")
        defer { scratch.remove() }
        let url = scratch.package()
        let coordinator = ProjectWriteCoordinator()

        #expect(try coordinator.write(Self.snapshot(5), to: url, revision: 5, savedAt: Sample.savedAt))
        let newest = try Package.files(in: url)
        #expect(try coordinator.write(Self.snapshot(3), to: url, revision: 3, savedAt: Sample.savedAt) == false)
        #expect(try coordinator.write(Self.snapshot(0), to: url, revision: 0) == false)

        #expect(try Package.files(in: url) == newest)
        #expect(try Self.title(at: url) == "REVISION 5")

        // The same revision again writes (a retry with the latest state), and so does a higher one.
        var retried = Self.snapshot(5)
        retried.views = 20
        #expect(try coordinator.write(retried, to: url, revision: 5, savedAt: Sample.savedAt))
        #expect(try ProjectStore.load(from: url).project == retried)
        #expect(try coordinator.write(Self.snapshot(6), to: url, revision: 6, savedAt: Sample.savedAt))
        #expect(try coordinator.write(Self.snapshot(5), to: url, revision: 5) == false)
        #expect(try Self.title(at: url) == "REVISION 6")
        #expect(try coordinator.write(Self.snapshot(.max), to: url, revision: .max))
        #expect(try coordinator.write(Self.snapshot(.max - 1), to: url, revision: .max - 1) == false)
        #expect(try Self.title(at: url) == "REVISION \(UInt64.max)")
    }

    @Test func revisionsAreRememberedPerPackageHoweverItsPathIsSpelled() throws {
        let scratch = try StoreScratch("paths")
        defer { scratch.remove() }
        let url = scratch.package(), other = scratch.package("Other")
        let coordinator = ProjectWriteCoordinator()
        try coordinator.write(Self.snapshot(9), to: url, revision: 9)

        // Another package starts from nothing…
        #expect(try coordinator.write(Self.snapshot(1), to: other, revision: 1))
        #expect(try Self.title(at: other) == "REVISION 1")
        // …and so does another coordinator: what was written is remembered, not read from the disk.
        #expect(try ProjectWriteCoordinator().write(Self.snapshot(2), to: url, revision: 2))
        #expect(try coordinator.write(Self.snapshot(9), to: url, revision: 9))

        // The same package by another spelling of its path is the same package.
        let dotted = scratch.dir.appending(path: "Nowhere/../Disc.holodisc")
        let slashed = URL(filePath: url.path, directoryHint: .isDirectory)
        #expect(try coordinator.write(Self.snapshot(4), to: dotted, revision: 4) == false)
        #expect(try coordinator.write(Self.snapshot(4), to: slashed, revision: 4) == false)
        #expect(try Self.title(at: url) == "REVISION 9")
        #expect(try coordinator.write(Self.snapshot(12), to: dotted, revision: 12))
        #expect(try coordinator.write(Self.snapshot(11), to: url, revision: 11) == false)
        #expect(try Self.title(at: url) == "REVISION 12")
    }

    @Test func theFirstWriteIntoAFolderThatDoesNotExistYetCounts() throws {
        let scratch = try StoreScratch("fresh")
        defer { scratch.remove() }
        // As on first launch, the write itself creates the folder. On macOS the temporary folder has
        // two spellings, and the long one is only folded into the short one once the folder exists.
        let short = scratch.store.autosaveURL
        let long = URL(filePath: (short.path.hasPrefix("/var/") ? "/private" : "") + short.path)
        let coordinator = ProjectWriteCoordinator()

        #expect(try coordinator.write(Self.snapshot(8), to: long, revision: 8))
        #expect(try coordinator.write(Self.snapshot(7), to: long, revision: 7) == false)
        #expect(try coordinator.write(Self.snapshot(6), to: short, revision: 6) == false)
        #expect(try Self.title(at: short) == "REVISION 8")
    }

    @Test func aWriteThatFailsIsNotRemembered() throws {
        let scratch = try StoreScratch("failed-write")
        defer { scratch.remove() }
        let url = scratch.package()
        let coordinator = ProjectWriteCoordinator()
        try coordinator.write(Self.snapshot(2), to: url, revision: 2)
        var damaged = Sample.quad
        damaged.indices[0] = 99
        var broken = Self.snapshot(9)
        broken.layers[0].content = .model3D(damaged)

        #expect(writeFailure { try coordinator.write(broken, to: url, revision: 9) } != nil)

        // Revision 9 never reached the disk, so 4 is still newer than what is there.
        #expect(try coordinator.write(Self.snapshot(4), to: url, revision: 4))
        #expect(try Self.title(at: url) == "REVISION 4")
        #expect(try coordinator.write(Self.snapshot(3), to: url, revision: 3) == false)
    }

    @Test func concurrentWritesEndWithTheHighestRevisionOnDisk() async throws {
        let scratch = try StoreScratch("race")
        defer { scratch.remove() }
        let url = scratch.package()
        let coordinator = ProjectWriteCoordinator()
        // 1…32 in a scrambled but fixed order (13 is coprime to 32).
        let revisions = (0..<32).map { UInt64($0 * 13 % 32 + 1) }
        try #require(Set(revisions).count == 32)
        let snapshots = revisions.map { ($0, Self.snapshot($0)) }

        let written = try await withThrowingTaskGroup(of: (UInt64, Bool).self) { group in
            for (revision, project) in snapshots {
                group.addTask {
                    (revision, try coordinator.write(project, to: url, revision: revision, savedAt: Sample.savedAt))
                }
            }
            var written: [UInt64: Bool] = [:]
            for try await (revision, wrote) in group { written[revision] = wrote }
            return written
        }

        #expect(written.count == 32)
        #expect(written[32] == true, "the newest snapshot is never the one skipped")
        let newest = try #require(snapshots.first { $0.0 == 32 }).1
        #expect(try ProjectStore.load(from: url).project == newest)
        #expect(try Package.names(in: scratch.dir) == ["Disc.holodisc"])
        // Once the newest is down, everything older is stale.
        #expect(try coordinator.write(Self.snapshot(31), to: url, revision: 31) == false)
    }
}

// MARK: - Launch, archive, recents

@Suite("ProjectStore: standard paths, launch document, archive and recent projects")
struct ProjectStoreLibraryTests {
    @Test func pathsHangOffTheBaseDirectory() {
        let base = URL(filePath: "/Users/someone/Library/Application Support/HoloDisc", directoryHint: .isDirectory)
        let store = ProjectStore(baseDirectory: base)

        #expect(store.baseDirectory == base)
        #expect(store.projectsDirectory.path == base.path + "/Projects")
        #expect(store.autosaveURL.path == base.path + "/Projects/Autosave.holodisc")
        #expect(store.archiveDirectory.path == base.path + "/Projects/Archive")
        #expect(store.recentProjectsURL.path == base.path + "/RecentProjects.json")
        #expect(store.projectsDirectory.hasDirectoryPath)
        #expect(store.archiveDirectory.hasDirectoryPath)
        #expect(ProjectStore.isProjectPackage(store.autosaveURL))
        #expect(store == ProjectStore(baseDirectory: base))
        #expect(store != ProjectStore(baseDirectory: base.appending(path: "Other", directoryHint: .isDirectory)))

        // The standard store is the app's own data directory. Only its paths are looked at here.
        #expect(ProjectStore.standard.baseDirectory == HoloDiscPaths.applicationSupport())
        #expect(ProjectStore.standard == ProjectStore())
        #expect(ProjectStore.autosaveURL == ProjectStore.standard.autosaveURL)
        #expect(ProjectStore.autosaveURL.lastPathComponent == "Autosave.holodisc")

        #expect(ProjectStore.fileExtension == "holodisc")
        #expect(ProjectStore.schemaVersion == 1)
        #expect(ProjectStore.maxRecentProjects == 10)
        #expect(ProjectStore.contentTypeIdentifier == "org.holodisc.project")
    }

    @Test func packagesAreKnownByTheirExtensionInAnyCase() {
        for name in ["Disc.holodisc", "Disc.HOLODISC", "Disc.HoloDisc", "two words.holodisc", ".tmp-1.holodisc",
                     "Disc.holodisc/", "archive.tar.holodisc"] {
            #expect(ProjectStore.isProjectPackage(URL(filePath: "/tmp/\(name)")), "\(name)")
        }
        for name in ["Disc", "Disc.holodisc.zip", "holodisc", "Disc.holo", "Disc.txt", "Disc.holodisc/project.json"] {
            #expect(!ProjectStore.isProjectPackage(URL(filePath: "/tmp/\(name)")), "\(name)")
        }
    }

    @Test func launchOpensTheLastDocumentThenTheAutosaveThenNothing() throws {
        let scratch = try StoreScratch("launch")
        defer { scratch.remove() }
        let store = scratch.store
        let document = scratch.package("Mixtape")
        let project = Sample.compactProject()

        // A fresh install: nothing to restore, whatever the preferences remember.
        #expect(store.launchDocumentURL(lastDocumentPath: nil) == nil)
        #expect(store.launchDocumentURL(lastDocumentPath: document.path) == nil)

        try ProjectStore.save(project, to: store.autosaveURL, savedAt: Sample.savedAt)
        #expect(store.launchDocumentURL(lastDocumentPath: nil)?.path == store.autosaveURL.path)
        #expect(store.launchDocumentURL(lastDocumentPath: "")?.path == store.autosaveURL.path)
        #expect(store.launchDocumentURL(lastDocumentPath: document.path)?.path == store.autosaveURL.path,
                "a document that is gone falls through to the autosave")

        try ProjectStore.save(project, to: document, savedAt: Sample.savedAt)
        let launch = try #require(store.launchDocumentURL(lastDocumentPath: document.path))
        #expect(launch.path == document.path)
        #expect(try ProjectStore.load(from: launch).project == project)

        // Only a package folder counts as the last document.
        let folder = scratch.dir.appending(path: "Folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = scratch.package("File")
        try Data("x".utf8).write(to: file)
        for stale in [folder.path, file.path, document.path + "/project.json", "Mixtape.holodisc"] {
            #expect(store.launchDocumentURL(lastDocumentPath: stale)?.path == store.autosaveURL.path, "\(stale)")
        }

        try FileManager.default.removeItem(at: store.autosaveURL)
        #expect(store.launchDocumentURL(lastDocumentPath: folder.path) == nil)
        #expect(store.launchDocumentURL(lastDocumentPath: document.path)?.path == document.path)
    }

    @Test func archivingMovesTheAutosaveUnderATimestampAndItsTitle() throws {
        let scratch = try StoreScratch("archive")
        defer { scratch.remove() }
        let store = scratch.store
        var project = Sample.compactProject()
        project.title = "MIDNIGHT MIXTAPE"
        try ProjectStore.save(project, to: store.autosaveURL, savedAt: Sample.savedAt)
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let archived = try #require(try store.archiveAutosave(now: now))

        // yyyyMMdd-HHmmss in local time, worked out here with a calendar rather than a date format.
        let parts = Calendar(identifier: .gregorian).dateComponents(in: .current, from: now)
        func digits(_ value: Int?, _ width: Int) throws -> String {
            let text = String(try #require(value))
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        let day = try digits(parts.year, 4) + digits(parts.month, 2) + digits(parts.day, 2)
        let time = try digits(parts.hour, 2) + digits(parts.minute, 2) + digits(parts.second, 2)
        #expect(archived.lastPathComponent == "\(day)-\(time)-midnight-mixtape.holodisc")
        #expect(archived.deletingLastPathComponent().path == store.archiveDirectory.path)
        #expect(try Package.names(in: store.archiveDirectory) == [archived.lastPathComponent])

        // Moved, not copied — and what was saved is what is there.
        #expect(!Package.exists(store.autosaveURL))
        let document = try ProjectStore.load(from: archived)
        #expect(document.project == project)
        #expect(document.savedAt == Sample.savedAt)
        #expect(store.launchDocumentURL(lastDocumentPath: nil) == nil)
        #expect(try store.archiveAutosave(now: now) == nil)
    }

    @Test func thereIsNothingToArchiveWithoutAnAutosave() throws {
        let scratch = try StoreScratch("archive-none")
        defer { scratch.remove() }
        let store = scratch.store

        #expect(try store.archiveAutosave() == nil)
        #expect(!Package.exists(store.baseDirectory), "asking must not create anything")
    }

    @Test func archiveStampIsLocalTimeInDigits() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let losAngeles = try #require(TimeZone(identifier: "America/Los_Angeles"))

        #expect(ProjectStore.archiveStamp(Sample.savedAt, timeZone: utc) == "20261208-091530")
        #expect(ProjectStore.archiveStamp(Sample.savedAt, timeZone: tokyo) == "20261208-181530")
        #expect(ProjectStore.archiveStamp(Sample.savedAt, timeZone: losAngeles) == "20261208-011530")
        #expect(ProjectStore.archiveStamp(Date(timeIntervalSince1970: 0), timeZone: utc) == "19700101-000000")
        let local = ProjectStore.archiveStamp(Sample.savedAt, timeZone: .current)
        #expect(ProjectStore.archiveStamp(Sample.savedAt) == local)
    }

    @Test func slugKeepsLowercaseASCIILettersAndDigits() {
        let cases = [
            ("MIDNIGHT MIXTAPE", "midnight-mixtape"),
            ("HOLODISC · 2026", "holodisc-2026"),
            ("  --Hello,   World!!  ", "hello-world"),
            ("Mix #1/2: “Side B”", "mix-1-2-side-b"),
            ("../../etc/passwd", "etc-passwd"),
            ("\u{DC}n\u{EF}c\u{F8}d\u{E9} 日本語 Mix", "n-c-d-mix"),
            ("\u{C0}\u{C9}\u{CE} ✨", "untitled"),
            ("", "untitled"),
            (" \n\t", "untitled"),
            ("···", "untitled"),
            ("a", "a"),
            ("42", "42"),
            (String(repeating: "a", count: 60), String(repeating: "a", count: 40)),
            (String(repeating: "a", count: 39) + " b c", String(repeating: "a", count: 39)),
            (String(repeating: "ab ", count: 20), String(repeating: "ab-", count: 13) + "a"),
        ]
        for (title, slug) in cases {
            #expect(ProjectStore.slug(title) == slug, "“\(title)”")
            #expect(ProjectStore.slug(title).count <= 40)
        }
    }

    @Test func anArchiveNameThatIsTakenGetsANumber() throws {
        let scratch = try StoreScratch("archive-collision")
        defer { scratch.remove() }
        let store = scratch.store
        var names: [String] = []
        for views in [10, 20, 30] {
            try ProjectStore.save(DiscProject(title: "Take", views: views), to: store.autosaveURL)
            names.append(try #require(try store.archiveAutosave(now: Sample.savedAt)).lastPathComponent)
        }

        let stem = "\(ProjectStore.archiveStamp(Sample.savedAt))-take"
        #expect(names == ["\(stem).holodisc", "\(stem)-2.holodisc", "\(stem)-3.holodisc"])
        #expect(try Package.names(in: store.archiveDirectory) == names.sorted())
        // Each kept its own content.
        let archived = names.map { store.archiveDirectory.appending(path: $0) }
        #expect(try archived.map { try ProjectStore.load(from: $0).project.views } == [10, 20, 30])
    }

    @Test func aDamagedAutosaveIsArchivedAllTheSame() throws {
        let scratch = try StoreScratch("archive-corrupt")
        defer { scratch.remove() }
        let store = scratch.store
        let fm = FileManager.default
        let stamp = ProjectStore.archiveStamp(Sample.savedAt)
        let projectFile = store.autosaveURL.appending(path: "project.json")

        // A project file that cannot be read, next to work that still can.
        try fm.createDirectory(at: store.autosaveURL.appending(path: "assets"), withIntermediateDirectories: true)
        try Data("{ \"title\": \"HALF WRIT".utf8).write(to: projectFile)
        try ProjectStore.encodeMesh(Sample.quad).write(to: store.autosaveURL.appending(path: "assets/mesh-1.bin"))
        let first = try #require(try store.archiveAutosave(now: Sample.savedAt))
        #expect(first.lastPathComponent == "\(stamp)-untitled.holodisc")
        #expect(try Package.files(in: first) == ["project.json": Data("{ \"title\": \"HALF WRIT".utf8),
                                                  "assets/mesh-1.bin": ProjectStore.encodeMesh(Sample.quad)])
        #expect(!Package.exists(store.autosaveURL))

        // A title that is not text.
        try fm.createDirectory(at: store.autosaveURL, withIntermediateDirectories: true)
        try Data(#"{ "title": 7 }"#.utf8).write(to: projectFile)
        let second = try #require(try store.archiveAutosave(now: Sample.savedAt))
        #expect(second.lastPathComponent == "\(stamp)-untitled-2.holodisc")

        // A readable title is used even when the rest of the file is not a project this version opens.
        try fm.createDirectory(at: store.autosaveURL, withIntermediateDirectories: true)
        try Data(#"{ "title": "Rescue Me", "schemaVersion": 99 }"#.utf8).write(to: projectFile)
        let third = try #require(try store.archiveAutosave(now: Sample.savedAt))
        #expect(third.lastPathComponent == "\(stamp)-rescue-me.holodisc")

        // No project file at all, and not even a folder.
        try fm.createDirectory(at: store.autosaveURL, withIntermediateDirectories: true)
        let fourth = try #require(try store.archiveAutosave(now: Sample.savedAt))
        #expect(fourth.lastPathComponent == "\(stamp)-untitled-3.holodisc")
        try Data("not a folder".utf8).write(to: store.autosaveURL)
        let fifth = try #require(try store.archiveAutosave(now: Sample.savedAt))
        #expect(fifth.lastPathComponent == "\(stamp)-untitled-4.holodisc")
        #expect(try Data(contentsOf: fifth) == Data("not a folder".utf8))
        #expect(try Package.names(in: store.projectsDirectory) == ["Archive"])
    }

    @Test func anArchiveThatCannotBeMadeLeavesTheAutosaveInPlace() throws {
        let scratch = try StoreScratch("archive-blocked")
        defer { scratch.remove() }
        let store = scratch.store
        let project = Sample.compactProject()
        try ProjectStore.save(project, to: store.autosaveURL, savedAt: Sample.savedAt)
        // A file sits where the Archive folder belongs.
        try Data("in the way".utf8).write(to: URL(filePath: store.archiveDirectory.path, directoryHint: .notDirectory))

        let message = writeFailure { try store.archiveAutosave(now: Sample.savedAt) }

        #expect(message?.hasPrefix("The unnamed project couldn’t be moved to the archive. ") == true)
        #expect(try ProjectStore.load(from: store.autosaveURL).project == project)
    }

    @Test func recentProjectsAreNewestFirstWithoutRepeats() throws {
        let scratch = try StoreScratch("recents")
        defer { scratch.remove() }
        let store = scratch.store
        let packages = try Package.makeEmpty(["A", "B", "C"], in: scratch.dir)
        let (a, b, c) = (packages[0], packages[1], packages[2])
        #expect(store.recentProjects().isEmpty)

        #expect(store.noteRecent(a) == [a])
        #expect(store.noteRecent(b) == [b, a])
        #expect(store.noteRecent(c) == [c, b, a])
        #expect(store.recentProjects() == [c, b, a])
        // Opening one again moves it to the front; it is not listed twice.
        #expect(store.noteRecent(a) == [a, c, b])
        #expect(store.noteRecent(a) == [a, c, b])
        #expect(store.recentProjects().allSatisfy { !$0.hasDirectoryPath && $0.isFileURL })

        // The list is a JSON array of absolute paths, and another store on the same folder reads it.
        let stored = try JSONSerialization.jsonObject(with: Data(contentsOf: store.recentProjectsURL)) as? [String]
        #expect(stored == [a.path, c.path, b.path])
        #expect(ProjectStore(baseDirectory: store.baseDirectory).recentProjects() == [a, c, b])

        #expect(store.removeRecent(c) == [a, b])
        #expect(store.removeRecent(c) == [a, b])
        #expect(store.recentProjects() == [a, b])
        store.clearRecentProjects()
        #expect(store.recentProjects().isEmpty)
        let cleared = try JSONSerialization.jsonObject(with: Data(contentsOf: store.recentProjectsURL)) as? [String]
        #expect(cleared == [])
    }

    @Test func theSamePackageByAnotherSpellingIsListedOnce() throws {
        let scratch = try StoreScratch("recents-spelling")
        defer { scratch.remove() }
        let store = scratch.store
        let a = try Package.makeEmpty(["A"], in: scratch.dir)[0]
        let spellings = [scratch.dir.appending(path: "Nowhere/../A.holodisc"),
                         URL(filePath: a.path, directoryHint: .isDirectory),
                         scratch.dir.appending(path: "./A.holodisc"), a]

        for spelling in spellings { store.noteRecent(spelling) }

        #expect(store.recentProjects() == [a])
        #expect(store.removeRecent(spellings[0]).isEmpty)
        #expect(store.recentProjects().isEmpty)
    }

    @Test func atMostTenRecentProjectsAreKept() throws {
        let scratch = try StoreScratch("recents-cap")
        defer { scratch.remove() }
        let store = scratch.store
        let packages = try Package.makeEmpty((1...13).map { "Disc \($0)" }, in: scratch.dir)

        for package in packages { store.noteRecent(package) }

        #expect(store.recentProjects() == Array(packages.reversed().prefix(10)))
        let stored = try JSONSerialization.jsonObject(with: Data(contentsOf: store.recentProjectsURL)) as? [String]
        #expect(stored?.count == 10)
        // A hand-edited list that is longer is cut down on reading as well.
        try JSONSerialization.data(withJSONObject: packages.map(\.path)).write(to: store.recentProjectsURL)
        #expect(store.recentProjects() == Array(packages.prefix(10)))
    }

    @Test func onlyPackagesThatStillExistAreListedAndNeverTheAutosave() throws {
        let scratch = try StoreScratch("recents-existing")
        defer { scratch.remove() }
        let store = scratch.store
        let fm = FileManager.default
        let packages = try Package.makeEmpty(["A", "B", "C"], in: scratch.dir)
        let (a, b, c) = (packages[0], packages[1], packages[2])
        for package in packages { store.noteRecent(package) }

        // Deleted, or replaced by something that is not a package folder.
        try fm.removeItem(at: b)
        #expect(store.recentProjects() == [c, a])
        try fm.removeItem(at: c)
        try Data("a file now".utf8).write(to: c)
        #expect(store.recentProjects() == [a])
        // Back again before the list is next written: it is listed again, in its old place.
        try fm.createDirectory(at: b, withIntermediateDirectories: true)
        #expect(store.recentProjects() == [b, a])

        // The autosave is where unnamed work lives, not a document to reopen.
        try ProjectStore.save(DiscProject(), to: store.autosaveURL)
        #expect(store.noteRecent(store.autosaveURL) == [b, a])
        // Nor is anything else that is not an existing .holodisc folder.
        let folder = scratch.dir.appending(path: "Folder")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let remote = try #require(URL(string: "https://example.com/A.holodisc"))
        for other in [folder, scratch.package("Never saved"), c, remote] {
            #expect(store.noteRecent(other) == [b, a], "\(other.lastPathComponent)")
        }
        try JSONSerialization.data(withJSONObject: [store.autosaveURL.path, folder.path, a.path])
            .write(to: store.recentProjectsURL)
        #expect(store.recentProjects() == [a])
    }

    @Test func aBrokenRecentsFileReadsAsEmptyAndIsReplaced() throws {
        let scratch = try StoreScratch("recents-garbage")
        defer { scratch.remove() }
        let store = scratch.store
        let a = try Package.makeEmpty(["A"], in: scratch.dir)[0]
        try FileManager.default.createDirectory(at: store.baseDirectory, withIntermediateDirectories: true)

        for garbage in ["", "not json", "{ \"recent\": [] }", "42", "[", "\u{0}\u{1}\u{2}"] {
            try Data(garbage.utf8).write(to: store.recentProjectsURL)
            #expect(store.recentProjects().isEmpty, "“\(garbage)”")
        }
        // Entries that are not absolute paths are skipped; the good one among them is kept.
        let mixed = "[1, null, { \"path\": \"x\" }, \"relative/Disc.holodisc\", \"\", [\"\(a.path)\"], \"\(a.path)\"]"
        try Data(mixed.utf8).write(to: store.recentProjectsURL)
        #expect(store.recentProjects() == [a])

        try Data("not json".utf8).write(to: store.recentProjectsURL)
        #expect(store.noteRecent(a) == [a])
        #expect(store.recentProjects() == [a])
    }

    @Test func recentProjectsNeverGetInTheWayWhenTheyCannotBeStored() throws {
        let scratch = try StoreScratch("recents-blocked")
        defer { scratch.remove() }
        let a = try Package.makeEmpty(["A"], in: scratch.dir)[0]
        // A file sits where the data folder belongs, so nothing can be written under it.
        let blocked = scratch.dir.appending(path: "blocked")
        try Data("in the way".utf8).write(to: blocked)
        let store = ProjectStore(baseDirectory: blocked)

        #expect(store.recentProjects().isEmpty)
        #expect(store.noteRecent(a) == [a], "the list is still answered")
        #expect(store.recentProjects().isEmpty)
        #expect(store.removeRecent(a).isEmpty)
        store.clearRecentProjects()
        #expect(try Data(contentsOf: blocked) == Data("in the way".utf8))
    }

    @Test func recentProjectsNotedFromSeveralThreadsAreAllKept() async throws {
        let scratch = try StoreScratch("recents-threads")
        defer { scratch.remove() }
        let store = scratch.store
        let packages = try Package.makeEmpty((1...10).map { "Disc \($0)" }, in: scratch.dir)

        await withTaskGroup(of: Void.self) { group in
            for package in packages {
                group.addTask { _ = store.noteRecent(package) }
            }
        }

        #expect(Set(store.recentProjects()) == Set(packages))
    }

    @Test func theUntouchedStarterIsNotWorthArchiving() throws {
        let scratch = try StoreScratch("starter-check")
        defer { scratch.remove() }
        #expect(ProjectStore.isUntouchedStarter(DiscProject.starter()))
        // The app starts on the full span, and layer IDs are new on every launch.
        var spanned = DiscProject.starter()
        for span in DiscSpan.allCases {
            spanned.discSpan = span
            #expect(ProjectStore.isUntouchedStarter(spanned), "\(span)")
        }
        // Restored from the autosave it is still the starter.
        try ProjectStore.save(spanned, to: scratch.package())
        let restored = try ProjectStore.load(from: scratch.package()).project
        #expect(ProjectStore.isUntouchedStarter(restored))

        func edited(_ what: String, _ change: (inout DiscProject) -> Void) {
            var project = DiscProject.starter()
            change(&project)
            #expect(!ProjectStore.isUntouchedStarter(project), "\(what)")
        }
        edited("title") { $0.title = "MINE" }
        edited("views") { $0.views += 1 }
        edited("light elevation") { $0.lightElevationDeg += 0.5 }
        edited("light azimuth") { $0.lightAzimuthDeg -= 0.5 }
        edited("media position") { $0.mediaPosition = .outer }
        edited("render style") { $0.renderStyle = .stereoParallax3D }
        edited("media preset") { $0.mediaPreset = .standard }
        edited("spiral shear") { $0.spiralShearTrimDeg = 20 }
        edited("trim outer margin") { $0.trimUnusedOuterMargin = true }
        edited("animation mode") { $0.animation.mode = .turntable }
        edited("animation preset") { $0.animation.preset = .pulse }
        edited("flipbook") { $0.animation.flipbook = Flipbook(name: "Loop", frames: [], layerID: UUID()) }
        edited("media file") {
            $0.mediaFiles = [MediaFile(url: URL(filePath: "/a.mov"), discPath: "a.mov", sizeBytes: 1)]
        }
        edited("layer moved") { $0.layers[0].angleDeg += 1 }
        edited("layer scaled") { $0.layers[0].scale *= 1.01 }
        edited("layer hidden") { $0.layers[1].isVisible = false }
        edited("layer renamed") { $0.layers[1].name = "Title" }
        edited("layer repeated") { $0.layers[0].repeatCount = 6 }
        edited("layer mirrored") { $0.layers[0].symmetryMode = .mirrorX }
        edited("text changed") { $0.layers[1].content = .curvedText3D(CurvedTextSpec(text: "HOLODISC · 2027")) }
        edited("model changed") { $0.layers[0].content = .model3D(ProceduralMeshes.crystal()) }
        edited("layers swapped") { $0.layers.swapAt(0, 1) }
        edited("layer added") { $0.layers.append($0.layers[0]) }
        edited("layer removed") { $0.layers.removeLast() }
        edited("all layers removed") { $0.layers = [] }
        #expect(!ProjectStore.isUntouchedStarter(DiscProject()))
        #expect(!ProjectStore.isUntouchedStarter(Sample.compactProject()))
    }
}

// MARK: - Saved assets

@Suite("ProjectStore: saved 3-D models and depth generations are found again")
struct ProjectStoreSavedAssetTests {
    @Test func modelFilesAreListedNewestFirst() throws {
        let scratch = try StoreScratch("meshes")
        defer { scratch.remove() }
        let fm = FileManager.default
        let directory = scratch.dir.appending(path: "MeshyCache", directoryHint: .isDirectory)
        try fm.createDirectory(at: directory.appending(path: "nested"), withIntermediateDirectories: true)
        try fm.createDirectory(at: directory.appending(path: "folder.obj"), withIntermediateDirectories: true)
        let day = Date(timeIntervalSince1970: 1_796_000_000)
        // Name, size in bytes, days after `day`.
        let files: [(String, Int, Double)] = [
            ("old chair.obj", 10, 0), ("Robot.USDZ", 2_000, 3), ("scan.ply", 30, 2), ("bracket.StL", 4, 2),
            ("newest.obj", 0, 5), ("notes.txt", 5, 9), ("model.obj.zip", 6, 9), ("obj", 7, 9), ("texture.png", 8, 9),
            (".hidden.obj", 9, 9), ("nested/inner.obj", 11, 9), ("folder.obj/part.obj", 12, 9),
        ]
        for (name, size, _) in files {
            try Data(repeating: 0x61, count: size).write(to: directory.appending(path: name))
        }
        for (name, _, days) in files {
            try Package.setModified(day.addingTimeInterval(days * 86_400), of: directory.appending(path: name))
        }
        try Package.setModified(day.addingTimeInterval(9 * 86_400), of: directory.appending(path: "folder.obj"))

        let assets = SavedAssetStore(meshDirectory: directory, depthDirectory: scratch.dir).meshAssets()

        // Newest first; the two from the same moment by name.
        #expect(assets.map(\.name) == ["newest", "Robot", "bracket", "scan", "old chair"])
        #expect(assets.map(\.url.lastPathComponent) == ["newest.obj", "Robot.USDZ", "bracket.StL", "scan.ply",
                                                        "old chair.obj"])
        #expect(assets.map(\.fileSize) == [0, 2_000, 4, 30, 10])
        #expect(assets.map(\.modifiedAt) == [5, 3, 2, 2, 0].map { day.addingTimeInterval($0 * 86_400) })
        let folder = directory.standardizedFileURL.path
        for asset in assets {
            #expect(asset.id == asset.url.path)
            #expect(asset.id.hasPrefix("/"))
            #expect(try Data(contentsOf: asset.url).count == Int(asset.fileSize))
            #expect(asset.url.deletingLastPathComponent().standardizedFileURL.path == folder)
        }
        #expect(Set(assets.map(\.id)).count == assets.count)
    }

    @Test func aMissingOrEmptyFolderHoldsNoAssets() throws {
        let scratch = try StoreScratch("no-assets")
        defer { scratch.remove() }
        let missing = SavedAssetStore(meshDirectory: scratch.dir.appending(path: "nope"),
                                      depthDirectory: scratch.dir.appending(path: "neither"))
        #expect(missing.meshAssets().isEmpty)
        #expect(missing.depthAssets().isEmpty)

        let empty = SavedAssetStore(meshDirectory: scratch.dir, depthDirectory: scratch.dir)
        #expect(empty.meshAssets().isEmpty)
        #expect(empty.depthAssets().isEmpty)
        // A file where a folder is expected is no reason to fail either.
        let file = scratch.dir.appending(path: "cache.obj")
        try Data("v 0 0 0".utf8).write(to: file)
        let wrong = SavedAssetStore(meshDirectory: file, depthDirectory: file)
        #expect(wrong.meshAssets().isEmpty)
        #expect(wrong.depthAssets().isEmpty)
        #expect(empty.meshAssets().map(\.name) == ["cache"])
    }

    @Test func depthGenerationsComeBackWithPromptDateFilesAndSettings() throws {
        let scratch = try StoreScratch("depth")
        defer { scratch.remove() }
        let directory = scratch.dir.appending(path: "DepthCache", directoryHint: .isDirectory)
        let cache = DepthCacheStore(directory: directory)
        let map = DepthMap(width: 2, height: 2, inverseDepth: [0.1, 0.2, 0.3, 0.4])
        let tuned = DepthReliefSettings(reliefDepth: 0.6, backgroundCutoff: 0.3, gamma: 1.2, smoothing: 0.5,
                                        resolution: 200, baseThickness: 0.04, edgeFeather: 0.1)
        let older = try cache.save(sourcePNG: Data([1, 2, 3]), depth: map, prompt: "a paper crane", settings: tuned,
                                   imageModel: "image-model", depthModel: "depth-model",
                                   createdAt: Date(timeIntervalSince1970: 1_796_000_000))
        let newer = try cache.save(sourcePNG: Data([4, 5]), depth: map, prompt: "", settings: DepthReliefSettings(),
                                   sourceName: "holiday photo.heic",
                                   createdAt: Date(timeIntervalSince1970: 1_796_500_000))

        let assets = SavedAssetStore(meshDirectory: scratch.dir, depthDirectory: directory).depthAssets()

        #expect(assets.map(\.id) == [newer.id, older.id])
        #expect(assets.map(\.prompt) == ["", "a paper crane"])
        #expect(assets.map(\.createdAt) == [1_796_500_000, 1_796_000_000].map(Date.init(timeIntervalSince1970:)))
        #expect(assets.map(\.settings) == [DepthReliefSettings(), tuned])
        #expect(assets.map(\.sourceName) == ["holiday photo.heic", nil])
        #expect(assets.map(\.imageModel) == [nil, "image-model"])
        #expect(assets.map(\.depthModel) == [nil, "depth-model"])
        #expect(try assets.map { try Data(contentsOf: $0.sourceImageURL) } == [Data([4, 5]), Data([1, 2, 3])])
        for asset in assets {
            #expect(asset.sourceImageURL.lastPathComponent == "source.png")
            #expect(asset.depthMapURL.lastPathComponent == "depth.bin")
            #expect(try DepthMap.decode(Data(contentsOf: asset.depthMapURL)) == map)
        }
        // Exactly what the depth cache itself lists.
        #expect(assets == cache.entries())
    }

    @Test func theDefaultFoldersAreTheAppsCaches() {
        let store = SavedAssetStore()
        #expect(store.meshDirectory == MeshyClient.cacheDirectory)
        #expect(store.depthDirectory == DepthCacheStore.defaultDirectory)
        #expect(SavedAssetStore.meshExtensions == ["obj", "usdz", "ply", "stl"])

        let url = URL(filePath: "/tmp/a.obj")
        let asset = SavedMeshAsset(id: "/tmp/a.obj", name: "a", url: url, fileSize: 3, modifiedAt: Sample.savedAt)
        #expect(asset.id == "/tmp/a.obj")
        #expect(asset.name == "a")
        #expect(asset.fileSize == 3)
        #expect(asset == SavedMeshAsset(id: "/tmp/a.obj", name: "a", url: url, fileSize: 3, modifiedAt: Sample.savedAt))
    }
}
