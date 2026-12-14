import AppKit
import HoloDiscCore
import MetalKit
import SwiftUI
import UniformTypeIdentifiers
import simd

/// `MTKView` turning mouse input into select / polar-drag, orbit, lamp and zoom.
final class BenchMTKView: MTKView {
    enum Gesture { case none, orbit, lamp, layer }

    // Recorded after submission so UI tests observe the live canvas, not just
    // the scene prepared by the CPU or a separate offscreen renderer.
    fileprivate(set) var submittedSceneVersion: Int?

    // A second Finder open can stop MetalKit's display link even though AppKit
    // is still updating the window. Static scenes need an explicit redraw.
    func refresh(animated: Bool) {
        if animated {
            if enableSetNeedsDisplay { enableSetNeedsDisplay = false }
            if isPaused { isPaused = false }
        } else {
            if !isPaused { isPaused = true }
            if !enableSetNeedsDisplay { enableSetNeedsDisplay = true }
            needsDisplay = true
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && isPaused { needsDisplay = true }
    }

    /// Returns true when the press lands on a layer (starts a polar drag).
    var onPress: ((SIMD2<Double>, Float) -> Bool)?
    var onLayerDrag: ((SIMD2<Double>, Float) -> Void)?
    var onLayerDragEnd: (() -> Void)?
    var onClickEmpty: (() -> Void)?
    var onOrbit: ((CGFloat, CGFloat) -> Void)?
    var onLamp: ((CGFloat, CGFloat) -> Void)?
    var onLampEnd: (() -> Void)?
    var onZoom: ((CGFloat) -> Void)?
    var onDelete: (() -> Void)?
    var onDropTargeted: ((Bool) -> Void)?
    var onDropFiles: (([URL]) -> Void)?
    private var gesture = Gesture.none
    private var lastDragPoint: NSPoint?
    private var moved = false
    private var cursorPushed = false

    private func popCursorIfNeeded() {
        if cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            if gesture == .layer {
                onLayerDragEnd?()
            }
            popCursorIfNeeded()
            gesture = .none
            lastDragPoint = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }
    private var dragSessionAccepted = false

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Native AppKit Drag-and-Drop (Zero SwiftUI Hover Overhead)

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let accepted = sender.draggingPasteboard.types?.contains(.fileURL) == true
        dragSessionAccepted = accepted
        if accepted { onDropTargeted?(true) }
        return accepted ? .copy : []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dragSessionAccepted ? .copy : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if dragSessionAccepted {
            dragSessionAccepted = false
            onDropTargeted?(false)
        }
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        if dragSessionAccepted {
            dragSessionAccepted = false
            onDropTargeted?(false)
        }
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dragSessionAccepted = false
        onDropTargeted?(false)
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
              !urls.isEmpty else { return false }
        onDropFiles?(urls)
        return true
    }

    private func normalized(_ event: NSEvent) -> SIMD2<Double> {
        let p = convert(event.locationInWindow, from: nil)
        return SIMD2(Double(p.x / max(bounds.width, 1)), Double(1 - p.y / max(bounds.height, 1)))
    }

    private var aspect: Float { Float(max(bounds.width, 1) / max(bounds.height, 1)) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        moved = false
        lastDragPoint = event.locationInWindow
        if event.modifierFlags.contains(.option) {
            gesture = .lamp
        } else if onPress?(normalized(event), aspect) == true {
            gesture = .layer
            if !cursorPushed {
                NSCursor.closedHand.push()
                cursorPushed = true
            }
        } else {
            gesture = .orbit
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard gesture != .none else { return }
        moved = true
        let current = event.locationInWindow
        let previous = lastDragPoint ?? current
        lastDragPoint = current
        // Absolute pointer sources can change the cursor position without reporting
        // relative motion. AppKit's window Y axis is the inverse of mouse deltaY.
        let absolute = event.deltaX == 0 && event.deltaY == 0
        let dx = absolute ? current.x - previous.x : event.deltaX
        let dy = absolute ? previous.y - current.y : event.deltaY
        switch gesture {
        case .lamp: onLamp?(dx, dy)
        case .layer: onLayerDrag?(normalized(event), aspect)
        case .orbit: onOrbit?(dx, dy)
        case .none: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch gesture {
        case .lamp: onLampEnd?()
        case .layer:
            popCursorIfNeeded()
            onLayerDragEnd?()
        case .orbit: if !moved { onClickEmpty?() }
        case .none: break
        }
        gesture = .none
        lastDragPoint = nil
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 { onDelete?() } else { super.keyDown(with: event) }
    }

    override func scrollWheel(with event: NSEvent) {
        onZoom?(event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.6 : 6))
    }

    override func magnify(with event: NSEvent) {
        onZoom?(event.magnification * 160)
    }
}

/// Isolated drag-target state so entering/leaving the drop zone never invalidates `DiscCanvas` or `MTKView`.
@MainActor
@Observable
final class CanvasDropState {
    var isTargeted = false
}

/// Metal optical bench: spectral BD-R disc + shaded 3-D overlay.
struct MetalDiscView: NSViewRepresentable {
    @Bindable var model: StudioModel
    var dropState: CanvasDropState
    // SwiftUI observes these values when the view is created. Reading them only
    // inside MTKViewDelegate.draw does not invalidate this NSViewRepresentable.
    struct Frame: Equatable {
        let document: UInt64
        let version: Int
        let render: DiscRenderSettings
        let mode: StudioMode
        let eye: StereoEyePreview
        let spinRate: Double
        let rockRate: Double
        var animated: Bool { spinRate != 0 || rockRate != 0 }

