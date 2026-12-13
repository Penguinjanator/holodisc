import AppKit
import CryptoKit
import HoloDiscCore
import Metal
import SwiftUI

/// Renders and caches crisp 384×384 3D Metal disc thumbnails (showing the sculpted 3D model
/// preview on the BD-R disc) for `.holodisc` projects on the Home screen.
/// Uses a shared offscreen `DiscRenderer` (`showOverlay = true`), fast single-view field
/// projection, in-memory cache, and disk cache under `Application Support/HoloDisc/Thumbnails/`.
@MainActor
@Observable
final class ProjectThumbnailStore {
    static let shared = ProjectThumbnailStore()

    /// Rendered thumbnails keyed by `cacheKey(for:)`.
    private(set) var images: [String: NSImage] = [:]
    @ObservationIgnored private var inFlight: Set<String> = []

    private init() {}

    /// Bump version tag whenever thumbnail framing or shading changes so cached PNGs refresh.
    private static let renderVersion = "v7-hi"

    static func cacheKey(for entry: SavedProjectSummary) -> String {
        cacheKey(path: entry.id, savedAt: entry.savedAt)
    }

    static func cacheKey(for template: StarterTemplate) -> String {
        "tpl-\(renderVersion)-\(template.rawValue)"
    }

    static func cacheKey(path: String, savedAt: Date) -> String {
        let raw = "\(renderVersion)|\(path)|\(Int(savedAt.timeIntervalSince1970))"
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    func thumbnail(for entry: SavedProjectSummary) -> NSImage? {
        let key = Self.cacheKey(for: entry)
        if let cached = images[key] { return cached }
        requestThumbnail(for: entry, key: key)
        return nil
    }

    /// Pre-loads or renders thumbnails for Home entries off the main thread.
    func prefetch(_ entries: [SavedProjectSummary]) {
        for entry in entries {
            let key = Self.cacheKey(for: entry)
            if images[key] == nil {
                requestThumbnail(for: entry, key: key)
            }
        }
    }

    func thumbnail(for template: StarterTemplate) -> NSImage? {
        let key = Self.cacheKey(for: template)
        if let cached = images[key] { return cached }
        requestTemplateThumbnail(for: template, key: key)
        return nil
    }

    /// Pre-loads or renders 3D Metal disc thumbnails for all starter templates off the main thread.
    func prefetchTemplates() {
        for template in StarterTemplate.galleryCases {
            let key = Self.cacheKey(for: template)
            if images[key] == nil {
                requestTemplateThumbnail(for: template, key: key)
            }
        }
    }

    /// Synchronously renders a 384×384 Metal 3D preview image for a starter template (used for
    /// background thumbnail caching and visual QA verification).
    nonisolated static func renderTemplateCGImage(_ template: StarterTemplate) -> CGImage? {
        let project = template.project()
        let placed = MultiviewProjector.placedMeshes(project)
        let merged = TriangleMesh.merged(placed)
        var thumbProject = project
        thumbProject.renderStyle = .sculpted3D
        thumbProject.views = 1
        thumbProject.animation.mode = .static3D
        let opts = MultiviewProjector.Options(radialBins: 112, angularBins: 360, rasterSize: 288)
        let field = MultiviewProjector.project(thumbProject, placed: placed, options: opts)
        return Metal3DThumbnailEngine.shared.render(field: field, preview: merged, project: project)
    }

    private func requestTemplateThumbnail(for template: StarterTemplate, key: String) {
        guard !inFlight.contains(key) else { return }
        inFlight.insert(key)
        let dir = Self.cacheDirectory()
        let fileURL = dir.appending(path: "\(key).png")

        Task.detached(priority: .userInitiated) { [weak self] in
            if let data = try? Data(contentsOf: fileURL),
               let img = NSImage(data: data),
               let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                await MainActor.run {
                    self?.images[key] = NSImage(cgImage: cg, size: NSSize(width: 192, height: 192))
                    _ = self?.inFlight.remove(key)
                }
                return
            }

            guard let cg = Self.renderTemplateCGImage(template) else {
                await MainActor.run { _ = self?.inFlight.remove(key) }
                return
            }
            if let png = Metal3DThumbnailEngine.pngData(from: cg) {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? png.write(to: fileURL, options: .atomic)
            }
            await MainActor.run {
                self?.images[key] = NSImage(cgImage: cg, size: NSSize(width: 192, height: 192))
                _ = self?.inFlight.remove(key)
            }
        }
    }

