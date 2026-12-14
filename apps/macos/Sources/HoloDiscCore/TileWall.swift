import Foundation
import simd

/// Placement of etched 12:00 alignment tick + coordinate code (`A1`..`L12`) on each wall tile.
public enum TileRegistrationPlacement: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
    case innerRing
    case outerRim
    case none

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .innerRing: "Inner Hub Ring (A1..L12)"
        case .outerRim: "Outer Rim (A1..L12)"
        case .none: "Off"
        }
    }
}

/// Persisted burn checklist state for one tile of a Multi-Disc Hologram Wall.
public enum TileBurnState: String, Codable, Sendable, Hashable {
    case burned
    case skipped
}

/// Multi-Disc Hologram Wall ("Tile Wall") configuration (up to 12×12 = 144 discs).
/// Shared 1:1 with Desktop (`project.json` `tileGrid` camelCase object).
public struct TileGridConfig: Codable, Sendable, Hashable {
    public static let maxDimension = 12
    public static let discOuterDiameterMm = 120.0

    public var enabled: Bool
    public var cols: Int
    public var rows: Int
    public var gapMm: Double
    public var activeCol: Int
    public var activeRow: Int
    public var registrationMarks: TileRegistrationPlacement
    public var spotlightConvergence: Bool
    public var spotlightDistanceMm: Double
    public var spotlightElevationMm: Double
    public var tileStatus: [String: TileBurnState]

    public init(
        enabled: Bool = false,
        cols: Int = 3,
        rows: Int = 3,
        gapMm: Double = 6.0,
        activeCol: Int = 1,
        activeRow: Int = 1,
        registrationMarks: TileRegistrationPlacement = .innerRing,
        spotlightConvergence: Bool = true,
        spotlightDistanceMm: Double = 1800.0,
        spotlightElevationMm: Double = 1200.0,
        tileStatus: [String: TileBurnState] = [:]
    ) {
        let c = max(1, min(Self.maxDimension, cols))
        let r = max(1, min(Self.maxDimension, rows))
        self.enabled = enabled
        self.cols = c
        self.rows = r
        self.gapMm = max(0, min(30, gapMm))
        self.activeCol = max(0, min(c - 1, activeCol))
        self.activeRow = max(0, min(r - 1, activeRow))
        self.registrationMarks = registrationMarks
        self.spotlightConvergence = spotlightConvergence
        self.spotlightDistanceMm = max(400, min(6000, spotlightDistanceMm))
        self.spotlightElevationMm = max(0, min(4000, spotlightElevationMm))
        self.tileStatus = tileStatus
    }

    public var isActive: Bool { enabled && (cols > 1 || rows > 1) }

    public var normalized: TileGridConfig {
        TileGridConfig(
            enabled: enabled,
            cols: cols,
            rows: rows,
            gapMm: gapMm,
            activeCol: activeCol,
            activeRow: activeRow,
            registrationMarks: registrationMarks,
            spotlightConvergence: spotlightConvergence,
            spotlightDistanceMm: spotlightDistanceMm,
            spotlightElevationMm: spotlightElevationMm,
            tileStatus: tileStatus
        )
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        let cols = try c.decodeIfPresent(Int.self, forKey: .cols) ?? 3
        let rows = try c.decodeIfPresent(Int.self, forKey: .rows) ?? 3
        let gapMm = try c.decodeIfPresent(Double.self, forKey: .gapMm) ?? 6.0
        let activeCol = try c.decodeIfPresent(Int.self, forKey: .activeCol) ?? (cols / 2)
        let activeRow = try c.decodeIfPresent(Int.self, forKey: .activeRow) ?? (rows / 2)
        let reg = try c.decodeIfPresent(TileRegistrationPlacement.self, forKey: .registrationMarks) ?? .innerRing
        let spot = try c.decodeIfPresent(Bool.self, forKey: .spotlightConvergence) ?? true
        let dist = try c.decodeIfPresent(Double.self, forKey: .spotlightDistanceMm) ?? 1800.0
        let elev = try c.decodeIfPresent(Double.self, forKey: .spotlightElevationMm) ?? 1200.0
        let rawStatus = (try? c.decodeIfPresent([String: TileBurnState].self, forKey: .tileStatus)) ?? [:]
        self.init(
            enabled: enabled,
            cols: cols,
            rows: rows,
            gapMm: gapMm,
            activeCol: activeCol,
            activeRow: activeRow,
            registrationMarks: reg,
            spotlightConvergence: spot,
            spotlightDistanceMm: dist,
            spotlightElevationMm: elev,
            tileStatus: rawStatus
        )
    }
}