        @MainActor init(_ model: StudioModel, reduceMotion: Bool) {
            document = model.previewDocument
            version = model.sceneVersion
            render = model.render
            mode = model.mode
            eye = model.stereoEyePreview
            // The turntable preset respects Reduce Motion. Explicit playback
            // uses the same slower speed as the Windows and Linux apps.
            spinRate = model.spinning ? (reduceMotion ? 8 : 18) : 0
            rockRate = (model.rocking && model.mode == .animate) ? (reduceMotion ? 0.25 : 0.9) : 0
        }
    }
    let frame: Frame

    func makeCoordinator() -> Coordinator { Coordinator(model: model, dropState: dropState) }

    func makeNSView(context: Context) -> BenchMTKView {
        let view = BenchMTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        view.sampleCount = 4
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.layer?.isOpaque = false
        view.preferredFramesPerSecond = 60
        view.registerForDraggedTypes([.fileURL])
        view.setAccessibilityLabel("120 mm hologram disc canvas")
        view.setAccessibilityHelp("Click a layer to select it, drag to move it around the disc, drag empty space to orbit.")
        let coordinator = context.coordinator
        if let device = view.device {
            do {
                coordinator.renderer = try DiscRenderer(device: device, sampleCount: 4)
            } catch {
                model.fail(error)
            }
        }
        view.delegate = coordinator
        view.onPress = { v, aspect in
            guard let model = coordinator.currentModel else { return false }
            if model.spinning { model.spinning = false }
            return model.beginDiscPress(view: v, aspect: aspect)
        }
        view.onLayerDrag = { v, aspect in coordinator.currentModel?.dragDisc(view: v, aspect: aspect) }
        view.onLayerDragEnd = { coordinator.currentModel?.endDiscDrag() }
        view.onClickEmpty = { coordinator.currentModel?.clickEmptyDisc() }
        view.onDelete = {
            guard let model = coordinator.currentModel, model.mode == .design else { return }
            model.deleteSelection()
        }
        view.onDropTargeted = { targeted in
            if coordinator.dropState.isTargeted != targeted {
                coordinator.dropState.isTargeted = targeted
            }
        }
        view.onDropFiles = { urls in
            coordinator.currentModel?.importFiles(urls)
        }
        view.onOrbit = { dx, dy in
            coordinator.currentModel?.orbitCamera(dx: Double(dx), dy: Double(dy))
        }
        view.onLamp = { dx, dy in
            guard let model = coordinator.currentModel else { return }
            model.render.lightAzimuthDeg = (model.render.lightAzimuthDeg - Double(dx) * 0.5 + 360)
                .truncatingRemainder(dividingBy: 360)
            model.render.lightElevationDeg = min(85, max(5, model.render.lightElevationDeg - Double(dy) * 0.3))
        }
        view.onLampEnd = { coordinator.currentModel?.commitLamp() }
        view.onZoom = { delta in
            guard let model = coordinator.currentModel else { return }
            model.render.cameraDistanceMm = min(520, max(80, model.render.cameraDistanceMm - Double(delta)))
        }
        return view
    }

    func updateNSView(_ view: BenchMTKView, context: Context) {
        context.coordinator.model = model
        context.coordinator.dropState = dropState
        context.coordinator.apply(frame, to: view)
    }