    /// Immediately renders and caches a 3D thumbnail from the already-computed studio `field`
    /// and `preview` mesh (no disk reload or hologram re-compose needed).
    func storeLiveThumbnail(
        field: HologramField,
        preview: TriangleMesh,
        project: DiscProject,
        url: URL,
        savedAt: Date
    ) {
        let stdPath = url.standardizedFileURL.resolvingSymlinksInPath().path
        let key = Self.cacheKey(path: stdPath, savedAt: savedAt)
        let dir = Self.cacheDirectory()
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let cg = Metal3DThumbnailEngine.shared.render(field: field, preview: preview, project: project),
                  let pngData = Metal3DThumbnailEngine.pngData(from: cg) else { return }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? pngData.write(to: dir.appending(path: "\(key).png"), options: .atomic)
            await MainActor.run {
                self?.images[key] = NSImage(cgImage: cg, size: NSSize(width: 192, height: 192))
            }
        }
    }

    private func requestThumbnail(for entry: SavedProjectSummary, key: String) {
        guard !inFlight.contains(key) else { return }
        inFlight.insert(key)
        let dir = Self.cacheDirectory()
        let fileURL = dir.appending(path: "\(key).png")
        let projectURL = entry.url

        Task.detached(priority: .userInitiated) { [weak self] in
            // 1. Fast disk cache hit
            if let data = try? Data(contentsOf: fileURL),
               let img = NSImage(data: data),
               let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                await MainActor.run {
                    self?.images[key] = NSImage(cgImage: cg, size: NSSize(width: 192, height: 192))
                    _ = self?.inFlight.remove(key)
                }
                return
            }

            // 2. Load package + build 3D placed mesh + fast single-view disc field (~10–25 ms)
            guard let doc = try? ProjectStore.load(from: projectURL) else {
                await MainActor.run { _ = self?.inFlight.remove(key) }
                return
            }
            let placed = MultiviewProjector.placedMeshes(doc.project)
            let merged = TriangleMesh.merged(placed)
            var thumbProject = doc.project
            thumbProject.renderStyle = .sculpted3D
            thumbProject.views = 1
            thumbProject.animation.mode = .static3D
            let opts = MultiviewProjector.Options(radialBins: 96, angularBins: 360, rasterSize: 256)
            let field = MultiviewProjector.project(thumbProject, placed: placed, options: opts)

            guard let cg = Metal3DThumbnailEngine.shared.render(field: field, preview: merged, project: doc.project) else {
                await MainActor.run { _ = self?.inFlight.remove(key) }
                return
            }
            if let png = Metal3DThumbnailEngine.pngData(from: cg) {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? png.write(to: fileURL, options: .atomic)
            }
            await MainActor.run {
                self?.images[key] = NSImage(cgImage: cg, size: NSSize(width: 192, height: 192))
                _ = self?.inFlight.remove(key)
            }
        }
    }

    private static func cacheDirectory() -> URL {
        HoloDiscPaths.applicationSupport().appending(path: "Thumbnails", directoryHint: .isDirectory)
    }
}

/// Thread-safe shared offscreen Metal `DiscRenderer` that draws the live 3D sculpted
/// mesh overlay on the BD-R disc at Studio camera perspective (`384×384`).
private final class Metal3DThumbnailEngine: @unchecked Sendable {
    static let shared = Metal3DThumbnailEngine()

    private let lock = NSLock()
    private let device: MTLDevice?
    private var renderer: DiscRenderer?
    private var colorTex: MTLTexture?
    private var depthTex: MTLTexture?
    private let size = 384

    private init() {
        device = MTLCreateSystemDefaultDevice()
    }

    func render(field: HologramField, preview: TriangleMesh, project: DiscProject) -> CGImage? {
        lock.lock()
        defer { lock.unlock() }

        guard let device else { return nil }
        if renderer == nil {
            renderer = try? DiscRenderer(device: device, sampleCount: 1)
        }
        guard let renderer else { return nil }

        if colorTex == nil || depthTex == nil {
            let colorDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: size, height: size, mipmapped: false
            )
            colorDesc.usage = [.renderTarget, .shaderRead]
            colorDesc.storageMode = .shared
            colorTex = device.makeTexture(descriptor: colorDesc)

            let depthDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .depth32Float, width: size, height: size, mipmapped: false
            )
            depthDesc.usage = [.renderTarget]
            depthDesc.storageMode = .private
            depthTex = device.makeTexture(descriptor: depthDesc)
        }
        guard let colorTex, let depthTex else { return nil }

        var settings = DiscRenderSettings()
        settings.cameraYawDeg = -90
        settings.cameraPitchDeg = 64
        settings.cameraDistanceMm = 224
        settings.lightAzimuthDeg = project.lightAzimuthDeg
        settings.lightElevationDeg = project.lightElevationDeg
        settings.showOverlay = true
        settings.overlayLiftMm = 1.5

        let evaluateTilt = (project.renderStyle == .stereoParallax3D && project.animation.mode == .static3D && field.animation != nil)
            || field.animation?.mode == .tiltFlipbook
        renderer.updateField(evaluateTilt ? field.evaluated(atTiltDeg: 0) : field)
        renderer.updateMesh(preview)
        renderer.settings = settings

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = colorTex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.depthAttachment.texture = depthTex
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1.0

        guard let cmd = renderer.queue.makeCommandBuffer(),
              let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        renderer.encode(enc, aspect: 1.0)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()

        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        colorTex.getBytes(&bytes, bytesPerRow: size * 4, from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)

        for i in stride(from: 0, to: bytes.count, by: 4) {
            let b = bytes[i]
            bytes[i] = bytes[i + 2]
            bytes[i + 2] = b
        }

        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: size,
            height: size,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    static func pngData(from image: CGImage) -> Data? {
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .png, properties: [:])
    }
}
