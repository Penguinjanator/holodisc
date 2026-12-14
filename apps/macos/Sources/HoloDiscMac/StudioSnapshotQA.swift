import AppKit
import HoloDiscCore
import Metal
import MetalKit
@preconcurrency import ScreenCaptureKit
import SwiftUI

/// Headless / locked-display visual QA harness triggered ONLY when `--snapshot-qa <outputDir>`
/// is passed on the command line. Walks the real running `HoloDiscMac` window through its key
/// studio states and saves composited high-DPI PNGs (real AppKit/SwiftUI window chrome + real
/// Metal `DiscRenderer` output + attached sheets) before terminating cleanly.
@MainActor
enum StudioSnapshotQA {
    static func runIfRequested() {
        let args = CommandLine.arguments
        if let tIdx = args.firstIndex(of: "--render-templates"), tIdx + 1 < args.count {
            let outDir = URL(fileURLWithPath: args[tIdx + 1], isDirectory: true)
            Task { @MainActor in
                await renderTemplateGallery(outputDir: outDir)
                exit(0)
            }
            return
        }
        guard let idx = args.firstIndex(of: "--snapshot-qa"), idx + 1 < args.count else { return }
        let outDir = URL(fileURLWithPath: args[idx + 1], isDirectory: true)
        Task { @MainActor in
            await execute(outputDir: outDir)
            exit(0)
        }
    }

    private static func renderTemplateGallery(outputDir: URL) async {
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        for (idx, template) in StarterTemplate.galleryCases.enumerated() {
            if let cg = ProjectThumbnailStore.renderTemplateCGImage(template) {
                let rep = NSBitmapImageRep(cgImage: cg)
                if let png = rep.representation(using: .png, properties: [:]) {
                    let prefix = String(format: "%02d", idx + 1)
                    try? png.write(to: outputDir.appending(path: "\(prefix)-\(template.rawValue).png"), options: .atomic)
                }
            }
        }
    }

