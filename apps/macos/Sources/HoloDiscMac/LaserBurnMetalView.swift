import AppKit
import HoloDiscCore
import MetalKit
import SwiftUI

// MARK: - Real-Time Metal Laser-Scan Burn Visualizer

/// Dedicated 60 FPS Metal optical renderer that visualizes the hologram being written in real
/// time on Blu-ray, DVD or CD media.
struct LaserBurnMetalView: NSViewRepresentable {
    var field: HologramField
    var fieldVersion: Int
    var progress: BurnProgress?
    var radialMap: DiscRadialMap
    var isPreparing: Bool
    var isVirtual: Bool
    var format: DiscFormat

    func makeCoordinator() -> Coordinator { Coordinator() }

    private var voiceOverLabel: String {
        let medium = switch format {
        case .bdr25: "Blu-ray"
        case .dvdr47: "DVD-R"
        case .cdr700: "CD-R / CD-RW"
        }
        return "Real-time \(format.laserWavelengthNm) nm \(medium) laser burn visualizer"
    }

    func makeNSView(context: Context) -> MTKView {
        let view = LaserOrbitMTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0.032, green: 0.036, blue: 0.056, alpha: 1.0)
        view.preferredFramesPerSecond = 60
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.layer?.isOpaque = true
        view.setAccessibilityLabel(voiceOverLabel)
        if let device = view.device {
            context.coordinator.setup(device: device, pixelFormat: view.colorPixelFormat)
        }
        view.onOrbitDelta = { [weak coord = context.coordinator] dYaw, dPitch in
            coord?.orbitBy(dYaw: dYaw, dPitch: dPitch)
        }
        view.onResetCamera = { [weak coord = context.coordinator] in
            coord?.resetCamera()
        }
        view.delegate = context.coordinator
        sync(coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        let label = voiceOverLabel
        if nsView.accessibilityLabel() != label {
            nsView.setAccessibilityLabel(label)
        }
        sync(coordinator: context.coordinator)
    }

    private func sync(coordinator: Coordinator) {
        coordinator.update(
            field: field,
            fieldVersion: fieldVersion,
            progress: progress,
            radialMap: radialMap,
            isPreparing: isPreparing,
            isVirtual: isVirtual,
            useRedLaser: format != .bdr25
        )
    }

    // MARK: Uniforms (must match MSL LaserUniforms layout byte-for-byte)

    private struct LaserUniforms {
        var resolution: SIMD2<Float>
        var time: Float
        var spinAngle: Float
        var writtenRadiusMm: Float
        var innerRadiusMm: Float
        var outerRadiusMm: Float
        var fieldMinMm: Float
        var fieldMaxMm: Float
        var laserIntensity: Float
        var completionPulse: Float
        var headAngleRad: Float
        var stageCode: Int32      // 0 = preparing/calibrating, 1 = writing, 2 = finalizing, 3 = completed, 4 = stopped
        var reduceMotion: Int32
        var isDvd: Int32          // Red DVD/CD simulation or blue Blu-ray. Keep the existing MSL layout.
        var cameraYaw: Float      // azimuth orbit around +Z (radians)
        var cameraPitch: Float    // tilt away from top-down +Z, strictly clamped [0, 68°] (no underside)
    }

    /// Interactive MTKView subclass supporting canvas-like drag/scroll orbit (clamped above the disc plane)
    /// and double-click to reset back to overhead view.
    private final class LaserOrbitMTKView: MTKView {
        var onOrbitDelta: ((Float, Float) -> Void)?
        var onResetCamera: (() -> Void)?
        private var lastDragPoint: NSPoint?
        private var cursorPushed = false

        override var acceptsFirstResponder: Bool { true }

        private func popCursorIfNeeded() {
            if cursorPushed {
                NSCursor.pop()
                cursorPushed = false
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                lastDragPoint = nil
                popCursorIfNeeded()
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                lastDragPoint = nil
                popCursorIfNeeded()
                onResetCamera?()
                HapticManager.shared.detent()
                return
            }
            lastDragPoint = convert(event.locationInWindow, from: nil)
            if !cursorPushed {
                NSCursor.closedHand.push()
                cursorPushed = true
            }
        }

        override func mouseDragged(with event: NSEvent) {
            let pt = convert(event.locationInWindow, from: nil)
            defer { lastDragPoint = pt }
            guard let prev = lastDragPoint else { return }
            let dx = Float(pt.x - prev.x)
            let dy = Float(pt.y - prev.y)
            onOrbitDelta?(-dx * 0.0085, -dy * 0.0075)
        }

        override func mouseUp(with event: NSEvent) {
            lastDragPoint = nil
            popCursorIfNeeded()
        }

        override func scrollWheel(with event: NSEvent) {
            let dx = Float(event.scrollingDeltaX)
            let dy = Float(event.scrollingDeltaY)
            guard abs(dx) > 0.01 || abs(dy) > 0.01 else { return }
            let scale: Float = event.hasPreciseScrollingDeltas ? 0.0055 : 0.03
            onOrbitDelta?(dx * scale, dy * scale)
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }
    }

    @MainActor
    final class Coordinator: NSObject, MTKViewDelegate {
        private var device: MTLDevice?
        private var queue: MTLCommandQueue?
        private var pipeline: MTLRenderPipelineState?
        private var sampler: MTLSamplerState?
        private var fieldTexture: MTLTexture?

        private var uploadedFieldVersion = -1
        private var fieldMinMm: Float = Float(BD.innerRadiusMm)
        private var fieldMaxMm: Float = Float(BD.outerRadiusMm)

