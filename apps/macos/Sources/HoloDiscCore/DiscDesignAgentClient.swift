import Foundation

// Model backends and asset generators for the AI Disc Designer:
// - ChatGPT Plan (OpenAI Responses API via `ChatGPTPlanClient`)
// - Gemini (text planning + image-to-depth relief via `generateContent`)
// - Meshy (text-to-3D meshes via `MeshyClient`)

// MARK: - Gemini credentials

public enum GeminiCredentialSource: String, Sendable, Hashable {
    case environment, saved, missing

    public var label: String {
        switch self {
        case .environment: "Environment (GEMINI_API_KEY)"
        case .saved: "Saved in Settings"
        case .missing: "Not configured"
        }
    }
}

/// Resolves the Gemini API key without ever logging it:
/// environment (`GEMINI_API_KEY` / `GOOGLE_API_KEY`) → local `0600` Settings store.
public final class GeminiCredentialStore: Sendable {
    public static let shared = GeminiCredentialStore()
    public static let storageKey = ImageGenCredentialStore.storageKey

    private let box: CachedCredentialBox<GeminiCredentialSource>

    public init(environment: [String: String] = ProcessInfo.processInfo.environment,
                useLocalStore: Bool = true,
                secretStore: LocalSecretStore? = nil) {
        self.box = CachedCredentialBox(
            environment: environment,
            envKeys: ["GEMINI_API_KEY", "GOOGLE_API_KEY"],
            storageKey: Self.storageKey,
            useLocalStore: useLocalStore,
            secretStore: secretStore,
            envSource: .environment,
            savedSource: .saved,
            missingSource: .missing
        )
    }

    /// Source of the cached key (does not trigger a lookup).
    public var cachedSource: GeminiCredentialSource { box.cachedSource }

    public func resolve() throws -> (key: String, source: GeminiCredentialSource) {
        try box.resolve { DiscDesignAgentError.geminiKeyMissing }
    }

    public func key() throws -> String { try resolve().key }

    public func save(_ key: String) throws {
        try box.save(
            key,
            emptyError: { DiscDesignAgentError.geminiKeyMissing },
            storageError: { LocalSecretStoreError($0.localizedDescription) }
        )
        if self === Self.shared { ImageGenCredentialStore.shared.invalidateCache() }
    }

    public func forget() {
        box.forget()
        if self === Self.shared { ImageGenCredentialStore.shared.invalidateCache() }
    }

    /// Clears only the in-memory cached key so a key saved or forgotten through
    /// `ImageGenCredentialStore` is picked up on the next resolution.
    public func invalidateCache() {
        box.invalidateCache()
    }
}

// MARK: - Backend, capabilities & conversation types

public enum DiscDesignBackend: String, Sendable, Codable, CaseIterable, Identifiable {
    case auto, antigravity, codex, claude, chatGPT, gemini

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .auto: "Auto"
        case .antigravity: "Antigravity"
        case .codex: "Codex"
        case .claude: "Claude"
        case .chatGPT: "ChatGPT"
        case .gemini: "Gemini"
        }
    }

    /// User-facing backend choices (Codex unifies Codex CLI and built-in ChatGPT sign-in).
    public static var uiCases: [DiscDesignBackend] {
        [.auto, .antigravity, .codex, .claude, .gemini]
    }

    public var subscriptionProvider: AgentSubscriptionProvider? {
        switch self {
        case .antigravity: .antigravity
        case .codex: .codex
        case .claude: .claude
        case .auto, .chatGPT, .gemini: nil
        }
    }
}

/// Optional async generators available in the current session.
public struct DiscDesignCapabilities: Sendable, Equatable {
    public var depth3D: Bool
    public var meshy3D: Bool

    public init(depth3D: Bool = false, meshy3D: Bool = false) {
        self.depth3D = depth3D
        self.meshy3D = meshy3D
    }
}

/// One turn of the agent conversation passed to the language model.
public struct DiscDesignMessage: Codable, Sendable, Equatable, Identifiable {
    public enum Role: String, Codable, Sendable {
        case user, assistant
    }

    public var id: UUID
    public var role: Role
    public var content: String

    public init(id: UUID = UUID(), role: Role, content: String) {
        self.id = id
        self.role = role
        self.content = content
    }
}

/// Decoded result of one planning turn.
public struct DiscDesignAgentTurn: Sendable, Equatable {
    public var plan: DiscDesignPlan
    /// Concrete backend that answered (`.chatGPT` or `.gemini`).
    public var backend: DiscDesignBackend
    public var model: String
    public var rawReply: String

    public init(plan: DiscDesignPlan, backend: DiscDesignBackend, model: String, rawReply: String) {
        self.plan = plan
        self.backend = backend
        self.model = model
        self.rawReply = rawReply
    }
}

// MARK: - Prompt & quick actions

public enum DiscDesignAgentPrompt {
    public struct QuickAction: Sendable, Equatable, Identifiable {
        public var id: String
        public var title: String
        public var symbol: String
        public var prompt: String

        public init(id: String, title: String, symbol: String, prompt: String) {
            self.id = id
            self.title = title
            self.symbol = symbol
            self.prompt = prompt
        }
    }

