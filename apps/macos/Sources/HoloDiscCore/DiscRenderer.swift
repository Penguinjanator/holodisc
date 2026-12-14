import Foundation
import Metal
import simd

/// Physical lamp-and-eye viewing geometries for inspecting diffractive optical discs
/// (incorporating measured BD-R 0.32 µm and DVD-R 0.74 µm diffraction sweet spots).
public enum ViewingConfigurationPreset: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case benchDefault
    case bdWideStereo
    case bdTurntable360
    case bdNearAxis360
    case dvdStereo

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .benchDefault: "Studio Bench"
        case .bdWideStereo: "BD Wide Stereo (0.32 µm)"
        case .bdTurntable360: "BD 360° Turntable (0.32 µm)"
        case .bdNearAxis360: "BD Near-Axis 360° (0.32 µm)"
        case .dvdStereo: "DVD still (0.74 µm)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .benchDefault: "Studio"
        case .bdWideStereo: "BD Stereo"
        case .bdTurntable360: "BD 360°"
        case .bdNearAxis360: "Near-Axis"
        case .dvdStereo: "DVD still"
        }
    }

    public var symbol: String {
        switch self {
        case .benchDefault: "view.3d"
        case .bdWideStereo: "eye"
        case .bdTurntable360: "arrow.triangle.2.circlepath.circle"
        case .bdNearAxis360: "rays"
        case .dvdStereo: "opticaldisc"
        }
    }

    /// Real-world flashlight + eye instruction for viewing the burned disc in hand.
    public var viewingGuide: String {
        switch self {
        case .benchDefault:
            "Hold a point flashlight at ~35° elevation, or close to your head/disc axis to widen the bright sweet spot, and tilt gently."
        case .bdWideStereo:
            "Place a point light to the right (3:00) at 28° elevation (~62° from normal) and view from directly overhead (0°). Illuminates the 12:00/6:00 bowtie across a 48° stereo sweep."
        case .bdTurntable360:
            "Place a point light on the left (9:00) at 21° elevation and look from 6:00 at 34° elevation while spinning 360° (~73% continuous visibility)."
        case .bdNearAxis360:
            "Hold a phone LED or overhead pin LED close to the disc's rotation axis (~12° from normal) to widen the bright sweet spot; spinning on a motorized turntable sweeps the visible window around the full 360° disc (binocular 3D stereo peaks at 12:00/6:00)."
        case .dvdStereo:
            "Place a point light to the right (3:00) at 59° elevation (~31° from normal) and view from overhead."
        }
    }

    /// True when side-lamp diffraction creates a 12:00/6:00 bright bowtie and 3:00/9:00 dark wedges.
    public var showsBowtieGuide: Bool {
        self == .bdWideStereo || self == .dvdStereo
    }

    /// Half-angle (deg) of the dark dead-zone wedges centered at 3:00 (0°) and 9:00 (180°).
    public var darkWedgeHalfAngleDeg: Double {
        switch self {
        case .bdWideStereo: 30
        case .dvdStereo: 24
        case .benchDefault, .bdTurntable360, .bdNearAxis360: 0
        }
    }

    public func apply(to settings: inout DiscRenderSettings) {
        switch self {
        case .benchDefault:
            settings.cameraYawDeg = -90
            settings.cameraPitchDeg = 52
            settings.cameraDistanceMm = 205
            settings.lightAzimuthDeg = 225
            settings.lightElevationDeg = 35
            settings.tiltDeg = 0
        case .bdWideStereo:
            // Light (+214, +2, +114) mm -> azimuth ~0° (3:00), elevation ~28.1° (+61.9° from normal).
            // Eye overhead at 277 mm -> sweeps -28.6°..+19.0° horizontally.
            settings.cameraYawDeg = -90
            settings.cameraPitchDeg = 84
            settings.cameraDistanceMm = 277
            settings.lightAzimuthDeg = 0
            settings.lightElevationDeg = 28.1
            settings.tiltDeg = 0
        case .bdTurntable360:
            // Light (-227, +8, +86) mm -> azimuth ~178° (9:00), elevation ~20.8° (-69.2° from normal).
            // Eye (+13, -133, +91) mm -> yaw ~-84°, pitch ~34.3°, distance ~161 mm.
            settings.cameraYawDeg = -84
            settings.cameraPitchDeg = 34.3
            settings.cameraDistanceMm = 161
            settings.lightAzimuthDeg = 178
            settings.lightElevationDeg = 20.8
            settings.tiltDeg = 0
        case .bdNearAxis360:
            // Small angle between overhead pin-LED and disc rotation axis (~12° off normal -> 78° elevation)
            // widens the bright viewing sweet spot and sweeps the visible window around 360° when spun.
            settings.cameraYawDeg = -90
            settings.cameraPitchDeg = 78
            settings.cameraDistanceMm = 260
            settings.lightAzimuthDeg = 0
            settings.lightElevationDeg = 78
            settings.tiltDeg = 0
        case .dvdStereo:
            // Light (+139, -1, +230) mm -> azimuth ~0° (3:00), elevation ~58.8° (+31.2° from normal).
            // Eye overhead at 271 mm -> sweeps -17.0°..+16.8°.
            settings.cameraYawDeg = -90
            settings.cameraPitchDeg = 84
            settings.cameraDistanceMm = 271
            settings.lightAzimuthDeg = 0
            settings.lightElevationDeg = 58.8
            settings.tiltDeg = 0
        }
    }
}