public struct TileWallMetrics: Sendable, Hashable {
    public var cols: Int
    public var rows: Int
    public var gapMm: Double
    public var pitchMm: Double
    public var wallWidthMm: Double
    public var wallHeightMm: Double
    public var wallScale: Double
    public var totalTiles: Int
}

public struct TileWallTileInfo: Sendable, Hashable, Identifiable {
    public enum Status: String, Sendable, Hashable {
        case burned, skipped, pending, empty
    }
    public var id: String { label }
    public var col: Int
    public var row: Int
    public var label: String
    public var centerXMm: Double
    public var centerYMm: Double
    public var hasContent: Bool
    public var status: Status
}

/// Multi-Disc Hologram Wall geometry, per-tile mesh slicing, spotlight convergence, and 12:00
/// registration tick generation. Mirrors `desktop/src/lib/tileWall.ts` 1:1.
public enum TileWall {
    /// Only a physical disc updates the checklist. The operator may have
    /// selected another tile while the original tile was in the drive.
    public static func completedLabel(original: DiscProject, current: DiscProject, drive: OpticalDrive) -> String? {
        guard !drive.isVirtual, let grid = original.tileGrid?.normalized, grid.isActive,
              var selected = current.tileGrid?.normalized else { return nil }
        let label = Self.label(col: grid.activeCol, row: grid.activeRow)
        guard selected.tileStatus[label] == grid.tileStatus[label] else { return nil }
        selected.activeCol = grid.activeCol
        selected.activeRow = grid.activeRow
        selected.tileStatus = grid.tileStatus
        var comparable = current
        comparable.tileGrid = selected
        guard comparable == original else { return nil }
        return label
    }

    /// Row letter `A`..`L` + 1-based column `1`..`12` (`A1` = top-left, `L12` = bottom-right).
    public static func label(col: Int, row: Int) -> String {
        let r = max(0, min(25, row))
        let c = max(0, col)
        let letter = String(UnicodeScalar(65 + r)!)
        return "\(letter)\(c + 1)"
    }

    public static func metrics(for grid: TileGridConfig) -> TileWallMetrics {
        let g = grid.normalized
        let pitch = TileGridConfig.discOuterDiameterMm + g.gapMm
        let wallW = Double(g.cols - 1) * pitch + TileGridConfig.discOuterDiameterMm
        let wallH = Double(g.rows - 1) * pitch + TileGridConfig.discOuterDiameterMm
        let wallScale = min(wallW, wallH) / TileGridConfig.discOuterDiameterMm
        return TileWallMetrics(
            cols: g.cols,
            rows: g.rows,
            gapMm: g.gapMm,
            pitchMm: pitch,
            wallWidthMm: wallW,
            wallHeightMm: wallH,
            wallScale: wallScale,
            totalTiles: g.cols * g.rows
        )
    }

    public static func tileCenterWallMm(grid: TileGridConfig, col: Int, row: Int) -> (cx: Double, cy: Double) {
        let m = metrics(for: grid)
        let cx = (Double(col) - Double(m.cols - 1) * 0.5) * m.pitchMm
        let cy = (Double(m.rows - 1) * 0.5 - Double(row)) * m.pitchMm
        return (cx, cy)
    }