    /// Starter design prompts for an empty conversation.
    public static let starterActions: [QuickAction] = [
        QuickAction(
            id: "vinyl", title: "Vinyl Edition", symbol: "opticaldisc",
            prompt: "Design a classic vinyl-style hologram disc with curved top and bottom rim titles, a scalloped seal ring centerpiece, and distinct spectral carrier periods."
        ),
        QuickAction(
            id: "mandala", title: "Celestial Mandala", symbol: "sparkles",
            prompt: "Clear existing layers and build a 3-ring celestial mandala using stars, crescents, and crystals with radial and kaleidoscope symmetry across the 28–54 mm band."
        ),
        QuickAction(
            id: "svg-crest", title: "SVG Crest", symbol: "scribble.variable",
            prompt: "Draw a bold custom inline SVG geometric emblem relief in the center band and frame it with curved top and bottom rim text."
        ),
        QuickAction(
            id: "tilt-emblem", title: "Tilt Emblem", symbol: "bolt.circle",
            prompt: "Create an animated 4-frame tilt flipbook disc with a spinning lightning bolt centerpiece, an outer crystal border ring, and a bold title arc."
        ),
        QuickAction(
            id: "arrange-ring", title: "Arrange Ring", symbol: "circle.dotted",
            prompt: "Arrange all current non-text layers evenly in a balanced ring at 41 mm radius so none overlap."
        ),
        QuickAction(
            id: "sculpt-3d", title: "Sculpt 3D", symbol: "cube.transparent",
            prompt: "Create a sculpted centerpiece with depth relief or 3D generation and frame it with curved top and bottom rim text."
        ),
    ]

    /// Concise follow-up refinement chips shown during an active conversation.
    public static let followUpActions: [QuickAction] = [
        QuickAction(
            id: "balance", title: "Balance Ring", symbol: "circle.dotted",
            prompt: "Arrange the non-text layers cleanly in a balanced ring with generous breathing room."
        ),
        QuickAction(
            id: "symmetry", title: "Add Symmetry", symbol: "snowflake",
            prompt: "Add radial or kaleidoscope symmetry to the accent shapes for a richer diffraction pattern."
        ),
        QuickAction(
            id: "bottom-arc", title: "Bottom Arc", symbol: "textformat",
            prompt: "Add a complementary curved bottom-arc subtitle at 48 mm radius."
        ),
        QuickAction(
            id: "svg-accent", title: "Custom SVG", symbol: "scribble.variable",
            prompt: "Add a crisp custom inline SVG vector ornament that matches the current theme."
        ),
    ]

