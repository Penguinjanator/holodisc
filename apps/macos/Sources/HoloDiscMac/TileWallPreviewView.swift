import AppKit
import CoreGraphics
import HoloDiscCore
import simd
import SwiftUI

enum WallViewMode: String, Hashable {
    case wall
    case tile
}

/// Native macOS CoreGraphics + SwiftUI 60 fps Multi-Disc Hologram Wall preview (up to 12×12 = 144 discs).
struct TileWallPreviewView: View {
    @Bindable var model: StudioModel
    @State private var hoveredTile: (col: Int, row: Int)? = nil
    @State private var wallTiltDeg: Double = 0
    @State private var dragStartTilt: Double = 0
    @State private var dragStartAz: Double = 0
    @State private var isDragging = false

    private var grid: TileGridConfig {
        (model.project.tileGrid ?? TileGridConfig()).normalized
    }

    var body: some View {
        let g = grid
        let m = TileWall.metrics(for: g)
        let tiles = model.wallTiles
        let activeLbl = TileWall.label(col: g.activeCol, row: g.activeRow)
        let hoverLbl = hoveredTile.map { TileWall.label(col: $0.col, row: $0.row) }

        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height) * 0.86
            ZStack {
                if let img = renderWallImage(grid: g, metrics: m, tiles: tiles) {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: side, height: side)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let pt):
                                hoveredTile = hitTestTile(point: pt, side: side, grid: g, metrics: m)
                            case .ended:
                                hoveredTile = nil
                            }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    let dist = hypot(value.translation.width, value.translation.height)
                                    if dist > 4 {
                                        if !isDragging {
                                            isDragging = true
                                            dragStartTilt = wallTiltDeg
                                            dragStartAz = model.project.lightAzimuthDeg
                                        }
                                        wallTiltDeg = max(-35, min(35, dragStartTilt + value.translation.width * 0.25))
                                        model.project.lightAzimuthDeg = (dragStartAz + value.translation.height * 0.4).truncatingRemainder(dividingBy: 360)
                                    }
                                }
                                .onEnded { value in
                                    let wasDragging = isDragging
                                    isDragging = false
                                    if !wasDragging, let hit = hitTestTile(point: value.location, side: side, grid: g, metrics: m) {
                                        let alreadyActive = hit.col == g.activeCol && hit.row == g.activeRow
                                        model.selectWallTile(col: hit.col, row: hit.row, inspect: alreadyActive)
                                    }
                                }
                        )
                }

                VStack {
                    HStack(spacing: 8) {
                        Text("\(m.cols)×\(m.rows) Wall (\(String(format: "%.0f × %.0f cm", m.wallWidthMm / 10, m.wallHeightMm / 10)))")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("·")
                            .foregroundStyle(.secondary)
                        Text("Tile \(hoverLbl ?? activeLbl) — click to select, click again to inspect")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .glassCapsule()
                    .padding(.top, 14)
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func hitTestTile(point: CGPoint, side: CGFloat, grid: TileGridConfig, metrics: TileWallMetrics) -> (col: Int, row: Int)? {
        guard side > 1 else { return nil }
        let nx = Double((point.x / side) * 2 - 1)
        let ny = Double(1 - (point.y / side) * 2)
        let maxWall = max(metrics.wallWidthMm, metrics.wallHeightMm)
        let halfSpan = (maxWall * 0.5) / 0.90
        let wx = nx * halfSpan
        let wy = ny * halfSpan

        var best: (col: Int, row: Int, dist: Double)? = nil
        for row in 0..<metrics.rows {
            for col in 0..<metrics.cols {
                let c = TileWall.tileCenterWallMm(grid: grid, col: col, row: row)
                let d = hypot(wx - c.cx, wy - c.cy)
                if d <= 62.0 && (best == nil || d < best!.dist) {
                    best = (col, row, d)
                }
            }
        }
        return best.map { ($0.col, $0.row) }
    }

    private func renderWallImage(grid: TileGridConfig, metrics: TileWallMetrics, tiles: [TileWallTileInfo]) -> NSImage? {
        let size = 640
        let maxWall = max(metrics.wallWidthMm, metrics.wallHeightMm)
        let padPx = Double(size) * 0.05
        let pxPerMm = (Double(size) - padPx * 2.0) / maxWall
        let cx0 = Double(size) * 0.5
        let cy0 = Double(size) * 0.5
        let cols = metrics.cols
        let rows = metrics.rows
        let pitch = metrics.pitchMm
        let halfCols = Double(cols - 1) * 0.5
        let halfRows = Double(rows - 1) * 0.5
        let wallScale = metrics.wallScale

        // Rasterize wall master field in single-disc cartesian space (no hub hole!) using placed meshes
        let masterRes = 256
        var masterShade = [Float](repeating: 0, count: masterRes * masterRes)
        var masterDepth = [Float](repeating: -.infinity, count: masterRes * masterRes)
        let placed = MultiviewProjector.placedMeshes(model.project)
        let elev = model.project.lightElevationDeg * .pi / 180.0
        let az = model.project.lightAzimuthDeg * .pi / 180.0
        let light = simd_normalize(SIMD3<Float>(Float(cos(elev) * cos(az)), Float(cos(elev) * sin(az)), Float(sin(elev))))
        let mHalf = Float(masterRes) * 0.5

        for mesh in placed {
            let triCount = mesh.indices.count / 3
            let hasN = mesh.normals.count == mesh.positions.count
            for t in 0..<triCount {
                let ia = Int(mesh.indices[t * 3])
                let ib = Int(mesh.indices[t * 3 + 1])
                let ic = Int(mesh.indices[t * 3 + 2])
                guard ia < mesh.positions.count, ib < mesh.positions.count, ic < mesh.positions.count else { continue }
                let a = mesh.positions[ia], b = mesh.positions[ib], c = mesh.positions[ic]
                let ax = mHalf + (a.x / 60.0) * mHalf, ay = mHalf - (a.y / 60.0) * mHalf
                let bx = mHalf + (b.x / 60.0) * mHalf, by = mHalf - (b.y / 60.0) * mHalf
                let cxv = mHalf + (c.x / 60.0) * mHalf, cyv = mHalf - (c.y / 60.0) * mHalf
                let minX = max(0, Int(floor(min(ax, min(bx, cxv)))))
                let maxX = min(masterRes - 1, Int(ceil(max(ax, max(bx, cxv)))))
                let minY = max(0, Int(floor(min(ay, min(by, cyv)))))
                let maxY = min(masterRes - 1, Int(ceil(max(ay, max(by, cyv)))))
                if minX > maxX || minY > maxY { continue }
                let denom = (by - cyv) * (ax - cxv) + (cxv - bx) * (ay - cyv)
                if abs(denom) < 1e-5 { continue }
                let invD = 1.0 / denom
                let fn = hasN
                    ? simd_normalize(mesh.normals[ia] + mesh.normals[ib] + mesh.normals[ic])
                    : simd_normalize(simd_cross(b - a, c - a))
                let ndl = max(0.0, simd_dot(fn, light))
                let shadeVal = min(1.0, 0.28 + 0.72 * ndl)
                for py in minY...maxY {
                    let fy = Float(py) + 0.5
                    let rowOff = py * masterRes
                    for px in minX...maxX {
                        let fx = Float(px) + 0.5
                        let w0 = ((by - cyv) * (fx - cxv) + (cxv - bx) * (fy - cyv)) * invD
                        let w1 = ((cyv - ay) * (fx - cxv) + (ax - cxv) * (fy - cyv)) * invD
                        let w2 = 1.0 - w0 - w1
                        if w0 >= -0.001 && w1 >= -0.001 && w2 >= -0.001 {
                            let z = w0 * a.z + w1 * b.z + w2 * c.z
                            let idx = rowOff + px
                            if z >= masterDepth[idx] {
                                masterDepth[idx] = z
                                masterShade[idx] = shadeVal
                            }
                        }
                    }
                }
            }
        }

        // Precompute per-tile spotlight azimuth
        var tileAzRad = [Double](repeating: az, count: cols * rows)
        for r in 0..<rows {
            for c in 0..<cols {
                let eff = TileWall.effectiveLight(grid: grid, col: c, row: r, baseAzimuthDeg: model.project.lightAzimuthDeg, baseElevationDeg: model.project.lightElevationDeg)
                tileAzRad[r * cols + c] = eff.azimuthDeg * .pi / 180.0
            }
        }

        let isDVD = model.project.discFormat == .dvdr47
        let baseR: Double = isDVD ? 26 : 19
        let baseG: Double = isDVD ? 26 : 21
        let baseB: Double = isDVD ? 40 : 32
        let tiltFactor = wallTiltDeg / 30.0
        let parallaxGain = tan(wallTiltDeg * .pi / 180.0) * 1.15

        var rgba = [UInt8](repeating: 255, count: size * size * 4)
        for py in 0..<size {
            let wy = (cy0 - Double(py)) / pxPerMm
            let row = Int((halfRows - wy / pitch).rounded())
            let rowOff = py * size
            for px in 0..<size {
                let p4 = (rowOff + px) * 4
                guard row >= 0 && row < rows else {
                    rgba[p4] = 8; rgba[p4 + 1] = 9; rgba[p4 + 2] = 13; continue
                }
                let wx = (Double(px) - cx0) / pxPerMm
                let col = Int((wx / pitch + halfCols).rounded())
                guard col >= 0 && col < cols else {
                    rgba[p4] = 8; rgba[p4 + 1] = 9; rgba[p4 + 2] = 13; continue
                }
                let tcx = (Double(col) - halfCols) * pitch
                let tcy = (halfRows - Double(row)) * pitch
                let lx = wx - tcx, ly = wy - tcy
                let rMm = hypot(lx, ly)
                if rMm > 60.0 {
                    rgba[p4] = 10; rgba[p4 + 1] = 11; rgba[p4 + 2] = 16; continue
                }
                if rMm < 7.5 {
                    rgba[p4] = 6; rgba[p4 + 1] = 7; rgba[p4 + 2] = 10; continue
                }
                if rMm < 23.0 {
                    let s: UInt8 = rMm < 15.0 ? 34 : 20
                    rgba[p4] = s; rgba[p4 + 1] = s + 2; rgba[p4 + 2] = s + 6; continue
                }

                let designX = wx / wallScale
                let designY = wy / wallScale
                let sx0 = Int((Double(masterRes) * 0.5 + (designX / 60.0) * Double(masterRes) * 0.5).rounded())
                let sy0 = Int((Double(masterRes) * 0.5 - (designY / 60.0) * Double(masterRes) * 0.5).rounded())
                var bVal = 0.0
                var zVal = 0.0
                if sx0 >= 0 && sx0 < masterRes && sy0 >= 0 && sy0 < masterRes {
                    let d0 = masterDepth[sy0 * masterRes + sx0]
                    zVal = d0.isFinite ? Double(d0) : 0.0
                    let shiftX = (zVal * parallaxGain) / wallScale
                    let sx = max(0, min(masterRes - 1, Int((Double(masterRes) * 0.5 + ((designX - shiftX) / 60.0) * Double(masterRes) * 0.5).rounded())))
                    bVal = Double(masterShade[sy0 * masterRes + sx])
                }

                let theta = atan2(ly, lx)
                let rel = theta - tileAzRad[row * cols + col]
                let radialNorm = (rMm - 23.0) / 37.0
                var rCol = baseR + radialNorm * 10.0
                var gCol = baseG + radialNorm * 11.0
                var bCol = baseB + radialNorm * 14.0
                let sheen = pow(abs(sin(rel)), 2.2) * 16.0
                rCol += sheen * 0.72; gCol += sheen * 0.85; bCol += sheen * 1.15

                if bVal > 0.015 && rMm <= 58.3 {
                    let tang = pow(abs(sin(rel)), 0.45)
                    let wave = 468.0 + sin(rel * 1.1 + tiltFactor * 1.45 + zVal * 0.045) * 96.0 + radialNorm * 38.0
                    let rgb = Self.wavelengthToRgb(max(400, min(690, wave)))
                    let gain = bVal * (0.60 + 0.82 * tang)
                    rCol += (rgb.0 * 0.72 + 0.28) * gain * 244.0
                    gCol += (rgb.1 * 0.72 + 0.28) * gain * 244.0
                    bCol += (rgb.2 * 0.72 + 0.28) * gain * 250.0
                }
                if rMm >= 58.8 {
                    rCol += 58; gCol += 64; bCol += 76
                }
                rgba[p4] = UInt8(min(255, max(0, Int(rCol))))
                rgba[p4 + 1] = UInt8(min(255, max(0, Int(gCol))))
                rgba[p4 + 2] = UInt8(min(255, max(0, Int(bCol))))
            }
        }

        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // Draw crisp frame + tile status rings + labels
        let frameW = metrics.wallWidthMm * pxPerMm
        let frameH = metrics.wallHeightMm * pxPerMm
        ctx.setStrokeColor(CGColor(red: 0.58, green: 0.64, blue: 0.72, alpha: 0.30))
        ctx.setLineWidth(1.5)
        ctx.stroke(CGRect(x: cx0 - frameW * 0.5 - 6, y: cy0 - frameH * 0.5 - 6, width: frameW + 12, height: frameH + 12))

        let discR = 60.0 * pxPerMm
        let showLabels = max(cols, rows) <= 6
        for tile in tiles {
            let tx = cx0 + tile.centerXMm * pxPerMm
            let ty = cy0 + tile.centerYMm * pxPerMm // CoreGraphics Y is bottom-up (+Y up matches wallY!)
            let isAct = tile.col == grid.activeCol && tile.row == grid.activeRow
            let isHov = hoveredTile.map { $0.col == tile.col && $0.row == tile.row } ?? false
            let circleRect = CGRect(x: tx - discR, y: ty - discR, width: discR * 2, height: discR * 2)

            if tile.status == .burned {
                ctx.setStrokeColor(CGColor(red: 0.29, green: 0.87, blue: 0.50, alpha: 0.8))
                ctx.setLineWidth(1.8)
                ctx.strokeEllipse(in: circleRect)
            } else if tile.status == .empty {
                ctx.setFillColor(CGColor(red: 0.02, green: 0.02, blue: 0.04, alpha: 0.42))
                ctx.fillEllipse(in: circleRect)
            }

            if isAct || isHov {
                ctx.setStrokeColor(isAct
                    ? CGColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1.0)
                    : CGColor(red: 1, green: 1, blue: 1, alpha: 0.75))
                ctx.setLineWidth(isAct ? 2.4 : 1.5)
                ctx.strokeEllipse(in: circleRect.insetBy(dx: -1.5, dy: -1.5))
            }

            if showLabels || isAct || isHov {
                let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = nsCtx
                let fontSize = max(9.5, min(16, CGFloat(discR * 0.34)))
                let color: NSColor = isAct
                    ? NSColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1)
                    : (tile.status == .burned ? NSColor(red: 0.29, green: 0.87, blue: 0.50, alpha: 1) : NSColor.white.withAlphaComponent(tile.hasContent ? 0.78 : 0.40))
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
                    .foregroundColor: color,
                ]
                let str = tile.label as NSString
                let sz = str.size(withAttributes: attrs)
                str.draw(at: NSPoint(x: tx - Double(sz.width) * 0.5, y: ty - Double(sz.height) * 0.5), withAttributes: attrs)
                NSGraphicsContext.restoreGraphicsState()
            }
        }

        guard let cg = ctx.makeImage() else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: size, height: size))
    }

    static func wavelengthToRgb(_ nm: Double) -> (Double, Double, Double) {
        if nm >= 380 && nm < 440 { return (-(nm - 440) / 60, 0, 1) }
        if nm >= 440 && nm < 490 { return (0, (nm - 440) / 50, 1) }
        if nm >= 490 && nm < 510 { return (0, 1, -(nm - 510) / 20) }
        if nm >= 510 && nm < 580 { return ((nm - 510) / 70, 1, 0) }
        if nm >= 580 && nm < 645 { return (1, -(nm - 645) / 65, 0) }
        if nm >= 645 && nm <= 720 { return (1, 0, 0) }
        return (0, 0, 0)
    }
}