        private var targetWrittenRadiusMm: Float = Float(BD.innerRadiusMm)
        private var smoothWrittenRadiusMm: Float = Float(BD.innerRadiusMm)
        private var innerRadiusMm: Float = Float(BD.innerRadiusMm)
        private var outerRadiusMm: Float = Float(BD.outerRadiusMm)
        private var stageCode: Int32 = 0
        private var isDvd: Int32 = 0
        private var spinAngle: Double = 0
        private var completionTime: Double = 0
        private var elapsed: Double = 0
        private var lastFrameTime = CACurrentMediaTime()
        private var targetYaw: Float = 0
        private var targetPitch: Float = Coordinator.defaultPitchRad
        private var currentYaw: Float = 0
        private var currentPitch: Float = Coordinator.defaultPitchRad
        private var cachedReduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        private nonisolated(unsafe) var accessibilityObserver: NSObjectProtocol?
        /// Cache compiled Metal pipeline per device+pixelFormat so reopening the Burn sheet never recompiles MSL.
        private static var cachedPipelines: [String: MTLRenderPipelineState] = [:]
        /// Natural 26° studio pitch so interior recessed hologram parallax is immediately visible on open.
        private static let defaultPitchRad: Float = 26.0 * .pi / 180.0
        /// Maximum oblique tilt (68° from overhead) so the camera never crosses the disc plane to show the underside.
        private static let maxPitchRad: Float = 68.0 * .pi / 180.0

