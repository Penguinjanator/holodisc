import Foundation
import simd
import Testing
@testable import HoloDiscCore

@Suite("Design tools: shapes, arrays, history, on-disc editing")
struct DesignToolsTests {
    @Test(arguments: ParametricShape.allCases)
    func parametricShapeIsClosedNormalisedMesh(_ shape: ParametricShape) {
        let mesh = shape.mesh
        #expect(!mesh.isEmpty, "\(shape.label) has triangles")
        #expect(mesh.triangleCount >= 12)
        #expect(mesh.hasValidIndices, "\(shape.label) indices")
        #expect(mesh.isWatertight, "\(shape.label) is a closed manifold")
        #expect(mesh.normals.count == mesh.positions.count)
        let (lo, hi) = mesh.bounds
        #expect(simd_reduce_max(hi) <= 1.0001 && simd_reduce_min(lo) >= -1.0001)
        #expect(simd_reduce_max(hi - lo) > 1.99, "\(shape.label) spans the unit cube")
        // Non-degenerate: positive total area.
        var area: Float = 0
        var t = 0
        while t + 2 < mesh.indices.count {
            let a = mesh.positions[Int(mesh.indices[t])], b = mesh.positions[Int(mesh.indices[t + 1])]
            let c = mesh.positions[Int(mesh.indices[t + 2])]
            area += simd_length(simd_cross(b - a, c - a)) / 2
            t += 3
        }
        #expect(area > 0.5)
    }

    @Test func shapeLookupByName() {
        #expect(ParametricShape.allCases.count == 13)
        #expect(ParametricShape.platonicSolids == [.tetrahedron, .cube, .octahedron, .dodecahedron, .icosahedron])
        #expect(ParametricShape.named("Lightning Bolt") == .lightningBolt)
        #expect(ParametricShape.named("saturn + ring") == .saturn)
        #expect(ParametricShape.named("Seal Ring") == .sealRing)
        #expect(ParametricShape.named("chrome moon") == .crescent)
        #expect(ParametricShape.named("Tetrahedron") == .tetrahedron)
        #expect(ParametricShape.named("Cube") == .cube)
        #expect(ParametricShape.named("Octahedron") == .octahedron)
        #expect(ParametricShape.named("Dodecahedron") == .dodecahedron)
        #expect(ParametricShape.named("Icosahedron") == .icosahedron)
        #expect(ParametricShape.named("???") == nil)
    }

    @Test func radialSymmetryArrayPlacesSixEvenCopies() {
        var layer = DiscLayer(name: "Star", content: .model3D(ParametricShape.star.mesh), radiusMm: 40, angleDeg: 90,
                              scale: 5, repeatCount: 6)
        #expect(layer.arrayAnglesDeg.count == 6)
        let angles = layer.arrayAnglesDeg
        for k in angles.indices {
            #expect(abs(angles[k] - DiscLayer.normalizedAngle(90 + 60 * Double(k))) < 1e-9)
        }
        let gaps = zip(angles.sorted(), angles.sorted().dropFirst()).map { $1 - $0 }
        #expect(gaps.allSatisfy { abs($0 - 60) < 1e-9 })

        let single = DiscLayer(name: "Star", content: .model3D(ParametricShape.star.mesh), radiusMm: 40, angleDeg: 90, scale: 5)
        let arrayed = layer.placedMesh()
        #expect(arrayed.triangleCount == single.placedMesh().triangleCount * 6)
        // Each copy's centroid sits at r ≈ 40 mm on its own spoke.
        let n = single.placedMesh().positions.count
        for k in 0..<6 {
            let copy = arrayed.positions[(k * n)..<((k + 1) * n)]
            let c = copy.reduce(SIMD3<Float>.zero, +) / Float(n)
            let r = simd_length(SIMD2(c.x, c.y))
            #expect(abs(Double(r) - 40) < 1.5, "copy \(k) radius \(r)")
            let a = DiscLayer.normalizedAngle(Double(atan2(c.y, c.x)) * 180 / .pi)
            #expect(DiscHitTester.angularDistance(a, angles[k]) < 3)
        }
        layer.repeatCount = 40
        #expect(layer.repeatCount == 12)
        layer.repeatCount = 0
        #expect(layer.repeatCount == 1)
    }

