import Foundation
import simd
import XCTest
@testable import HoloDiscCore

final class TileWallTests: XCTestCase {
    func testTwelveByTwelveMetricsAndLabels() {
        let grid = TileGridConfig(enabled: true, cols: 12, rows: 12, gapMm: 6.0)
        let m = TileWall.metrics(for: grid)
        XCTAssertEqual(m.totalTiles, 144)
        XCTAssertEqual(m.pitchMm, 126.0, accuracy: 1e-6)
        XCTAssertEqual(m.wallWidthMm, 1506.0, accuracy: 1e-6)
        XCTAssertEqual(m.wallHeightMm, 1506.0, accuracy: 1e-6)
        XCTAssertEqual(m.wallScale, 1506.0 / 120.0, accuracy: 1e-6)
        XCTAssertEqual(TileWall.label(col: 0, row: 0), "A1")
        XCTAssertEqual(TileWall.label(col: 11, row: 11), "L12")

        let topLeft = TileWall.tileCenterWallMm(grid: grid, col: 0, row: 0)
        let botRight = TileWall.tileCenterWallMm(grid: grid, col: 11, row: 11)
        XCTAssertEqual(topLeft.cx, -botRight.cx, accuracy: 1e-6)
        XCTAssertEqual(topLeft.cy, -botRight.cy, accuracy: 1e-6)
    }

    func testSliceMeshScalesLaterallyPreservesZAndCullsOffTile() {
        let grid = TileGridConfig(enabled: true, cols: 12, rows: 12, gapMm: 6.0)
        // Small triangle near top-left corner of single-disc space (x=-50, y=+50, z=+4.2 mm)
        let mesh = TriangleMesh(
            positions: [
                SIMD3(-52, 50, 4.2),
                SIMD3(-48, 50, 4.2),
                SIMD3(-50, 52, 4.2),
            ],
            normals: [SIMD3(0, 0, 1), SIMD3(0, 0, 1), SIMD3(0, 0, 1)],
            indices: [0, 1, 2]
        )
        // Should be culled completely from bottom-right tile L12
        let culled = TileWall.sliceMeshForTile(mesh, grid: grid, col: 11, row: 11)
        XCTAssertTrue(culled.isEmpty)

        // Should land inside top-left tile A1 (or B2) with Z preserved at exactly 4.2 mm
        let m = TileWall.metrics(for: grid)
        let wx = -50.0 * m.wallScale
        let wy = 50.0 * m.wallScale
        let targetCol = Int((wx / m.pitchMm + 5.5).rounded())
        let targetRow = Int((5.5 - wy / m.pitchMm).rounded())
        let sliced = TileWall.sliceMeshForTile(mesh, grid: grid, col: targetCol, row: targetRow)
        XCTAssertEqual(sliced.triangleCount, 1)
        for p in sliced.positions {
            XCTAssertEqual(p.z, 4.2, accuracy: 1e-4, "Optical Z-depth must stay in physical mm")
        }
    }

    func testRegistrationMarksAreFlatAtZeroZ() {
        let inner = TileWall.registrationMesh(label: "G7", placement: .innerRing)
        XCTAssertFalse(inner.isEmpty)
        XCTAssertTrue(inner.positions.allSatisfy { abs($0.z) < 1e-5 && $0.y >= 24.0 && $0.y <= 28.0 })

        let outer = TileWall.registrationMesh(label: "L12", placement: .outerRim)
        XCTAssertFalse(outer.isEmpty)
        XCTAssertTrue(outer.positions.allSatisfy { abs($0.z) < 1e-5 && $0.y >= 56.0 && $0.y <= 58.0 })

        let none = TileWall.registrationMesh(label: "A1", placement: .none)
        XCTAssertTrue(none.isEmpty)
    }

    func testSpotlightConvergenceTiltsCornerTilesTowardLight() {
        let grid = TileGridConfig(
            enabled: true,
            cols: 12,
            rows: 12,
            gapMm: 6,
            spotlightConvergence: true,
            spotlightDistanceMm: 1800,
            spotlightElevationMm: 1200
        )
        let left = TileWall.effectiveLight(grid: grid, col: 0, row: 6, baseAzimuthDeg: 90, baseElevationDeg: 35)
        let right = TileWall.effectiveLight(grid: grid, col: 11, row: 6, baseAzimuthDeg: 90, baseElevationDeg: 35)
        // Left tile points up-right (< 90°); right tile points up-left (> 90°)
        XCTAssertLessThan(left.azimuthDeg, 90.0)
        XCTAssertGreaterThan(right.azimuthDeg, 90.0)
    }

    func testProjectStoreRoundTripsTileGrid() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appending(path: "holodisc-tilewall-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let pkg = tmpDir.appending(path: "Mural12x12.holodisc")

        var proj = DiscProject.starter()
        proj.tileGrid = TileGridConfig(
            enabled: true,
            cols: 12,
            rows: 12,
            gapMm: 4,
            activeCol: 5,
            activeRow: 6,
            registrationMarks: .outerRim,
            spotlightConvergence: true,
            spotlightDistanceMm: 2200,
            spotlightElevationMm: 1400,
            tileStatus: ["A1": .burned, "B2": .skipped]
        )
        try ProjectStore.save(proj, to: pkg)
        let loaded = try ProjectStore.load(from: pkg).project
        XCTAssertEqual(loaded.tileGrid, proj.tileGrid?.normalized)
    }
}