    public static func effectiveLight(
        grid: TileGridConfig,
        col: Int,
        row: Int,
        baseAzimuthDeg: Double,
        baseElevationDeg: Double
    ) -> (azimuthDeg: Double, elevationDeg: Double) {
        guard grid.isActive, grid.spotlightConvergence else {
            return (baseAzimuthDeg, baseElevationDeg)
        }
        let center = tileCenterWallMm(grid: grid, col: col, row: row)
        let dx = -center.cx
        let dy = grid.spotlightElevationMm - center.cy
        let dz = max(300.0, grid.spotlightDistanceMm)
        let planar = hypot(dx, dy)
        var az = atan2(dy, dx) * 180.0 / .pi
        if az < 0 { az += 360.0 }
        let el = max(15.0, min(75.0, atan2(dz, max(1e-3, planar)) * 180.0 / .pi))
        return (az, el)
    }

    /// Transform a placed single-disc mesh into tile `(col, row)`'s local `[-60, +60] mm` coordinates:
    /// scales `(X, Y)` laterally by `wallScale`, preserves physical optical Z-depth inside the
    /// white-LED focus envelope, shifts by `-tileCenter`, and fast-culls triangles outside `[-74, +74] mm`.
    public static func sliceMeshForTile(
        _ mesh: TriangleMesh,
        grid: TileGridConfig,
        col: Int,
        row: Int
    ) -> TriangleMesh {
        guard !mesh.isEmpty else { return .empty }
        let m = metrics(for: grid)
        let center = tileCenterWallMm(grid: grid, col: col, row: row)
        let scale = Float(m.wallScale)
        let cx = Float(center.cx)
        let cy = Float(center.cy)
        let clipBound: Float = 74.0

        var outPos: [SIMD3<Float>] = []
        var outNrm: [SIMD3<Float>] = []
        var outIdx: [UInt32] = []
        var remap: [UInt32: UInt32] = [:]

        let hasNormals = mesh.normals.count == mesh.positions.count
        let triCount = mesh.indices.count / 3
        outIdx.reserveCapacity(mesh.indices.count / 4)

        for t in 0..<triCount {
            let ia = Int(mesh.indices[t * 3])
            let ib = Int(mesh.indices[t * 3 + 1])
            let ic = Int(mesh.indices[t * 3 + 2])
            guard ia < mesh.positions.count, ib < mesh.positions.count, ic < mesh.positions.count else { continue }
            let pa = mesh.positions[ia]
            let pb = mesh.positions[ib]
            let pc = mesh.positions[ic]

            let ax = pa.x * scale - cx, ay = pa.y * scale - cy
            let bx = pb.x * scale - cx, by = pb.y * scale - cy
            let cxv = pc.x * scale - cx, cyv = pc.y * scale - cy

            if max(ax, max(bx, cxv)) < -clipBound || min(ax, min(bx, cxv)) > clipBound { continue }
            if max(ay, max(by, cyv)) < -clipBound || min(ay, min(by, cyv)) > clipBound { continue }

            for orig in [ia, ib, ic] {
                let key = UInt32(orig)
                if let mapped = remap[key] {
                    outIdx.append(mapped)
                } else {
                    let p = mesh.positions[orig]
                    let newIdx = UInt32(outPos.count)
                    outPos.append(SIMD3(p.x * scale - cx, p.y * scale - cy, p.z))
                    outNrm.append(hasNormals ? mesh.normals[orig] : SIMD3(0, 0, 1))
                    remap[key] = newIdx
                    outIdx.append(newIdx)
                }
            }
        }

        return outIdx.isEmpty ? .empty : TriangleMesh(positions: outPos, normals: outNrm, indices: outIdx)
    }