/// Renders a print-ready Gallery Framing & Mounting Assembly Map PNG on macOS.
enum TileWallAssemblyMapExporter {
    @MainActor
    static func exportPNG(project: DiscProject, tiles: [TileWallTileInfo]) -> URL? {
        guard let grid = project.tileGrid?.normalized, grid.isActive else { return nil }
        let m = TileWall.metrics(for: grid)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let safeTitle = project.title.replacingOccurrences(of: " ", with: "_")
        panel.nameFieldStringValue = "\(safeTitle)_\(m.cols)x\(m.rows)_assembly_map.png"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }

        let W = 1600, H = 1760
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: W,
            pixelsHigh: H,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep, let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let ctx = nsCtx.cgContext

        ctx.setFillColor(CGColor(red: 0.03, green: 0.035, blue: 0.055, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 34, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 19, weight: .medium),
            .foregroundColor: NSColor(white: 0.68, alpha: 1),
        ]
        ("\(project.title) — \(m.cols)×\(m.rows) Hologram Wall Assembly Map" as NSString)
            .draw(at: NSPoint(x: 64, y: H - 96), withAttributes: titleAttrs)

        let activeCount = tiles.filter(\.hasContent).count
        let burnedCount = tiles.filter { $0.status == .burned }.count
        let summary = String(
            format: "Frame opening: %.0f × %.0f mm (%.1f × %.1f cm / %.1f × %.1f in) · Pitch: %.1f mm · %d active / %d total (%d burned)",
            m.wallWidthMm, m.wallHeightMm,
            m.wallWidthMm / 10, m.wallHeightMm / 10,
            m.wallWidthMm / 25.4, m.wallHeightMm / 25.4,
            m.pitchMm, activeCount, m.totalTiles, burnedCount
        )
        (summary as NSString).draw(at: NSPoint(x: 64, y: H - 134), withAttributes: subAttrs)