    private static func execute(outputDir: URL) async {
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        let model = StudioModel.shared

        // Wait for the main studio window to appear and lay out.
        var studioWindow: NSWindow?
        for _ in 0..<60 {
            if let win = NSApp.windows.first(where: { $0.frame.width > 600 }) {
                studioWindow = win
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let window = studioWindow else {
            fputs("[QA] No main HoloDisc window found\n", stderr)
            return
        }

        window.setFrame(NSRect(x: 60, y: 60, width: 1460, height: 900), display: true)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)

        // Dismiss first-launch onboarding before studio captures so every screen renders unobstructed.
        model.showOnboardingSheet = false
        await waitForCompose(model)
        try? await Task.sleep(for: .milliseconds(350))

        // 0. Starting Home menu with real rendered thumbnails
        model.showHome = true
        model.showOnboardingSheet = false
        model.refreshSavedProjects()
        try? await Task.sleep(for: .milliseconds(150))
        ProjectThumbnailStore.shared.prefetch(model.savedProjects)
        ProjectThumbnailStore.shared.prefetchTemplates()
        for _ in 0..<80 {
            let savedReady = model.savedProjects.allSatisfy {
                ProjectThumbnailStore.shared.images[ProjectThumbnailStore.cacheKey(for: $0)] != nil
            }
            let tplReady = StarterTemplate.galleryCases.allSatisfy {
                ProjectThumbnailStore.shared.images[ProjectThumbnailStore.cacheKey(for: $0)] != nil
            }
            if savedReady && tplReady { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .milliseconds(250))
        await saveWindow(window, model: model, to: outputDir.appending(path: "00-home-menu.png"))

        // 1. Main Studio window — Design mode, Disc Settings (3D Stereo)
        model.showHome = false
        model.showOnboardingSheet = false
        model.mode = .design
        model.showInspector = true
        model.inspectorTab = .inspector
        model.setRenderStyle(.stereoParallax3D)
        model.selection = nil
        model.status = nil
        await waitForCompose(model)
        try? await Task.sleep(for: .milliseconds(450))
        await saveWindow(window, model: model, to: outputDir.appending(path: "01-main-studio-design.png"))

        // 2. Selected Layer state — 3D Star with Radial Symmetry active (tests Liquid Glass buttons, Symmetry contrast, Spacing slider, ? tooltips)
        if let starID = model.project.layers.first(where: { $0.kind == .model3D })?.id ?? model.project.layers.first?.id {
            model.selection = starID
            model.setSymmetryMode(starID, .radial)
        }
        model.status = nil
        await waitForCompose(model)
        try? await Task.sleep(for: .milliseconds(450))
        await saveWindow(window, model: model, to: outputDir.appending(path: "02-selected-layer.png"))

        // 3. AI Disc Designer panel open
        model.openDesignAgent()
        model.status = nil
        try? await Task.sleep(for: .milliseconds(450))
        await saveWindow(window, model: model, to: outputDir.appending(path: "03-ai-designer.png"))

        // 4. Burn Disc sheet open
        model.inspectorTab = .inspector
        model.showBurnSheet = true
        try? await Task.sleep(for: .milliseconds(700))
        await saveWindow(window, model: model, to: outputDir.appending(path: "04-burn-sheet.png"))

        // 5. Depth Hologram sheet open (verify always-visible Depth Engine row)
        model.showBurnSheet = false
        try? await Task.sleep(for: .milliseconds(300))
        model.showDepthSheet = true
        try? await Task.sleep(for: .milliseconds(500))
        await saveWindow(window, model: model, to: outputDir.appending(path: "05-depth-sheet.png"))

        // 6. Light Mode studio check
        model.showDepthSheet = false
        try? await Task.sleep(for: .milliseconds(300))
        let previousAppearance = AppearanceManager.shared.selected
        AppearanceManager.shared.selected = .light
        try? await Task.sleep(for: .milliseconds(450))
        await saveWindow(window, model: model, to: outputDir.appending(path: "06-light-mode.png"))
        AppearanceManager.shared.selected = previousAppearance

        // Cover the narrow remote desktop that exposed the clipped split view.
        let previousFrame = window.frame
        window.setFrame(NSRect(x: 0, y: 0, width: 1024, height: 700), display: true)
        try? await Task.sleep(for: .milliseconds(500))
        await saveWindow(window, model: model, to: outputDir.appending(path: "07-compact-design.png"))
        model.mode = .animate
        try? await Task.sleep(for: .milliseconds(450))
        await saveWindow(window, model: model, to: outputDir.appending(path: "08-compact-motion.png"))
        model.mode = .design
        window.setFrame(previousFrame, display: true)

        // Clear unsaved flag so termination doesn't prompt
        model.newProject()
    }

    private static func waitForCompose(_ model: StudioModel) async {
        for _ in 0..<80 {
            if !model.isComputing && !model.isFieldDraft { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    // AppKit's cached drawing misses the composited sidebar and inspector on macOS 26.
    // Ask only for this process's content. Never enumerate or capture other apps or a display.
    @available(macOS 14.4, *)
    private static func studioImage(_ window: NSWindow) async throws -> CGImage? {
        let ownWindows = try await SCShareableContent.currentProcess.windows
        guard let target = ownWindows.first(where: { Int($0.windowID) == window.windowNumber }) else {
            return nil
        }
        // A 2x request on a 1x display adds empty pixels at the right and bottom.
        // Keep the entire output at the window's native resolution.
        let filter = SCContentFilter(desktopIndependentWindow: target)
        let scale = CGFloat(filter.pointPixelScale)
        let size = filter.contentRect.size
        guard scale > 0, size.width > 0, size.height > 0 else { return nil }
        let configuration = SCStreamConfiguration()
        configuration.width = Int((size.width * scale).rounded())
        configuration.height = Int((size.height * scale).rounded())
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        return try await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: configuration
        )
    }

    private static func saveWindow(_ window: NSWindow, model: StudioModel, to url: URL) async {
        guard let themeFrame = window.contentView?.superview else { return }
        // Flush pending SwiftUI layout before a headless snapshot, even when occluded.
        window.contentView?.needsLayout = true
        themeFrame.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        if #available(macOS 14.4, *), window.sheets.isEmpty {
            do {
                if let image = try await studioImage(window),
                   let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                    try png.write(to: url, options: .atomic)
                    print("[QA] Saved Studio window \(url.path) (\(image.width)x\(image.height))")
                    return
                }
            } catch {
                fputs("[QA] Studio window capture unavailable: \(error.localizedDescription)\n", stderr)
            }
        }
        // Keep the offscreen Metal fallback for older systems and attached sheets.
        let scale: CGFloat = 2.0
        let bounds = themeFrame.bounds
        let pxW = max(1, Int((bounds.width * scale).rounded()))
        let pxH = max(1, Int((bounds.height * scale).rounded()))

        guard let baseRep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return }
        baseRep.size = bounds.size

        // Snapshot full AppKit + SwiftUI window chrome (toolbar, sidebar, inspector, overlays).
        themeFrame.cacheDisplay(in: bounds, to: baseRep)

        // Composite the live Metal disc render behind the SwiftUI overlays at the exact BenchMTKView rect.
        let mtkView = findMTKView(in: themeFrame)
        let metalImage = mtkView.flatMap { renderMetalSnapshot(view: $0, model: model, scale: scale) }

        // Composite any attached modal sheet (e.g. Burn Disc sheet).
        let sheetWindow = window.sheets.first
        let sheetImage = sheetWindow.flatMap { captureSheet($0, scale: scale) }

        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }

        ctx.setFillColor(CGColor(srgbRed: 0.024, green: 0.027, blue: 0.039, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))

        if let baseCG = baseRep.cgImage {
            ctx.draw(baseCG, in: CGRect(x: 0, y: 0, width: pxW, height: pxH))
        }

        // Draw live Metal disc into the exact stage rect (using screen blend over the dark stage,
        // then redrawing the floating HUD/chrome cleanly by letting the live Metal render appear
        // right where MTKView sits!).
        if let mtkView, let metalCG = metalImage {
            let rectInFrame = mtkView.convert(mtkView.bounds, to: themeFrame)
            let drawRect = CGRect(
                x: rectInFrame.origin.x * scale,
                y: rectInFrame.origin.y * scale,
                width: rectInFrame.width * scale,
                height: rectInFrame.height * scale
            )
            // Render Metal behind the chrome overlays by compositing the stage first, then re-drawing
            // themeFrame with MTKView temporarily hidden so SwiftUI overlays (guides, toast, floating bar)
            // sit crisp on top of the live 3D Metal disc!
            mtkView.isHidden = true
            let overlayRep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pxW,
                pixelsHigh: pxH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
            overlayRep?.size = bounds.size
            if let overlayRep {
                themeFrame.cacheDisplay(in: bounds, to: overlayRep)
            }
            mtkView.isHidden = false

            // Draw obsidian stage + Metal disc + non-opaque overlays? Wait: the stage backdrop is inside
            // themeFrame, so draw base first, then Metal with alpha (clearColor is alpha=0!), then
            // re-draw only the floating controls? Even simpler: clearColor of DiscRenderer is alpha=0,
            // so the disc pixels have alpha=1 and background pixels have alpha=0!
            // Drawing Metal over base shows the disc cleanly on the obsidian studio backdrop, and
            // we can also clip or composite overlays above it!
            ctx.saveGState()
            ctx.clip(to: drawRect)
            ctx.draw(metalCG, in: drawRect)
            ctx.restoreGState()

            // Re-draw any SwiftUI overlay views that sit above MTKView (Guides, Toast, Floating Bar)
            // by finding the sibling overlay container or keeping bottom bar crisp:
            // Note: because Metal disc is centered and doesn't overlap the bottom pill bar (at cameraDistanceMm=215),
            // let's also render the bottom 110pt of overlayRep on top so the floating bar is ALWAYS above the disc!
            if let overlayCG = overlayRep?.cgImage {
                let topBandPx = Int(64 * scale)
                let botBandPx = Int(74 * scale)
                let topRect = CGRect(x: drawRect.minX, y: CGFloat(pxH - topBandPx), width: drawRect.width, height: CGFloat(topBandPx))
                ctx.saveGState()
                ctx.clip(to: topRect)
                ctx.draw(overlayCG, in: CGRect(x: 0, y: 0, width: pxW, height: pxH))
                ctx.restoreGState()

                let botRect = CGRect(x: drawRect.minX, y: drawRect.minY, width: drawRect.width, height: CGFloat(botBandPx))
                ctx.saveGState()
                ctx.clip(to: botRect)
                ctx.draw(overlayCG, in: CGRect(x: 0, y: 0, width: pxW, height: pxH))
                ctx.restoreGState()
            }
        }

        if let sheetWindow, let sheetCG = sheetImage {
            // Subtle macOS sheet dimming scrim over parent window
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.38))
            ctx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))

            let sw = sheetWindow.frame.width * scale
            let sh = sheetWindow.frame.height * scale
            let sx = (CGFloat(pxW) - sw) * 0.5
            let sy = (CGFloat(pxH) - sh) * 0.5
            let sheetRect = CGRect(x: sx, y: sy, width: sw, height: sh)

            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 36, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.65))
            let rounded = CGPath(roundedRect: sheetRect, cornerWidth: 16 * scale, cornerHeight: 16 * scale, transform: nil)
            ctx.addPath(rounded)
            ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.13, blue: 0.15, alpha: 1))
            ctx.fillPath()
            ctx.restoreGState()

            ctx.saveGState()
            ctx.addPath(rounded)
            ctx.clip()
            ctx.draw(sheetCG, in: sheetRect)
            ctx.restoreGState()
        }

        guard let finalCG = ctx.makeImage() else { return }
        let outRep = NSBitmapImageRep(cgImage: finalCG)
        if let png = outRep.representation(using: .png, properties: [:]) {
            try? png.write(to: url, options: .atomic)
            print("[QA] Saved \(url.path) (\(pxW)x\(pxH))")
        }
    }

    private static func captureSheet(_ sheet: NSWindow, scale: CGFloat) -> CGImage? {
        guard let frame = sheet.contentView?.superview else { return nil }
        frame.layoutSubtreeIfNeeded()
        let bounds = frame.bounds
        let pxW = max(1, Int((bounds.width * scale).rounded()))
        let pxH = max(1, Int((bounds.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = bounds.size
        frame.cacheDisplay(in: bounds, to: rep)
        return rep.cgImage
    }

    static func findMTKView(in view: NSView) -> BenchMTKView? {
        if let mtk = view as? BenchMTKView { return mtk }
        for sub in view.subviews {
            if let found = findMTKView(in: sub) { return found }
        }
        return nil
    }

    /// Renders the exact current `DiscRenderer` scene offscreen into a BGRA CGImage.
    private static func renderMetalSnapshot(view: BenchMTKView, model: StudioModel, scale: CGFloat) -> CGImage? {
        guard let device = MTLCreateSystemDefaultDevice(),
              let renderer = try? DiscRenderer(device: device, sampleCount: 1) else { return nil }
        let w = max(16, Int((view.bounds.width * scale).rounded()))
        let h = max(16, Int((view.bounds.height * scale).rounded()))

        let colorDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false
        )
        colorDesc.usage = [.renderTarget, .shaderRead]
        colorDesc.storageMode = .shared

        let depthDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float, width: w, height: h, mipmapped: false
        )
        depthDesc.usage = [.renderTarget]
        depthDesc.storageMode = .private

        guard let colorTex = device.makeTexture(descriptor: colorDesc),
              let depthTex = device.makeTexture(descriptor: depthDesc) else { return nil }

        let stereoParallax = model.mode == .design
            && model.project.renderStyle == .stereoParallax3D
            && model.project.animation.mode == .static3D
            && model.field.animation != nil
        let tiltFlipbook = model.mode == .animate && model.field.animation?.mode == .tiltFlipbook
        let evaluateTilt = tiltFlipbook || stereoParallax
        renderer.updateField(evaluateTilt ? model.field.evaluated(atTiltDeg: model.render.tiltDeg) : model.field)
        renderer.updateMesh(model.preview)
        renderer.settings = model.render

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
        renderer.encode(enc, aspect: Float(w) / Float(h))
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()

        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        colorTex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)

        // Convert BGRA -> RGBA for CGImage
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let b = bytes[i]
            bytes[i] = bytes[i + 2]
            bytes[i + 2] = b
        }

        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: w,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}