        override init() {
            super.init()
            accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.cachedReduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                }
            }
        }

        deinit {
            if let accessibilityObserver {
                NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
            }
        }

        func orbitBy(dYaw: Float, dPitch: Float) {
            targetYaw += dYaw
            targetPitch = min(Self.maxPitchRad, max(0.0, targetPitch + dPitch))
        }

        func resetCamera() {
            targetYaw = 0
            targetPitch = Self.defaultPitchRad
        }

        func setup(device: MTLDevice, pixelFormat: MTLPixelFormat) {
            self.device = device
            self.queue = device.makeCommandQueue()
            let cacheKey = "\(device.registryID)-\(pixelFormat.rawValue)"
            if let cached = Self.cachedPipelines[cacheKey] {
                self.pipeline = cached
            } else {
                do {
                    let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
                    let desc = MTLRenderPipelineDescriptor()
                    desc.label = "HoloDisc Laser Burn Visualizer"
                    desc.vertexFunction = library.makeFunction(name: "laserBurnVertex")
                    desc.fragmentFunction = library.makeFunction(name: "laserBurnFragment")
                    desc.colorAttachments[0].pixelFormat = pixelFormat
                    let compiled = try device.makeRenderPipelineState(descriptor: desc)
                    Self.cachedPipelines[cacheKey] = compiled
                    self.pipeline = compiled
                } catch {
                    self.pipeline = nil
                }
            }
            let s = MTLSamplerDescriptor()
            s.minFilter = .linear
            s.magFilter = .linear
            s.sAddressMode = .repeat
            s.tAddressMode = .clampToEdge
            self.sampler = device.makeSamplerState(descriptor: s)
            uploadField(.blank(), version: -2)
        }

        func update(
            field: HologramField,
            fieldVersion: Int,
            progress: BurnProgress?,
            radialMap: DiscRadialMap,
            isPreparing: Bool,
            isVirtual: Bool,
            useRedLaser: Bool
        ) {
            if fieldVersion != uploadedFieldVersion {
                uploadField(field, version: fieldVersion)
            }
            // A new plan may reuse the same texture. Map the texture independently of its upload.
            let radii = radialMap.previewFieldRadii(field)
            fieldMinMm = Float(radii.lowerBound)
            fieldMaxMm = Float(radii.upperBound)
            isDvd = useRedLaser ? 1 : 0
            innerRadiusMm = Float(radialMap.coveredRadiusMm.lowerBound)
            outerRadiusMm = Float(radialMap.coveredRadiusMm.upperBound)

            if isPreparing || progress == nil {
                stageCode = 0
                targetWrittenRadiusMm = innerRadiusMm
                completionTime = 0
                return
            }
            guard let p = progress else { return }
            let frac = Float(min(1, max(0, p.fraction)))
            let mappedRadius: Float = {
                if p.radiusMm >= Double(innerRadiusMm) && p.radiusMm <= Double(BD.outerRadiusMm) + 0.5 {
                    return Float(p.radiusMm)
                }
                // Area-linear radius interpolation (matches real CLV spiral area growth on BD-R).
                let r0Sq = innerRadiusMm * innerRadiusMm
                let r1Sq = outerRadiusMm * outerRadiusMm
                return sqrt(r0Sq + frac * (r1Sq - r0Sq))
            }()

            switch p.stage {
            case .probing, .settingSpeed, .calibrating:
                stageCode = 0
                targetWrittenRadiusMm = innerRadiusMm
                completionTime = 0
            case .writing:
                stageCode = 1
                targetWrittenRadiusMm = max(innerRadiusMm, min(outerRadiusMm, mappedRadius))
                completionTime = 0
            case .synchronizing, .closingTrack, .finalizing:
                stageCode = 2
                targetWrittenRadiusMm = outerRadiusMm
                completionTime = 0
            case .completed:
                stageCode = 3
                targetWrittenRadiusMm = outerRadiusMm
            case .cancelled, .failed:
                stageCode = 4
                targetWrittenRadiusMm = max(innerRadiusMm, min(outerRadiusMm, mappedRadius))
            }
        }

        private func uploadField(_ field: HologramField, version: Int) {
            guard let device else { return }
            let w = max(1, field.angularBins)
            let h = max(1, field.radialBins)
            var bytes = field.textureRGBA()
            let pixelCount = w * h
            guard bytes.count >= pixelCount * 4 else { return }

            // Pack per-cell 3D elevation (depthMm in [-10, +10] mm) into Alpha so the interior
            // raymarch shader places each sculpted motif at its real recessed depth inside the disc.
            let hasDepth = field.depthMm.count >= pixelCount
            for k in 0..<pixelCount {
                let dNorm: Float = hasDepth
                    ? min(1.0, max(0.0, (field.depthMm[k] + 10.0) / 20.0))
                    : 0.5
                bytes[k * 4 + 3] = UInt8(dNorm * 255.0)
            }

            let tex: MTLTexture
            if let existing = fieldTexture, existing.width == w, existing.height == h {
                tex = existing
            } else {
                let d = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .rgba8Unorm,
                    width: w,
                    height: h,
                    mipmapped: false
                )
                d.usage = .shaderRead
                d.storageMode = .shared
                guard let created = device.makeTexture(descriptor: d) else { return }
                fieldTexture = created
                tex = created
            }
            bytes.withUnsafeBytes { raw in
                tex.replace(
                    region: MTLRegionMake2D(0, 0, w, h),
                    mipmapLevel: 0,
                    withBytes: raw.baseAddress!,
                    bytesPerRow: w * 4
                )
            }
            uploadedFieldVersion = version
        }

        nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        nonisolated func draw(in view: MTKView) {
            MainActor.assumeIsolated { render(in: view) }
        }

        private func render(in view: MTKView) {
            guard let pipeline, let queue, let fieldTexture, let sampler,
                  let pass = view.currentRenderPassDescriptor,
                  let drawable = view.currentDrawable,
                  let cmd = queue.makeCommandBuffer(),
                  let enc = cmd.makeRenderCommandEncoder(descriptor: pass)
            else { return }

            let now = CACurrentMediaTime()
            let dt = min(0.05, max(0.001, now - lastFrameTime))
            lastFrameTime = now
            elapsed += dt

            let reduceMotion = cachedReduceMotion

            // Smooth optical pickup sled tracking without jitter.
            let lerpAlpha = Float(1.0 - exp(-dt * 12.0))
            smoothWrittenRadiusMm += (targetWrittenRadiusMm - smoothWrittenRadiusMm) * lerpAlpha
            if abs(targetWrittenRadiusMm - smoothWrittenRadiusMm) < 0.005 {
                smoothWrittenRadiusMm = targetWrittenRadiusMm
            }

            // Realistic CLV angular speed modulation: inner tracks spin faster than outer tracks.
            let radialRatio = Double(max(24.0, smoothWrittenRadiusMm)) / 36.0
            let spinVel: Double = {
                // Reduced motion: slow steady spin while writing, near-still otherwise; a stopped/failed disc (stage 4) stays still (Desktop BurnChamberWebGL parity).
                if reduceMotion { return stageCode == 1 ? 0.35 : (stageCode == 4 ? 0.0 : 0.08) }
                switch stageCode {
                case 0: return 1.15
                case 1: return min(4.8, max(1.9, 3.2 / radialRatio))
                case 2: return 1.6
                case 3: return 0.42
                default: return 0.0
                }
            }()
            spinAngle = (spinAngle + dt * spinVel).truncatingRemainder(dividingBy: .pi * 2.0)

            let laserIntensity: Float
            if stageCode == 3 {
                completionTime += dt
                laserIntensity = Float(max(0.0, 1.0 - completionTime * 1.8))
            } else if stageCode == 1 {
                let microMod = reduceMotion ? 1.0 : (0.93 + 0.07 * sin(elapsed * 47.0))
                laserIntensity = Float(microMod)
            } else if stageCode == 0 {
                laserIntensity = Float(0.45 + 0.25 * sin(elapsed * 5.2))
            } else if stageCode == 2 {
                laserIntensity = Float(0.55 + 0.2 * sin(elapsed * 7.5))
            } else {
                laserIntensity = 0.0
            }

            let completionPulse: Float = stageCode == 3
                ? Float(min(1.0, completionTime / 1.4))
                : 0.0

            // Smooth camera orbit damping (strictly clamped to [0, 68°] above the disc plane)
            let camBlend = Float(min(1.0, dt * 14.0))
            currentYaw += (targetYaw - currentYaw) * camBlend
            currentPitch += (targetPitch - currentPitch) * camBlend
            currentPitch = min(Self.maxPitchRad, max(0.0, currentPitch))

            var uniforms = LaserUniforms(
                resolution: SIMD2<Float>(Float(view.drawableSize.width), Float(view.drawableSize.height)),
                time: Float(elapsed),
                spinAngle: Float(spinAngle),
                writtenRadiusMm: smoothWrittenRadiusMm,
                innerRadiusMm: innerRadiusMm,
                outerRadiusMm: outerRadiusMm,
                fieldMinMm: fieldMinMm,
                fieldMaxMm: fieldMaxMm,
                laserIntensity: laserIntensity,
                completionPulse: completionPulse,
                headAngleRad: -0.52, // Lower-right precision optical sled axis (-30°)
                stageCode: stageCode,
                reduceMotion: reduceMotion ? 1 : 0,
                isDvd: isDvd,
                cameraYaw: currentYaw,
                cameraPitch: currentPitch
            )

            enc.setRenderPipelineState(pipeline)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<LaserUniforms>.stride, index: 0)
            enc.setFragmentTexture(fieldTexture, index: 0)
            enc.setFragmentSamplerState(sampler, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
            cmd.present(drawable)
            cmd.commit()
        }

        // MARK: Embedded Metal Shading Language (405 nm BD-R Optical Chamber)

        private static let shaderSource = """
        #include <metal_stdlib>
        using namespace metal;

        struct VertexOut {
            float4 position [[position]];
            float2 uv;
        };

        struct LaserUniforms {
            float2 resolution;
            float time;
            float spinAngle;
            float writtenRadiusMm;
            float innerRadiusMm;
            float outerRadiusMm;
            float fieldMinMm;
            float fieldMaxMm;
            float laserIntensity;
            float completionPulse;
            float headAngleRad;
            int stageCode;
            int reduceMotion;
            int isDvd;
            float cameraYaw;
            float cameraPitch;
        };

        vertex VertexOut laserBurnVertex(uint vid [[vertex_id]]) {
            // Full-screen oversized triangle
            float2 pos[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
            VertexOut out;
            out.position = float4(pos[vid], 0.0, 1.0);
            out.uv = pos[vid] * 0.5 + 0.5;
            return out;
        }

        // Smooth physical rainbow spectrum from phase t in [0, 1] (matches portfolio specCol)
        static inline float3 spectralColor(float t) {
            return float3(0.54, 0.52, 0.56) + float3(0.46, 0.46, 0.44) * cos(6.2831853 * (t + float3(0.00, 0.30, 0.64)));
        }

        // Polar texture lookup for an interior disc point pXY at current spindle spin
        static inline float4 sampleDiscField(
            float2 pXY,
            float spinAngle,
            float fieldMinMm,
            float fieldMaxMm,
            texture2d<float> fieldTex,
            sampler fieldSamp
        ) {
            float rq = length(pXY);
            float thetaQ = atan2(pXY.y, pXY.x) - spinAngle;
            float uTex = fract(thetaQ / 6.2831853 + 1.0);
            float vTex = clamp((rq - fieldMinMm) / max(fieldMaxMm - fieldMinMm, 1e-6f), 0.0, 1.0);
            return fieldTex.sample(fieldSamp, float2(uTex, vTex));
        }

        // Compute recessed interior front-surface Z (mm, strictly < 0 inside the polycarbonate cavity)
        static inline float interiorFrontZ(float brightness, float depthNorm) {
            float relief = pow(clamp(brightness, 0.0, 1.0), 0.72);
            float depthLift = (depthNorm - 0.5) * 3.4; // +/- 1.7 mm from per-cell 3D elevation
            return clamp(-mix(6.4, 1.85, relief) + depthLift, -9.2, -1.05);
        }

        // Signed distance to a rounded box
        static inline float sdRoundBox(float2 p, float2 b, float r) {
            float2 q = abs(p) - b + r;
            return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
        }

        // Signed distance to a line segment
        static inline float sdSegment(float2 p, float2 a, float2 b) {
            float2 pa = p - a, ba = b - a;
            float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
            return length(pa - ba * h);
        }

        fragment float4 laserBurnFragment(
            VertexOut in [[stage_in]],
            constant LaserUniforms& u [[buffer(0)]],
            texture2d<float> fieldTex [[texture(0)]],
            sampler fieldSamp [[sampler(0)]]
        ) {
            float2 res = max(u.resolution, float2(1.0));
            float minDim = min(res.x, res.y);
            // Perspective 3D orbit camera strictly above the disc plane (pitch in [0, 68°]):
            // at pitch = 0 matches the exact 138 mm top-down framing; dragging tilts cleanly without ever showing the underside.
            float2 fragPx = in.uv * res;
            float2 centerPx = float2(res.x * 0.485, res.y * 0.50);
            float2 ndc = (fragPx - centerPx) / (minDim * 0.5);
            float pitch = clamp(u.cameraPitch, 0.0, 1.1868);
            float yaw = u.cameraYaw;
            float camDist = 265.0;
            float focal = camDist / 69.0; // matches 138 mm across minDim at pitch = 0
            float sp = sin(pitch), cp = cos(pitch);
            float sy = sin(yaw), cy = cos(yaw);

            float3 camPos = float3(sp * sy, -sp * cy, cp) * camDist;
            float3 camForward = normalize(-camPos);
            float3 camRight = float3(cy, sy, 0.0);
            float3 camUp = normalize(cross(camRight, camForward));
            float3 rd = normalize(camForward * focal + camRight * ndc.x + camUp * ndc.y);

            // Deep Obsidian Optical Bench Chamber backdrop (always drawn, even above horizon when tilted)
            float2 bgNdc = in.uv * 2.0 - 1.0;
            float3 col = mix(float3(0.020, 0.023, 0.039), float3(0.044, 0.050, 0.084), exp(-dot(bgNdc, bgNdc) * 1.1));

            // Ray-plane intersection with top disc surface (z = 0). Never render below z = 0 (underside forbidden).
            float tHit = -camPos.z / min(rd.z, -1e-5);
            if (rd.z >= -1e-4 || tHit <= 0.0 || tHit > 1200.0) {
                float2 normUV = in.uv * 2.0 - 1.0;
                float vig = 1.0 - dot(normUV * float2(0.42, 0.48), normUV * float2(0.42, 0.48));
                col *= clamp(vig, 0.76, 1.0);
                col = (col * (2.51 * col + 0.03)) / (col * (2.43 * col + 0.59) + 0.14);
                return float4(clamp(col, 0.0, 1.0), 1.0);
            }

            float2 p = camPos.xy + rd.xy * tHit;
            float r = length(p);
            float theta = atan2(p.y, p.x);

            // 1. Deep Obsidian Optical Bench Chamber radial highlight on the bench plane
            float bgGrad = exp(-dot(p, p) / (86.0 * 86.0));
            col = mix(col, float3(0.052, 0.058, 0.095), bgGrad * 0.85);

            // Subtle 1.2 mm polycarbonate side-edge rim visible when tilted obliquely
            if (pitch > 0.03) {
                float tBottom = (-1.35 - camPos.z) / min(rd.z, -1e-5);
                float2 pBot = camPos.xy + rd.xy * tBottom;
                float rBot = length(pBot);
                float sideMask = smoothstep(60.35, 59.85, rBot) * smoothstep(59.85, 60.35, r);
                if (sideMask > 0.001) {
                    float edgeLight = 0.45 + 0.55 * max(0.0, cos(atan2(pBot.y, pBot.x) - yaw - 0.8));
                    float3 sideCol = float3(0.14, 0.17, 0.28) + float3(0.28, 0.34, 0.52) * edgeLight;
                    col = mix(col, sideCol, sideMask * 0.92);
                }
            }

            // Subtle machined calibration ring ticks around the optical chamber
            float chamberRing = exp(-abs(r - 64.5) * 3.8) * 0.14;
            float tickPhase = fract((theta / 6.2831853 + 1.0) * 72.0);
            float tickMask = smoothstep(0.08, 0.0, abs(tickPhase - 0.5)) * smoothstep(66.5, 65.8, r) * smoothstep(63.2, 63.8, r);
            col += float3(0.26, 0.34, 0.58) * (chamberRing + tickMask * 0.12);

            // Laser color: 405 nm blue-violet (BD-R) or 650 nm ruby-red (DVD-R), matching Desktop BurnChamberWebGL
            float dvdMix = u.isDvd != 0 ? 1.0 : 0.0;
            float3 laserGlow = mix(float3(0.38, 0.44, 1.0), float3(1.0, 0.22, 0.30), dvdMix);
            float3 laserCore = mix(float3(0.76, 0.84, 1.0), float3(1.0, 0.72, 0.78), dvdMix);

            // Ambient laser chamber bounce from the active pickup
            float2 headDir = float2(cos(u.headAngleRad), sin(u.headAngleRad));
            float2 laserSpot = headDir * u.writtenRadiusMm;
            float distToLaser = length(p - laserSpot);
            col += laserGlow * exp(-distToLaser * 0.042) * 0.24 * u.laserIntensity;

            // Soft drop shadow beneath the 120 mm polycarbonate disc
            float shadow = smoothstep(66.5, 58.0, r) * 0.55;
            col *= (1.0 - shadow * smoothstep(58.0, 62.5, r));

            // 2. 120 mm BD-R Optical Disc (r = 0..60 mm)
            float discEdgeAA = smoothstep(60.35, 59.85, r);
            if (discEdgeAA > 0.001) {
                float3 discCol = float3(0.0);

                // Rotate polar coordinates with spindle spin
                float spunTheta = theta - u.spinAngle;
                float uTex = fract(spunTheta / 6.2831853 + 1.0);
                float vTex = clamp((r - u.fieldMinMm) / max(u.fieldMaxMm - u.fieldMinMm, 1e-6f), 0.0, 1.0);
                float4 sampleVal = fieldTex.sample(fieldSamp, float2(uTex, vTex));
                float isMedia = sampleVal.b;

                // Subtle anisotropic brushed-radial specular highlight (studio overhead light)
                float aniso1 = pow(abs(sin(theta * 2.0 - 0.85)), 7.0);
                float aniso2 = pow(abs(cos(theta * 2.0 + 0.45)), 12.0);
                float sheen = aniso1 * 0.18 + aniso2 * 0.11;

                // Ultra-fine spiral micro-grooves
                float grooves = 0.5 + 0.5 * sin(r * 24.0 + spunTheta * 2.0);

                // Central spindle chuck (r < 7.5 mm)
                if (r < 7.5) {
                    // Machined dark titanium spindle motor chuck
                    float chuck = smoothstep(7.5, 6.2, r);
                    float3 metal = float3(0.09, 0.10, 0.14) + float3(0.14, 0.17, 0.24) * pow(max(0.0, cos(theta - 0.9)), 3.0);
                    float centerPin = smoothstep(2.4, 2.0, r);
                    discCol = mix(float3(0.02, 0.025, 0.04), metal, chuck);
                    discCol = mix(discCol, float3(0.28, 0.31, 0.39), centerPin * 0.7);
                } else if (r < 15.0) {
                    // Inner translucent polycarbonate ring
                    float innerRingRim = exp(-abs(r - 7.7) * 5.0) * 0.35 + exp(-abs(r - 14.8) * 5.0) * 0.25;
                    discCol = float3(0.075, 0.085, 0.125) + float3(0.20, 0.24, 0.36) * sheen + innerRingRim;
                } else if (r < 22.8) {
                    // Metallic clamping hub / BCA barcode ring
                    float bca = smoothstep(21.0, 21.3, r) * smoothstep(22.6, 22.3, r)
                        * (0.5 + 0.5 * sin(spunTheta * 64.0));
                    discCol = float3(0.13, 0.15, 0.21) + float3(0.32, 0.36, 0.48) * sheen + bca * 0.08;
                    discCol += float3(0.22, 0.26, 0.38) * exp(-abs(r - 22.7) * 4.0) * 0.35;
                } else if (r < 58.2) {
                    // Active BD-R Recording Zone (22.8..58.2 mm)
                    // Disc-local view & studio overhead LED vectors (disc top surface is z = 0, normal = +Z)
                    float3 vLocal = normalize(-rd);
                    float3 lLocal = normalize(float3(-0.56, 0.32, 0.76));
                    float ndvSurf = clamp(vLocal.z, 0.0, 1.0);
                    float fresSurf = pow(1.0 - ndvSurf, 4.0);
                    float3 halfSurf = normalize(lLocal + vLocal);
                    float specSurf = pow(max(halfSurf.z, 0.0), 170.0);

                    // Top z = 0 polycarbonate clearcoat gloss & view/LED-locked spectral bowtie sheen
                    float2 rHat = p / max(r, 1e-4);
                    float2 tHat = float2(-rHat.y, rHat.x);
                    float2 du = vLocal.xy + lLocal.xy;
                    float drBow = dot(du, rHat);
                    float dtBow = dot(du, tHat);
                    float bowRadial = exp(-32.0 * drBow * drBow);
                    float dtP1 = abs(dtBow) - 0.54;
                    float bowTang = exp(-12.0 * dtP1 * dtP1) + 0.34 * exp(-10.0 * dtBow * dtBow);
                    float bowtieMask = bowRadial * bowTang * smoothstep(23.2, 26.5, r) * (1.0 - smoothstep(55.5, 58.1, r));
                    float3 bowSpec = spectralColor(abs(dtBow) * 0.95 + (r - 24.0) * 0.015 + u.cameraYaw * 0.14);
                    float3 glassCoat = float3(0.14, 0.20, 0.34) * (fresSurf * 0.32)
                        + float3(0.96, 0.97, 1.00) * (specSurf * 0.42)
                        + float3(0.06, 0.10, 0.18) * (grooves * 0.18);

                    // Blank unburned organic dye beneath the glass coat (BD-R obsidian violet-indigo, DVD-R plum)
                    float3 blankDye = mix(float3(0.022, 0.024, 0.056), float3(0.044, 0.018, 0.062), dvdMix)
                        + mix(float3(0.036, 0.034, 0.088), float3(0.062, 0.024, 0.095), dvdMix) * sheen
                        + float3(0.010, 0.012, 0.028) * grooves
                        + glassCoat * 0.72;

                    // Target burn band boundary subtle guide ring
                    float targetEdge = exp(-abs(r - u.outerRadiusMm) * 5.5) * 0.20;
                    blankDye += float3(0.24, 0.36, 0.68) * targetEdge;

                    // Written hologram diffraction zone (r inside inner..writtenRadiusMm)
                    float inWrittenSpan = smoothstep(u.innerRadiusMm - 0.22, u.innerRadiusMm + 0.16, r)
                        * smoothstep(u.writtenRadiusMm + 0.18, u.writtenRadiusMm - 0.22, r);

                    // 1. Snell-refracted interior view ray entering the n ~ 1.58 polycarbonate cavity (z < 0)
                    float3 roInt = float3(p, 0.0);
                    float3 rdInt = normalize(float3(-vLocal.xy * 0.76, -max(vLocal.z, 0.28)));

                    // 2. Deep recessed optical cavity back-plane reticle (z = -12.8 mm) shifting with true parallax
                    float tBack = 12.8 / max(-rdInt.z, 0.25);
                    float2 pBack = roInt.xy + rdInt.xy * tBack;
                    float rBack = length(pBack);
                    float backZone = smoothstep(u.innerRadiusMm - 0.5, u.innerRadiusMm + 1.5, rBack)
                        * (1.0 - smoothstep(u.writtenRadiusMm - 1.2, u.writtenRadiusMm + 0.5, rBack));
                    float backRings = smoothstep(0.968, 0.996, abs(sin(rBack * 0.95)));
                    float angBack = atan2(pBack.y, pBack.x) - u.spinAngle;
                    float backRays = smoothstep(0.990, 0.999, abs(cos(angBack * 6.0)));
                    float backPattern = max(backRings * 0.65, backRays * 0.38) * backZone;
                    float3 backCol = float3(0.005, 0.008, 0.022) + float3(0.022, 0.082, 0.235) * backPattern;

                    // 3. 28-step interior volumetric/relief raymarch through the user's etched 3D hologram inside the disc
                    float3 writtenCol = backCol;
                    if (inWrittenSpan > 0.002) {
                        float tStart = 0.85 / max(-rdInt.z, 0.25);
                        float tEnd = 10.6 / max(-rdInt.z, 0.25);
                        const int STEPS = 28;
                        float dtStep = (tEnd - tStart) / float(STEPS);

                        float hit = 0.0;
                        float tHitInt = tStart;
                        float4 hitSample = float4(0.0);
                        float glowAcc = 0.0;
                        float prevT = tStart;

                        for (int i = 0; i < STEPS; i++) {
                            float t = tStart + (float(i) + 0.5) * dtStep;
                            float3 q = roInt + rdInt * t;
                            float rq = length(q.xy);
                            if (rq >= u.innerRadiusMm - 0.2 && rq <= u.writtenRadiusMm + 0.2) {
                                float4 sv = sampleDiscField(q.xy, u.spinAngle, u.fieldMinMm, u.fieldMaxMm, fieldTex, fieldSamp);
                                float bVal = sv.r * (1.0 - smoothstep(0.3, 0.7, sv.b));
                                float zFront = interiorFrontZ(bVal, sv.a);
                                float zBackSlab = zFront - (1.8 + bVal * 2.2);

                                // Volumetric suspended light aura inside the glass cavity
                                glowAcc += bVal * exp(-abs(q.z - zFront) * 0.54) * 0.052;

                                if (bVal > 0.045 && q.z <= zFront && q.z >= zBackSlab) {
                                    // 5-step binary refinement for silky, zero-aliasing 3D beveled interior sidewalls
                                    float lo = prevT;
                                    float hi = t;
                                    for (int rStep = 0; rStep < 5; rStep++) {
                                        float mid = 0.5 * (lo + hi);
                                        float3 qm = roInt + rdInt * mid;
                                        float4 svm = sampleDiscField(qm.xy, u.spinAngle, u.fieldMinMm, u.fieldMaxMm, fieldTex, fieldSamp);
                                        float bm = svm.r * (1.0 - smoothstep(0.3, 0.7, svm.b));
                                        float zfm = interiorFrontZ(bm, svm.a);
                                        if (bm > 0.045 && qm.z <= zfm) {
                                            hi = mid;
                                            hitSample = svm;
                                        } else {
                                            lo = mid;
                                        }
                                    }
                                    tHitInt = hi;
                                    if (hitSample.r < 0.01) hitSample = sv;
                                    hit = 1.0;
                                    break;
                                }
                            }
                            prevT = t;
                        }

                        if (hit > 0.5) {
                            float3 hitPos = roInt + rdInt * tHitInt;
                            // Estimate 3D interior surface normal via finite-difference depth gradient
                            const float eps = 0.55;
                            float4 sxP = sampleDiscField(hitPos.xy + float2(eps, 0.0), u.spinAngle, u.fieldMinMm, u.fieldMaxMm, fieldTex, fieldSamp);
                            float4 sxN = sampleDiscField(hitPos.xy - float2(eps, 0.0), u.spinAngle, u.fieldMinMm, u.fieldMaxMm, fieldTex, fieldSamp);
                            float4 syP = sampleDiscField(hitPos.xy + float2(0.0, eps), u.spinAngle, u.fieldMinMm, u.fieldMaxMm, fieldTex, fieldSamp);
                            float4 syN = sampleDiscField(hitPos.xy - float2(0.0, eps), u.spinAngle, u.fieldMinMm, u.fieldMaxMm, fieldTex, fieldSamp);
                            float dzdx = (interiorFrontZ(sxP.r, sxP.a) - interiorFrontZ(sxN.r, sxN.a)) / (2.0 * eps);
                            float dzdy = (interiorFrontZ(syP.r, syP.a) - interiorFrontZ(syN.r, syN.a)) / (2.0 * eps);
                            float3 nInt = normalize(float3(-dzdx * 0.85, -dzdy * 0.85, 1.0));

                            float wrapDiff = clamp(dot(nInt, lLocal) * 0.58 + 0.42, 0.0, 1.0);
                            float ndvObj = clamp(dot(nInt, -rdInt), 0.0, 1.0);
                            float fresObj = pow(1.0 - ndvObj, 2.15);
                            float depthFade = exp(hitPos.z * 0.048);
                            float grooveScan = 0.85 + 0.15 * sin(hitPos.y * 2.1 + hitPos.z * 1.9 + length(hitPos.xy) * 1.1);

                            float holoLuma = pow(clamp(hitSample.r, 0.0, 1.0), 0.76);
                            float specPhase = hitSample.g * 0.95 + dot(nInt, lLocal) * 0.34 + ndvObj * 0.26
                                + (-hitPos.z) * 0.065 + length(hitPos.xy) * 0.015 + u.spinAngle * 0.14 + u.cameraYaw * 0.16;
                            float3 prism = spectralColor(specPhase);
                            float3 hObj = normalize(lLocal - rdInt);
                            float specObj = pow(max(dot(nInt, hObj), 0.0), 38.0);

                            float3 surfLit = prism * (0.24 + wrapDiff * 0.56 + fresObj * 1.05) * holoLuma * depthFade * grooveScan
                                + mix(prism, float3(0.95, 0.98, 1.0), 0.60) * (specObj * 0.42 * depthFade);
                            writtenCol = surfLit + backCol * 0.18;
                        }

                        // Volumetric holographic aura glowing inside the obsidian aperture
                        float3 auraTint = spectralColor(length(p) * 0.022 + u.time * 0.08 + u.cameraYaw * 0.12);
                        writtenCol += auraTint * clamp(glowAcc, 0.0, 1.0) * (hit > 0.5 ? 0.07 : 0.22);

                        // Real Mixtape data band (crystalline sapphire satin finish)
                        float3 mediaBandCol = float3(0.10, 0.19, 0.36)
                            + float3(0.18, 0.32, 0.58) * sheen
                            + float3(0.08, 0.16, 0.30) * grooves;
                        writtenCol = mix(writtenCol, mediaBandCol, smoothstep(0.3, 0.7, isMedia));

                        // Composite z = 0 clearcoat glass & spectral bowtie physically ABOVE the recessed hologram
                        writtenCol += bowSpec * (bowtieMask * 0.44) + glassCoat;
                    }

                    // Celebratory full-disc prismatic shimmer wave upon completion
                    if (u.stageCode == 3 && u.completionPulse > 0.001) {
                        float waveR = mix(u.innerRadiusMm, u.outerRadiusMm + 6.0, u.completionPulse);
                        float wave = exp(-abs(r - waveR) * 0.42) * (1.0 - u.completionPulse * 0.7);
                        writtenCol += spectralColor(r * 0.02 + u.time * 0.4) * wave * 0.78;
                    }

                    // Subtle recessed calibration cavity glow even while preparing / calibrating (stageCode == 0)
                    if (u.stageCode == 0) {
                        float prepZone = smoothstep(u.innerRadiusMm - 0.5, u.innerRadiusMm + 1.5, rBack)
                            * (1.0 - smoothstep(u.outerRadiusMm - 1.5, u.outerRadiusMm + 0.5, rBack));
                        float prepRings = smoothstep(0.972, 0.996, abs(sin(rBack * 0.95 - u.time * 1.4))) * prepZone;
                        blankDye += float3(0.04, 0.11, 0.30) * prepRings + bowSpec * (bowtieMask * 0.24);
                    }

                    discCol = mix(blankDye, writtenCol, inWrittenSpan);

                    // Active write frontier & angular thermal fade trail behind the laser spot
                    if (u.laserIntensity > 0.01 && (u.stageCode == 1 || u.stageCode == 2 || u.stageCode == 0)) {
                        float dr = abs(r - u.writtenRadiusMm);
                        float ringBand = exp(-dr * dr * 1.45);
                        // Angular distance trailing behind the laser head along the disc spin direction
                        float dTheta = fract((theta - u.headAngleRad) / 6.2831853 + 1.0);
                        float trail = exp(-dTheta * 4.2) * ringBand;
                        float fineTrack = exp(-dr * 9.0) * 0.55;
                        discCol += (laserGlow * (trail * 1.15 + fineTrack * 0.55)
                                  + laserCore * exp(-dTheta * 18.0) * exp(-dr * 5.0) * 1.3) * u.laserIntensity;
                    }
                } else {
                    // Outer translucent polycarbonate bevel (58.2..60 mm)
                    float rimHighlight = exp(-abs(r - 59.3) * 4.2) * 0.55;
                    float bevelSheen = 0.25 + 0.75 * pow(max(0.0, cos(theta - 2.35)), 2.0);
                    discCol = float3(0.12, 0.14, 0.22) + float3(0.45, 0.52, 0.75) * rimHighlight * bevelSheen;
                }

                // Crisp inner/outer bevel rim lines
                discCol += float3(0.38, 0.46, 0.68) * exp(-abs(r - 58.15) * 6.0) * 0.22;
                col = mix(col, discCol, discEdgeAA);
            }

            // 3. Precision Machined Optical Pickup Sled Rail & Translating Objective Lens
            // Transform into sled local coordinates (x along rail from disc center outward, y perpendicular)
            float2 perpDir = float2(-headDir.y, headDir.x);
            float2 sledP = float2(dot(p, headDir), dot(p, perpDir));

            // Twin stainless guide rails (r = 22..68 mm, offset +/- 4.2 mm)
            if (sledP.x > 21.5 && sledP.x < 68.0) {
                float railDist = min(abs(sledP.y - 4.2), abs(sledP.y + 4.2));
                float railMask = smoothstep(0.85, 0.45, railDist);
                if (railMask > 0.001) {
                    float railSpec = 0.35 + 0.65 * exp(-pow((abs(sledP.y) - 4.2) * 2.6, 2.0));
                    float3 railCol = float3(0.16, 0.18, 0.24) + float3(0.28, 0.32, 0.42) * railSpec;
                    railCol += laserGlow * exp(-abs(sledP.x - u.writtenRadiusMm) * 0.14) * 0.25 * u.laserIntensity;
                    col = mix(col, railCol, railMask * 0.82);
                }
            }

            // Translating optical pickup carriage centered at writtenRadiusMm
            float2 carriageP = sledP - float2(u.writtenRadiusMm, 0.0);
            float carriageSDF = sdRoundBox(carriageP, float2(5.4, 5.8), 1.6);
            float carriageMask = smoothstep(0.35, -0.35, carriageSDF);
            if (carriageMask > 0.001) {
                float bevel = smoothstep(-0.3, -1.6, carriageSDF);
                float3 chassis = mix(float3(0.22, 0.25, 0.34), float3(0.085, 0.095, 0.135), bevel);
                // Metallic anodized top highlight
                chassis += float3(0.12, 0.15, 0.22) * smoothstep(4.0, -4.0, carriageP.y) * 0.45;
                // Subtle laser status LED bar on the outer end of the carriage
                float ledSDF = sdRoundBox(carriageP - float2(3.4, 0.0), float2(0.55, 2.4), 0.25);
                float ledMask = smoothstep(0.2, -0.1, ledSDF);
                float3 ledCol = u.stageCode == 3 ? float3(0.20, 0.88, 0.56) : mix(float3(0.42, 0.55, 1.0), laserGlow, dvdMix);
                chassis = mix(chassis, ledCol * (0.7 + 0.5 * u.laserIntensity), ledMask);
                col = mix(col, chassis, carriageMask * 0.94);
            }

            // Objective lens barrel & glowing laser-colored aperture right over the active track
            float lensR = length(carriageP);
            float lensRim = smoothstep(2.9, 2.5, lensR) * smoothstep(1.5, 1.9, lensR);
            float lensGlass = smoothstep(1.85, 1.45, lensR);
            if (lensRim > 0.001) {
                col = mix(col, float3(0.32, 0.36, 0.46), lensRim * 0.92);
            }
            if (lensGlass > 0.001) {
                float3 glassCol = float3(0.08, 0.14, 0.34) + laserGlow * (0.45 + 0.95 * u.laserIntensity);
                col = mix(col, glassCol, lensGlass * 0.95);
            }

            // 4. Additive Laser Beam (405 nm BD-R / 650 nm DVD-R), Plasma Focal Point & Optical Caustic Flare
            if (u.laserIntensity > 0.01) {
                // Tight radial feed beam from outer laser diode housing into the objective lens
                float2 diodeOrigin = headDir * 66.0;
                float dBeam = sdSegment(p, diodeOrigin, laserSpot);
                float beamCore = exp(-dBeam * 3.8) * 0.32;
                float beamHalo = exp(-dBeam * 0.95) * 0.12;
                col += (laserCore * beamCore + laserGlow * beamHalo) * u.laserIntensity;

                // Intense plasma focal point right on the disc track
                float coreDot = exp(-distToLaser * distToLaser * 1.15);
                float innerHalo = exp(-distToLaser * 0.52);
                float wideBloom = exp(-distToLaser * 0.13);

                // Delicate cross-diffraction micro-star flare on the laser spot
                float flareA = exp(-abs(carriageP.x) * 1.6) * exp(-abs(carriageP.y) * 0.18);
                float flareB = exp(-abs(carriageP.y) * 1.6) * exp(-abs(carriageP.x) * 0.18);
                float microFlare = (flareA + flareB) * 0.42;

                col += (float3(1.0, 0.99, 1.0) * coreDot * 1.45
                      + laserCore * (innerHalo * 0.72 + microFlare)
                      + laserGlow * wideBloom * 0.42) * u.laserIntensity;
            }

            // Subtle vignette to frame the chamber cleanly
            float2 normUV = in.uv * 2.0 - 1.0;
            float vig = 1.0 - dot(normUV * float2(0.42, 0.48), normUV * float2(0.42, 0.48));
            col *= clamp(vig, 0.76, 1.0);

            // Gentle ACES-like filmic roll-off so laser bloom stays luminous without harsh clipping
            col = (col * (2.51 * col + 0.03)) / (col * (2.43 * col + 0.59) + 0.14);
            return float4(clamp(col, 0.0, 1.0), 1.0);
        }
        """
    }
}

// MARK: - Floating Liquid Glass Background Burn Queue Drawer