/// Camera, lamp and display toggles for the optical bench.
public struct DiscRenderSettings: Sendable, Hashable {
    public var cameraYawDeg: Double = -90
    public var cameraPitchDeg: Double = 52
    public var cameraDistanceMm: Double = 205
    public var lightAzimuthDeg: Double = 225
    public var lightElevationDeg: Double = 35
    public var spinDeg: Double = 0
    /// Left ↔ right disc tilt (deg) for the tilt-animation scrubber.
    public var tiltDeg: Double = 0
    public var twinOrders = false
    public var dvdGlare = false
    public var showOverlay = true
    public var overlayLiftMm: Double = 3
    public var periodScale: Double = 1
    public var time: Double = 0

    public init() {}

    public static let `default` = DiscRenderSettings()

    public var eye: SIMD3<Float> {
        let y = cameraYawDeg * .pi / 180, p = cameraPitchDeg * .pi / 180
        return SIMD3(Float(cos(p) * cos(y)), Float(cos(p) * sin(y)), Float(sin(p))) * Float(cameraDistanceMm)
    }

    public var lamp: SIMD3<Float> {
        let a = lightAzimuthDeg * .pi / 180, e = lightElevationDeg * .pi / 180
        return SIMD3(Float(cos(e) * cos(a)), Float(cos(e) * sin(a)), Float(sin(e))) * 320
    }
}

/// Uniform block matching `DiscUniforms` in `DiscMetalShaderSource`.
struct DiscUniforms {
    var viewProj: simd_float4x4
    var discModel: simd_float4x4
    var cameraPos: SIMD4<Float>
    var lightPos: SIMD4<Float>
    var field: SIMD4<Float>
    var flags: SIMD4<Float>
    var media: SIMD4<Float>
    var overlay: SIMD4<Float>
}

public enum DiscRendererError: Error, LocalizedError {
    case noDevice
    case pipeline(String)

    public var errorDescription: String? {
        switch self {
        case .noDevice: "Metal is unavailable on this Mac."
        case .pipeline(let m): "Metal pipeline error: \(m)"
        }
    }
}

/// Renders the spectral BD-R disc plus the shaded 3-D overlay. Used by the
/// app's `MTKView` and by the offscreen pipeline test.
public final class DiscRenderer {
    public let device: MTLDevice
    public let queue: MTLCommandQueue
    public let library: MTLLibrary
    let discPipeline: MTLRenderPipelineState
    let meshPipeline: MTLRenderPipelineState
    let discDepthState: MTLDepthStencilState
    let depthState: MTLDepthStencilState
    let sampler: MTLSamplerState
    private struct GPUMeshSlot {
        var positionBuffer: MTLBuffer
        var indexBuffer: MTLBuffer
        var indexCount: Int
    }

    private final class GPULayerRing {
        var identity: MultiviewProjector.PlacedMeshIdentity
        var slots: [GPUMeshSlot]
        var cursor: Int = 0
        var activeSlot: GPUMeshSlot { slots[cursor] }

        init(identity: MultiviewProjector.PlacedMeshIdentity, firstSlot: GPUMeshSlot) {
            self.identity = identity
            self.slots = [firstSlot]
        }
    }