    static func dismantleNSView(_ view: BenchMTKView, coordinator: Coordinator) {
        view.isPaused = true
        view.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, MTKViewDelegate {
        var model: StudioModel
        var dropState: CanvasDropState
        var renderer: DiscRenderer?
        private var uploadedMeshVersion = -1
        private var uploadedFieldVersion = -1
        private var uploadedTilt = Double.nan
        private var uploadedFrame = -1
        private let document: UInt64
        // AppKit can detach the old view and deliver mouse-up after another
        // document is already using the shared Studio model.
        var currentModel: StudioModel? { model.previewDocument == document ? model : nil }
        private var lastTime: CFTimeInterval?
        private var rockPhase = 0.0
        private var spinRate = 0.0
        private var rockRate = 0.0
        private var lastPublishedTiltDeg = Double.nan

        init(model: StudioModel, dropState: CanvasDropState) {
            self.model = model
            self.dropState = dropState
            self.document = model.previewDocument
            super.init()
        }

        func apply(_ frame: Frame, to view: BenchMTKView) {
            spinRate = frame.spinRate
            rockRate = frame.rockRate
            if view.isPaused || !frame.animated { lastTime = nil }
            view.refresh(animated: frame.animated)
        }

        nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        nonisolated func draw(in view: MTKView) {
            MainActor.assumeIsolated { render(view) }
        }

        private func render(_ view: MTKView) {
            guard let model = currentModel else { return }
            guard let renderer, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
                  let buffer = renderer.queue.makeCommandBuffer(),
                  let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
            let now = CACurrentMediaTime()
            let dt = lastTime.map { now - $0 } ?? 0
            lastTime = view.isPaused ? nil : now
            if model.spinning {
                model.playbackOffsetDeg = (model.playbackOffsetDeg + dt * spinRate).truncatingRemainder(dividingBy: 360)
            }
            if model.rocking && model.mode == .animate {
                rockPhase += dt * rockRate
                let nextTilt = 25 * sin(rockPhase)
                if lastPublishedTiltDeg.isNaN || abs(nextTilt - lastPublishedTiltDeg) >= 0.5 {
                    lastPublishedTiltDeg = nextTilt
                    model.render.tiltDeg = nextTilt
                }
            } else {
                lastPublishedTiltDeg = .nan
            }
            let tiltFlipbook = model.mode == .animate && model.field.animation?.mode == .tiltFlipbook
            let stereoParallax = model.mode == .design
                && model.project.renderStyle == .stereoParallax3D
                && model.project.animation.mode == .static3D
                && model.field.animation != nil
            let evaluateTilt = tiltFlipbook || stereoParallax
            let effectiveTilt: Double = {
                if tiltFlipbook { return model.render.tiltDeg }
                let angles = model.stereoEyeAngles
                switch model.stereoEyePreview {
                case .left:
                    return angles.left
                case .right:
                    return angles.right
                case .center:
                    // Combine explicit tilt with horizontal camera orbit around default yaw (-90°).
                    let yawDelta = wrapCentered(model.render.cameraYawDeg + 90.0, 360.0)
                    let combined = angles.center + model.render.tiltDeg + yawDelta * 0.5
                    return min(TiltResponseModel.tiltRangeDeg.upperBound,
                               max(TiltResponseModel.tiltRangeDeg.lowerBound, combined))
                }
            }()
            // Field (texture) and overlay mesh upload independently: dragging a
            // layer re-uploads only the mesh; field refinements only the texture.
            let fieldChanged = uploadedFieldVersion != model.fieldVersion
            if fieldChanged || (evaluateTilt && abs(effectiveTilt - uploadedTilt) > 0.35)
                || (!evaluateTilt && !uploadedTilt.isNaN) {
                renderer.updateField(evaluateTilt ? model.field.evaluated(atTiltDeg: effectiveTilt) : model.field)
                uploadedTilt = evaluateTilt ? effectiveTilt : .nan
            }
            let frame = tiltFlipbook && !model.framePreviews.isEmpty ? min(model.currentFrameIndex, model.framePreviews.count - 1) : -1
            if uploadedMeshVersion != model.meshVersion || frame != uploadedFrame || (frame >= 0 && fieldChanged) {
                if frame >= 0 {
                    renderer.updateMesh(model.framePreviews[frame])
                } else {
                    renderer.updateLayerMeshes(model.placedPreviewLayers)
                }
                uploadedFrame = frame
            }
            uploadedMeshVersion = model.meshVersion
            uploadedFieldVersion = model.fieldVersion
            var settings = model.displayedRender
            settings.time = now
            renderer.settings = settings
            let size = view.drawableSize
            renderer.encode(encoder, aspect: Float(max(size.width, 1) / max(size.height, 1)))
            encoder.endEncoding()
            buffer.present(drawable)
            buffer.commit()
            (view as? BenchMTKView)?.submittedSceneVersion = uploadedMeshVersion &+ uploadedFieldVersion
        }
    }
}

// MARK: - Full-Bleed Optical Stage

/// Edge-to-edge Metal optical stage: deep obsidian studio lighting behind the live BD-R disc,
/// transient top-left activity toast only during work, and a clean floating Liquid Glass studio bar.
struct DiscCanvas: View {
    @Bindable var model: StudioModel
    @State private var dropState = CanvasDropState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            // Full-bleed stage extending cleanly beneath the unified translucent macOS toolbar.
            ZStack {
                Theme.studioBackdrop
                GeometryReader { geo in
                    // The disc spans about 78% of the default viewport height.
                    // Keep the Metal surface, guides and pointer mapping together.
                    let size = CGSize(width: geo.size.width,
                                      height: min(geo.size.height, geo.size.width * 1.2))
                    ZStack {
                        if model.isTileWallActive && model.wallViewMode == .wall {
                            TileWallPreviewView(model: model)
                        } else {
                            // A reused Metal layer can keep the previous drawable
                            // after a second Finder open. Rebuild only on document
                            // changes, never for edits or Save As.
                            let frame = MetalDiscView.Frame(model, reduceMotion: reduceMotion)
                            MetalDiscView(model: model, dropState: dropState, frame: frame)
                                .id(frame.document)
                            ReferenceGuideOverlay(model: model, size: size)
                                .allowsHitTesting(false)
                            if model.mode == .design {
                                GuidesOverlay(model: model, size: size)
                                    .allowsHitTesting(false)
                            }
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                }
            }
            .clipped()
            .ignoresSafeArea(.container, edges: .top)

            // Safe-area chrome: transient toast top-left, floating studio bar bottom-center.
            VStack {
                HStack(alignment: .top) {
                    transientToast
                    Spacer()
                    if let g = model.project.tileGrid?.normalized, g.isActive {
                        HStack(spacing: 4) {
                            Button("Wall \(g.cols)×\(g.rows)") {
                                model.wallViewMode = .wall
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(model.wallViewMode == .wall ? Theme.accent : Color.white.opacity(0.14))
                            .controlSize(.small)

                            Button("Tile \(TileWall.label(col: g.activeCol, row: g.activeRow))") {
                                model.wallViewMode = .tile
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(model.wallViewMode == .tile ? Theme.accent : Color.white.opacity(0.14))
                            .controlSize(.small)
                        }
                        .padding(4)
                        .glassCapsule()
                    }
                }
                Spacer()
                bottomStudioBar
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            CanvasDropOverlay(model: model, state: dropState)
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced { model.spinning = false }
        }
    }

    @ViewBuilder
    private var transientToast: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.exportProgress != nil || model.status != nil {
                HStack(spacing: 8) {
                    if let status = model.status {
                        Text(status)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    if let p = model.exportProgress {
                        ProgressView(value: p)
                            .frame(width: 86)
                            .controlSize(.small)
                            .tint(Theme.accent)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .glassCapsule()
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }

            if let failure = model.saveFailure {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.warn)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .glass(12)
            }
        }
        .frame(maxWidth: 460, alignment: .leading)
        .allowsHitTesting(false)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: model.status)
    }

    @ViewBuilder
    private var bottomStudioBar: some View {
        switch model.mode {
        case .design:
            DesignStageBar(model: model)
        case .animate:
            AnimateStageBar(model: model)
        case .mixtape:
            MixtapeStageBar(model: model)
        }
    }
}

// MARK: - Bottom Floating Studio Bar (Design Mode)

/// Minimal native Liquid Glass floating bar: Spin, quick view toggles
/// (Guides, Snap, 3D Mesh, Studio Light), Camera Axis Lock, and Camera Reset.
struct DesignStageBar: View {
    @Bindable var model: StudioModel
    @State private var showLightPopover = false

    var body: some View {
        let spinHelp = model.spinning ? "Pause Spin" : "Spin"
        let guidesHelp = "Guides"
        let snapHelp = "Snap"
        let meshHelp = "3D Mesh"
        let lightHelp = "Light"
        let viewingHelp = "View"
        let resetHelp = "Reset View"

        HStack(spacing: 6) {
            StageIconButton(
                symbol: model.spinning ? "pause.fill" : "play.fill",
                active: model.spinning,
                prominentActive: true,
                label: model.spinning ? "Pause Spin" : "Spin Disc",
                help: spinHelp
            ) {
                model.spinning.toggle()
            }

            stageDivider

            StageIconButton(
                symbol: "circle.grid.cross",
                active: model.showGuides,
                label: "Show Guides",
                help: guidesHelp
            ) {
                model.showGuides.toggle()
            }

            StageIconButton(
                symbol: "dot.squareshape.split.2x2",
                active: model.snapEnabled,
                label: "Snap to Grid",
                help: snapHelp
            ) {
                model.snapEnabled.toggle()
                if !model.snapEnabled { model.activeSnap = nil }
            }

            StageIconButton(
                symbol: "cube.transparent",
                active: model.render.showOverlay,
                label: "3D Guide Mesh",
                help: meshHelp
            ) {
                model.render.showOverlay.toggle()
            }

            StageIconButton(
                symbol: "sun.max",
                active: showLightPopover,
                label: "Studio Light",
                help: lightHelp,
                tooltipSuppressed: showLightPopover
            ) {
                showLightPopover.toggle()
            }
            .popover(isPresented: $showLightPopover, arrowEdge: .top) {
                StudioLightPopover(model: model)
            }

            Menu {
                ForEach(ViewingConfigurationPreset.allCases) { preset in
                    Button {
                        model.applyViewingPreset(preset)
                    } label: {
                        if model.viewingPreset == preset {
                            Label(preset.label, systemImage: "checkmark")
                        } else {
                            Label(preset.label, systemImage: preset.symbol)
                        }
                    }
                }
                Divider()
                Toggle("Show Bowtie Sweet-Spot Guide", isOn: $model.showBowtieGuide)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: model.viewingPreset.symbol)
                        .font(.system(size: 11.5, weight: .medium))
                    Text(model.viewingPreset.shortLabel)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(model.viewingPreset == .benchDefault ? Color.primary.opacity(0.84) : Theme.accent)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(
                    model.viewingPreset == .benchDefault ? Color.clear : Theme.accent.opacity(0.16),
                    in: Capsule()
                )
                .contentShape(Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .stageTooltip(viewingHelp)
            .accessibilityLabel(viewingHelp)

            stageDivider

            CameraAxisLockButton(model: model)

            StageIconButton(
                symbol: "arrow.counterclockwise",
                active: false,
                label: "Reset Camera",
                help: resetHelp
            ) {
                model.resetView()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .glassCapsule()
        .shadow(color: .black.opacity(0.22), radius: 16, y: 8)
        .stageTooltipHost(suppressed: showLightPopover)
    }

    private var stageDivider: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(width: 1, height: 18)
            .padding(.horizontal, 2)
            .accessibilityHidden(true)
    }
}

private struct StudioLightPopover: View {
    @Bindable var model: StudioModel

    var body: some View {
        let elevation = Binding<Double>(
            get: { model.project.lightElevationDeg },
            set: {
                model.project.lightElevationDeg = $0
                model.render.lightElevationDeg = $0
            }
        )
        let azimuth = Binding<Double>(
            get: { model.project.lightAzimuthDeg },
            set: {
                model.project.lightAzimuthDeg = $0
                model.render.lightAzimuthDeg = $0
            }
        )
        VStack(alignment: .leading, spacing: 12) {
            Text("Studio Lamp")
                .font(Theme.sectionHeader)
            InstrumentSlider(label: "Elevation", value: elevation, range: 5...85, defaultValue: 35) {
                String(format: "%.0f°", $0)
            }
            InstrumentSlider(label: "Azimuth", value: azimuth, range: 0...360, defaultValue: 225) {
                String(format: "%.0f°", $0)
            }
            Text("Tip: Hold Option and drag on the disc to move the light directly.")
                .font(Theme.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 240)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Preference payload carrying the hovered control's bounds anchor so its tooltip renders
/// outside Liquid Glass clipping while staying centered directly above that exact control.
private struct HoveredStageTooltip: Equatable {
    let text: String
    let anchor: Anchor<CGRect>
}

private struct HoveredStageTooltipKey: PreferenceKey {
    static let defaultValue: HoveredStageTooltip? = nil
    static func reduce(value: inout HoveredStageTooltip?, nextValue: () -> HoveredStageTooltip?) {
        if let next = nextValue() { value = next }
    }
}

private struct StageTooltipTrigger: ViewModifier {
    let text: String
    var suppressed: Bool = false
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .onHover { hovered = $0 }
            .onDisappear { hovered = false }
            .anchorPreference(key: HoveredStageTooltipKey.self, value: .bounds) { anchor in
                (hovered && !suppressed) ? HoveredStageTooltip(text: text, anchor: anchor) : nil
            }
    }
}

private extension View {
    func stageTooltip(_ text: String, suppressed: Bool = false) -> some View {
        modifier(StageTooltipTrigger(text: text, suppressed: suppressed))
    }

    func stageTooltipHost(suppressed: Bool = false) -> some View {
        overlayPreferenceValue(HoveredStageTooltipKey.self) { tip in
            GeometryReader { proxy in
                if let tip, !suppressed {
                    let rect = proxy[tip.anchor]
                    Text(tip.text)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.95))
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(hex: 0x11151E).opacity(0.94), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75))
                        .shadow(color: .black.opacity(0.55), radius: 10, y: 4)
                        .position(x: rect.midX, y: -20)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .transaction { $0.animation = nil }
            .allowsHitTesting(false)
        }
    }
}

private struct CameraAxisLockButton: View {
    @Bindable var model: StudioModel
    @State private var hovered = false

    private var isLocked: Bool { model.cameraAxisLock != .free }

    var body: some View {
        Menu {
            ForEach(CameraAxisLock.allCases) { option in
                Button {
                    model.cameraAxisLock = option
                } label: {
                    if model.cameraAxisLock == option {
                        Label(option.label, systemImage: "checkmark")
                    } else {
                        Label(option.label, systemImage: option.symbol)
                    }
                }
            }
        } label: {
            Image(systemName: model.cameraAxisLock.symbol)
                .font(.system(size: 12.5, weight: isLocked ? .semibold : .medium))
                .foregroundStyle(isLocked ? Theme.accent : (hovered ? Color.primary : Color.primary.opacity(0.76)))
                .frame(width: 28, height: 28)
                .background(
                    isLocked
                        ? Theme.accent.opacity(0.18)
                        : (hovered ? Theme.surfaceHover : Color.clear),
                    in: Circle()
                )
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovered = $0 }
        .stageTooltip(model.cameraAxisLock.tooltip)
        .accessibilityLabel(model.cameraAxisLock.tooltip)
    }
}

private struct StageIconButton: View {
    let symbol: String
    let active: Bool
    var prominentActive = false
    let label: String
    let help: String
    var tooltipSuppressed = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .frame(width: 28, height: 28)
                .foregroundStyle(foreground)
                .background(background, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(TactilePressButtonStyle())
        .onHover { hovered = $0 }
        .onDisappear { hovered = false }
        .stageTooltip(help, suppressed: tooltipSuppressed)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var foreground: Color {
        if active && prominentActive { return Color.white }
        if active { return Theme.accent }
        return hovered ? Color.primary : Color.primary.opacity(0.72)
    }

    private var background: Color {
        if active && prominentActive { return Theme.accent }
        if active { return Theme.accent.opacity(0.18) }
        return hovered ? Theme.surfaceHover : .clear
    }
}

// MARK: - Bottom Floating Studio Bar (Animate Mode)

struct AnimateStageBar: View {
    @Bindable var model: StudioModel

    var body: some View {
        ViewThatFits(in: .horizontal) {
            controls(compact: false).fixedSize(horizontal: true, vertical: false)
            controls(compact: true)
        }
    }

    private func controls(compact: Bool) -> some View {
        let rockHelp = model.rocking ? "Pause Rock" : "Auto-Rock"
        let tiltHelp = "Tilt Angle"
        let lightHelp = "Viewing Light"
        let resetHelp = "Reset View"

        return HStack(spacing: compact ? 6 : 12) {
            StageIconButton(
                symbol: model.rocking ? "pause.fill" : "play.fill",
                active: model.rocking,
                prominentActive: true,
                label: model.rocking ? "Pause Auto-Rock" : "Play Auto-Rock",
                help: rockHelp
            ) {
                model.rocking.toggle()
            }

            VStack(alignment: .leading, spacing: 2) {
                Slider(value: $model.render.tiltDeg, in: TiltResponseModel.tiltRangeDeg) { Text("Tilt") }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: compact ? 165 : 230)
                    .disabled(model.rocking)
                    .accessibilityLabel("Disc tilt")
                    .accessibilityValue(String(format: "%.0f degrees", model.render.tiltDeg))
                HStack {
                    Text("−25°")
                    Spacer()
                    Text(frameLabel).foregroundStyle(.primary)
                    Spacer()
                    Text("+25°")
                }
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(maxWidth: compact ? 165 : 230)
            }
            .frame(width: compact ? nil : 230)
            .stageTooltip(tiltHelp)
            .accessibilityLabel(tiltHelp)

            Text(String(format: "%+.0f°", model.render.tiltDeg))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .frame(width: 38, alignment: .trailing)

            Rectangle()
                .fill(Theme.hairline)
                .frame(width: 1, height: 22)

            Group {
                if compact {
                    lightPicker.pickerStyle(.menu).frame(width: 85)
                } else {
                    lightPicker.pickerStyle(.segmented).frame(width: 220)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .stageTooltip(lightHelp)
            .accessibilityLabel(lightHelp)

            CameraAxisLockButton(model: model)

            StageIconButton(
                symbol: "arrow.counterclockwise",
                active: false,
                label: "Reset Camera",
                help: resetHelp
            ) {
                model.resetView()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glass(18)
        .shadow(color: .black.opacity(0.45), radius: 20, y: 10)
        .stageTooltipHost()
    }

    private var lightPicker: some View {
        Picker("Light", selection: $model.discAnimation.illuminant) {
            ForEach(Illuminant.allCases) { Text($0.shortLabel).tag($0) }
        }
    }

    private var frameLabel: String {
        switch model.project.animation.mode {
        case .static3D: return "Motion Off"
        case .tiltFlipbook: return "Frame \(model.currentFrameIndex + 1) of \(model.project.animation.resolvedFrameCount)"
        case .turntable: return model.project.animation.mode.label
        }
    }
}

// MARK: - Bottom Floating Studio Bar (Mixtape Mode)

struct MixtapeStageBar: View {
    @Bindable var model: StudioModel
    @State private var addMediaHovered = false

    var body: some View {
        let spinHelp = model.spinning ? "Pause Spin" : "Spin"
        let addHelp = "Add Files"
        let resetHelp = "Reset View"
        let count = model.project.mediaFiles.count

        HStack(spacing: 8) {
            StageIconButton(
                symbol: model.spinning ? "pause.fill" : "play.fill",
                active: model.spinning,
                prominentActive: true,
                label: model.spinning ? "Pause Spin" : "Spin Disc",
                help: spinHelp
            ) {
                model.spinning.toggle()
            }

            Rectangle()
                .fill(Theme.hairline)
                .frame(width: 1, height: 22)

            Button { model.chooseMedia(for: nil) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    Text(count == 0
                         ? "Add Disc Files…"
                         : "\(count) file\(count == 1 ? "" : "s") · \(formatBytes(model.project.mediaBytes))")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(
                    addMediaHovered ? Theme.surfaceHover : Theme.surfaceElevated,
                    in: Capsule()
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { addMediaHovered = $0 }
            .stageTooltip(addHelp)
            .accessibilityLabel(addHelp)

            Rectangle()
                .fill(Theme.hairline)
                .frame(width: 1, height: 22)

            CameraAxisLockButton(model: model)

            StageIconButton(
                symbol: "arrow.counterclockwise",
                active: false,
                label: "Reset Camera",
                help: resetHelp
            ) {
                model.resetView()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .glass(18)
        .shadow(color: .black.opacity(0.45), radius: 20, y: 10)
        .stageTooltipHost()
    }
}

struct CanvasDropOverlay: View {
    let model: StudioModel
    let state: CanvasDropState

    var body: some View {
        if state.isTargeted {
            let message = model.mode == .mixtape
                ? "Drop files anywhere to add to your hybrid disc"
                : "Drop projects, 3D models, Gaussian splats, images, GIFs, or disc media"
            ZStack {
                Theme.accent.opacity(0.07)
                    .ignoresSafeArea(.container, edges: .top)
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .padding(16)
                Label(message, systemImage: "square.and.arrow.down")
                    .font(Theme.labelMedium)
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Color(hex: 0x0D1118).opacity(0.92), in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.65), lineWidth: 1))
            }
            .allowsHitTesting(false)
        }
    }
}

// MARK: - Reference Photo Guide Overlay

/// Non-burning translucent reference photo projected to match the 120 mm disc's live zoom,
/// center, and tilt so designers can trace artwork directly onto the hologram disc.
private struct ReferenceGuideOverlay: View {
    @Bindable var model: StudioModel
    let size: CGSize

    var body: some View {
        if model.showReferenceGuide,
           let image = model.referenceGuideImage,
           model.referenceGuideOpacity > 0.005,
           size.width > 10, size.height > 10 {
            let aspect = Float(max(size.width, 1) / max(size.height, 1))
            let render = model.displayedRender
            if let centerNorm = render.viewPoint(disc: .zero, height: 0.1, aspect: aspect),
               let rightNorm = render.viewPoint(disc: SIMD2(BD.outerRadiusMm, 0), height: 0.1, aspect: aspect),
               let leftNorm = render.viewPoint(disc: SIMD2(-BD.outerRadiusMm, 0), height: 0.1, aspect: aspect),
               let topNorm = render.viewPoint(disc: SIMD2(0, BD.outerRadiusMm), height: 0.1, aspect: aspect),
               let botNorm = render.viewPoint(disc: SIMD2(0, -BD.outerRadiusMm), height: 0.1, aspect: aspect) {
                let cx = centerNorm.x * size.width
                let cy = centerNorm.y * size.height
                let wPt = hypot((rightNorm.x - leftNorm.x) * size.width, (rightNorm.y - leftNorm.y) * size.height)
                let hPt = hypot((topNorm.x - botNorm.x) * size.width, (topNorm.y - botNorm.y) * size.height)
                let diameter = max(wPt, hPt)
                let yScale = diameter > 1 ? max(0.08, min(1.0, min(wPt, hPt) / diameter)) : 1.0
                let axisAngle = atan2((rightNorm.y - leftNorm.y) * size.height, (rightNorm.x - leftNorm.x) * size.width)

                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: diameter, height: diameter)
                    .rotationEffect(.degrees(model.referenceGuideRotationDeg))
                    .clipShape(
                        DiscAnnulusMaskShape(innerRatio: CGFloat(7.5 / BD.outerRadiusMm)),
                        style: FillStyle(eoFill: true)
                    )
                    .rotationEffect(.radians(axisAngle))
                    .scaleEffect(x: 1.0, y: yScale)
                    .opacity(model.referenceGuideOpacity)
                    .position(x: cx, y: cy)
            }
        }
    }
}

private struct DiscAnnulusMaskShape: Shape {
    let innerRatio: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addEllipse(in: rect)
        let holeW = rect.width * innerRatio
        let holeH = rect.height * innerRatio
        let holeRect = CGRect(
            x: rect.midX - holeW / 2,
            y: rect.midY - holeH / 2,
            width: holeW,
            height: holeH
        )
        path.addEllipse(in: holeRect)
        return path
    }
}

// MARK: - Guides Overlay

/// Snap rings, clock axes and the selected layer outline projected onto the disc.
struct GuidesOverlay: View {
    @Bindable var model: StudioModel
    let size: CGSize
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let ringColor = colorScheme == .light ? Color.black.opacity(0.14) : Color.white.opacity(0.09)
        let axisColor = colorScheme == .light ? Color.black.opacity(0.11) : Color.white.opacity(0.07)
        // Read the pose in the body so SwiftUI invalidates the overlay when
        // Metal advances. The selection must follow the object during spin.
        let render = model.displayedRender
        Canvas { ctx, size in
            let aspect = Float(max(size.width, 1) / max(size.height, 1))
            let transform = render.viewProjection(aspect: aspect) * render.discModel
            func point(_ p: SIMD2<Double>, height: Double = 0) -> CGPoint? {
                DiscRenderSettings.viewPoint(disc: p, height: height, transform: transform)
                    .map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
            }
            func polyline(_ pts: [SIMD2<Double>], closed: Bool, height: Double = 0) -> Path {
                var path = Path()
                var started = false
                for p in pts {
                    guard let q = point(p, height: height) else { started = false; continue }
                    if started { path.addLine(to: q) } else { path.move(to: q); started = true }
                }
                if closed { path.closeSubpath() }
                return path
            }
            func circle(center: SIMD2<Double>, radius: Double, segments: Int = 96, height: Double = 0) -> Path {
                polyline((0..<segments).map { k in
                    let a = Double(k) / Double(segments) * 2 * .pi
                    return center + SIMD2(cos(a), sin(a)) * radius
                }, closed: true, height: height)
            }
            let snap = model.snapEnabled ? model.activeSnap : nil
            if model.showBowtieGuide && model.mode == .design {
                let halfWedge = max(20.0, model.viewingPreset.darkWedgeHalfAngleDeg > 0 ? model.viewingPreset.darkWedgeHalfAngleDeg : 30.0)
                // Dark optical dead-zone wedges at 3:00 (0°) and 9:00 (180°) under right-side lamp illumination.
                for centerDeg in [0.0, 180.0] {
                    let steps = 28
                    var pts: [SIMD2<Double>] = []
                    for k in 0...steps {
                        let a = (centerDeg - halfWedge + Double(k) / Double(steps) * (halfWedge * 2)) * .pi / 180
                        pts.append(SIMD2(cos(a), sin(a)) * BD.outerRadiusMm)
                    }
                    for k in (0...steps).reversed() {
                        let a = (centerDeg - halfWedge + Double(k) / Double(steps) * (halfWedge * 2)) * .pi / 180
                        pts.append(SIMD2(cos(a), sin(a)) * BD.innerRadiusMm)
                    }
                    let wedge = polyline(pts, closed: true)
                    ctx.fill(wedge, with: .color(Color.black.opacity(0.32)))
                    ctx.stroke(wedge, with: .color(Theme.warn.opacity(0.38)), style: StrokeStyle(lineWidth: 0.9, dash: [4, 4]))
                }
                // Luminous hero bowtie sweet-spot arcs at 12:00 (90°) and 6:00 (270°).
                let sweetHalf = 90.0 - halfWedge
                for heroDeg in [90.0, 270.0] {
                    let steps = 32
                    let arcPts = (0...steps).map { k -> SIMD2<Double> in
                        let a = (heroDeg - sweetHalf + Double(k) / Double(steps) * (sweetHalf * 2)) * .pi / 180
                        return SIMD2(cos(a), sin(a)) * (BD.outerRadiusMm + 0.6)
                    }
                    ctx.stroke(polyline(arcPts, closed: false), with: .color(Theme.accent.opacity(0.68)),
                               style: StrokeStyle(lineWidth: 1.6))
                }
            }
            if model.showGuides && model.mode == .design {
                for ring in PolarSnap.rings {
                    let hit = snap?.ring == ring
                    ctx.stroke(circle(center: .zero, radius: ring),
                               with: .color(hit ? Theme.accent : ringColor),
                               style: StrokeStyle(lineWidth: hit ? 1.5 : 0.75, dash: hit ? [] : [3, 5]))
                }
                for axis in PolarSnap.axes {
                    let a = axis * .pi / 180
                    let hit = snap?.axis == axis
                    ctx.stroke(polyline([SIMD2(cos(a), sin(a)) * 20, SIMD2(cos(a), sin(a)) * 59], closed: false),
                               with: .color(hit ? Theme.accent : axisColor),
                               style: StrokeStyle(lineWidth: hit ? 1.5 : 0.75))
                }
            }
            let selected = model.selectedLayers
            guard model.mode == .design, !selected.isEmpty else { return }
            if model.showGuides, selected.count == 1, let only = selected.first {
                let isCover = only.fillMode == .cover && only.kind != .curvedText3D
                if !isCover {
                    for axis in only.symmetryAxisAnglesDeg {
                        let d = SIMD2(cos(axis * .pi / 180), sin(axis * .pi / 180))
                        ctx.stroke(polyline([d * -59, d * 59], closed: false),
                                   with: .color(Theme.accent.opacity(0.35)),
                                   style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    }
                }
            }
            for layer in selected {
                let lift = render.showOverlay ? layer.zOffsetMm + render.overlayLiftMm + 0.7 : 0
                let isPrimary = layer.id == model.selection
                let highlight = Theme.accent.opacity(isPrimary || selected.count == 1 ? 0.88 : 0.72)
                let isCover = layer.fillMode == .cover && layer.kind != .curvedText3D
                if isCover {
                    ctx.stroke(circle(center: .zero, radius: BD.innerRadiusMm, segments: 96, height: lift),
                               with: .color(highlight), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                    ctx.stroke(circle(center: .zero, radius: BD.outerRadiusMm, segments: 96, height: lift),
                               with: .color(highlight), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                    let panCenter = SIMD2<Double>(layer.coverOffsetXMm, layer.coverOffsetYMm)
                    if let cp = point(panCenter, height: lift) {
                        if abs(layer.coverOffsetXMm) > 0.05 || abs(layer.coverOffsetYMm) > 0.05,
                           let origin = point(.zero, height: lift) {
                            var tether = Path()
                            tether.move(to: origin)
                            tether.addLine(to: cp)
                            ctx.stroke(tether, with: .color(highlight.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        }
                        ctx.fill(Path(ellipseIn: CGRect(x: cp.x - 3.5, y: cp.y - 3.5, width: 7, height: 7)),
                                 with: .color(highlight))
                        ctx.stroke(Path(ellipseIn: CGRect(x: cp.x - 6, y: cp.y - 6, width: 12, height: 12)),
                                   with: .color(highlight.opacity(0.5)), lineWidth: 1)
                    }
                    continue
                }
                for inst in layer.symmetryInstances {
                    let a = inst.angleDeg * .pi / 180
                    switch layer.content {
                    case .curvedText3D(let spec):
                        let span = spec.arcSpanDeg ?? CurvedText3D.autoArcSpanDeg(spec, radiusMm: layer.radiusMm)
                        let halfR = max(spec.fontSizeMm * 0.55, 2.2)
                        let lo = layer.radiusMm - halfR
                        let hi = layer.radiusMm + halfR
                        let steps = 48
                        var pts: [SIMD2<Double>] = []
                        for k in 0...steps {
                            let t = a + (Double(k) / Double(steps) - 0.5) * span * .pi / 180
                            pts.append(SIMD2(cos(t), sin(t)) * hi)
                        }
                        for k in (0...steps).reversed() {
                            let t = a + (Double(k) / Double(steps) - 0.5) * span * .pi / 180
                            pts.append(SIMD2(cos(t), sin(t)) * lo)
                        }
                        ctx.stroke(polyline(pts, closed: true, height: lift), with: .color(highlight),
                                   style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                    case .model3D, .design2D:
                        let c = SIMD2(cos(a), sin(a)) * layer.radiusMm
                        ctx.stroke(circle(center: c, radius: max(3, layer.scale * 1.1), segments: 48, height: lift),
                                   with: .color(highlight), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                        if let q = point(c, height: lift) {
                            ctx.fill(Path(ellipseIn: CGRect(x: q.x - 2.5, y: q.y - 2.5, width: 5, height: 5)), with: .color(highlight))
                        }
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}