        let padX = 96.0
        let availW = Double(W) - padX * 2
        let availH = 1380.0
        let pxPerMm = min(availW / m.wallWidthMm, availH / m.wallHeightMm)
        let frameW = m.wallWidthMm * pxPerMm
        let frameH = m.wallHeightMm * pxPerMm
        let cx0 = Double(W) * 0.5
        let cy0 = 190.0 + availH * 0.5
        let discR = 60.0 * pxPerMm
        let hubR = 23.0 * pxPerMm

        ctx.setStrokeColor(CGColor(red: 0.58, green: 0.64, blue: 0.72, alpha: 0.35))
        ctx.setLineWidth(2)
        ctx.stroke(CGRect(x: cx0 - frameW * 0.5 - 10, y: cy0 - frameH * 0.5 - 10, width: frameW + 20, height: frameH + 20))

        for t in tiles {
            let x = cx0 + t.centerXMm * pxPerMm
            let y = cy0 + t.centerYMm * pxPerMm
            let rect = CGRect(x: x - discR, y: y - discR, width: discR * 2, height: discR * 2)
            if t.status == .burned {
                ctx.setFillColor(CGColor(red: 0.13, green: 0.77, blue: 0.37, alpha: 0.24))
                ctx.setStrokeColor(CGColor(red: 0.29, green: 0.87, blue: 0.50, alpha: 1))
            } else if t.status == .pending {
                ctx.setFillColor(CGColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 0.16))
                ctx.setStrokeColor(CGColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1))
            } else {
                ctx.setFillColor(CGColor(red: 0.39, green: 0.45, blue: 0.55, alpha: 0.08))
                ctx.setStrokeColor(CGColor(red: 0.58, green: 0.64, blue: 0.72, alpha: 0.3))
            }
            ctx.setLineWidth(max(1.2, discR * 0.03))
            ctx.fillEllipse(in: rect)
            ctx.strokeEllipse(in: rect)

            let hRect = CGRect(x: x - hubR, y: y - hubR, width: hubR * 2, height: hubR * 2)
            ctx.setFillColor(CGColor(red: 0.03, green: 0.035, blue: 0.055, alpha: 1))
            ctx.fillEllipse(in: hRect)
            ctx.setStrokeColor(CGColor(red: 0.58, green: 0.64, blue: 0.72, alpha: 0.32))
            ctx.setLineWidth(1)
            ctx.strokeEllipse(in: hRect)

            // 12:00 tick
            ctx.move(to: CGPoint(x: x, y: y + discR * 0.72))
            ctx.addLine(to: CGPoint(x: x, y: y + discR * 0.94))
            ctx.setStrokeColor(t.hasContent ? CGColor(gray: 0.96, alpha: 1) : CGColor(gray: 0.55, alpha: 0.45))
            ctx.setLineWidth(max(1.2, discR * 0.04))
            ctx.strokePath()

            let fontPx = max(10, min(26, CGFloat(discR * 0.42)))
            let lblAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontPx, weight: .bold),
                .foregroundColor: t.hasContent ? NSColor.white : NSColor(white: 0.45, alpha: 1),
            ]
            let s = t.label as NSString
            let sz = s.size(withAttributes: lblAttrs)
            s.draw(at: NSPoint(x: x - Double(sz.width) * 0.5, y: y - Double(sz.height) * 0.5), withAttributes: lblAttrs)
        }

        let footAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 18, weight: .semibold),
            .foregroundColor: NSColor(white: 0.82, alpha: 1),
        ]
        let regNote = grid.registrationMarks == .none
            ? "Registration marks disabled."
            : "Align each disc's etched 12:00 tick & code (\(grid.registrationMarks == .innerRing ? "inner hub ring" : "outer rim")) upright at 12 o'clock."
        ("Mounting: \(regNote)" as NSString).draw(at: NSPoint(x: 64, y: 92), withAttributes: footAttrs)

        let spotNote = grid.spotlightConvergence
            ? String(format: "Spotlight Convergence: mount one point LED %.2f m in front and %.2f m above wall center.", grid.spotlightDistanceMm / 1000, grid.spotlightElevationMm / 1000)
            : "Uniform lighting: illuminate with an overhead point LED ~35°–45° off axis."
        (spotNote as NSString).draw(at: NSPoint(x: 64, y: 56), withAttributes: subAttrs)

        NSGraphicsContext.restoreGraphicsState()
        guard let pngData = rep.representation(using: .png, properties: [:]) else { return nil }
        do {
            try pngData.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