    private(set) var fieldTexture: MTLTexture
    private var fieldTextureRing: [MTLTexture] = []
    private var fieldTextureCursor = 0
    private var activeMeshSlots: [GPUMeshSlot] = []
    private var singleMeshRing: [GPUMeshSlot] = []
    private var singleMeshCursor = 0
    private var cachedLayerRings: [UUID: GPULayerRing] = [:]
    private var fieldRange = SIMD2<Float>(Float(BD.innerRadiusMm), Float(BD.outerRadiusMm))
    private var mediaBand: SIMD2<Float>?
    public var settings = DiscRenderSettings()

    public init(device: MTLDevice, colorFormat: MTLPixelFormat = .bgra8Unorm,
                depthFormat: MTLPixelFormat = .depth32Float, sampleCount: Int = 1) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw DiscRendererError.noDevice }
        self.queue = queue
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: DiscMetalShaderSource.source, options: nil)
        } catch {
            throw DiscRendererError.pipeline("shader compile: \(error)")
        }
        self.library = library
        func function(_ name: String) throws -> MTLFunction {
            guard let f = library.makeFunction(name: name) else { throw DiscRendererError.pipeline("missing \(name)") }
            return f
        }
        let disc = MTLRenderPipelineDescriptor()
        disc.label = "HoloDisc disc"
        disc.vertexFunction = try function(DiscMetalShaderSource.discVertex)
        disc.fragmentFunction = try function(DiscMetalShaderSource.discFragment)
        disc.colorAttachments[0].pixelFormat = colorFormat
        disc.depthAttachmentPixelFormat = depthFormat
        disc.rasterSampleCount = sampleCount
        let mesh = MTLRenderPipelineDescriptor()
        mesh.label = "HoloDisc overlay"
        mesh.vertexFunction = try function(DiscMetalShaderSource.meshVertex)
        mesh.fragmentFunction = try function(DiscMetalShaderSource.meshFragment)
        mesh.colorAttachments[0].pixelFormat = colorFormat
        mesh.colorAttachments[0].isBlendingEnabled = true
        mesh.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        mesh.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        mesh.depthAttachmentPixelFormat = depthFormat
        mesh.rasterSampleCount = sampleCount
        do {
            discPipeline = try device.makeRenderPipelineState(descriptor: disc)
            meshPipeline = try device.makeRenderPipelineState(descriptor: mesh)
        } catch {
            throw DiscRendererError.pipeline("\(error)")
        }
        let discDepth = MTLDepthStencilDescriptor()
        discDepth.depthCompareFunction = .always
        discDepth.isDepthWriteEnabled = false
        guard let discDepthState = device.makeDepthStencilState(descriptor: discDepth) else {
            throw DiscRendererError.pipeline("disc depth state")
        }
        self.discDepthState = discDepthState
        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .less
        depth.isDepthWriteEnabled = true
        guard let depthState = device.makeDepthStencilState(descriptor: depth) else {
            throw DiscRendererError.pipeline("depth state")
        }
        self.depthState = depthState
        let s = MTLSamplerDescriptor()
        s.minFilter = .linear
        s.magFilter = .linear
        s.sAddressMode = .repeat
        s.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: s) else { throw DiscRendererError.pipeline("sampler") }
        self.sampler = sampler
        fieldTexture = try Self.makeFieldTexture(device: device, field: .blank())
    }

    private static func makeFieldTexture(device: MTLDevice, field: HologramField) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: field.angularBins,
                                                         height: field.radialBins, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: d) else { throw DiscRendererError.pipeline("field texture") }
        let bytes = field.textureRGBA()
        bytes.withUnsafeBytes { raw in
            texture.replace(region: MTLRegionMake2D(0, 0, field.angularBins, field.radialBins), mipmapLevel: 0,
                            withBytes: raw.baseAddress!, bytesPerRow: field.angularBins * 4)
        }
        return texture
    }

    public func updateField(_ field: HologramField) {
        let w = field.angularBins, h = field.radialBins
        if fieldTextureRing.first?.width != w || fieldTextureRing.first?.height != h {
            fieldTextureRing.removeAll(keepingCapacity: true)
            fieldTextureCursor = 0
        }
        if fieldTextureRing.count < 3 {
            if let texture = try? Self.makeFieldTexture(device: device, field: field) {
                fieldTextureRing.append(texture)
                fieldTextureCursor = fieldTextureRing.count - 1
                fieldTexture = texture
            }
        } else {
            fieldTextureCursor = (fieldTextureCursor + 1) % fieldTextureRing.count
            let target = fieldTextureRing[fieldTextureCursor]
            let bytes = field.textureRGBA()
            bytes.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                target.replace(region: MTLRegionMake2D(0, 0, w, h),
                               mipmapLevel: 0, withBytes: base, bytesPerRow: w * 4)
            }
            fieldTexture = target
        }
        fieldRange = SIMD2(Float(field.rMinMm), Float(field.rMaxMm))
        mediaBand = field.mediaDesignBand.map { SIMD2(Float($0.lowerBound), Float($0.upperBound)) }
    }

    private func uploadIndexedMesh(_ mesh: TriangleMesh, reusing existing: GPUMeshSlot? = nil) -> GPUMeshSlot? {
        guard !mesh.isEmpty, !mesh.positions.isEmpty, !mesh.indices.isEmpty else { return nil }
        let posBytes = mesh.positions.count * MemoryLayout<SIMD3<Float>>.stride
        let idxBytes = mesh.indices.count * MemoryLayout<UInt32>.stride

        let posBuffer: MTLBuffer
        if let existing, existing.positionBuffer.length >= posBytes {
            posBuffer = existing.positionBuffer
            mesh.positions.withUnsafeBytes { raw in
                if let src = raw.baseAddress {
                    memcpy(posBuffer.contents(), src, posBytes)
                }
            }
        } else {
            let allocBytes = max(posBytes, 256)
            guard let buf = device.makeBuffer(length: allocBytes, options: .storageModeShared) else { return nil }
            mesh.positions.withUnsafeBytes { raw in
                if let src = raw.baseAddress {
                    memcpy(buf.contents(), src, posBytes)
                }
            }
            posBuffer = buf
        }

        let idxBuffer: MTLBuffer
        if let existing, existing.indexBuffer.length >= idxBytes {
            idxBuffer = existing.indexBuffer
            mesh.indices.withUnsafeBytes { raw in
                if let src = raw.baseAddress {
                    memcpy(idxBuffer.contents(), src, idxBytes)
                }
            }
        } else {
            let allocBytes = max(idxBytes, 256)
            guard let buf = device.makeBuffer(length: allocBytes, options: .storageModeShared) else { return nil }
            mesh.indices.withUnsafeBytes { raw in
                if let src = raw.baseAddress {
                    memcpy(buf.contents(), src, idxBytes)
                }
            }
            idxBuffer = buf
        }

        return GPUMeshSlot(positionBuffer: posBuffer, indexBuffer: idxBuffer, indexCount: mesh.indices.count)
    }

    /// Upload overlay geometry (disc mm) as an indexed triangle mesh via direct `memcpy`
    /// into a triple-buffered GPU ring (zero per-vertex Swift array unpacking, tear-free).
    public func updateMesh(_ mesh: TriangleMesh) {
        guard !mesh.isEmpty else {
            activeMeshSlots = []
            return
        }
        let slot: GPUMeshSlot?
        if singleMeshRing.count < 3 {
            slot = uploadIndexedMesh(mesh, reusing: nil)
            if let slot {
                singleMeshRing.append(slot)
                singleMeshCursor = singleMeshRing.count - 1
            }
        } else {
            singleMeshCursor = (singleMeshCursor + 1) % singleMeshRing.count
            slot = uploadIndexedMesh(mesh, reusing: singleMeshRing[singleMeshCursor])
            if let slot { singleMeshRing[singleMeshCursor] = slot }
        }
        activeMeshSlots = slot.map { [$0] } ?? []
    }

    /// Upload per-layer overlay meshes with GPU buffer caching: unchanged layers reuse their
    /// existing `MTLBuffer`s with zero copy, and moved layers rotate through a 3-slot ring.
    public func updateLayerMeshes(_ layers: [MultiviewProjector.PlacedLayerMesh]) {
        guard !layers.isEmpty else {
            cachedLayerRings.removeAll(keepingCapacity: true)
            activeMeshSlots = []
            return
        }
        var nextCache: [UUID: GPULayerRing] = [:]
        nextCache.reserveCapacity(layers.count)
        var slots: [GPUMeshSlot] = []
        slots.reserveCapacity(layers.count)
        for entry in layers {
            guard !entry.mesh.isEmpty else { continue }
            if let ring = cachedLayerRings[entry.layerID] {
                if ring.identity == entry.identity {
                    nextCache[entry.layerID] = ring
                    slots.append(ring.activeSlot)
                    continue
                }
                if ring.slots.count < 3 {
                    if let uploaded = uploadIndexedMesh(entry.mesh, reusing: nil) {
                        ring.slots.append(uploaded)
                        ring.cursor = ring.slots.count - 1
                        ring.identity = entry.identity
                        nextCache[entry.layerID] = ring
                        slots.append(uploaded)
                    }
                } else {
                    let nextCursor = (ring.cursor + 1) % ring.slots.count
                    if let uploaded = uploadIndexedMesh(entry.mesh, reusing: ring.slots[nextCursor]) {
                        ring.slots[nextCursor] = uploaded
                        ring.cursor = nextCursor
                        ring.identity = entry.identity
                        nextCache[entry.layerID] = ring
                        slots.append(uploaded)
                    }
                }
            } else if let uploaded = uploadIndexedMesh(entry.mesh, reusing: nil) {
                let ring = GPULayerRing(identity: entry.identity, firstSlot: uploaded)
                nextCache[entry.layerID] = ring
                slots.append(uploaded)
            }
        }
        cachedLayerRings = nextCache
        activeMeshSlots = slots
    }

    func uniforms(aspect: Float) -> DiscUniforms {
        let s = settings
        let eye = s.eye
        return DiscUniforms(
            viewProj: s.viewProjection(aspect: aspect),
            discModel: s.discModel,
            cameraPos: SIMD4(eye, 1),
            lightPos: SIMD4(s.lamp, 1),
            field: SIMD4(fieldRange.x, fieldRange.y, Float(BD.trackPitchUm), Float(s.periodScale)),
            flags: SIMD4(s.twinOrders ? 1 : 0, s.dvdGlare ? 1 : 0, Float(CarrierLibrary.darkField.periodUm), Float(s.time)),
            media: SIMD4(mediaBand?.x ?? 0, mediaBand?.y ?? 0, mediaBand == nil ? 0 : 1, Float(s.overlayLiftMm)),
            overlay: SIMD4(0.94, 0, 0, 0)
        )
    }

    /// Encode the disc + overlay into an existing render pass.
    public func encode(_ encoder: MTLRenderCommandEncoder, aspect: Float) {
        var u = uniforms(aspect: aspect)
        encoder.setDepthStencilState(discDepthState)
        encoder.setRenderPipelineState(discPipeline)
        encoder.setVertexBytes(&u, length: MemoryLayout<DiscUniforms>.stride, index: 1)
        encoder.setFragmentBytes(&u, length: MemoryLayout<DiscUniforms>.stride, index: 1)
        encoder.setFragmentTexture(fieldTexture, index: 0)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        if settings.showOverlay, !activeMeshSlots.isEmpty {
            encoder.setDepthStencilState(depthState)
            encoder.setRenderPipelineState(meshPipeline)
            encoder.setVertexBytes(&u, length: MemoryLayout<DiscUniforms>.stride, index: 1)
            encoder.setFragmentBytes(&u, length: MemoryLayout<DiscUniforms>.stride, index: 1)
            for slot in activeMeshSlots {
                encoder.setVertexBuffer(slot.positionBuffer, offset: 0, index: 0)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: slot.indexCount, indexType: .uint32,
                                              indexBuffer: slot.indexBuffer, indexBufferOffset: 0)
            }
        }
    }

    public static let clearColor = MTLClearColor(red: 0x07 / 255.0, green: 0x08 / 255.0, blue: 0x0B / 255.0, alpha: 1)

    /// Render one frame into a fresh BGRA texture and read it back.
    public func renderOffscreen(width: Int, height: Int) throws -> [UInt8] {
        let cd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height,
                                                          mipmapped: false)
        cd.usage = [.renderTarget, .shaderRead]
        cd.storageMode = .shared
        let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: width, height: height,
                                                          mipmapped: false)
        dd.usage = .renderTarget
        dd.storageMode = .private
        guard let color = device.makeTexture(descriptor: cd), let depth = device.makeTexture(descriptor: dd),
              let buffer = queue.makeCommandBuffer() else { throw DiscRendererError.pipeline("offscreen targets") }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = Self.clearColor
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else {
            throw DiscRendererError.pipeline("encoder")
        }
        encoder.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(width), height: Double(height), znear: 0, zfar: 1))
        encode(encoder, aspect: Float(width) / Float(height))
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        if let error = buffer.error { throw DiscRendererError.pipeline("\(error)") }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { raw in
            color.getBytes(raw.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        return pixels
    }
}