    private static let vectorGlyphs: [Character: [(Float, Float, Float, Float)]] = [
        "0": [(0, 0, 1, 0), (1, 0, 1, 1), (1, 1, 0, 1), (0, 1, 0, 0)],
        "1": [(0.5, 0, 0.5, 1), (0.2, 0.8, 0.5, 1), (0.2, 0, 0.8, 0)],
        "2": [(0, 1, 1, 1), (1, 1, 1, 0.5), (1, 0.5, 0, 0.5), (0, 0.5, 0, 0), (0, 0, 1, 0)],
        "3": [(0, 1, 1, 1), (1, 1, 1, 0), (0, 0, 1, 0), (0.2, 0.5, 1, 0.5)],
        "4": [(0, 1, 0, 0.45), (0, 0.45, 1, 0.45), (0.85, 1, 0.85, 0)],
        "5": [(1, 1, 0, 1), (0, 1, 0, 0.5), (0, 0.5, 1, 0.5), (1, 0.5, 1, 0), (1, 0, 0, 0)],
        "6": [(1, 1, 0, 1), (0, 1, 0, 0), (0, 0, 1, 0), (1, 0, 1, 0.5), (1, 0.5, 0, 0.5)],
        "7": [(0, 1, 1, 1), (1, 1, 0.35, 0)],
        "8": [(0, 0, 1, 0), (1, 0, 1, 1), (1, 1, 0, 1), (0, 1, 0, 0), (0, 0.5, 1, 0.5)],
        "9": [(1, 0, 1, 1), (1, 1, 0, 1), (0, 1, 0, 0.5), (0, 0.5, 1, 0.5)],
        "A": [(0, 0, 0.5, 1), (0.5, 1, 1, 0), (0.2, 0.38, 0.8, 0.38)],
        "B": [(0, 0, 0, 1), (0, 1, 0.8, 1), (0.8, 1, 1, 0.78), (1, 0.78, 0.8, 0.52), (0, 0.52, 0.85, 0.52), (0.85, 0.52, 1, 0.25), (1, 0.25, 0.8, 0), (0.8, 0, 0, 0)],
        "C": [(1, 1, 0, 1), (0, 1, 0, 0), (0, 0, 1, 0)],
        "D": [(0, 0, 0, 1), (0, 1, 0.7, 1), (0.7, 1, 1, 0.7), (1, 0.7, 1, 0.3), (1, 0.3, 0.7, 0), (0.7, 0, 0, 0)],
        "E": [(1, 1, 0, 1), (0, 1, 0, 0), (0, 0, 1, 0), (0, 0.5, 0.75, 0.5)],
        "F": [(1, 1, 0, 1), (0, 1, 0, 0), (0, 0.5, 0.75, 0.5)],
        "G": [(1, 1, 0, 1), (0, 1, 0, 0), (0, 0, 1, 0), (1, 0, 1, 0.5), (1, 0.5, 0.5, 0.5)],
        "H": [(0, 0, 0, 1), (1, 0, 1, 1), (0, 0.5, 1, 0.5)],
        "I": [(0.2, 1, 0.8, 1), (0.5, 1, 0.5, 0), (0.2, 0, 0.8, 0)],
        "J": [(0.2, 1, 1, 1), (0.75, 1, 0.75, 0.15), (0.75, 0.15, 0.4, 0), (0.4, 0, 0, 0.2)],
        "K": [(0, 0, 0, 1), (1, 1, 0, 0.45), (0.25, 0.55, 1, 0)],
        "L": [(0, 1, 0, 0), (0, 0, 1, 0)],
    ]