    @Test func undoRedoHistory() {
        var history = StudioHistory<DiscProject>(limit: 3)
        var project = DiscProject.starter()
        let original = project
        history.record(project)
        project.layers[0].radiusMm = 30
        let moved = project
        history.record(project)
        project.layers.removeLast()
        #expect(history.canUndo && !history.canRedo)
        project = history.undo(current: project)!
        #expect(project == moved)
        project = history.undo(current: project)!
        #expect(project == original)
        #expect(history.undo(current: project) == nil)
        project = history.redo(current: project)!
        #expect(project == moved)
        // A new edit drops the redo branch.
        history.record(project)
        #expect(!history.canRedo)
        for _ in 0..<10 { history.record(DiscProject(title: UUID().uuidString)) }
        #expect(history.undoStack.count == 3)
    }

    @Test func mirrorDuplicateAndSnap() {
        let layer = DiscLayer(name: "Bolt", content: .model3D(ParametricShape.lightningBolt.mesh), radiusMm: 40,
                              angleDeg: 30, rotationDeg: 20)
        let m = layer.mirrored()
        #expect(abs(m.angleDeg - 330) < 1e-9 && m.rotationDeg == -20)
        let snapped = PolarSnap.snap(radiusMm: 42.3, angleDeg: 97, enabled: true)
        #expect(snapped.radiusMm == 41 && snapped.ring == 41)
        #expect(snapped.angleDeg == 90 && snapped.axis == 90)
        let free = PolarSnap.snap(radiusMm: 35, angleDeg: 97, enabled: false)
        #expect(free.radiusMm == 35 && free.angleDeg == 97 && free.ring == nil && free.axis == nil)
        let freeNearGuide = PolarSnap.snap(radiusMm: 41.5, angleDeg: 271.5, enabled: false)
        #expect(freeNearGuide.radiusMm == 41.5 && freeNearGuide.angleDeg == 271.5 && freeNearGuide.ring == nil && freeNearGuide.axis == nil)
        #expect(PolarSnap.snap(radiusMm: 33, angleDeg: 52, enabled: true).angleDeg == 45)
        #expect(PolarSnap.nearestRing(55) == 58)
    }

    @Test func hitTestingSelectsLayersOnTheDisc() {
        var project = DiscProject.starter()
        let star = project.layers[0] // r 40 @ 270°, scale 11
        let text = project.layers[1] // r 50 @ 90° curved
        #expect(DiscHitTester.layer(at: SIMD2(0, -40), in: project.layers)?.id == star.id)
        #expect(DiscHitTester.layer(at: SIMD2(0, 51), in: project.layers)?.id == text.id)
        #expect(DiscHitTester.layer(at: SIMD2(40, 0), in: project.layers) == nil)
        project.layers[0].repeatCount = 4
        #expect(DiscHitTester.layer(at: SIMD2(40, 0), in: project.layers)?.id == star.id)
        project.layers[0].isVisible = false
        #expect(DiscHitTester.layer(at: SIMD2(0, -40), in: project.layers) == nil)
    }

    @Test func cameraPickRayRoundTripsIncludingTilt() throws {
        var settings = DiscRenderSettings()
        for tilt in [0.0, -18, 22] {
            settings.tiltDeg = tilt
            settings.spinDeg = 33
            for p in [SIMD2(0.0, -40), SIMD2(41, 12), SIMD2(-25, 30)] {
                let v = try #require(settings.viewPoint(disc: p, aspect: 1.5))
                #expect(v.x > 0 && v.x < 1 && v.y > 0 && v.y < 1)
                let back = try #require(settings.discPoint(view: v, aspect: 1.5))
                #expect(simd_distance(back, p) < 0.05, "tilt \(tilt) \(p) → \(back)")
            }
        }
    }

    @Test(arguments: SculptedStarterMesh.allCases)
    func sculptedStarterMeshLoadsCleanly(_ kind: SculptedStarterMesh) {
        let mesh = kind.mesh
        #expect(mesh.hasValidIndices)
        #expect(mesh.triangleCount >= 1000, "\(kind.rawValue) has \(mesh.triangleCount) tris")
        #expect(mesh.normals.count == mesh.positions.count)
        let (lo, hi) = mesh.bounds
        let ext = hi - lo
        #expect(abs(max(ext.x, max(ext.y, ext.z)) - 2.0) < 0.02, "\(kind.rawValue) normalized extent \(ext)")
        #expect(signedVolume(mesh) > 0, "\(kind.rawValue) outward winding")
    }

