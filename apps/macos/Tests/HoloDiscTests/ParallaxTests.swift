import Foundation
import Testing
@testable import HoloDiscCore

struct ParallaxTests {
    @Test func channelDataDirectory() {
        let root = HoloDiscPaths.applicationSupport(environment: [:])
        #if HOLODISC_NIGHTLY
        #expect(root.lastPathComponent == "HoloDisc Nightly")
        #else
        #expect(root.lastPathComponent == "HoloDisc")
        #endif
    }

    @Test func portableSolid() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        if !FileManager.default.fileExists(atPath: root.appendingPathComponent("core/schema").path) {
            root.deleteLastPathComponent()
        }
        let fixture = root.appendingPathComponent("core/schema/fixtures/Windows.holodisc")
        var project = try ProjectStore.load(from: fixture).project
        #expect(project.views == 8)
        let layer = try #require(project.layers.first)
        #expect(layer.stereoViewMask == 255)
        #expect(layer.spectralTint == .neutral)
        let focused = project.focusingFrontFace(layer)
        let originalBounds = layer.placedMesh().bounds
        let focusedBounds = focused.placedMesh().bounds
        #expect(abs(focusedBounds.max.z) < 0.0001)
        let span = originalBounds.max.z - originalBounds.min.z
        #expect(abs(focusedBounds.max.z - focusedBounds.min.z - span) < 0.0001)
        #expect(focused.depthScale == layer.depthScale)
        #expect(focused.spectralTint == layer.spectralTint)
        #expect(focused.stereoViewMask == layer.stereoViewMask)
        #expect(project.focusingFrontFace(focused).zOffsetMm == focused.zOffsetMm)
        #expect(project.layers[0].zOffsetMm == 0)
        var pair = project
        pair.stereoViewPreset = .ultraBrightPair
        #expect(pair.focusingFrontFace(layer).zOffsetMm == layer.zOffsetMm)
        #expect(project.viewingInstruction.contains("55°"))
        #expect(pair.viewingInstruction.contains("40°"))
        let meshes = MultiviewProjector.placedMeshes(project)
        let center = FullParallax.render(meshes, horizontal: 0, vertical: 0)
        let left = FullParallax.render(meshes, horizontal: -8, vertical: 0)
        let right = FullParallax.render(meshes, horizontal: 8, vertical: 0)
        let up = FullParallax.render(meshes, horizontal: 0, vertical: 8)
        let down = FullParallax.render(meshes, horizontal: 0, vertical: -8)
        let corner = 70 * FullParallax.size + 329
        #expect(center[corner] > 18)
        #expect(left[corner] > right[corner])
        #expect(down[corner] > up[corner])
        let eye = SIMD2<Double>(32.5 / FullParallax.distance, 0)
        let point = SIMD3<Float>(0, 0, -30)
        let first = try #require(FullParallax.project(point, tangent: eye))
        let second = try #require(FullParallax.project(point, tangent: -eye))
        #expect(abs(first.x - second.x - 3.48) < 0.005)
        let options = MultiviewProjector.Options(radialBins: 96, angularBins: 512, rasterSize: 384)
        let field = MultiviewProjector.projectStereoParallax(project, options: options)
        let report = try #require(field.parallax)
        #expect(report.active == 8)
        #expect(report.travel > 6)
        #expect(!report.warning)
        project.layers[0].depthScale = 0.1
        let shallow = MultiviewProjector.projectStereoParallax(project, options: options)
        #expect(shallow.parallax?.warning == true)
        #expect(abs(project.fittingParallax(project.layers[0]).depthScale - 77.6 / 78) < 0.001)
        #expect(project.layers[0].depthScale == 0.1)
    }
}