    /// Crisp flat (`z = 0.0 mm`) 12:00 orientation hairline + coordinate code (`A1`..`L12`) mesh.
    public static func registrationMesh(label: String, placement: TileRegistrationPlacement) -> TriangleMesh {
        guard placement != .none else { return .empty }
        let chars = Array(label.uppercased().trimmingCharacters(in: .whitespaces))
        guard !chars.isEmpty else { return .empty }

        let isInner = placement == .innerRing
        let baseY: Float = isInner ? 25.15 : 56.45
        let charH: Float = isInner ? 1.55 : 1.35
        let charW = charH * 0.68
        let gap = charH * 0.28
        let strokeHalfW: Float = isInner ? 0.14 : 0.13

        var pos: [SIMD3<Float>] = []
        var nrm: [SIMD3<Float>] = []
        var idx: [UInt32] = []

        func pushQuad(_ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float, hw: Float) {
            let dx = x1 - x0, dy = y1 - y0
            let len = hypot(dx, dy)
            guard len > 1e-5 else { return }
            let px = (-dy / len) * hw
            let py = (dx / len) * hw
            let base = UInt32(pos.count)
            pos.append(SIMD3(x0 + px, y0 + py, 0))
            pos.append(SIMD3(x0 - px, y0 - py, 0))
            pos.append(SIMD3(x1 - px, y1 - py, 0))
            pos.append(SIMD3(x1 + px, y1 + py, 0))
            for _ in 0..<4 { nrm.append(SIMD3(0, 0, 1)) }
            idx.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
        }

        // 12:00 vertical alignment hairline tick
        pushQuad(0, isInner ? 24.15 : 57.15, 0, isInner ? 24.85 : 57.85, hw: 0.16)

        let totalW = Float(chars.count) * charW + Float(max(0, chars.count - 1)) * gap
        var curX = -totalW * 0.5
        for ch in chars {
            if let segs = vectorGlyphs[ch] {
                for (sx0, sy0, sx1, sy1) in segs {
                    pushQuad(
                        curX + sx0 * charW,
                        baseY + sy0 * charH,
                        curX + sx1 * charW,
                        baseY + sy1 * charH,
                        hw: strokeHalfW
                    )
                }
            }
            curX += charW + gap
        }

        return idx.isEmpty ? .empty : TriangleMesh(positions: pos, normals: nrm, indices: idx)
    }

    /// Transform a project + placed meshes for its active tile when `tileGrid?.isActive == true`.
    /// No-op when Tile Wall is off (returns inputs unchanged).
    public static func prepareForActiveTile(
        _ project: DiscProject,
        placed: [TriangleMesh]
    ) -> (project: DiscProject, placed: [TriangleMesh]) {
        guard let grid = project.tileGrid?.normalized, grid.isActive else {
            return (project, placed)
        }
        var adjusted = project
        adjusted.stereoProjectionMode = .uprightTopArc
        let spot = effectiveLight(
            grid: grid,
            col: grid.activeCol,
            row: grid.activeRow,
            baseAzimuthDeg: project.lightAzimuthDeg,
            baseElevationDeg: project.lightElevationDeg
        )
        adjusted.lightAzimuthDeg = spot.azimuthDeg
        adjusted.lightElevationDeg = spot.elevationDeg

        var sliced = placed.map { sliceMeshForTile($0, grid: grid, col: grid.activeCol, row: grid.activeRow) }
        let regMesh = registrationMesh(label: label(col: grid.activeCol, row: grid.activeRow), placement: grid.registrationMarks)
        if !regMesh.isEmpty {
            let regLayer = DiscLayer(
                name: "Tile \(label(col: grid.activeCol, row: grid.activeRow)) Mark",
                content: .curvedText3D(CurvedTextSpec(text: label(col: grid.activeCol, row: grid.activeRow))),
                radiusMm: 25,
                angleDeg: 90,
                scale: 1,
                depthScale: 0,
                zOffsetMm: 0,
                carrierPeriodUm: 1.19,
                spectralTint: .neutral
            )
            adjusted.layers.append(regLayer)
            sliced.append(regMesh)
        }
        return (adjusted, sliced)
    }