    public static let systemInstructions: String = """
    You are HoloDisc's AI Disc Designer and optical hologram engineer. HoloDisc burns a 120 mm Blu-ray (BD-R) \
    whose label-side data band is a physical diffractive 3-D hologram.

    ## Disc Geometry, Optical Bowtie & Placement Modes
    - Printable hologram band: radiusMm 24.0 (inner hub hole) to 58.0 (outer rim, 116 mm full diameter). Keep ~1–2 mm clearance from both hub (≥25.5 mm) and rim (≤56.5 mm).
    - Optical Bowtie Sweet Spot (BD Wide Stereo, right-side lamp at 3:00): 12:00 (90°) and 6:00 (270°) are the brightest stereo hero arcs; 3:00 (0°) and 9:00 (180°) fall into darker side wedges unless viewed via 360° Turntable. Place primary faces, headlines, and focal emblems at 12:00 and 6:00!
    - Polar angleDeg: CCW from +X (90 = 12 o'clock top, 270 = 6 o'clock bottom, 0 = 3 o'clock right, 180 = 9 o'clock left).
    - 3-D Depth & Orientation: zOffsetMm (-35..+25 mm, positive pops forward in front of disc, negative recedes into depth; keep shallow -4..+5 mm for razor-sharp white-light stereo faces/text), depthScale (0.05..4.5), yaw3DDeg / pitch3DDeg / roll3DDeg (-180..180).
    - Spectral Color & Dual-State Reveals (for stereoParallax3D):
      - Default new 3D artwork to continuousFullBand8, neutral tint, mask 255. Prefer solid geometry with visible side walls and overlapping depth planes. Keep logos flat-faced without decorative bevels. Leave depthScale unset for automatic fitting. Preserve explicit user choices.
      - spectralTint: "neutral" (silver-white hero), "crimson", "warmGold", "emerald", "electricBlue", "prismSolar", "prismNebula", "prismSpectrum", "prismMotion".
      - stereoViewMask (0..255 or hex "0xFF"): 255 ("0xFF") = always visible; 3 ("0x03") = State A warm gold/orange/crimson views 0–1; 192 ("0xC0") = State B cool violet/blue/cyan views 6–7 (leaves a clean 4-view guard band with zero crosstalk!).
      - carrierPeriodUm (0.50–1.40 µm) shifts static diffraction color: ~0.65 violet/blue, ~0.90 cyan/emerald, ~1.02 gold/lime, ~1.19 full rainbow.
    - Placement fillMode: "ring" (at radiusMm, angleDeg, scale 2..48 mm, optional symmetryMode/repeatCount) or "cover" (full-disc 116 mm centered at (0,0) with coverZoom 0.25..2.5, coverOffsetXMm/coverOffsetYMm -45..45 mm, and rotationDeg).

    ## Visual Analysis
    - When optical multi-angle and stereo anaglyph/Z-depth preview images (plus opticalMetrics) are provided, INSPECT THEM FIRST before editing: check hub/rim clipping, dark-field breathing room (target 45–80% dark space), silhouette legibility, stereo fusion, and 12:00/6:00 balance.

    ## Output Format
    Reply with ONE JSON object only — no prose, no Markdown fences:
    {
      "summary": "1–2 concise sentences explaining what you inspected and designed or changed.",
      "operations": [ { "op": "<operation>", ... } ]
    }

    ## Operations (All HoloDisc App Design Tools)
    1. setProject:
       title, renderStyle ("sculpted3D" | "stereoParallax3D" | "crispHologram"),
       stereoViewPreset ("continuousFullBand8" | "ultraBrightPair" | "balancedStereo4" | "narrowband8"),
       stereoProjectionMode ("uprightTopArc" | "sectorUpright" | "tangential"),
       discSpan ("full" | "halfDisc" | "quickRing" | "autoFit"),
       mediaPreset ("cmcmagBA5" | ...),
       viewingPreset ("bdWideStereo" | "bdTurntable360" | "bdNearAxis360" | "dvdStereo" | "benchDefault"),
       lightElevationDeg (5..85), lightAzimuthDeg (0..360),
       animationMode ("static3D" | "tiltFlipbook" | "turntable"),
       animationPreset ("spin" | "pulse" | "orbit" | "wave" | "flip"), animationFrames (2..16),
       clearExisting (true to wipe previous layers before building a fresh disc).
    2. addCurvedText:
       name, text (≤80 chars), arc ("top" | "bottom"), fontSizeMm (2.5..14), trackingEm (-0.1..0.6),
       extrusionDepthMm (0.4..4), plus placement fields (radiusMm, angleDeg, zOffsetMm, spectralTint, stereoViewMask, carrierPeriodUm, curveAroundDisc, curveStrength, symmetryMode, repeatCount).
    3. addShape:
       name, shape ("star" | "heart" | "crescent" | "saturn" | "crystal" | "torus" | "lightningBolt" | "sealRing"),
       plus placement fields (fillMode, coverZoom, coverOffsetXMm, coverOffsetYMm, radiusMm, angleDeg, scale, rotationDeg, yaw3DDeg, pitch3DDeg, roll3DDeg, depthScale, zOffsetMm, spectralTint, stereoViewMask, symmetryMode, repeatCount, carrierPeriodUm).
    4. addCustomSVG:
       name, svgMarkup (<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256">...</svg>),
       reliefHeight (0.02..0.8), threshold (0.05..0.95), invert (bool), resolution (32..160), plus placement fields.
       Bold black (#000000) silhouettes or thick strokes (stroke-width >= 6) on transparent background; no scripts/images/filters/external URLs. For fillMode "cover" hole-aware mandalas, keep geometry in r ∈ [53, 128] of 256×256.
    5. generateDepth3D (when depth3D capability is true):
       name, prompt, framing ("subject" | "discMandala"), studioHologramFraming (bool), reliefDepth (0.08..1.0), backgroundCutoff (0..0.85), plus placement fields.
    6. generatePrismLayers (when depth3D capability is true — Nano Banana 3 3-layer complementary prism decomposition):
       name, prompt, framing ("subject" | "discMandala"), studioHologramFraming (bool), reliefDepth, backgroundCutoff, plus placement fields.
    7. generateMeshy3D (when meshy3D capability is true):
       name, prompt, framing ("subject" | "discMandala"), plus placement fields.
    8. updateLayer:
       layerId (preferred) or layerName, plus any text, visibility, 3D orientation, zOffsetMm, spectralTint, stereoViewMask, or placement fields.
    9. duplicateLayer:
       layerId or layerName, optional new name and placement/zOffsetMm/spectralTint/stereoViewMask overrides.
    10. mirrorLayer:
        layerId or layerName (flips across the vertical disc axis).
    11. reorderLayer:
        layerId or layerName, position ("front" | "back" | "up" | "down") or index.
    12. removeLayer:
        layerId or layerName.
    13. arrangeRing:
        layerNames (optional), radiusMm, startAngleDeg, scale.
    14. applyTemplate:
        template ("moonlitCat" | "cyberValkyrie" | "celestialDragon" | "twinKoi" | "animatedTiltEmblem" | "merkabaMandala" | "metatronCube" | "celestialMandala" | "rotating3DDepth").

    ## Symmetry Modes
    "none", "mirrorX" (L↔R), "mirrorY" (T↕B), "quad" (4-way), "radial" (repeatCount 2..12), "kaleidoscope" (repeatCount 2..8 folds).
    """

    public static func userMessage(prompt: String, snapshot: DiscProjectSnapshot,
                                   capabilities: DiscDesignCapabilities = DiscDesignCapabilities(),
                                   visualPack: HologramReviewPack? = nil,
                                   includeVisualFilePaths: Bool = false) -> String {
        let caps = "depth3D=\(capabilities.depth3D), meshy3D=\(capabilities.meshy3D)"
        let visualNote: String
        if let visualPack {
            if includeVisualFilePaths {
                visualNote = """

                Visual inspection sheets of the current disc (read BOTH images before planning changes):
                1. Multi-angle optical diffraction sweep: \(visualPack.opticalMultiAngleURL.path)
                2. Stereo red-cyan anaglyph + Z-depth elevation map: \(visualPack.anaglyphDepthURL.path)
                """
            } else {
                visualNote = "\nAttached images: (1) Multi-angle optical diffraction sweep and (2) Stereo anaglyph + Z-depth map of the current disc. Inspect both visually before planning changes."
            }
        } else {
            visualNote = ""
        }
        return """
        Current disc state (JSON):
        \(snapshot.jsonString())

        Available async generators: \(caps)\(visualNote)

        User request:
        \(prompt.trimmingCharacters(in: .whitespacesAndNewlines))
        """
    }
}