    @Test(arguments: StarterTemplate.allCases)
    func starterTemplatesCompose(_ template: StarterTemplate) {
        let project = template.project(title: "TEST")
        #expect(!project.layers.isEmpty)
        let field = AnimationComposer.compose(project, options: .init(radialBins: 32, angularBins: 128, rasterSize: 128))
        #expect(field.meanCoverage > 0 || field.brightness.contains { $0 > 0 })
        if template == .animatedTiltEmblem {
            #expect(field.animation?.frameCount == 4)
        }
        // Verify zero hub/rim clipping and optimal white-light Z relief across all sculpted & sacred-geometry templates.
        let sculptedAndSacred: Set<StarterTemplate> = [
            .moonlitCat, .cyberValkyrie, .celestialDragon, .twinKoi,
            .animatedTiltEmblem, .merkabaMandala, .metatronCube, .celestialMandala,
        ]
        if sculptedAndSacred.contains(template) {
            let placed = MultiviewProjector.placedMeshes(project)
            for (idx, mesh) in placed.enumerated() where !mesh.isEmpty {
                for p in mesh.positions {
                    let r = hypot(Double(p.x), Double(p.y))
                    #expect(r >= BD.innerRadiusMm - 0.1 && r <= BD.outerRadiusMm + 0.1,
                            "\(template.rawValue) layer \(idx) clips annulus at r=\(r)mm")
                }
            }
            // Combined placed scene straddles z = 0 with crisp white-light parallax relief (~6–12 mm).
            let merged = TriangleMesh.merged(placed)
            #expect(merged.triangleCount >= 4000, "\(template.rawValue) mesh too low-res (\(merged.triangleCount) tris)")
            let (lo, hi) = merged.bounds
            let reliefMm = Double(hi.z - lo.z)
            #expect(lo.z < -2.0 && hi.z > 2.0,
                    "\(template.rawValue) Z bounds [\(lo.z), \(hi.z)] should straddle z=0")
            #expect(reliefMm >= 5.5 && reliefMm <= 12.5,
                    "\(template.rawValue) Z relief \(reliefMm)mm outside optimal white-light budget")
        }
    }

    // MARK: Text arc, symmetry, lifted picking

    private func textLayer(angle: Double, bottom: Bool = false) -> DiscLayer {
        DiscLayer(name: "T", content: .curvedText3D(CurvedTextSpec(text: "HOLO", fontSizeMm: 5.6, flipForBottomArc: bottom)),
                  radiusMm: 48, angleDeg: angle, scale: 1, curveAroundDisc: true)
    }

    private func signedVolume(_ m: TriangleMesh) -> Float {
        var v: Float = 0
        var t = 0
        while t + 2 < m.indices.count {
            let a = m.positions[Int(m.indices[t])], b = m.positions[Int(m.indices[t + 1])]
            let c = m.positions[Int(m.indices[t + 2])]
            v += simd_dot(a, simd_cross(b, c)) / 6
            t += 3
        }
        return v
    }

    @Test func setTextArcMovesTextIntoMatchingHalf() {
        let cases: [(Double, TextArcPlacement, Double)] = [
            (90, .bottom, 270), (60, .bottom, 300), (0, .bottom, 270), (180, .bottom, 270), (300, .bottom, 300),
            (270, .top, 90), (300, .top, 60), (0, .top, 90), (180, .top, 90), (60, .top, 60),
        ]
        for (start, arc, expected) in cases {
            var layer = textLayer(angle: start, bottom: arc == .top)
            layer.setTextArc(arc)
            #expect(layer.textArc == arc)
            #expect(layer.textSpec?.flipForBottomArc == (arc == .bottom))
            #expect(abs(layer.angleDeg - expected) < 1e-9, "\(start)° → \(arc): \(layer.angleDeg)")
        }
        var model = DiscLayer(name: "Star", content: .model3D(ParametricShape.star.mesh), angleDeg: 90)
        model.setTextArc(.bottom)
        #expect(model.angleDeg == 90 && model.textArc == nil)
    }

    @Test func curvedTextHitTestingIsSymmetricOnBothArcs() throws {
        for (angle, bottom) in [(90.0, false), (270.0, true)] {
            let layer = textLayer(angle: angle, bottom: bottom)
            let a = angle * .pi / 180
            for dr in [-5.6 * 0.45, 0, 5.6 * 0.45] {
                let p = SIMD2(cos(a), sin(a)) * (48 + dr)
                #expect(DiscHitTester.contains(layer, p), "angle \(angle) dr \(dr)")
            }
            #expect(!DiscHitTester.contains(layer, SIMD2(cos(a), sin(a)) * 40))
            #expect(!DiscHitTester.contains(layer, SIMD2(cos(a + .pi), sin(a + .pi)) * 48))
        }
        var settings = DiscRenderSettings()
        for tilt in [0.0, -18, 22] {
            settings.tiltDeg = tilt
            settings.spinDeg = 47
            let transform = settings.viewProjection(aspect: 1.4) * settings.discModel
            for p in [SIMD2(0.0, 48), SIMD2(-30, -20), SIMD2(12, 41)] {
                let v = try #require(settings.viewPoint(disc: p, height: 3.7, aspect: 1.4))
                let guide = try #require(DiscRenderSettings.viewPoint(disc: p, height: 3.7, transform: transform))
                #expect(simd_distance(guide, v) < 1e-6)
                let back = try #require(settings.discPoint(view: v, height: 3.7, aspect: 1.4))
                #expect(simd_distance(back, p) < 0.05, "tilt \(tilt) \(p) → \(back)")
                // Picking the lifted point on the bare disc plane lands somewhere else.
                if tilt != 0, let flat = settings.discPoint(view: v, aspect: 1.4) {
                    #expect(simd_distance(flat, p) > 0.05)
                }
            }
        }
    }

    @Test func mirrorXReflectsAngleAndKeepsMeshWatertight() {
        let star = ParametricShape.lightningBolt.mesh
        let mirrored = star.mirroredX()
        #expect(mirrored.isWatertight && mirrored.hasValidIndices)
        #expect(signedVolume(star) * signedVolume(mirrored) > 0, "outward winding preserved")
        #expect(abs(signedVolume(star) - signedVolume(mirrored)) < 1e-3)

        var layer = DiscLayer(name: "Bolt", content: .model3D(star), radiusMm: 40, angleDeg: 90, scale: 6, rotationDeg: 15)
        layer.setSymmetryMode(.mirrorX)
        #expect(layer.symmetryMode == .mirrorX && layer.repeatCount == 1)
        #expect(layer.angleDeg == 60, "nudged off the vertical axis")
        let inst = layer.symmetryInstances
        #expect(inst.count == 2)
        #expect(abs(inst[1].angleDeg - 120) < 1e-9 && inst[1].mirrorLocalX && !inst[1].flipArc)
        #expect(inst[1].rotationDeg == -15)
        #expect(layer.symmetryAxisAnglesDeg == [90])
        #expect(layer.symmetryBadge == "L↔R")
        var single = layer
        single.setSymmetryMode(.none)
        let placed = layer.placedMesh()
        #expect(placed.triangleCount == single.placedMesh().triangleCount * 2)
        #expect(placed.hasValidIndices)
        // Right copy centroid mirrors the left one across the Y axis.
        let n = single.placedMesh().positions.count
        let c0 = placed.positions[0..<n].reduce(SIMD3<Float>.zero, +) / Float(n)
        let c1 = placed.positions[n..<(2 * n)].reduce(SIMD3<Float>.zero, +) / Float(n)
        #expect(abs(c0.x + c1.x) < 0.2 && abs(c0.y - c1.y) < 0.2)
    }

    @Test func mirrorYReflectsAngleAndFlipsTextArc() {
        var layer = textLayer(angle: 0)
        layer.setSymmetryMode(.mirrorY)
        #expect(layer.angleDeg == 30, "nudged off the horizontal axis")
        let inst = layer.symmetryInstances
        #expect(inst.count == 2)
        #expect(abs(inst[1].angleDeg - 330) < 1e-9 && inst[1].flipArc && inst[1].mirrorLocalX)
        #expect(layer.symmetryAxisAnglesDeg == [0] && layer.symmetryBadge == "T↕B")
        var single = layer
        single.setSymmetryMode(.none)
        #expect(layer.placedMesh().triangleCount == single.placedMesh().triangleCount * 2)
        // The reflected copy reads as bottom-arc text: same mesh as a flipped single layer at 330°.
        var flipped = single
        flipped.angleDeg = 330
        flipped.rotationDeg = -single.rotationDeg
        flipped.setTextArc(.bottom)
        flipped.angleDeg = 330
        let placed = layer.placedMesh()
        let tail = Array(placed.positions.suffix(flipped.placedMesh().positions.count))
        #expect(tail == flipped.placedMesh().positions)
    }

    @Test func quadPlacesFourCorners() {
        var layer = DiscLayer(name: "Star", content: .model3D(ParametricShape.star.mesh), radiusMm: 40, angleDeg: 90, scale: 5)
        layer.setSymmetryMode(.quad)
        #expect(layer.angleDeg == 45)
        let inst = layer.symmetryInstances
        #expect(inst.map(\.angleDeg) == [45, 135, 315, 225])
        #expect(inst.map(\.mirrorLocalX) == [false, true, true, false])
        #expect(inst.map(\.flipArc) == [false, false, true, true])
        #expect(layer.symmetryAxisAnglesDeg == [0, 90] && layer.symmetryBadge == "4×")
        #expect(layer.placedMesh().hasValidIndices)
    }

    @Test func radialPlacesNCopies() {
        var layer = DiscLayer(name: "Star", content: .model3D(ParametricShape.star.mesh), radiusMm: 40, angleDeg: 90, scale: 5)
        layer.setSymmetryMode(.radial)
        #expect(layer.repeatCount == 6 && layer.symmetryInstances.count == 6 && layer.symmetryBadge == "×6")
        #expect(layer.angleDeg == 90 && layer.symmetryAxisAnglesDeg.isEmpty)
        layer.repeatCount = 12
        #expect(layer.arrayAnglesDeg.count == 12)
        layer.setSymmetryMode(.none)
        #expect(layer.repeatCount == 1 && layer.symmetryInstances.count == 1 && layer.symmetryBadge == nil)
        // Legacy init still maps repeatCount > 1 onto radial.
        #expect(DiscLayer(name: "S", content: .model3D(ParametricShape.star.mesh), repeatCount: 4).symmetryMode == .radial)
    }

    @Test func symmetrySpacingAdjustsCopySeparation() {
        var radial = DiscLayer(name: "Star", content: .model3D(ParametricShape.star.mesh), radiusMm: 40, angleDeg: 90,
                               scale: 5, repeatCount: 6, symmetryMode: .radial)
        radial.symmetrySpacing = 0.5
        #expect(radial.arrayAnglesDeg == [90, 120, 150, 180, 210, 240])

        var mirrorX = DiscLayer(name: "Star", content: .model3D(ParametricShape.star.mesh), radiusMm: 40, angleDeg: 60,
                                scale: 5, symmetryMode: .mirrorX)
        mirrorX.symmetrySpacing = 0.5
        #expect(mirrorX.arrayAnglesDeg == [75, 105])
        mirrorX.symmetrySpacing = 1.5
        #expect(mirrorX.arrayAnglesDeg == [45, 135])

        var mirrorY = DiscLayer(name: "Star", content: .model3D(ParametricShape.star.mesh), radiusMm: 40, angleDeg: 30,
                                scale: 5, symmetryMode: .mirrorY)
        mirrorY.symmetrySpacing = 0.5
        #expect(mirrorY.arrayAnglesDeg == [15, 345])

        var kaleid = DiscLayer(name: "Star", content: .model3D(ParametricShape.star.mesh), radiusMm: 40, angleDeg: 20,
                               scale: 4, repeatCount: 3, symmetryMode: .kaleidoscope)
        kaleid.symmetrySpacing = 0.5
        #expect(kaleid.arrayAnglesDeg == [10, 350, 130, 110, 250, 230])

        // Full-disc coverZoom allows zooming out below 0.8× down to 0.25×.
        var cover = DiscLayer(name: "Cover", content: .model3D(ParametricShape.cube.mesh), fillMode: .cover, coverZoom: 0.35)
        #expect(abs(cover.coverZoom - 0.35) < 1e-9)
        cover.coverZoom = 0.1
        #expect(cover.coverZoom == 0.25)
    }

    @Test func kaleidoscopeFoldsWithAlternatingMirrors() {
        var layer = DiscLayer(name: "Star", content: .model3D(ParametricShape.star.mesh), radiusMm: 40, angleDeg: 20,
                              scale: 4, symmetryMode: .kaleidoscope)
        #expect(layer.repeatCount == 6)
        layer.repeatCount = 3
        let inst = layer.symmetryInstances
        #expect(inst.count == 6)
        #expect(inst.map(\.angleDeg) == [20, 340, 140, 100, 260, 220])
        #expect(inst.map(\.mirrorLocalX) == [false, true, false, true, false, true])
        #expect(layer.symmetryAxisAnglesDeg == [0, 60, 120] && layer.symmetryBadge == "K3")
        layer.repeatCount = 20
        #expect(layer.repeatCount == 8 && layer.symmetryMode == .kaleidoscope)
        // On-axis copies dedupe instead of z-fighting.
        var onAxis = layer
        onAxis.repeatCount = 4
        onAxis.angleDeg = 0
        #expect(onAxis.symmetryInstances.count == 4)
        var single = onAxis
        single.setSymmetryMode(.none)
        #expect(onAxis.placedMesh().triangleCount == single.placedMesh().triangleCount * 4)
        // setSymmetryMode nudges off a fold axis.
        var nudged = DiscLayer(name: "Star", content: .model3D(ParametricShape.star.mesh), radiusMm: 40, angleDeg: 90)
        nudged.setSymmetryMode(.kaleidoscope)
        #expect(nudged.repeatCount == 6 && nudged.angleDeg == 105)
        #expect(nudged.symmetryInstances.count == 12)
        var untouched = DiscLayer(name: "Star", content: .model3D(ParametricShape.star.mesh), radiusMm: 40, angleDeg: 90)
        untouched.setSymmetryMode(.mirrorX, nudgeOffAxis: false)
        #expect(untouched.angleDeg == 90 && untouched.symmetryInstances.count == 1)
    }

    @Test func hitTesterIdentifiesPrimaryAndMirroredInstances() throws {
        var layer = DiscLayer(name: "Star", content: .model3D(ParametricShape.star.mesh), radiusMm: 40, angleDeg: 60, scale: 5)
        layer.setSymmetryMode(.mirrorX)
        let a = 60.0 * .pi / 180, b = 120.0 * .pi / 180
        let primary = try #require(DiscHitTester.hit(at: SIMD2(cos(a), sin(a)) * 40, in: [layer]))
        #expect(primary.layer.id == layer.id && !primary.instance.mirrorLocalX)
        let mirror = try #require(DiscHitTester.hit(at: SIMD2(cos(b), sin(b)) * 40, in: [layer]))
        #expect(mirror.layer.id == layer.id && mirror.instance.mirrorLocalX)
        #expect(abs(mirror.instance.angleDeg - 120) < 1e-9)
        #expect(DiscHitTester.hit(at: SIMD2(0, -40), in: [layer]) == nil)
    }

    @Test func autoFitFillsWholeLayerWithMedia() {
        var project = DiscProject.starter()
        project.mediaFiles = [MediaFile(url: URL(fileURLWithPath: "/x"), discPath: "x.bin", sizeBytes: 300 << 20)]
        project.discSpan = .autoFit
        #expect(project.autoFitClusters == BD.clustersPerLayer)
        #expect(project.discClusters == BD.clustersPerLayer)
    }

    @Test func crispStyleRendersBrightTextAndDiffersFromSculptedAndParallax() {
        let text = DiscLayer(name: "Text",
                             content: .curvedText3D(CurvedTextSpec(text: "HOLODISC", fontSizeMm: 6, trackingEm: 0.1,
                                                                   extrusionDepthMm: 1.4)),
                             radiusMm: 48, angleDeg: 90, scale: 1, curveAroundDisc: true, curveStrength: 1,
                             carrierPeriodUm: 1.02)
        let star = DiscLayer(name: "Star", content: .model3D(StarterModel.star.mesh), radiusMm: 36, angleDeg: 270,
                             scale: 10, carrierPeriodUm: 1.19)
        var project = DiscProject(layers: [text, star])
        #expect(project.renderStyle == .sculpted3D)
        #expect(project.mediaPreset == .verbatimHTL)
        let sculpted = MultiviewProjector.project(project, options: .interactive)
        #expect(sculpted.brightness.indices.contains { sculpted.layerIndex[$0] != 255 && sculpted.brightness[$0] < 0.75 })

        project.renderStyle = .crispHologram
        let crisp = MultiviewProjector.project(project, options: .interactive)
        let textCells = crisp.brightness.indices.filter { crisp.layerIndex[$0] == 0 }
        #expect(!textCells.isEmpty)
        #expect(textCells.allSatisfy { crisp.brightness[$0] >= 0.75 }, "crisp letters render bright")
        let starCells = crisp.brightness.indices.filter { crisp.layerIndex[$0] == 1 }
        #expect(starCells.allSatisfy { crisp.brightness[$0] >= 0.5 })
        #expect(sculpted.brightness != crisp.brightness, "styles render distinct fields")

        project.renderStyle = .stereoParallax3D
        let stereo = MultiviewProjector.project(project, options: .interactive)
        #expect(stereo.animation != nil)
        #expect(stereo.brightness != crisp.brightness)
    }
}