    /// Fast per-tile content occupancy analysis across all `cols × rows` discs (up to 144 tiles in < 2 ms).
    public static func analyzeCoverage(placed: [TriangleMesh], grid: TileGridConfig) -> [TileWallTileInfo] {
        let g = grid.normalized
        let m = metrics(for: g)
        let scale = m.wallScale
        let halfW = m.wallWidthMm * 0.5
        let halfH = m.wallHeightMm * 0.5
        let occRes = 192
        var occ = [UInt8](repeating: 0, count: occRes * occRes)

        @inline(__always) func toOx(_ wx: Double) -> Int {
            max(0, min(occRes - 1, Int(((wx + halfW) / m.wallWidthMm) * Double(occRes))))
        }
        @inline(__always) func toOy(_ wy: Double) -> Int {
            max(0, min(occRes - 1, Int(((halfH - wy) / m.wallHeightMm) * Double(occRes))))
        }

        for mesh in placed {
            let triCount = mesh.indices.count / 3
            for t in 0..<triCount {
                let ia = Int(mesh.indices[t * 3])
                let ib = Int(mesh.indices[t * 3 + 1])
                let ic = Int(mesh.indices[t * 3 + 2])
                guard ia < mesh.positions.count, ib < mesh.positions.count, ic < mesh.positions.count else { continue }
                let x0 = Double(mesh.positions[ia].x) * scale, y0 = Double(mesh.positions[ia].y) * scale
                let x1 = Double(mesh.positions[ib].x) * scale, y1 = Double(mesh.positions[ib].y) * scale
                let x2 = Double(mesh.positions[ic].x) * scale, y2 = Double(mesh.positions[ic].y) * scale
                let minX = toOx(min(x0, min(x1, x2)))
                let maxX = toOx(max(x0, max(x1, x2)))
                let minY = toOy(max(y0, max(y1, y2)))
                let maxY = toOy(min(y0, min(y1, y2)))
                for oy in minY...maxY {
                    let rowOff = oy * occRes
                    for ox in minX...maxX { occ[rowOff + ox] = 1 }
                }
            }
        }

        var result: [TileWallTileInfo] = []
        result.reserveCapacity(m.totalTiles)
        for row in 0..<m.rows {
            for col in 0..<m.cols {
                let lbl = label(col: col, row: row)
                let center = tileCenterWallMm(grid: g, col: col, row: row)
                var hasContent = false
                let xMin = toOx(center.cx - 58.5)
                let xMax = toOx(center.cx + 58.5)
                let yMin = toOy(center.cy + 58.5)
                let yMax = toOy(center.cy - 58.5)
                outer: for oy in yMin...yMax {
                    let wy = halfH - (Double(oy) + 0.5) / Double(occRes) * m.wallHeightMm
                    let dy = wy - center.cy
                    let rowOff = oy * occRes
                    for ox in xMin...xMax {
                        if occ[rowOff + ox] == 0 { continue }
                        let wx = (Double(ox) + 0.5) / Double(occRes) * m.wallWidthMm - halfW
                        let r = hypot(wx - center.cx, dy)
                        if r >= 23.0 && r <= 59.0 {
                            hasContent = true
                            break outer
                        }
                    }
                }
                let status: TileWallTileInfo.Status
                if let saved = g.tileStatus[lbl] {
                    status = saved == .burned ? .burned : .skipped
                } else {
                    status = hasContent ? .pending : .empty
                }
                result.append(TileWallTileInfo(
                    col: col,
                    row: row,
                    label: lbl,
                    centerXMm: center.cx,
                    centerYMm: center.cy,
                    hasContent: hasContent,
                    status: status
                ))
            }
        }
        return result
    }

    public static func nextPendingTile(
        in tiles: [TileWallTileInfo],
        afterCol col: Int,
        row: Int,
        cols: Int
    ) -> TileWallTileInfo? {
        guard !tiles.isEmpty else { return nil }
        let start = max(0, row * cols + col)
        for offset in 1...tiles.count {
            let candidate = tiles[(start + offset) % tiles.count]
            if candidate.status == .pending { return candidate }
        }
        return nil
    }
}