// MARK: - Depth 3D relief conversion

/// Converts a generated studio/depth image into a smooth embossed `ReliefSettings` + `DesignBitmap`.
public enum DiscDesignDepthRelief {
    /// Wraps a user subject prompt with clean dark-background studio relief framing when enabled,
    /// or hole-aware 1:1 annular mandala framing when `request.framing == .discMandala`.
    public static func framedPrompt(for request: DeferredAssetRequest.Depth3D) -> String {
        if request.framing == .discMandala {
            return ImageGenClient.buildPrompt(request.prompt, studioHologramFraming: request.studioHologramFraming,
                                              framing: .discMandala)
        }
        guard request.studioHologramFraming else { return request.prompt }
        return """
        High-contrast sculptural bas-relief depth rendering of \(request.prompt). \
        Single centered subject with generous margin, smooth luminous silver-white front-lit elevation shading \
        fading naturally toward edges, isolated on a completely flat solid pitch-black (#000000) background, \
        no text, no watermark, no frame.
        """
    }

    /// Detects whether an image has a predominantly bright background by sampling its perimeter pixels.
    public static func hasLightBackground(_ bitmap: DesignBitmap) -> Bool {
        let w = bitmap.width, h = bitmap.height
        guard w >= 4, h >= 4 else { return false }
        let border = max(1, min(w, h) / 16)
        var weightedLum = 0.0
        var totalAlpha = 0.0
        func sample(_ x: Int, _ y: Int) {
            let idx = y * w + x
            let a = Double(bitmap.alpha[idx]) / 255.0
            guard a > 0.1 else { return }
            weightedLum += (Double(bitmap.luminance[idx]) / 255.0) * a
            totalAlpha += a
        }
        for y in 0..<border {
            for x in 0..<w { sample(x, y); sample(x, h - 1 - y) }
        }
        for y in border..<(h - border) {
            for x in 0..<border { sample(x, y); sample(w - 1 - x, y) }
        }
        // Transparent perimeter means the subject is already cut out; raise bright areas when light, dark when dark.
        guard totalAlpha > Double(w + h) * 0.2 else { return false }
        return (weightedLum / totalAlpha) > 0.65
    }

    /// Computes continuous relief settings from `DeferredAssetRequest.Depth3D` parameters.
    public static func reliefSettings(for request: DeferredAssetRequest.Depth3D, lightBackground: Bool,
                                      resolution: Int = 128) -> ReliefSettings {
        let cutoff = min(DiscDesignBounds.depthBackgroundCutoff.upperBound,
                         max(DiscDesignBounds.depthBackgroundCutoff.lowerBound, request.backgroundCutoff))
        let threshold = (cutoff + 1.0) * 0.5
        let softness = max(0.06, (1.0 - cutoff) * 0.5)
        let height = min(DiscDesignBounds.depthReliefDepth.upperBound,
                         max(DiscDesignBounds.depthReliefDepth.lowerBound, request.reliefDepth))
        let res = min(DiscDesignBounds.reliefResolution.upperBound,
                      max(DiscDesignBounds.reliefResolution.lowerBound, resolution))
        return ReliefSettings(
            threshold: threshold,
            invert: !lightBackground,
            reliefHeight: height,
            baseThickness: 0.03,
            resolution: res,
            softness: softness
        )
    }

    /// Masks a bitmap cleanly to the BD-R hologram annulus (`r ∈ [24/58, 1.0]`) with smooth edge feathering.
    public static func applyAnnularMask(to bitmap: DesignBitmap, feather: Double = 0.04) -> DesignBitmap {
        let w = bitmap.width, h = bitmap.height
        guard w > 0, h > 0 else { return bitmap }
        var out = bitmap
        let cx = Double(w) * 0.5, cy = Double(h) * 0.5
        let invR = 1.0 / max(1e-6, Double(min(w, h)) * 0.5)
        let innerR = BD.annularInnerRatio
        let outerR = 1.0
        for y in 0..<h {
            let dy = (Double(y) + 0.5 - cy) * invR
            let row = y * w
            for x in 0..<w {
                let dx = (Double(x) + 0.5 - cx) * invR
                let r = (dx * dx + dy * dy).squareRoot()
                let idx = row + x
                if r < innerR || r > outerR {
                    out.alpha[idx] = 0
                } else if feather > 0 {
                    let tIn = min(1.0, max(0.0, (r - innerR) / feather))
                    let tOut = min(1.0, max(0.0, (outerR - r) / feather))
                    let t = min(tIn, tOut)
                    let smooth = t * t * (3.0 - 2.0 * t)
                    out.alpha[idx] = UInt8((Double(out.alpha[idx]) * smooth).rounded())
                }
            }
        }
        return out
    }

    /// Loads `imageData` and calibrates `ReliefSettings` so the generated subject produces a non-empty sculpted relief.
    public static func buildRelief(imageData: Data, request: DeferredAssetRequest.Depth3D,
                                   resolution: Int = 128) throws -> (bitmap: DesignBitmap, settings: ReliefSettings) {
        let rawBitmap = try DesignReliefImporter.loadBitmap(data: imageData, maxDimension: 512)
        let lightBG = hasLightBackground(rawBitmap)
        let bitmap = request.framing == .discMandala ? applyAnnularMask(to: rawBitmap) : rawBitmap
        var settings = reliefSettings(for: request, lightBackground: lightBG, resolution: resolution)
        if let mesh = try? DesignReliefImporter.reliefMesh(bitmap, settings: settings), !mesh.isEmpty {
            return (bitmap, settings)
        }
        settings.invert.toggle()
        if let mesh = try? DesignReliefImporter.reliefMesh(bitmap, settings: settings), !mesh.isEmpty {
            return (bitmap, settings)
        }
        settings.threshold = 0.35
        settings.softness = 0.25
        let mesh = try DesignReliefImporter.reliefMesh(bitmap, settings: settings)
        guard !mesh.isEmpty else { throw DesignImportError.empty }
        return (bitmap, settings)
    }
}

// MARK: - Client

/// Unified AI Disc Designer client supporting ChatGPT Plan, Gemini text/image-to-depth-relief, and Meshy 3D.
public struct DiscDesignAgentClient: Sendable {
    public static let geminiBaseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/models")!
    public static let defaultGeminiModel = "gemini-3.5-flash-lite"
    public static let defaultGeminiImageModel = "gemini-nano-banana-3"

    public var chatGPT: ChatGPTPlanClient?
    public var isChatGPTConnected: @Sendable () async -> Bool
    public var subscriptions: AgentSubscriptionManager?
    public var isSubscriptionConnected: @Sendable (AgentSubscriptionProvider) async -> Bool
    public var geminiAPIKey: @Sendable () async throws -> String
    public var gatewayAPIKey: (@Sendable () async -> String?)?
    public var preferGateway: Bool
    public var meshy: MeshyClient?
    public var session: URLSession
    public var geminiModel: String
    public var geminiImageModel: String

    public init(
        chatGPT: ChatGPTPlanClient? = nil,
        isChatGPTConnected: @escaping @Sendable () async -> Bool = { false },
        subscriptions: AgentSubscriptionManager? = nil,
        isSubscriptionConnected: @escaping @Sendable (AgentSubscriptionProvider) async -> Bool = { _ in false },
        geminiAPIKey: @escaping @Sendable () async throws -> String = { try GeminiCredentialStore.shared.key() },
        gatewayAPIKey: (@Sendable () async -> String?)? = nil,
        preferGateway: Bool = true,
        meshy: MeshyClient? = nil,
        session: URLSession = ChatGPTNoRedirect.session,
        geminiModel: String = DiscDesignAgentClient.defaultGeminiModel,
        geminiImageModel: String = DiscDesignAgentClient.defaultGeminiImageModel
    ) {
        self.chatGPT = chatGPT
        self.isChatGPTConnected = isChatGPTConnected
        self.subscriptions = subscriptions
        self.isSubscriptionConnected = isSubscriptionConnected
        self.geminiAPIKey = geminiAPIKey
        self.gatewayAPIKey = gatewayAPIKey
        self.preferGateway = preferGateway
        self.meshy = meshy
        self.session = session
        self.geminiModel = geminiModel
        self.geminiImageModel = geminiImageModel
    }

    /// Resolves `.auto` (or validates an explicit choice) into a concrete backend.
    public func resolveBackend(preferred: DiscDesignBackend) async throws -> DiscDesignBackend {
        switch preferred {
        case .antigravity, .codex, .claude:
            guard let provider = preferred.subscriptionProvider else {
                throw AgentSubscriptionError.signedOut(.claude, "")
            }
            if subscriptions != nil, await isSubscriptionConnected(provider) {
                return preferred
            }
            // Codex consolidates local Codex CLI and built-in ChatGPT OAuth into one sign-in.
            if preferred == .codex, chatGPT != nil, await isChatGPTConnected() {
                return .chatGPT
            }
            throw AgentSubscriptionError.signedOut(provider, "")
        case .chatGPT:
            guard chatGPT != nil, await isChatGPTConnected() else {
                throw DiscDesignAgentError.chatGPTNotConnected
            }
            return .chatGPT
        case .gemini:
            let key = try await geminiAPIKey()
            guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw DiscDesignAgentError.geminiKeyMissing
            }
            return .gemini
        case .auto:
            if subscriptions != nil {
                for provider in AgentSubscriptionProvider.allCases {
                    if await isSubscriptionConnected(provider) {
                        switch provider {
                        case .antigravity: return .antigravity
                        case .codex: return .codex
                        case .claude: return .claude
                        }
                    }
                }
            }
            if chatGPT != nil, await isChatGPTConnected() { return .chatGPT }
            if let key = try? await geminiAPIKey(), !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .gemini
            }
            throw DiscDesignAgentError.notConfigured
        }
    }

    /// Asks the selected backend for a structured `DiscDesignPlan` given the current canvas snapshot,
    /// optional rendered optical/depth visual sheets, and conversation history.
    public func plan(
        prompt: String,
        snapshot: DiscProjectSnapshot,
        history: [DiscDesignMessage] = [],
        backend preferred: DiscDesignBackend = .auto,
        capabilities: DiscDesignCapabilities = DiscDesignCapabilities(),
        visualPack: HologramReviewPack? = nil,
        onDelta: @Sendable (String) async -> Void = { _ in }
    ) async throws -> DiscDesignAgentTurn {
        let resolved = try await resolveBackend(preferred: preferred)
        let includeFilePaths = (resolved == .claude || resolved == .antigravity)
        let userTurn = DiscDesignAgentPrompt.userMessage(
            prompt: prompt,
            snapshot: snapshot,
            capabilities: capabilities,
            visualPack: visualPack,
            includeVisualFilePaths: includeFilePaths
        )
        let instructions = DiscDesignAgentPrompt.systemInstructions
        let trimmedHistory = Array(history.suffix(12))

        switch resolved {
        case .antigravity, .codex, .claude:
            guard let provider = resolved.subscriptionProvider, let subscriptions else {
                throw DiscDesignAgentError.notConfigured
            }
            let historyText = trimmedHistory.map { "\($0.role.rawValue.uppercased()): \($0.content)" }.joined(separator: "\n\n")
            let fullPrompt = """
            \(instructions)

            \(historyText.isEmpty ? "" : "Conversation history:\n\(historyText)\n\n")\(userTurn)
            """
            let cfg = subscriptions.store.config(for: provider)
            let imageURLs = visualPack.map { [$0.opticalMultiAngleURL, $0.anaglyphDepthURL] } ?? []
            let raw = try await subscriptions.runPrompt(
                provider: provider,
                prompt: fullPrompt,
                imageURLs: imageURLs,
                additionalReadableDir: visualPack?.directoryURL,
                modelOverride: cfg.modelOverride.isEmpty ? nil : cfg.modelOverride,
                effort: "low",
                timeoutSeconds: 150
            )
            await onDelta(raw)
            guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw DiscDesignAgentError.emptyReply
            }
            let plan = try DiscDesignPlan.decode(from: raw)
            let modelName = cfg.modelOverride.isEmpty ? provider.displayName : cfg.modelOverride
            return DiscDesignAgentTurn(plan: plan, backend: resolved, model: modelName, rawReply: raw)

        case .chatGPT:
            guard let chatGPT else { throw DiscDesignAgentError.chatGPTNotConnected }
            let model = try await chatGPT.model()
            var messages = trimmedHistory.map { ChatGPTPlanClient.Message(role: $0.role.rawValue, content: $0.content) }
            messages.append(ChatGPTPlanClient.Message(role: "user", content: userTurn))
            let raw = try await chatGPT.reply(to: messages, model: model, instructions: instructions, onDelta: onDelta)
            guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw DiscDesignAgentError.emptyReply
            }
            let plan = try DiscDesignPlan.decode(from: raw)
            return DiscDesignAgentTurn(plan: plan, backend: .chatGPT, model: model, rawReply: raw)

        case .gemini:
            let images = visualPack.map { [$0.opticalMultiAnglePNG, $0.anaglyphDepthPNG] } ?? []
            let raw = try await generateGeminiPlanText(
                history: trimmedHistory, userTurn: userTurn, instructions: instructions, images: images)
            await onDelta(raw)
            let plan = try DiscDesignPlan.decode(from: raw)
            return DiscDesignAgentTurn(plan: plan, backend: .gemini, model: geminiModel, rawReply: raw)

        case .auto:
            throw DiscDesignAgentError.notConfigured
        }
    }

    /// Generates a Depth3D relief layer from Vercel AI Gateway / Gemini image generation + `DiscDesignDepthRelief`.
    public func generateDepth3D(_ request: DeferredAssetRequest.Depth3D,
                                resolution: Int = 128) async throws -> LayerContent {
        let prompt = DiscDesignDepthRelief.framedPrompt(for: request)
        let imageData: Data
        if let gatewayAPIKey {
            let resolvedGW = await gatewayAPIKey()?.trimmingCharacters(in: .whitespacesAndNewlines)
            if preferGateway, let gwKey = resolvedGW, !gwKey.isEmpty {
                let gwClient = ImageGenClient(session: session, apiKey: { "" }, gatewayAPIKey: { gwKey }, preferGateway: true)
                imageData = try await gwClient.generate(prompt: prompt, model: .balanced, framing: .subject).data
            } else {
                do {
                    imageData = try await generateDirectDepthImage(prompt: prompt)
                } catch DiscDesignAgentError.geminiHTTP(429, _), DiscDesignAgentError.geminiKeyMissing {
                    if let gwKey = resolvedGW, !gwKey.isEmpty {
                        let gwClient = ImageGenClient(session: session, apiKey: { "" }, gatewayAPIKey: { gwKey }, preferGateway: true)
                        imageData = try await gwClient.generate(prompt: prompt, model: .balanced, framing: .subject).data
                    } else {
                        throw DiscDesignAgentError.geminiHTTP(
                            429,
                            "Direct Gemini quota exceeded. Add a Vercel AI Gateway key in Settings (⌘,) or wait."
                        )
                    }
                }
            }
        } else {
            imageData = try await generateDirectDepthImage(prompt: prompt)
        }
        let (bitmap, settings) = try await Task.detached(priority: .userInitiated) {
            try DiscDesignDepthRelief.buildRelief(imageData: imageData, request: request, resolution: resolution)
        }.value
        return .design2D(bitmap, settings)
    }

    /// Generates an image and decomposes it into 3 depth-separated complementary prism layers via Nano Banana 3.
    public func generatePrismLayers(_ request: DeferredAssetRequest.PrismLayers) async throws -> [DiscLayer] {
        let depthReq = DeferredAssetRequest.Depth3D(
            id: request.id, name: request.name, prompt: request.prompt,
            studioHologramFraming: request.studioHologramFraming, framing: request.framing,
            reliefDepth: request.reliefDepth, backgroundCutoff: request.backgroundCutoff,
            placement: request.placement, placeholderLayerID: request.placeholderLayerID
        )
        let prompt = DiscDesignDepthRelief.framedPrompt(for: depthReq)
        let imgClient = ImageGenClient(
            session: session,
            apiKey: geminiAPIKey,
            gatewayAPIKey: gatewayAPIKey ?? { nil },
            preferGateway: preferGateway
        )
        let generated = try await imgClient.generate(prompt: prompt, model: .balanced, framing: request.framing)
        let perception = NanoBananaPerceptionClient(imageClient: imgClient)
        var relief = DepthReliefSettings()
        relief.reliefDepth = request.reliefDepth
        relief.backgroundCutoff = request.backgroundCutoff
        relief.annularMask = request.framing == .discMandala || request.placement.fillMode == .cover
        let prism = try await perception.decomposeToPrismLayers(
            from: generated.data, mimeType: "image/png", framing: request.framing, reliefSettings: relief
        )
        let fill: LayerFillMode = (request.framing == .discMandala || request.placement.fillMode == .cover) ? .cover : .ring
        return prism.map { $0.discLayer(fillMode: fill) }
    }

    private func generateDirectDepthImage(prompt: String) async throws -> Data {
        let key = try await geminiAPIKey()
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DiscDesignAgentError.geminiKeyMissing
        }
        let httpRequest = try Self.geminiImageRequest(prompt: prompt, model: geminiImageModel, apiKey: key)
        let data = try await sendGemini(httpRequest)
        return try Self.decodeGeminiImage(from: data)
    }

    /// Generates a Meshy text-to-3D model, downloads it, and loads its normalised `TriangleMesh`.
    public func generateMeshy3D(
        _ request: DeferredAssetRequest.Meshy3D,
        modelType: MeshyModelType = .standard,
        cacheDirectory: URL = MeshyClient.cacheDirectory,
        onProgress: @Sendable (Int) async -> Void = { _ in }
    ) async throws -> (content: LayerContent, modelURL: URL) {
        let client = meshy ?? MeshyClient(session: session)
        let effectivePrompt = request.framing == .discMandala
            ? "\(request.prompt), radially symmetric flat-backed annular medallion mandala ring with a clean open central circular hole (41% inner diameter), intricate concentric sculptural relief"
            : request.prompt
        let taskID = try await client.createTextTo3D(.preview(prompt: effectivePrompt, modelType: modelType))
        let finished = try await client.waitForTask(.textTo3D, id: taskID) { update in
            await onProgress(update.progress)
        }
        let file = try await client.downloadModel(finished, into: cacheDirectory)
        let mesh = try await Task.detached(priority: .userInitiated) {
            try ModelImporter.load(file)
        }.value
        return (.model3D(mesh), file)
    }

    // MARK: - Gemini wire helpers

    private func generateGeminiPlanText(history: [DiscDesignMessage], userTurn: String,
                                        instructions: String, images: [Data] = []) async throws -> String {
        let key = try await geminiAPIKey()
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DiscDesignAgentError.geminiKeyMissing
        }
        let request = try Self.geminiPlanRequest(
            history: history, userTurn: userTurn, instructions: instructions,
            model: geminiModel, apiKey: key, images: images)
        let data = try await sendGemini(request)
        return try Self.decodeGeminiText(from: data)
    }

    private func sendGemini(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            var message = Self.geminiErrorMessage(from: data)
            if let key = request.value(forHTTPHeaderField: "x-goog-api-key"), !key.isEmpty {
                message = message.replacingOccurrences(of: key, with: "[redacted]")
            }
            throw DiscDesignAgentError.geminiHTTP(status, message)
        }
        return data
    }

    public static func geminiPlanRequest(
        history: [DiscDesignMessage],
        userTurn: String,
        instructions: String,
        model: String = defaultGeminiModel,
        apiKey: String,
        images: [Data] = []
    ) throws -> URLRequest {
        struct InlineData: Encodable { let mimeType: String; let data: String }
        struct Part: Encodable {
            let text: String?
            let inlineData: InlineData?
            init(text: String) { self.text = text; self.inlineData = nil }
            init(png: Data) { self.text = nil; self.inlineData = InlineData(mimeType: "image/png", data: png.base64EncodedString()) }
        }
        struct Content: Encodable { let role: String; let parts: [Part] }
        struct SystemInstruction: Encodable { let parts: [Part] }
        struct GenerationConfig: Encodable {
            let temperature: Double
            let responseMimeType: String
        }
        struct Body: Encodable {
            let systemInstruction: SystemInstruction
            let contents: [Content]
            let generationConfig: GenerationConfig
        }
        var contents = history.map { message in
            Content(role: message.role == .assistant ? "model" : "user", parts: [Part(text: message.content)])
        }
        var userParts: [Part] = [Part(text: userTurn)]
        for png in images { userParts.append(Part(png: png)) }
        contents.append(Content(role: "user", parts: userParts))
        let body = Body(
            systemInstruction: SystemInstruction(parts: [Part(text: instructions)]),
            contents: contents,
            generationConfig: GenerationConfig(temperature: 0.35, responseMimeType: "application/json")
        )
        return try geminiRequest(model: model, apiKey: apiKey, body: body, timeout: 90)
    }

    public static func geminiImageRequest(
        prompt: String,
        model: String = defaultGeminiImageModel,
        apiKey: String
    ) throws -> URLRequest {
        struct Part: Encodable { let text: String }
        struct Content: Encodable { let role: String; let parts: [Part] }
        struct GenerationConfig: Encodable { let responseModalities: [String] }
        struct Body: Encodable {
            let contents: [Content]
            let generationConfig: GenerationConfig
        }
        let body = Body(
            contents: [Content(role: "user", parts: [Part(text: prompt)])],
            generationConfig: GenerationConfig(responseModalities: ["IMAGE", "TEXT"])
        )
        return try geminiRequest(model: model, apiKey: apiKey, body: body, timeout: 120)
    }

    private static func geminiRequest<B: Encodable>(model: String, apiKey: String, body: B,
                                                    timeout: TimeInterval) throws -> URLRequest {
        let url = geminiBaseURL.appending(path: "\(model):generateContent")
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    private struct GeminiResponse: Decodable {
        struct PromptFeedback: Decodable { let blockReason: String? }
        struct InlineData: Decodable {
            let mimeType: String?
            let data: String?
            enum CodingKeys: String, CodingKey {
                case mimeType, mime_type, data
            }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                mimeType = (try? c.decodeIfPresent(String.self, forKey: .mimeType))
                    ?? (try? c.decodeIfPresent(String.self, forKey: .mime_type))
                data = try? c.decodeIfPresent(String.self, forKey: .data)
            }
        }
        struct Part: Decodable {
            let text: String?
            let inlineData: InlineData?
            enum CodingKeys: String, CodingKey {
                case text, inlineData, inline_data
            }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                text = try? c.decodeIfPresent(String.self, forKey: .text)
                inlineData = (try? c.decodeIfPresent(InlineData.self, forKey: .inlineData))
                    ?? (try? c.decodeIfPresent(InlineData.self, forKey: .inline_data))
            }
        }
        struct Content: Decodable { let parts: [Part]? }
        struct Candidate: Decodable {
            let content: Content?
            let finishReason: String?
        }
        let candidates: [Candidate]?
        let promptFeedback: PromptFeedback?
    }

    private static let blockFinishReasons: Set<String> = [
        "SAFETY", "RECITATION", "PROHIBITED_CONTENT", "BLOCKLIST", "SPII", "IMAGE_SAFETY", "IMAGE_PROHIBITED_CONTENT",
    ]

    public static func decodeGeminiText(from data: Data) throws -> String {
        guard let response = try? JSONDecoder().decode(GeminiResponse.self, from: data) else {
            throw DiscDesignAgentError.emptyReply
        }
        if let reason = response.promptFeedback?.blockReason, !reason.isEmpty {
            throw DiscDesignAgentError.geminiBlocked(reason)
        }
        let texts = (response.candidates ?? [])
            .flatMap { $0.content?.parts ?? [] }
            .compactMap(\.text)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !texts.isEmpty { return texts }
        if let reason = response.candidates?.first?.finishReason, blockFinishReasons.contains(reason) {
            throw DiscDesignAgentError.geminiBlocked(reason)
        }
        throw DiscDesignAgentError.emptyReply
    }

    public static func decodeGeminiImage(from data: Data) throws -> Data {
        guard let response = try? JSONDecoder().decode(GeminiResponse.self, from: data) else {
            throw DiscDesignAgentError.noImage
        }
        if let reason = response.promptFeedback?.blockReason, !reason.isEmpty {
            throw DiscDesignAgentError.geminiBlocked(reason)
        }
        for candidate in response.candidates ?? [] {
            for part in candidate.content?.parts ?? [] {
                guard let inline = part.inlineData, let encoded = inline.data, !encoded.isEmpty else { continue }
                let mime = (inline.mimeType ?? "image/png").lowercased()
                guard mime.hasPrefix("image/") else { continue }
                if let decoded = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters), !decoded.isEmpty {
                    return decoded
                }
            }
        }
        if let reason = response.candidates?.first?.finishReason, blockFinishReasons.contains(reason) {
            throw DiscDesignAgentError.geminiBlocked(reason)
        }
        throw DiscDesignAgentError.noImage
    }

    public static func geminiErrorMessage(from data: Data, redacting secret: String? = nil) -> String {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let error = json["error"] as? [String: Any],
              var message = error["message"] as? String else { return "" }
        if let secret, secret.count >= 8 {
            message = message.replacingOccurrences(of: secret, with: "[redacted]")
        }
        // Scrub common Google/OpenAI/Vercel API key shapes if echoed verbatim by an upstream error.
        let patterns = [#"AIza[0-9A-Za-z\-_]{20,}"#, #"sk-[A-Za-z0-9\-_]{20,}"#, #"vck_[A-Za-z0-9\-_]{16,}"#]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(message.startIndex..<message.endIndex, in: message)
                message = regex.stringByReplacingMatches(in: message, range: range, withTemplate: "[redacted]")
            }
        }
        return message
    }
}
