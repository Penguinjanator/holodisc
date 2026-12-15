import Foundation

// The AI Disc Designer's core: what the agent sees (`DiscProjectSnapshot`), what it
// may ask for (`DiscDesignPlan` / `DiscDesignOperation`) and the deterministic executor
// that turns a plan into layers (`DiscDesignEngine`). The model backends live in
// `DiscDesignAgentClient.swift`.

// MARK: - Errors

public enum DiscDesignAgentError: Error, LocalizedError, Equatable, Sendable {
    /// Auto backend: ChatGPT is not connected and no Gemini key resolves.
    case notConfigured
    case chatGPTNotConnected
    case geminiKeyMissing
    case geminiHTTP(Int, String)
    case geminiBlocked(String)
    case emptyReply
    /// The reply held no readable design plan (carries a short excerpt for logs / tests).
    case unreadablePlan(String)
    /// The image model returned no image for a relief.
    case noImage

    public var errorDescription: String? {
        switch self {
        case .notConfigured: "Connect ChatGPT or add a Gemini API key to use the Disc Designer."
        case .chatGPTNotConnected: "Sign in with ChatGPT to use it for the Disc Designer."
        case .geminiKeyMissing: "No Gemini API key. Set GEMINI_API_KEY or save a key in the Disc Designer."
        case .geminiHTTP(let code, let message): "Gemini returned \(code)\(message.isEmpty ? "" : ": \(message)")"
        case .geminiBlocked(let reason): "Gemini declined this request (\(reason))."
        case .emptyReply: "The designer sent an empty reply. Try again."
        case .unreadablePlan: "The designer’s reply was not a readable design plan. Try again."
        case .noImage: "Gemini returned no image for the relief."
        }
    }
}

// MARK: - Canvas snapshot

/// Compact, JSON-friendly picture of a `DiscProject`: exactly what the design agent
/// sees each turn. Geometry (meshes, bitmaps) is left out; every layer keeps its id
/// so the model can target it in later turns.
public struct DiscProjectSnapshot: Codable, Sendable, Equatable {
    public struct LayerSummary: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var kind: String
        public var radiusMm: Double
        public var angleDeg: Double
        public var scale: Double
        public var rotationDeg: Double
        public var yaw3DDeg: Double
        public var pitch3DDeg: Double
        public var roll3DDeg: Double
        public var depthScale: Double
        public var zOffsetMm: Double
        public var curveAroundDisc: Bool
        public var curveStrength: Double
        public var symmetryMode: String
        public var repeatCount: Int
        public var fillMode: String
        public var coverZoom: Double
        public var coverOffsetXMm: Double
        public var coverOffsetYMm: Double
        public var carrierPeriodUm: Double
        public var spectralTint: String
        public var stereoViewMask: Int
        public var isVisible: Bool
        /// Curved-text layers only.
        public var text: String?
        public var arc: String?
        public var fontSizeMm: Double?

        public init(_ layer: DiscLayer) {
            id = layer.id.uuidString
            name = layer.name
            kind = layer.kind.rawValue
            radiusMm = DiscProjectSnapshot.rounded(layer.radiusMm)
            angleDeg = DiscProjectSnapshot.rounded(layer.angleDeg)
            scale = DiscProjectSnapshot.rounded(layer.scale)
            rotationDeg = DiscProjectSnapshot.rounded(layer.rotationDeg)
            yaw3DDeg = DiscProjectSnapshot.rounded(layer.yaw3DDeg)
            pitch3DDeg = DiscProjectSnapshot.rounded(layer.pitch3DDeg)
            roll3DDeg = DiscProjectSnapshot.rounded(layer.roll3DDeg)
            depthScale = DiscProjectSnapshot.rounded(layer.depthScale)
            zOffsetMm = DiscProjectSnapshot.rounded(layer.zOffsetMm)
            curveAroundDisc = layer.curveAroundDisc
            curveStrength = DiscProjectSnapshot.rounded(layer.curveStrength)
            symmetryMode = layer.symmetryMode.rawValue
            repeatCount = layer.repeatCount
            fillMode = layer.fillMode.rawValue
            coverZoom = DiscProjectSnapshot.rounded(layer.coverZoom)
            coverOffsetXMm = DiscProjectSnapshot.rounded(layer.coverOffsetXMm)
            coverOffsetYMm = DiscProjectSnapshot.rounded(layer.coverOffsetYMm)
            carrierPeriodUm = DiscProjectSnapshot.rounded(layer.carrierPeriodUm, places: 1000)
            spectralTint = layer.spectralTint.rawValue
            stereoViewMask = Int(layer.stereoViewMask)
            isVisible = layer.isVisible
            if let spec = layer.textSpec {
                text = spec.text
                arc = (spec.flipForBottomArc ? TextArcPlacement.bottom : .top).rawValue
                fontSizeMm = DiscProjectSnapshot.rounded(spec.fontSizeMm)
            }
        }
    }

    public var title: String
    public var renderStyle: String
    public var stereoViewPreset: String?
    public var stereoProjectionMode: String
    public var discSpan: String
    public var mediaPreset: String
    public var animationMode: String
    /// Only present while an animated mode is active.
    public var animationPreset: String?
    public var animationFrames: Int?
    public var lightElevationDeg: Double
    public var lightAzimuthDeg: Double
    public var layers: [LayerSummary]
    public var opticalMetrics: HologramReviewMetrics?

    public init(_ project: DiscProject, opticalMetrics: HologramReviewMetrics? = nil) {
        title = project.title
        renderStyle = project.renderStyle.rawValue
        stereoViewPreset = project.stereoViewPreset?.rawValue
        switch project.stereoProjectionMode {
        case .uprightTopArc: stereoProjectionMode = "uprightTopArc"
        case .sectorUpright(let n): stereoProjectionMode = "sectorUpright:\(n)"
        case .tangential: stereoProjectionMode = "tangential"
        }
        discSpan = project.discSpan.label
        mediaPreset = project.mediaPreset.rawValue
        animationMode = project.animation.mode.rawValue
        if project.animation.mode != .static3D {
            animationPreset = project.animation.preset?.rawValue
            animationFrames = project.animation.resolvedFrameCount
        }
        lightElevationDeg = Self.rounded(project.lightElevationDeg)
        lightAzimuthDeg = Self.rounded(project.lightAzimuthDeg)
        layers = project.layers.map(LayerSummary.init)
        self.opticalMetrics = opticalMetrics
    }

    /// Stable, compact JSON (sorted keys) handed to the model as the current disc state.
    public func jsonString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    static func rounded(_ value: Double, places: Double = 100) -> Double {
        (value * places).rounded() / places
    }
}

// MARK: - Bounds

/// Safe physical limits every plan value is clamped to before it touches the disc.
public enum DiscDesignBounds {
    /// Hologram band in mm: hub edge … outer rim (`BD.innerRadiusMm` … `BD.outerRadiusMm`).
    public static let radiusMm = 24.0...58.0
    /// Half-size (mm) of shapes, emblems and models in `.ring` placement.
    public static let scale = 2.0...48.0
    /// Zoom multiplier for `.cover` placement (`1.0` spans the full 116 mm disc diameter).
    public static let coverZoom = DiscLayer.coverZoomRange
    public static let coverOffsetMm = DiscLayer.coverOffsetRange
    public static let depthScale = DiscLayer.depthScaleRange
    public static let zOffsetMm = DiscLayer.zOffsetRange
    public static let curveStrength = 0.0...1.0
    public static let repeatCount = 1...12
    public static let carrierPeriodUm = 0.5...1.4
    public static let fontSizeMm = 2.5...14.0
    public static let trackingEm = -0.1...0.6
    public static let extrusionDepthMm = 0.4...4.0
    public static let lightElevationDeg = 5.0...85.0
    public static let reliefHeight = 0.02...0.8
    public static let reliefThreshold = 0.05...0.95
    public static let reliefResolution = 32...160
    public static let depthReliefDepth = 0.08...1.0
    public static let depthBackgroundCutoff = 0.0...0.85

    public static let maxOperations = 64
    public static let maxLayers = 48
    /// Generated assets (Meshy / depth) per plan: each one costs time and credits.
    public static let maxDeferredAssets = 4
    public static let maxSVGBytes = 200_000
    /// `<use>` elements per SVG: bounds how far nested references can fan out.
    public static let maxSVGUseElements = 24
    public static let maxTextLength = 80
    public static let maxNameLength = 60
    public static let maxTitleLength = 48
    public static let maxPromptLength = 600
    public static let maxWarnings = 8
}

extension Comparable {
    fileprivate func clamped(to range: ClosedRange<Self>) -> Self {
        min(range.upperBound, max(range.lowerBound, self))
    }
}

// MARK: - Lenient reading of model-written JSON

/// Normalisation shared by JSON keys, enum names and layer-name matching.
enum DiscAgentText {
    /// Letters and digits only, lowercased: "radius_mm" / "Radius (mm)" → "radiusmm".
    static func key(_ raw: String) -> String {
        raw.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Case-, accent- and width-insensitive form with single spaces, for matching layer names.
    static func folded(_ raw: String) -> String {
        raw.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Single-spaced, control-free, length-capped display text (names, titles, prompts).
    static func clean(_ raw: String?, limit: Int) -> String {
        guard let raw else { return "" }
        let printable = raw.unicodeScalars.map { $0.properties.generalCategory == .control ? " " : String($0) }.joined()
        let collapsed = printable.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(collapsed.prefix(limit)).trimmingCharacters(in: .whitespaces)
    }

    /// A number written as text: "50", "50 mm", "90°", "1.02µm". Nil for words and non-finite values.
    static func number(_ raw: String) -> Double? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = Double(text) { return direct.isFinite ? direct : nil }
        var prefix = ""
        var sawDigit = false, sawPoint = false
        for (offset, character) in text.enumerated() {
            if character.isASCII, character.isNumber {
                prefix.append(character)
                sawDigit = true
            } else if offset == 0, character == "-" || character == "+" {
                prefix.append(character)
            } else if character == ".", !sawPoint {
                prefix.append(character)
                sawPoint = true
            } else {
                break
            }
        }
        guard sawDigit, let value = Double(prefix), value.isFinite else { return nil }
        return value
    }
}

struct DiscAgentKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }

    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

/// Decodes any JSON value and discards it (steps an unkeyed container past a junk entry).
private struct DiscAgentSkip: Decodable {
    init(from decoder: Decoder) throws {}
}

/// Tolerant field access over a JSON object written by a language model: keys match
/// regardless of case and underscores, common synonyms are accepted, numbers may arrive
/// as text ("50 mm"), booleans as "yes" / 1, and fields may sit in a nested
/// "params"-style object.
struct DiscAgentFields {
    private struct Scope {
        let container: KeyedDecodingContainer<DiscAgentKey>
        /// Normalised key → actual key.
        let index: [String: DiscAgentKey]
    }

    /// Top-level object first, then any argument objects nested inside it.
    private var scopes: [Scope]

    private static let nestedObjects = ["params", "parameters", "args", "arguments", "payload", "props", "properties",
                                        "fields", "placement", "transform", "layout", "position"]

    init(_ decoder: Decoder) throws {
        self.init(container: try decoder.container(keyedBy: DiscAgentKey.self))
    }

    init(container: KeyedDecodingContainer<DiscAgentKey>) {
        let top = Self.scope(container)
        var all = [top]
        for name in Self.nestedObjects {
            guard let key = top.index[name],
                  let nested = try? container.nestedContainer(keyedBy: DiscAgentKey.self, forKey: key) else { continue }
            all.append(Self.scope(nested))
        }
        scopes = all
    }

    private static func scope(_ container: KeyedDecodingContainer<DiscAgentKey>) -> Scope {
        var index: [String: DiscAgentKey] = [:]
        // Sorted so duplicate spellings ("radiusMm" + "radius_mm") resolve the same way every run.
        for key in container.allKeys.sorted(by: { $0.stringValue < $1.stringValue }) {
            let normalised = DiscAgentText.key(key.stringValue)
            if index[normalised] == nil { index[normalised] = key }
        }
        return Scope(container: container, index: index)
    }

    /// First candidate key (in priority order) whose value converts.
    private func first<T>(_ names: [String],
                          _ convert: (KeyedDecodingContainer<DiscAgentKey>, DiscAgentKey) -> T?) -> T? {
        for name in names {
            for scope in scopes {
                guard let key = scope.index[name] else { continue }
                if let value = convert(scope.container, key) { return value }
            }
        }
        return nil
    }

    func has(_ names: String...) -> Bool {
        first(names) { container, key in (try? container.decodeNil(forKey: key)) == false ? true : nil } ?? false
    }

    func double(_ names: String...) -> Double? {
        first(names) { container, key in
            if let value = try? container.decode(Double.self, forKey: key) { return value.isFinite ? value : nil }
            if let text = try? container.decode(String.self, forKey: key) { return DiscAgentText.number(text) }
            return nil
        }
    }

    func int(_ names: String...) -> Int? {
        first(names) { container, key in
            var number: Double?
            if let value = try? container.decode(Double.self, forKey: key) {
                number = value
            } else if let text = try? container.decode(String.self, forKey: key) {
                number = DiscAgentText.number(text)
            }
            guard let number, number.isFinite, abs(number) < 1e9 else { return nil }
            return Int(number.rounded())
        }
    }

    func bool(_ names: String...) -> Bool? {
        first(names) { container, key in
            if let value = try? container.decode(Bool.self, forKey: key) { return value }
            if let value = try? container.decode(Double.self, forKey: key) { return value != 0 }
            guard let text = try? container.decode(String.self, forKey: key) else { return nil }
            switch DiscAgentText.key(text) {
            case "true", "yes", "y", "on", "1", "enabled": return true
            case "false", "no", "n", "off", "0", "disabled", "none": return false
            default: return nil
            }
        }
    }

    func string(_ names: String...) -> String? { string(names) }

    func string(_ names: [String]) -> String? {
        first(names) { container, key in Self.text(container, key) }
    }

    /// The text value of every listed key that has one, in the order given.
    func strings(each names: [String]) -> [String] {
        names.compactMap { string([$0]) }
    }

    private static func text(_ container: KeyedDecodingContainer<DiscAgentKey>, _ key: DiscAgentKey) -> String? {
        if let text = try? container.decode(String.self, forKey: key) { return text }
        if let value = try? container.decode(Double.self, forKey: key), value.isFinite { return text(value) }
        return nil
    }

    private static func text(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(value)
    }

    /// A list of strings; a single string counts as a one-element list and `{id|name}` objects are unwrapped.
    func strings(_ names: String...) -> [String]? {
        first(names) { container, key in
            if var list = try? container.nestedUnkeyedContainer(forKey: key) {
                var out: [String] = []
                while !list.isAtEnd {
                    if (try? list.decodeNil()) == true { continue }
                    if let text = try? list.decode(String.self) {
                        out.append(text)
                    } else if let value = try? list.decode(Double.self) {
                        out.append(Self.text(value))
                    } else if let reference = try? list.decode(LayerReference.self) {
                        if let name = reference.value { out.append(name) }
                    } else if (try? list.decode(DiscAgentSkip.self)) == nil {
                        break
                    }
                }
                return out
            }
            return Self.text(container, key).map { [$0] }
        }
    }

    /// `{"layerId": "…"}` / `{"name": "…"}` entries inside a target list.
    private struct LayerReference: Decodable {
        let value: String?
        init(from decoder: Decoder) throws {
            value = try DiscAgentFields(decoder).string("layerid", "id", "layername", "name")
        }
    }

    func decode<T: Decodable>(_ type: T.Type, _ names: String...) -> T? {
        first(names) { container, key in try? container.decode(type, forKey: key) }
    }

    /// An array of operations under any of the given keys.
    func operations(_ names: [String]) -> [DiscDesignOperation]? {
        first(names) { container, key in
            guard var list = try? container.nestedUnkeyedContainer(forKey: key) else { return nil }
            return DiscDesignOperation.list(from: &list)
        }
    }

    /// `{"addShape": {…}}`: an object keyed by its operation name.
    func wrappedOperation() -> (kind: DiscDesignOperation.Kind, fields: DiscAgentFields)? {
        guard let top = scopes.first else { return nil }
        for key in top.index.values.sorted(by: { $0.stringValue < $1.stringValue }) {
            guard let kind = DiscDesignOperation.Kind(named: key.stringValue),
                  let nested = try? top.container.nestedContainer(keyedBy: DiscAgentKey.self, forKey: key) else { continue }
            return (kind, DiscAgentFields(container: nested))
        }
        return nil
    }
}

/// Flat JSON writer for operations (omits nil fields).
struct DiscAgentWriter {
    private var container: KeyedEncodingContainer<DiscAgentKey>

    init(_ encoder: Encoder) { container = encoder.container(keyedBy: DiscAgentKey.self) }

    mutating func put<T: Encodable>(_ name: String, _ value: T?) throws {
        try container.encodeIfPresent(value, forKey: DiscAgentKey(name))
    }
}

/// Finds and repairs the JSON inside a model reply.
enum DiscAgentJSON {
    private static let quote = UInt8(ascii: "\""), backslash = UInt8(ascii: "\\")
    private static let openBrace = UInt8(ascii: "{"), closeBrace = UInt8(ascii: "}")
    private static let openBracket = UInt8(ascii: "["), closeBracket = UInt8(ascii: "]")

    /// JSON values worth trying, best first: the contents of ``` fences, then the whole reply.
    static func candidates(in reply: String) -> [String] {
        var out: [String] = []
        let parts = reply.components(separatedBy: "```")
        if parts.count >= 3 {
            // Odd-numbered parts sit inside a fence pair.
            for index in stride(from: 1, to: parts.count - 1, by: 2) { out += balancedValues(in: parts[index]) }
        }
        for value in balancedValues(in: reply) where !out.contains(value) { out.append(value) }
        return out
    }

    /// Top-level `{…}` / `[…]` spans, skipping braces inside JSON strings. Scanning stops at an
    /// unbalanced opener: what follows is the inside of a truncated value, not a plan of its own.
    static func balancedValues(in text: String) -> [String] {
        let bytes = Array(text.utf8)
        var out: [String] = []
        var index = 0
        while index < bytes.count {
            guard bytes[index] == openBrace || bytes[index] == openBracket else {
                index += 1
                continue
            }
            guard let end = matchingEnd(bytes, from: index) else { break }
            out.append(String(decoding: bytes[index...end], as: UTF8.self))
            index = end + 1
        }
        return out
    }

    private static func matchingEnd(_ bytes: [UInt8], from start: Int) -> Int? {
        var stack: [UInt8] = []
        var inString = false, escaped = false
        for index in start..<bytes.count {
            let byte = bytes[index]
            if inString {
                if escaped {
                    escaped = false
                } else if byte == backslash {
                    escaped = true
                } else if byte == quote {
                    inString = false
                }
                continue
            }
            switch byte {
            case quote:
                inString = true
            case openBrace, openBracket:
                stack.append(byte)
            case closeBrace, closeBracket:
                guard stack.popLast() == (byte == closeBrace ? openBrace : openBracket) else { return nil }
                if stack.isEmpty { return index }
            default:
                break
            }
        }
        return nil
    }

    /// Fixes the slips models make most: trailing commas, raw line breaks inside strings,
    /// `//` and `/* */` comments, Python-style `True` / `False` / `None` and stray backslashes.
    static func repaired(_ json: String) -> String {
        let bytes = Array(json.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count + 16)
        var inString = false
        var index = 0
        func isLetter(_ byte: UInt8) -> Bool { (byte | 0x20) >= UInt8(ascii: "a") && (byte | 0x20) <= UInt8(ascii: "z") }
        while index < bytes.count {
            let byte = bytes[index]
            let next: UInt8? = index + 1 < bytes.count ? bytes[index + 1] : nil
            if inString {
                switch byte {
                case backslash:
                    if let next, "\"\\/bfnrtu".utf8.contains(next) {
                        out += [byte, next]
                        index += 2
                    } else {
                        // "\'" and friends are not JSON escapes: keep the backslash as a literal.
                        out += [backslash, backslash]
                        index += 1
                    }
                    continue
                case quote:
                    inString = false
                    out.append(byte)
                case 0x0A:
                    out += Array("\\n".utf8)
                case 0x0D:
                    out += Array("\\r".utf8)
                case 0x09:
                    out += Array("\\t".utf8)
                case 0..<0x20:
                    out += Array(String(format: "\\u%04x", byte).utf8)
                default:
                    out.append(byte)
                }
                index += 1
                continue
            }
            if byte == quote {
                inString = true
                out.append(byte)
                index += 1
            } else if byte == UInt8(ascii: "/"), next == UInt8(ascii: "/") {
                while index < bytes.count, bytes[index] != 0x0A { index += 1 }
            } else if byte == UInt8(ascii: "/"), next == UInt8(ascii: "*") {
                index += 2
                while index + 1 < bytes.count, !(bytes[index] == UInt8(ascii: "*") && bytes[index + 1] == UInt8(ascii: "/")) {
                    index += 1
                }
                index = min(bytes.count, index + 2)
            } else if byte == closeBrace || byte == closeBracket {
                // Drop a trailing comma before the closer.
                var back = out.count - 1
                while back >= 0, out[back] == 0x20 || out[back] == 0x0A || out[back] == 0x0D || out[back] == 0x09 { back -= 1 }
                if back >= 0, out[back] == UInt8(ascii: ",") { out.remove(at: back) }
                out.append(byte)
                index += 1
            } else if isLetter(byte) {
                var end = index
                while end < bytes.count, isLetter(bytes[end]) { end += 1 }
                let word = String(decoding: bytes[index..<end], as: UTF8.self)
                switch word {
                case "True": out += Array("true".utf8)
                case "False": out += Array("false".utf8)
                case "None", "undefined", "NaN": out += Array("null".utf8)
                default: out += bytes[index..<end]
                }
                index = end
            } else {
                out.append(byte)
                index += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }
}

// MARK: - Design plan

/// What the agent wants done to the disc this turn.
public struct DiscDesignPlan: Codable, Sendable, Equatable {
    /// One or two sentences for the chat: what was designed or changed.
    public var summary: String
    public var operations: [DiscDesignOperation]

    public init(summary: String = "", operations: [DiscDesignOperation] = []) {
        self.summary = summary
        self.operations = operations
    }

    enum CodingKeys: String, CodingKey { case summary, operations }

    private static let operationKeys = ["operations", "ops", "actions", "steps", "commands", "changes", "edits", "plan"]

    /// Accepts the documented shape plus the common variations: other key spellings, a bare
    /// operations array, a `{"plan": {…}}` wrapper, a single operation object, or a summary alone.
    public init(from decoder: Decoder) throws {
        if var list = try? decoder.unkeyedContainer() {
            let operations = DiscDesignOperation.list(from: &list)
            guard !operations.isEmpty else { throw Self.notAPlan(decoder) }
            self = DiscDesignPlan(operations: operations)
            return
        }
        let fields = try DiscAgentFields(decoder)
        if let operations = fields.operations(Self.operationKeys) {
            let summary = fields.string("summary", "message", "reply", "response", "explanation", "description",
                                        "notes", "note", "answer", "text")
            self = DiscDesignPlan(summary: summary ?? "", operations: operations)
            return
        }
        if var nested = fields.decode(DiscDesignPlan.self, "plan", "design", "designplan", "result", "response",
                                      "output", "data") {
            if nested.summary.isEmpty { nested.summary = fields.string("summary", "message") ?? "" }
            self = nested
            return
        }
        if let operation = DiscDesignOperation.named(in: fields) {
            self = DiscDesignPlan(summary: fields.string("summary", "message") ?? "", operations: [operation])
            return
        }
        // A conversational turn: the model answered without changing the disc.
        guard let summary = fields.string("summary", "message", "reply", "answer"),
              !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Self.notAPlan(decoder) }
        self = DiscDesignPlan(summary: summary)
    }

    private static func notAPlan(_ decoder: Decoder) -> DecodingError {
        .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a disc design plan"))
    }

    /// Reads a plan out of a raw model reply: strips ``` fences and surrounding prose, pulls
    /// out the outer JSON value and tolerates slightly creative formatting (see `DiscAgentJSON.repaired`).
    public static func decode(from rawReply: String) throws -> DiscDesignPlan {
        let reply = rawReply.replacingOccurrences(of: "\u{FEFF}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let decoder = JSONDecoder()
        for candidate in DiscAgentJSON.candidates(in: reply) {
            if let plan = try? decoder.decode(DiscDesignPlan.self, from: Data(candidate.utf8)) { return plan }
            let repaired = DiscAgentJSON.repaired(candidate)
            if repaired != candidate, let plan = try? decoder.decode(DiscDesignPlan.self, from: Data(repaired.utf8)) {
                return plan
            }
        }
        throw DiscDesignAgentError.unreadablePlan(String(reply.prefix(160)))
    }

    /// Compact JSON of this plan for the conversation history. SVG markup, the bulk of a
    /// plan's tokens, is replaced by a short note; the engine's notes ride along so the
    /// model learns what was adjusted or skipped.
    public func historyJSON(engineNotes: [String] = []) -> String {
        struct Turn: Encodable {
            let summary: String
            let operations: [DiscDesignOperation]
            let engineNotes: [String]?
        }
        let slim = operations.map { operation -> DiscDesignOperation in
            guard case .addCustomSVG(var svg) = operation, let markup = svg.svgMarkup else { return operation }
            svg.svgMarkup = "[\(markup.count) characters of SVG markup omitted from history]"
            return .addCustomSVG(svg)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let turn = Turn(summary: summary, operations: slim, engineNotes: engineNotes.isEmpty ? nil : engineNotes)
        guard let data = try? encoder.encode(turn) else { return summary }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Where and how a layer sits on the disc. Every field is optional: omitted values fall
/// back to the operation's defaults (new layers) or leave the layer as it is (`updateLayer`).
public struct DiscDesignPlacement: Sendable, Equatable {
    public var radiusMm: Double?
    public var angleDeg: Double?
    public var scale: Double?
    public var rotationDeg: Double?
    public var yaw3DDeg: Double?
    public var pitch3DDeg: Double?
    public var roll3DDeg: Double?
    public var depthScale: Double?
    public var zOffsetMm: Double?
    public var curveAroundDisc: Bool?
    public var curveStrength: Double?
    public var symmetryMode: String?
    public var repeatCount: Int?
    public var carrierPeriodUm: Double?
    public var spectralTint: String?
    public var stereoViewMask: Int?
    public var fillMode: String?
    public var coverZoom: Double?
    public var coverOffsetXMm: Double?
    public var coverOffsetYMm: Double?

    public init(radiusMm: Double? = nil, angleDeg: Double? = nil, scale: Double? = nil, rotationDeg: Double? = nil,
                yaw3DDeg: Double? = nil, pitch3DDeg: Double? = nil, roll3DDeg: Double? = nil,
                depthScale: Double? = nil, zOffsetMm: Double? = nil, curveAroundDisc: Bool? = nil,
                curveStrength: Double? = nil, symmetryMode: String? = nil, repeatCount: Int? = nil,
                carrierPeriodUm: Double? = nil, spectralTint: String? = nil, stereoViewMask: Int? = nil,
                fillMode: String? = nil, coverZoom: Double? = nil,
                coverOffsetXMm: Double? = nil, coverOffsetYMm: Double? = nil) {
        self.radiusMm = radiusMm
        self.angleDeg = angleDeg
        self.scale = scale
        self.rotationDeg = rotationDeg
        self.yaw3DDeg = yaw3DDeg
        self.pitch3DDeg = pitch3DDeg
        self.roll3DDeg = roll3DDeg
        self.depthScale = depthScale
        self.zOffsetMm = zOffsetMm
        self.curveAroundDisc = curveAroundDisc
        self.curveStrength = curveStrength
        self.symmetryMode = symmetryMode
        self.repeatCount = repeatCount
        self.carrierPeriodUm = carrierPeriodUm
        self.spectralTint = spectralTint
        self.stereoViewMask = stereoViewMask
        self.fillMode = fillMode
        self.coverZoom = coverZoom
        self.coverOffsetXMm = coverOffsetXMm
        self.coverOffsetYMm = coverOffsetYMm
    }

    init(fields f: DiscAgentFields) {
        radiusMm = f.double("radiusmm", "radius", "ringradiusmm", "ringradius", "ringmm", "ring", "r")
        angleDeg = f.double("angledeg", "angle", "polarangledeg", "polarangle", "angledegrees", "theta")
        scale = f.double("scale", "scalemm", "size", "sizemm", "halfsizemm", "halfsize")
        rotationDeg = f.double("rotationdeg", "rotation", "rotatedeg", "rotate", "rotationdegrees")
        yaw3DDeg = f.double("yaw3ddeg", "yawdeg", "yaw")
        pitch3DDeg = f.double("pitch3ddeg", "pitchdeg", "pitch")
        roll3DDeg = f.double("roll3ddeg", "rolldeg", "roll")
        depthScale = f.double("depthscale", "depth", "heightscale")
        zOffsetMm = f.double("zoffsetmm", "zoffset", "zmm", "elevationmm", "depthplane")
        curveAroundDisc = f.bool("curvearounddisc", "curvearound", "curve", "curved", "wraparounddisc", "wrap")
        curveStrength = f.double("curvestrength", "curvature", "curveamount")
        symmetryMode = f.string("symmetrymode", "symmetry", "mirrormode", "mirror", "symmetrytype")
        repeatCount = f.int("repeatcount", "repeat", "repeats", "copies", "copycount", "count", "folds", "instances")
        carrierPeriodUm = f.double("carrierperiodum", "carrierperiod", "carrierum", "carrier", "gratingperiodum",
                                   "gratingperiod", "periodum", "period")
        spectralTint = f.string("spectraltint", "tint", "colortint", "hologramtint", "colorpalette")
        if let maskInt = f.int("stereoviewmask", "viewmask", "mask") {
            stereoViewMask = maskInt
        } else if let rawHex = f.string("stereoviewmask", "viewmask", "mask") {
            let trimmed = rawHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmed.hasPrefix("0x"), let parsed = Int(trimmed.dropFirst(2), radix: 16) {
                stereoViewMask = parsed
            }
        }
        fillMode = f.string("fillmode", "placementmode", "fitmode", "objectfit", "fill")
        coverZoom = f.double("coverzoom", "zoom", "zoomscale", "coverscale")
        coverOffsetXMm = f.double("coveroffsetxmm", "coveroffsetx", "panxmm", "panx", "offsetxmm", "offsetx")
        coverOffsetYMm = f.double("coveroffsetymm", "coveroffsety", "panymm", "pany", "offsetymm", "offsety")
    }

    func write(_ out: inout DiscAgentWriter) throws {
        try out.put("radiusMm", radiusMm)
        try out.put("angleDeg", angleDeg)
        try out.put("scale", scale)
        try out.put("rotationDeg", rotationDeg)
        try out.put("yaw3DDeg", yaw3DDeg)
        try out.put("pitch3DDeg", pitch3DDeg)
        try out.put("roll3DDeg", roll3DDeg)
        try out.put("depthScale", depthScale)
        try out.put("zOffsetMm", zOffsetMm)
        try out.put("curveAroundDisc", curveAroundDisc)
        try out.put("curveStrength", curveStrength)
        try out.put("symmetryMode", symmetryMode)
        try out.put("repeatCount", repeatCount)
        try out.put("carrierPeriodUm", carrierPeriodUm)
        try out.put("spectralTint", spectralTint)
        try out.put("stereoViewMask", stereoViewMask)
        try out.put("fillMode", fillMode)
        try out.put("coverZoom", coverZoom)
        try out.put("coverOffsetXMm", coverOffsetXMm)
        try out.put("coverOffsetYMm", coverOffsetYMm)
    }
}

/// One step of a design plan. JSON form: `{"op": "<name>", …fields}`.
public enum DiscDesignOperation: Codable, Sendable, Equatable {
    case setProject(SetProject)
    case addCurvedText(AddCurvedText)
    case addShape(AddShape)
    case addCustomSVG(AddCustomSVG)
    case generateDepth3D(GenerateDepth3D)
    case generateMeshy3D(GenerateMeshy3D)
    case generatePrismLayers(GeneratePrismLayers)
    case updateLayer(UpdateLayer)
    case duplicateLayer(DuplicateLayer)
    case mirrorLayer(MirrorLayer)
    case reorderLayer(ReorderLayer)
    case removeLayer(RemoveLayer)
    case arrangeRing(ArrangeRing)
    case applyTemplate(ApplyTemplate)
    /// An operation this build does not know: reported as a warning, never fatal to the plan.
    case unsupported(String)

    /// The operation names of the JSON schema (the `"op"` values).
    public enum Kind: String, CaseIterable, Sendable {
        case setProject, addCurvedText, addShape, addCustomSVG, generateDepth3D, generateMeshy3D,
             generatePrismLayers, updateLayer, duplicateLayer, mirrorLayer, reorderLayer,
             removeLayer, arrangeRing, applyTemplate

        /// Lenient lookup: "add_curved_text", "addText", "svg", "meshy", "delete"…
        public init?(named raw: String) {
            let key = DiscAgentText.key(raw)
            if let exact = Self.allCases.first(where: { $0.rawValue.lowercased() == key }) {
                self = exact
            } else if let alias = Self.aliases[key] {
                self = alias
            } else {
                return nil
            }
        }

        private static let aliases: [String: Kind] = [
            "project": .setProject, "setdisc": .setProject, "disc": .setProject, "discsettings": .setProject,
            "setdiscsettings": .setProject, "updateproject": .setProject, "setsettings": .setProject,
            "settings": .setProject, "configureproject": .setProject, "configuredisc": .setProject,
            "addtext": .addCurvedText, "curvedtext": .addCurvedText, "text": .addCurvedText,
            "addcurvedtext3d": .addCurvedText, "curvedtext3d": .addCurvedText, "addrimtext": .addCurvedText,
            "rimtext": .addCurvedText, "addarctext": .addCurvedText, "arctext": .addCurvedText,
            "shape": .addShape, "addparametricshape": .addShape, "parametricshape": .addShape, "add3dshape": .addShape,
            "addsvg": .addCustomSVG, "svg": .addCustomSVG, "customsvg": .addCustomSVG, "drawsvg": .addCustomSVG,
            "addvector": .addCustomSVG, "addvectorart": .addCustomSVG, "addartwork": .addCustomSVG,
            "addemblem": .addCustomSVG, "addcustomvector": .addCustomSVG,
            "depth3d": .generateDepth3D, "generatedepth": .generateDepth3D, "depth": .generateDepth3D,
            "adddepth3d": .generateDepth3D, "depthpro": .generateDepth3D, "depthpro2": .generateDepth3D,
            "generatedepthrelief": .generateDepth3D, "depthrelief": .generateDepth3D, "generaterelief": .generateDepth3D,
            "generateimage3d": .generateDepth3D, "image3d": .generateDepth3D, "imageto3d": .generateDepth3D,
            "meshy3d": .generateMeshy3D, "meshy": .generateMeshy3D, "generatemeshy": .generateMeshy3D,
            "addmeshy3d": .generateMeshy3D, "addmeshy": .generateMeshy3D, "generatemesh": .generateMeshy3D,
            "generatemodel": .generateMeshy3D, "generate3dmodel": .generateMeshy3D, "generate3d": .generateMeshy3D,
            "textto3d": .generateMeshy3D, "generatetextto3d": .generateMeshy3D,
            "update": .updateLayer, "editlayer": .updateLayer, "edit": .updateLayer, "modifylayer": .updateLayer,
            "modify": .updateLayer, "setlayer": .updateLayer, "patchlayer": .updateLayer, "patch": .updateLayer,
            "movelayer": .updateLayer, "move": .updateLayer, "changelayer": .updateLayer,
            "remove": .removeLayer, "deletelayer": .removeLayer, "delete": .removeLayer, "droplayer": .removeLayer,
            "arrange": .arrangeRing, "ringarrange": .arrangeRing, "arrangeinring": .arrangeRing,
            "distributering": .arrangeRing, "distribute": .arrangeRing, "arrangelayers": .arrangeRing,
            "layoutring": .arrangeRing, "arrangecircle": .arrangeRing,
            "duplicate": .duplicateLayer, "copylayer": .duplicateLayer, "clone": .duplicateLayer,
            "mirror": .mirrorLayer, "fliplayer": .mirrorLayer, "flip": .mirrorLayer,
            "reorder": .reorderLayer, "zorder": .reorderLayer, "bringtofront": .reorderLayer, "sendtoback": .reorderLayer,
            "template": .applyTemplate, "startertemplate": .applyTemplate, "presetlook": .applyTemplate,
            "prism": .generatePrismLayers, "prismlayers": .generatePrismLayers, "decomposeprism": .generatePrismLayers,
        ]
    }

    public var kind: Kind? {
        switch self {
        case .setProject: .setProject
        case .addCurvedText: .addCurvedText
        case .addShape: .addShape
        case .addCustomSVG: .addCustomSVG
        case .generateDepth3D: .generateDepth3D
        case .generateMeshy3D: .generateMeshy3D
        case .generatePrismLayers: .generatePrismLayers
        case .updateLayer: .updateLayer
        case .duplicateLayer: .duplicateLayer
        case .mirrorLayer: .mirrorLayer
        case .reorderLayer: .reorderLayer
        case .removeLayer: .removeLayer
        case .arrangeRing: .arrangeRing
        case .applyTemplate: .applyTemplate
        case .unsupported: nil
        }
    }

    /// The `"op"` value.
    public var name: String {
        if case .unsupported(let name) = self { return name }
        return kind?.rawValue ?? ""
    }

    // MARK: Payloads

    public struct SetProject: Sendable, Equatable {
        public var title: String?
        public var renderStyle: String?
        public var stereoViewPreset: String?
        public var stereoProjectionMode: String?
        public var discSpan: String?
        public var mediaPreset: String?
        public var viewingPreset: String?
        public var lightElevationDeg: Double?
        public var lightAzimuthDeg: Double?
        public var animationMode: String?
        public var animationPreset: String?
        public var animationFrames: Int?
        public var clearExisting: Bool?

        public init(title: String? = nil, renderStyle: String? = nil, stereoViewPreset: String? = nil,
                    stereoProjectionMode: String? = nil, discSpan: String? = nil, mediaPreset: String? = nil,
                    viewingPreset: String? = nil, lightElevationDeg: Double? = nil,
                    lightAzimuthDeg: Double? = nil, animationMode: String? = nil, animationPreset: String? = nil,
                    animationFrames: Int? = nil, clearExisting: Bool? = nil) {
            self.title = title
            self.renderStyle = renderStyle
            self.stereoViewPreset = stereoViewPreset
            self.stereoProjectionMode = stereoProjectionMode
            self.discSpan = discSpan
            self.mediaPreset = mediaPreset
            self.viewingPreset = viewingPreset
            self.lightElevationDeg = lightElevationDeg
            self.lightAzimuthDeg = lightAzimuthDeg
            self.animationMode = animationMode
            self.animationPreset = animationPreset
            self.animationFrames = animationFrames
            self.clearExisting = clearExisting
        }

        init(fields f: DiscAgentFields) {
            title = f.string("title", "projecttitle", "disctitle", "volumename", "volumelabel", "name")
            renderStyle = f.string("renderstyle", "style", "hologramstyle", "hologramrenderstyle", "rendermode")
            stereoViewPreset = f.string("stereoviewpreset", "stereopreset", "viewpreset")
            stereoProjectionMode = f.string("stereoprojectionmode", "projectionmode", "stereoprojection")
            discSpan = f.string("discspan", "span", "bandsize")
            mediaPreset = f.string("mediapreset", "mediastock", "discstock")
            viewingPreset = f.string("viewingpreset", "viewingsetup", "viewingmode", "viewingconfiguration")
            lightElevationDeg = f.double("lightelevationdeg", "lightelevation", "elevationdeg", "elevation",
                                         "lampelevationdeg", "lampelevation")
            lightAzimuthDeg = f.double("lightazimuthdeg", "lightazimuth", "azimuthdeg", "azimuth", "lampazimuthdeg",
                                       "lampazimuth")
            animationMode = f.string("animationmode", "animation", "animationtype", "mode")
            animationPreset = f.string("animationpreset", "motionpreset", "motion", "preset")
            animationFrames = f.int("animationframes", "animationframecount", "framecount", "frames")
            clearExisting = f.bool("clearexisting", "clearlayers", "clearall", "clearcanvas", "clear", "replaceexisting",
                                   "startfresh", "reset")
        }

        func write(_ out: inout DiscAgentWriter) throws {
            try out.put("title", title)
            try out.put("renderStyle", renderStyle)
            try out.put("stereoViewPreset", stereoViewPreset)
            try out.put("stereoProjectionMode", stereoProjectionMode)
            try out.put("discSpan", discSpan)
            try out.put("mediaPreset", mediaPreset)
            try out.put("viewingPreset", viewingPreset)
            try out.put("lightElevationDeg", lightElevationDeg)
            try out.put("lightAzimuthDeg", lightAzimuthDeg)
            try out.put("animationMode", animationMode)
            try out.put("animationPreset", animationPreset)
            try out.put("animationFrames", animationFrames)
            try out.put("clearExisting", clearExisting)
        }
    }

    public struct AddCurvedText: Sendable, Equatable {
        public var name: String?
        public var text: String?
        /// "top" or "bottom".
        public var arc: String?
        public var fontSizeMm: Double?
        public var trackingEm: Double?
        public var extrusionDepthMm: Double?
        public var placement: DiscDesignPlacement

        public init(name: String? = nil, text: String? = nil, arc: String? = nil, fontSizeMm: Double? = nil,
                    trackingEm: Double? = nil, extrusionDepthMm: Double? = nil,
                    placement: DiscDesignPlacement = DiscDesignPlacement()) {
            self.name = name
            self.text = text
            self.arc = arc
            self.fontSizeMm = fontSizeMm
            self.trackingEm = trackingEm
            self.extrusionDepthMm = extrusionDepthMm
            self.placement = placement
        }

        init(fields f: DiscAgentFields) {
            name = f.string("name", "layername")
            text = f.string("text", "string", "content", "label", "caption")
            arc = f.string("arc", "arcplacement", "textarc", "arcposition")
            fontSizeMm = f.double("fontsizemm", "fontsize", "textsizemm", "textsize", "size", "sizemm")
            trackingEm = f.double("trackingem", "tracking", "letterspacingem", "letterspacing")
            extrusionDepthMm = f.double("extrusiondepthmm", "extrusiondepth", "extrusionmm", "extrusion", "depthmm")
            placement = DiscDesignPlacement(fields: f)
        }

        func write(_ out: inout DiscAgentWriter) throws {
            try out.put("name", name)
            try out.put("text", text)
            try out.put("arc", arc)
            try out.put("fontSizeMm", fontSizeMm)
            try out.put("trackingEm", trackingEm)
            try out.put("extrusionDepthMm", extrusionDepthMm)
            try placement.write(&out)
        }
    }

    public struct AddShape: Sendable, Equatable {
        public var name: String?
        /// A `ParametricShape` name ("star", "Lightning Bolt", "moon"…).
        public var shape: String?
        public var placement: DiscDesignPlacement

        public init(name: String? = nil, shape: String? = nil, placement: DiscDesignPlacement = DiscDesignPlacement()) {
            self.name = name
            self.shape = shape
            self.placement = placement
        }

        init(fields f: DiscAgentFields) {
            name = f.string("name", "layername")
            shape = f.string("shape", "shapename", "shapetype", "parametricshape", "model", "preset")
            placement = DiscDesignPlacement(fields: f)
        }

        func write(_ out: inout DiscAgentWriter) throws {
            try out.put("name", name)
            try out.put("shape", shape)
            try placement.write(&out)
        }
    }

    public struct AddCustomSVG: Sendable, Equatable {
        public var name: String?
        /// Standalone `<svg viewBox="0 0 256 256">…</svg>` artwork drawn by the agent.
        public var svgMarkup: String?
        public var reliefHeight: Double?
        public var threshold: Double?
        public var invert: Bool?
        public var resolution: Int?
        public var placement: DiscDesignPlacement

        public init(name: String? = nil, svgMarkup: String? = nil, reliefHeight: Double? = nil, threshold: Double? = nil,
                    invert: Bool? = nil, resolution: Int? = nil, placement: DiscDesignPlacement = DiscDesignPlacement()) {
            self.name = name
            self.svgMarkup = svgMarkup
            self.reliefHeight = reliefHeight
            self.threshold = threshold
            self.invert = invert
            self.resolution = resolution
            self.placement = placement
        }

        init(fields f: DiscAgentFields) {
            name = f.string("name", "layername")
            svgMarkup = f.string("svgmarkup", "svg", "markup", "svgcode", "svgsource", "svgcontent", "svgstring",
                                 "vector", "artwork", "code")
            reliefHeight = f.double("reliefheight", "embossheight", "height", "relief", "reliefdepth")
            threshold = f.double("threshold", "inkthreshold", "cutoff")
            invert = f.bool("invert", "inverted", "invertpolarity", "negative")
            resolution = f.int("resolution", "gridresolution", "res", "detail")
            placement = DiscDesignPlacement(fields: f)
        }

        func write(_ out: inout DiscAgentWriter) throws {
            try out.put("name", name)
            try out.put("svgMarkup", svgMarkup)
            try out.put("reliefHeight", reliefHeight)
            try out.put("threshold", threshold)
            try out.put("invert", invert)
            try out.put("resolution", resolution)
            try placement.write(&out)
        }
    }

    public struct GenerateDepth3D: Sendable, Equatable {
        public var name: String?
        public var prompt: String?
        public var studioHologramFraming: Bool?
        /// `"subject"` (isolated subject) or `"discMandala"` (hole-aware 1:1 full-disc mandala).
        public var framing: String?
        public var reliefDepth: Double?
        public var backgroundCutoff: Double?
        public var placement: DiscDesignPlacement

        public init(name: String? = nil, prompt: String? = nil, studioHologramFraming: Bool? = nil,
                    framing: String? = nil, reliefDepth: Double? = nil, backgroundCutoff: Double? = nil,
                    placement: DiscDesignPlacement = DiscDesignPlacement()) {
            self.name = name
            self.prompt = prompt
            self.studioHologramFraming = studioHologramFraming
            self.framing = framing
            self.reliefDepth = reliefDepth
            self.backgroundCutoff = backgroundCutoff
            self.placement = placement
        }

        init(fields f: DiscAgentFields) {
            name = f.string("name", "layername")
            prompt = f.string("prompt", "description", "textprompt", "subject", "query")
            let rawFraming = f.string("framing", "framingmode", "imageframing", "imageframingmode")
            if let rawFraming {
                framing = rawFraming
                studioHologramFraming = f.bool("studiohologramframing", "studioframing", "hologramframing", "studio")
            } else {
                framing = nil
                studioHologramFraming = f.bool("studiohologramframing", "studioframing", "hologramframing", "studio",
                                               "framing")
            }
            reliefDepth = f.double("reliefdepth", "reliefheight", "relief", "depthstrength", "depthamount")
            backgroundCutoff = f.double("backgroundcutoff", "bgcutoff", "backgroundthreshold", "cutoff")
            placement = DiscDesignPlacement(fields: f)
        }

        func write(_ out: inout DiscAgentWriter) throws {
            try out.put("name", name)
            try out.put("prompt", prompt)
            try out.put("studioHologramFraming", studioHologramFraming)
            try out.put("framing", framing)
            try out.put("reliefDepth", reliefDepth)
            try out.put("backgroundCutoff", backgroundCutoff)
            try placement.write(&out)
        }
    }

    public struct GenerateMeshy3D: Sendable, Equatable {
        public var name: String?
        public var prompt: String?
        /// `"subject"` (isolated sculpture) or `"discMandala"` (hole-aware annular medallion).
        public var framing: String?
        public var placement: DiscDesignPlacement

        public init(name: String? = nil, prompt: String? = nil, framing: String? = nil,
                    placement: DiscDesignPlacement = DiscDesignPlacement()) {
            self.name = name
            self.prompt = prompt
            self.framing = framing
            self.placement = placement
        }

        init(fields f: DiscAgentFields) {
            name = f.string("name", "layername")
            prompt = f.string("prompt", "description", "textprompt", "subject", "query")
            framing = f.string("framing", "framingmode", "imageframing", "imageframingmode")
            placement = DiscDesignPlacement(fields: f)
        }

        func write(_ out: inout DiscAgentWriter) throws {
            try out.put("name", name)
            try out.put("prompt", prompt)
            try out.put("framing", framing)
            try placement.write(&out)
        }
    }

    public struct UpdateLayer: Sendable, Equatable {
        /// Target: the layer's UUID string (a unique prefix also matches)…
        public var layerId: String?
        /// …or its name (case-insensitive exact match, then substring).
        public var layerName: String?
        /// New name.
        public var name: String?
        public var text: String?
        public var arc: String?
        public var fontSizeMm: Double?
        public var trackingEm: Double?
        public var extrusionDepthMm: Double?
        public var isVisible: Bool?
        public var placement: DiscDesignPlacement

        public init(layerId: String? = nil, layerName: String? = nil, name: String? = nil, text: String? = nil,
                    arc: String? = nil, fontSizeMm: Double? = nil, trackingEm: Double? = nil,
                    extrusionDepthMm: Double? = nil, isVisible: Bool? = nil,
                    placement: DiscDesignPlacement = DiscDesignPlacement()) {
            self.layerId = layerId
            self.layerName = layerName
            self.name = name
            self.text = text
            self.arc = arc
            self.fontSizeMm = fontSizeMm
            self.trackingEm = trackingEm
            self.extrusionDepthMm = extrusionDepthMm
            self.isVisible = isVisible
            self.placement = placement
        }

        init(fields f: DiscAgentFields) {
            layerId = f.string("layerid", "id", "targetid", "uuid")
            layerName = f.string("layername", "targetname", "target", "layer", "targetlayer", "match")
            let rename = f.string("newname", "rename", "renameto")
            let plain = f.string("name")
            if layerId == nil, layerName == nil {
                // Only "name" was sent: it identifies the layer rather than renaming it.
                layerName = plain
                name = rename
            } else {
                name = rename ?? plain
            }
            text = f.string("text", "string", "content", "caption")
            arc = f.string("arc", "arcplacement", "textarc", "arcposition")
            fontSizeMm = f.double("fontsizemm", "fontsize", "textsizemm", "textsize")
            trackingEm = f.double("trackingem", "tracking", "letterspacingem", "letterspacing")
            extrusionDepthMm = f.double("extrusiondepthmm", "extrusiondepth", "extrusionmm", "extrusion", "depthmm")
            isVisible = f.bool("isvisible", "visible", "visibility", "show", "shown")
                ?? f.bool("hidden", "ishidden", "hide").map { !$0 }
            placement = DiscDesignPlacement(fields: f)
        }

        func write(_ out: inout DiscAgentWriter) throws {
            try out.put("layerId", layerId)
            try out.put("layerName", layerName)
            try out.put("name", name)
            try out.put("text", text)
            try out.put("arc", arc)
            try out.put("fontSizeMm", fontSizeMm)
            try out.put("trackingEm", trackingEm)
            try out.put("extrusionDepthMm", extrusionDepthMm)
            try out.put("isVisible", isVisible)
            try placement.write(&out)
        }
    }

    public struct RemoveLayer: Sendable, Equatable {
        public var layerId: String?
        public var layerName: String?

        public init(layerId: String? = nil, layerName: String? = nil) {
            self.layerId = layerId
            self.layerName = layerName
        }

        init(fields f: DiscAgentFields) {
            layerId = f.string("layerid", "id", "targetid", "uuid")
            layerName = f.string("layername", "name", "targetname", "target", "layer", "targetlayer", "match")
        }

        func write(_ out: inout DiscAgentWriter) throws {
            try out.put("layerId", layerId)
            try out.put("layerName", layerName)
        }
    }

    public struct ArrangeRing: Sendable, Equatable {
        /// Names or ids to arrange; empty = every visible non-text layer.
        public var layerNames: [String]?
        public var radiusMm: Double?
        public var startAngleDeg: Double?
        public var scale: Double?

        public init(layerNames: [String]? = nil, radiusMm: Double? = nil, startAngleDeg: Double? = nil,
                    scale: Double? = nil) {
            self.layerNames = layerNames
            self.radiusMm = radiusMm
            self.startAngleDeg = startAngleDeg
            self.scale = scale
        }

        init(fields f: DiscAgentFields) {
            layerNames = f.strings("layernames", "layers", "names", "layerids", "ids", "targets", "layername")
            radiusMm = f.double("radiusmm", "radius", "ringradiusmm", "ringradius", "ringmm", "ring", "r")
            startAngleDeg = f.double("startangledeg", "startangle", "startdeg", "start", "angledeg", "angle", "offsetdeg")
            scale = f.double("scale", "scalemm", "size", "sizemm")
        }

        func write(_ out: inout DiscAgentWriter) throws {
            try out.put("layerNames", layerNames)
            try out.put("radiusMm", radiusMm)
            try out.put("startAngleDeg", startAngleDeg)
            try out.put("scale", scale)
        }
    }

    public struct DuplicateLayer: Sendable, Equatable {
        public var layerId: String?
        public var layerName: String?
        public var name: String?
        public var placement: DiscDesignPlacement

        public init(layerId: String? = nil, layerName: String? = nil, name: String? = nil,
                    placement: DiscDesignPlacement = DiscDesignPlacement()) {
            self.layerId = layerId
            self.layerName = layerName
            self.name = name
            self.placement = placement
        }

        init(fields f: DiscAgentFields) {
            layerId = f.string("layerid", "id", "targetid", "uuid")
            layerName = f.string("layername", "targetname", "target", "layer", "source")
            name = f.string("newname", "copyname", "name")
            if layerId == nil, layerName == nil {
                layerName = name
                name = f.string("newname", "copyname")
            }
            placement = DiscDesignPlacement(fields: f)
        }

        func write(_ out: inout DiscAgentWriter) throws {
            try out.put("layerId", layerId)
            try out.put("layerName", layerName)
            try out.put("name", name)
            try placement.write(&out)
        }
    }

    public struct MirrorLayer: Sendable, Equatable {
        public var layerId: String?
        public var layerName: String?

        public init(layerId: String? = nil, layerName: String? = nil) {
            self.layerId = layerId
            self.layerName = layerName
        }

        init(fields f: DiscAgentFields) {
            layerId = f.string("layerid", "id", "targetid", "uuid")
            layerName = f.string("layername", "name", "targetname", "target", "layer")
        }

        func write(_ out: inout DiscAgentWriter) throws {
            try out.put("layerId", layerId)
            try out.put("layerName", layerName)
        }
    }

    public struct ReorderLayer: Sendable, Equatable {
        public var layerId: String?
        public var layerName: String?
        /// "front", "back", "up", "down"
        public var position: String?
        public var index: Int?

        public init(layerId: String? = nil, layerName: String? = nil, position: String? = nil, index: Int? = nil) {
            self.layerId = layerId
            self.layerName = layerName
            self.position = position
            self.index = index
        }

        init(fields f: DiscAgentFields) {
            layerId = f.string("layerid", "id", "targetid", "uuid")
            layerName = f.string("layername", "name", "targetname", "target", "layer")
            position = f.string("position", "direction", "move", "to")
            index = f.int("index", "toindex", "order")
        }

        func write(_ out: inout DiscAgentWriter) throws {
            try out.put("layerId", layerId)
            try out.put("layerName", layerName)
            try out.put("position", position)
            try out.put("index", index)
        }
    }

    public struct ApplyTemplate: Sendable, Equatable {
        public var template: String?

        public init(template: String? = nil) { self.template = template }

        init(fields f: DiscAgentFields) {
            template = f.string("template", "name", "preset", "look", "starter")
        }

        func write(_ out: inout DiscAgentWriter) throws {
            try out.put("template", template)
        }
    }

    public struct GeneratePrismLayers: Sendable, Equatable {
        public var name: String?
        public var prompt: String?
        public var framing: String?
        public var studioHologramFraming: Bool?
        public var reliefDepth: Double?
        public var backgroundCutoff: Double?
        public var placement: DiscDesignPlacement

        public init(name: String? = nil, prompt: String? = nil, framing: String? = nil,
                    studioHologramFraming: Bool? = nil, reliefDepth: Double? = nil,
                    backgroundCutoff: Double? = nil, placement: DiscDesignPlacement = DiscDesignPlacement()) {
            self.name = name
            self.prompt = prompt
            self.framing = framing
            self.studioHologramFraming = studioHologramFraming
            self.reliefDepth = reliefDepth
            self.backgroundCutoff = backgroundCutoff
            self.placement = placement
        }

        init(fields f: DiscAgentFields) {
            name = f.string("name", "layername")
            prompt = f.string("prompt", "description", "subject")
            framing = f.string("framing", "framingmode")
            studioHologramFraming = f.bool("studiohologramframing", "studioframing")
            reliefDepth = f.double("reliefdepth", "reliefheight", "relief")
            backgroundCutoff = f.double("backgroundcutoff", "cutoff")
            placement = DiscDesignPlacement(fields: f)
        }

        func write(_ out: inout DiscAgentWriter) throws {
            try out.put("name", name)
            try out.put("prompt", prompt)
            try out.put("framing", framing)
            try out.put("studioHologramFraming", studioHologramFraming)
            try out.put("reliefDepth", reliefDepth)
            try out.put("backgroundCutoff", backgroundCutoff)
            try placement.write(&out)
        }
    }

    // MARK: Coding

    private static let nameKeys = ["op", "operation", "action", "type", "kind", "command", "tool"]

    public init(from decoder: Decoder) throws {
        let fields = try DiscAgentFields(decoder)
        self = Self.named(in: fields) ?? .unsupported(fields.string(Self.nameKeys) ?? "unnamed")
    }

    /// The operation an object describes, or nil when nothing in it names a known one.
    static func named(in fields: DiscAgentFields) -> DiscDesignOperation? {
        for raw in fields.strings(each: nameKeys) {
            if let kind = Kind(named: raw) { return make(kind, fields) }
        }
        if let wrapped = fields.wrappedOperation() { return make(wrapped.kind, wrapped.fields) }
        // No usable name: two operations are unmistakable from their fields.
        if fields.has("svgmarkup", "svg") { return make(.addCustomSVG, fields) }
        if fields.has("shape") { return make(.addShape, fields) }
        return nil
    }

    private static func make(_ kind: Kind, _ fields: DiscAgentFields) -> DiscDesignOperation {
        switch kind {
        case .setProject: .setProject(SetProject(fields: fields))
        case .addCurvedText: .addCurvedText(AddCurvedText(fields: fields))
        case .addShape: .addShape(AddShape(fields: fields))
        case .addCustomSVG: .addCustomSVG(AddCustomSVG(fields: fields))
        case .generateDepth3D: .generateDepth3D(GenerateDepth3D(fields: fields))
        case .generateMeshy3D: .generateMeshy3D(GenerateMeshy3D(fields: fields))
        case .generatePrismLayers: .generatePrismLayers(GeneratePrismLayers(fields: fields))
        case .updateLayer: .updateLayer(UpdateLayer(fields: fields))
        case .duplicateLayer: .duplicateLayer(DuplicateLayer(fields: fields))
        case .mirrorLayer: .mirrorLayer(MirrorLayer(fields: fields))
        case .reorderLayer: .reorderLayer(ReorderLayer(fields: fields))
        case .removeLayer: .removeLayer(RemoveLayer(fields: fields))
        case .arrangeRing: .arrangeRing(ArrangeRing(fields: fields))
        case .applyTemplate: .applyTemplate(ApplyTemplate(fields: fields))
        }
    }

    /// Every JSON object in the list becomes an operation (unknown ones as `.unsupported`).
    static func list(from list: inout UnkeyedDecodingContainer) -> [DiscDesignOperation] {
        var out: [DiscDesignOperation] = []
        while !list.isAtEnd {
            if (try? list.decodeNil()) == true { continue }
            if let operation = try? list.decode(DiscDesignOperation.self) {
                out.append(operation)
            } else if (try? list.decode(DiscAgentSkip.self)) == nil {
                break
            }
        }
        return out
    }

    public func encode(to encoder: Encoder) throws {
        var out = DiscAgentWriter(encoder)
        try out.put("op", name)
        switch self {
        case .setProject(let op): try op.write(&out)
        case .addCurvedText(let op): try op.write(&out)
        case .addShape(let op): try op.write(&out)
        case .addCustomSVG(let op): try op.write(&out)
        case .generateDepth3D(let op): try op.write(&out)
        case .generateMeshy3D(let op): try op.write(&out)
        case .generatePrismLayers(let op): try op.write(&out)
        case .updateLayer(let op): try op.write(&out)
        case .duplicateLayer(let op): try op.write(&out)
        case .mirrorLayer(let op): try op.write(&out)
        case .reorderLayer(let op): try op.write(&out)
        case .removeLayer(let op): try op.write(&out)
        case .arrangeRing(let op): try op.write(&out)
        case .applyTemplate(let op): try op.write(&out)
        case .unsupported: break
        }
    }
}

// MARK: - Deferred assets & report

/// A generated asset the engine could only reserve a spot for: the app builds it
/// asynchronously (Meshy text-to-3D, or an AI image turned into a depth relief).
public enum DeferredAssetRequest: Sendable, Equatable, Identifiable {
    case depth3D(Depth3D)
    case meshy3D(Meshy3D)
    case prismLayers(PrismLayers)

    /// Fully resolved, clamped placement of the asset's layer.
    public struct Placement: Sendable, Equatable {
        public var fitDepth = false
        public var radiusMm: Double
        public var angleDeg: Double
        public var scale: Double
        public var rotationDeg: Double
        public var yaw3DDeg: Double
        public var pitch3DDeg: Double
        public var roll3DDeg: Double
        public var depthScale: Double
        public var zOffsetMm: Double
        public var curveAroundDisc: Bool
        public var curveStrength: Double
        public var symmetryMode: SymmetryMode
        public var repeatCount: Int
        public var carrierPeriodUm: Double
        public var spectralTint: LayerSpectralTint
        public var stereoViewMask: UInt8
        public var fillMode: LayerFillMode
        public var coverZoom: Double
        public var coverOffsetXMm: Double
        public var coverOffsetYMm: Double

        public init(radiusMm: Double, angleDeg: Double, scale: Double, rotationDeg: Double = 0,
                    yaw3DDeg: Double = 0, pitch3DDeg: Double = 0, roll3DDeg: Double = 0,
                    depthScale: Double = 1, zOffsetMm: Double = 0,
                    curveAroundDisc: Bool = false, curveStrength: Double = 1, symmetryMode: SymmetryMode = .none,
                    repeatCount: Int = 1, carrierPeriodUm: Double = 1.19,
                    spectralTint: LayerSpectralTint = .neutral, stereoViewMask: UInt8 = 0xFF,
                    fillMode: LayerFillMode = .ring, coverZoom: Double = 1.0,
                    coverOffsetXMm: Double = 0.0, coverOffsetYMm: Double = 0.0) {
            self.radiusMm = radiusMm
            self.angleDeg = angleDeg
            self.scale = scale
            self.rotationDeg = rotationDeg
            self.yaw3DDeg = yaw3DDeg
            self.pitch3DDeg = pitch3DDeg
            self.roll3DDeg = roll3DDeg
            self.depthScale = depthScale
            self.zOffsetMm = zOffsetMm
            self.curveAroundDisc = curveAroundDisc
            self.curveStrength = curveStrength
            self.symmetryMode = symmetryMode
            self.repeatCount = repeatCount
            self.carrierPeriodUm = carrierPeriodUm
            self.spectralTint = spectralTint
            self.stereoViewMask = stereoViewMask
            self.fillMode = fillMode
            self.coverZoom = DiscLayer.clampCoverZoom(coverZoom)
            self.coverOffsetXMm = DiscLayer.clampCoverOffset(coverOffsetXMm)
            self.coverOffsetYMm = DiscLayer.clampCoverOffset(coverOffsetYMm)
        }

        /// A layer with this placement (used for the stand-in and for the finished asset).
        public func layer(id: UUID = UUID(), name: String, content: LayerContent) -> DiscLayer {
            DiscLayer(id: id, name: name, content: content, radiusMm: radiusMm, angleDeg: angleDeg, scale: scale,
                      rotationDeg: rotationDeg, yaw3DDeg: yaw3DDeg, pitch3DDeg: pitch3DDeg, roll3DDeg: roll3DDeg,
                      depthScale: depthScale, zOffsetMm: zOffsetMm, curveAroundDisc: curveAroundDisc,
                      curveStrength: curveStrength, carrierPeriodUm: carrierPeriodUm, spectralTint: spectralTint,
                      stereoViewMask: stereoViewMask, repeatCount: repeatCount, symmetryMode: symmetryMode,
                      fillMode: fillMode, coverZoom: coverZoom,
                      coverOffsetXMm: coverOffsetXMm, coverOffsetYMm: coverOffsetYMm)
        }
    }

    public struct Depth3D: Sendable, Equatable {
        public var id: UUID
        public var name: String
        public var prompt: String
        public var studioHologramFraming: Bool
        public var framing: ImageFramingMode
        /// 0.08…1 (default 0.45).
        public var reliefDepth: Double
        /// 0…0.85 (default 0.18); higher removes more background.
        public var backgroundCutoff: Double
        public var placement: Placement
        /// Stand-in layer holding the asset's spot, when the engine inserted one.
        public var placeholderLayerID: UUID?

        public init(id: UUID, name: String, prompt: String, studioHologramFraming: Bool,
                    framing: ImageFramingMode = .subject, reliefDepth: Double, backgroundCutoff: Double,
                    placement: Placement, placeholderLayerID: UUID?) {
            self.id = id
            self.name = name
            self.prompt = prompt
            self.studioHologramFraming = studioHologramFraming
            self.framing = framing
            self.reliefDepth = reliefDepth
            self.backgroundCutoff = backgroundCutoff
            self.placement = placement
            self.placeholderLayerID = placeholderLayerID
        }
    }

    public struct Meshy3D: Sendable, Equatable {
        public var id: UUID
        public var name: String
        public var prompt: String
        public var framing: ImageFramingMode
        public var placement: Placement
        public var placeholderLayerID: UUID?

        public init(id: UUID, name: String, prompt: String, framing: ImageFramingMode = .subject,
                    placement: Placement, placeholderLayerID: UUID?) {
            self.id = id
            self.name = name
            self.prompt = prompt
            self.framing = framing
            self.placement = placement
            self.placeholderLayerID = placeholderLayerID
        }
    }

    public struct PrismLayers: Sendable, Equatable {
        public var id: UUID
        public var name: String
        public var prompt: String
        public var studioHologramFraming: Bool
        public var framing: ImageFramingMode
        public var reliefDepth: Double
        public var backgroundCutoff: Double
        public var placement: Placement
        public var placeholderLayerID: UUID?

        public init(id: UUID, name: String, prompt: String, studioHologramFraming: Bool,
                    framing: ImageFramingMode = .subject, reliefDepth: Double, backgroundCutoff: Double,
                    placement: Placement, placeholderLayerID: UUID?) {
            self.id = id
            self.name = name
            self.prompt = prompt
            self.studioHologramFraming = studioHologramFraming
            self.framing = framing
            self.reliefDepth = reliefDepth
            self.backgroundCutoff = backgroundCutoff
            self.placement = placement
            self.placeholderLayerID = placeholderLayerID
        }
    }

    public var id: UUID {
        switch self {
        case .depth3D(let request): request.id
        case .meshy3D(let request): request.id
        case .prismLayers(let request): request.id
        }
    }

    public var name: String {
        switch self {
        case .depth3D(let request): request.name
        case .meshy3D(let request): request.name
        case .prismLayers(let request): request.name
        }
    }

    public var prompt: String {
        switch self {
        case .depth3D(let request): request.prompt
        case .meshy3D(let request): request.prompt
        case .prismLayers(let request): request.prompt
        }
    }

    public var placement: Placement {
        switch self {
        case .depth3D(let request): request.placement
        case .meshy3D(let request): request.placement
        case .prismLayers(let request): request.placement
        }
    }

    public var placeholderLayerID: UUID? {
        switch self {
        case .depth3D(let request): request.placeholderLayerID
        case .meshy3D(let request): request.placeholderLayerID
        case .prismLayers(let request): request.placeholderLayerID
        }
    }
}

/// What applying a plan did.
public struct DiscDesignApplyReport: Sendable, Equatable {
    /// The plan's summary (or a generated one when the model sent none).
    public var summary: String
    /// New layers, in insertion order (includes stand-ins for deferred assets).
    public var addedLayerIDs: [UUID]
    /// Pre-existing layers that changed (`updateLayer` and `arrangeRing`).
    public var updatedLayerIDs: [UUID]
    /// Pre-existing layers removed (`removeLayer` and `clearExisting`).
    public var removedCount: Int
    public var deferredAssets: [DeferredAssetRequest]
    /// Things skipped or adjusted, in plain language.
    public var warnings: [String]
    /// Compact chips for the chat card: "+2 text", "+1 SVG", "arranged 4"…
    public var badges: [String]
    /// False when the plan left the project exactly as it was.
    public var didChange: Bool
    /// Optional bench viewing setup requested by the agent (`bdWideStereo`, `bdTurntable360`, etc.).
    public var viewingPreset: ViewingConfigurationPreset? = nil
}

// MARK: - Engine

/// Pure, deterministic executor of design plans: no network, no UI. Every numeric value
/// is clamped to `DiscDesignBounds`; anything it cannot do is skipped with a warning
/// instead of failing the plan.
public enum DiscDesignEngine {
    public struct Options: Sendable, Equatable {
        /// Hold each generated asset's spot with a parametric stand-in layer until the real
        /// one arrives, so the layout (and later turns) can already refer to it.
        public var insertPlaceholders: Bool

        public init(insertPlaceholders: Bool = true) { self.insertPlaceholders = insertPlaceholders }
    }

    public static func apply(
        _ plan: DiscDesignPlan,
        to project: inout DiscProject,
        options: Options = Options(),
        calibrationLookup: @escaping @Sendable (BluRayMediaPreset) -> Double = { SpiralCalibrationStore.shearTrimDeg(for: $0) }
    ) -> DiscDesignApplyReport {
        var run = Run(project: project, options: options, calibrationLookup: calibrationLookup)
        for (index, operation) in plan.operations.enumerated() {
            guard index < DiscDesignBounds.maxOperations else {
                run.warn("The plan was long: only its first \(DiscDesignBounds.maxOperations) operations were applied.")
                break
            }
            run.apply(operation)
        }
        run.project.normalizeGroups()
        let report = run.report(summary: plan.summary, original: project)
        project = run.project
        return report
    }

    // MARK: Lenient names

    /// Render style by raw value, label or loose wording.
    public static func renderStyle(named raw: String) -> HologramRenderStyle? {
        let key = DiscAgentText.key(raw)
        // Any style this build knows ("sculpted3D", "stereoParallax3D", "crispHologram").
        if let exact = HologramRenderStyle.allCases.first(where: {
            DiscAgentText.key($0.rawValue) == key || DiscAgentText.key($0.label) == key
        }) { return exact }
        // Legacy "deepParallax" maps to `.sculpted3D` (`.deepParallax` alias).
        if key == "deepparallax" { return .sculpted3D }
        let nearest: [(String, HologramRenderStyle)] = [
            ("stereo", .stereoParallax3D), ("parallax", .stereoParallax3D),
            ("sculpted", .sculpted3D), ("true3d", .sculpted3D),
            ("3d", .sculpted3D), ("depth", .sculpted3D), ("deep", .sculpted3D),
            ("crisp", .crispHologram), ("sharp", .crispHologram), ("flat", .crispHologram), ("art", .crispHologram),
            ("rainbow", .crispHologram),
        ]
        return nearest.first { key.contains($0.0) }?.1
    }

    /// Symmetry mode by raw value or alias ("quad", "radial", "kaleidoscope", "mirrorX", "mandala", "off"…).
    public static func symmetryMode(named raw: String) -> SymmetryMode? {
        let key = DiscAgentText.key(raw)
        if let exact = SymmetryMode.allCases.first(where: { $0.rawValue.lowercased() == key }) { return exact }
        func has(_ words: String...) -> Bool { words.contains { key.contains($0) } }
        if has("kaleid", "mandala", "snowflake", "dihedral") { return .kaleidoscope }
        if has("quad", "4way", "fourway", "fourfold", "4fold") { return .quad }
        if has("radial", "rotation", "circular", "polar", "array", "spoke") { return .radial }
        if has("mirrory", "vertical", "topbottom", "updown") || key == "y" || key == "tb" { return .mirrorY }
        if has("mirrorx", "horizontal", "leftright", "bilateral", "mirror") || key == "x" || key == "lr" { return .mirrorX }
        if ["off", "no", "false", "single", "0", "nosymmetry", "asymmetric"].contains(key) { return SymmetryMode.none }
        return nil
    }

    public static func animationMode(named raw: String) -> DiscAnimationMode? {
        let key = DiscAgentText.key(raw)
        if let exact = DiscAnimationMode.allCases.first(where: {
            DiscAgentText.key($0.rawValue) == key || DiscAgentText.key($0.label) == key
        }) { return exact }
        func has(_ words: String...) -> Bool { words.contains { key.contains($0) } }
        if has("turntable", "spin", "rotat", "360") { return .turntable }
        if has("tilt", "flip", "animat") { return .tiltFlipbook }
        if has("static", "depth", "parallax", "still") || ["none", "off", "3d"].contains(key) { return .static3D }
        return nil
    }

    public static func textArc(named raw: String) -> TextArcPlacement? {
        let key = DiscAgentText.key(raw)
        if key.contains("bottom") || key.contains("lower") || key.contains("under") || key.contains("down") { return .bottom }
        if key.contains("top") || key.contains("upper") || key.contains("over") || key.contains("up") { return .top }
        return nil
    }

    /// Fill mode by raw value, label or alias (`"ring"`, `"cover"`, `"fullDisc"`, `"full"`…).
    public static func fillMode(named raw: String) -> LayerFillMode? {
        let key = DiscAgentText.key(raw)
        if let exact = LayerFillMode.allCases.first(where: {
            DiscAgentText.key($0.rawValue) == key || DiscAgentText.key($0.label) == key
        }) { return exact }
        if ["cover", "fulldisc", "full", "annular", "mandala", "whole", "wholedisc", "disc"].contains(key) {
            return .cover
        }
        if ["ring", "orbit", "spot", "placed", "local"].contains(key) {
            return .ring
        }
        return nil
    }

    /// Image framing mode by raw value, label or alias (`"subject"`, `"discMandala"`, `"mandala"`…).
    public static func imageFramingMode(named raw: String) -> ImageFramingMode? {
        let key = DiscAgentText.key(raw)
        if let exact = ImageFramingMode.allCases.first(where: {
            DiscAgentText.key($0.rawValue) == key || DiscAgentText.key($0.label) == key
        }) { return exact }
        if key.contains("mandala") || key.contains("annul") || key.contains("fulldisc")
            || key.contains("disc") || key.contains("cover") || key.contains("hole") {
            return .discMandala
        }
        if key.contains("subject") || key.contains("isolated") || key.contains("single")
            || key.contains("object") || key.contains("studio") {
            return .subject
        }
        return nil
    }

    /// Resolves a requested symmetry (either part may be missing) against the layer's
    /// current one. Mirror modes have a fixed copy count; radial × 1 is a single copy.
    public static func symmetry(mode requested: SymmetryMode?, count requestedCount: Int?, current: SymmetryMode = .none,
                                currentCount: Int = 1) -> (mode: SymmetryMode, count: Int) {
        let count = requestedCount.map { $0.clamped(to: DiscDesignBounds.repeatCount) }
        guard let requested else {
            guard let count else { return (current, current.usesCount ? currentCount : 1) }
            if count > 1 {
                let mode = current.usesCount ? current : SymmetryMode.radial
                return (mode, count.clamped(to: mode.countRange))
            }
            return current.usesCount ? (.none, 1) : (current, 1)
        }
        switch requested {
        case .none, .mirrorX, .mirrorY, .quad:
            return (requested, 1)
        case .radial:
            if count == 1 { return (.none, 1) }
            return (.radial, (count ?? (currentCount >= 2 ? currentCount : 6)).clamped(to: requested.countRange))
        case .kaleidoscope:
            return (.kaleidoscope, (count ?? (currentCount >= 2 ? currentCount : 6)).clamped(to: requested.countRange))
        }
    }

    public static func spectralTint(named raw: String) -> LayerSpectralTint? {
        let key = DiscAgentText.key(raw)
        if let exact = LayerSpectralTint.allCases.first(where: {
            DiscAgentText.key($0.rawValue) == key || DiscAgentText.key($0.label) == key
        }) { return exact }
        if key.contains("silver") || key.contains("white") || key.contains("neutral") { return .neutral }
        if key.contains("crimson") || key.contains("red") || key.contains("fire") { return .crimson }
        if key.contains("gold") || key.contains("amber") || key.contains("yellow") { return .warmGold }
        if key.contains("emerald") || key.contains("green") { return .emerald }
        if key.contains("blue") || key.contains("cyan") || key.contains("ice") { return .electricBlue }
        if key.contains("solar") { return .prismSolar }
        if key.contains("nebula") || key.contains("violet") || key.contains("purple") { return .prismNebula }
        if key.contains("motion") || key.contains("dual") || key.contains("flip") { return .prismMotion }
        if key.contains("spectrum") || key.contains("rainbow") || key.contains("prism") { return .prismSpectrum }
        return nil
    }

    public static func stereoViewPreset(named raw: String) -> StereoViewPreset? {
        let key = DiscAgentText.key(raw)
        if let exact = StereoViewPreset.allCases.first(where: {
            DiscAgentText.key($0.rawValue) == key || DiscAgentText.key($0.label) == key
        }) { return exact }
        if key.contains("continuous") || key.contains("fullband") || key.contains("smooth") || key.contains("8") {
            return .continuousFullBand8
        }
        if key.contains("bright") || key.contains("pair") || key.contains("2") { return .ultraBrightPair }
        if key.contains("balanced") || key.contains("4") { return .balancedStereo4 }
        if key.contains("narrow") || key.contains("laser") { return .narrowband8 }
        return nil
    }

    public static func stereoProjectionMode(named raw: String) -> StereoProjectionMode? {
        let key = DiscAgentText.key(raw)
        if key.contains("tangential") { return .tangential }
        if key.contains("sector") {
            let digits = raw.filter(\.isNumber)
            let n = Int(digits) ?? 4
            return .sectorUpright(sectorCount: max(1, min(12, n)))
        }
        if key.contains("upright") || key.contains("top") { return .uprightTopArc }
        return nil
    }

    public static func discSpan(named raw: String) -> DiscSpan? {
        let key = DiscAgentText.key(raw)
        if let exact = DiscSpan.allCases.first(where: { DiscAgentText.key($0.label) == key }) { return exact }
        if key.contains("full") || key.contains("34") || key.contains("25") { return .full }
        if key.contains("half") || key.contains("20") { return .halfDisc }
        if key.contains("quick") || key.contains("7") { return .quickRing }
        if key.contains("auto") { return .autoFit }
        if key.contains("track") { return .track }
        if key.contains("band") { return .band }
        if key.contains("lab") { return .lab }
        return nil
    }

    public static func mediaPreset(named raw: String) -> BluRayMediaPreset? {
        if raw.contains(",") { return BluRayMediaPreset(rawValue: raw) }
        let key = DiscAgentText.key(raw)
        if let exact = BluRayMediaPreset.allCases.first(where: {
            DiscAgentText.key($0.rawValue) == key || DiscAgentText.key($0.label) == key
        }) { return exact }
        if key.contains("cmc") || key.contains("ba5") { return .cmcmagBA5 }
        return nil
    }

    public static func viewingPreset(named raw: String) -> ViewingConfigurationPreset? {
        let key = DiscAgentText.key(raw)
        if let exact = ViewingConfigurationPreset.allCases.first(where: {
            DiscAgentText.key($0.rawValue) == key || DiscAgentText.key($0.label) == key || DiscAgentText.key($0.shortLabel) == key
        }) { return exact }
        if key.contains("turntable") || key.contains("360") || key.contains("spin") { return .bdTurntable360 }
        if key.contains("dvd") { return .dvdStereo }
        if key.contains("wide") || key.contains("stereo") || key.contains("bd") { return .bdWideStereo }
        if key.contains("bench") || key.contains("studio") || key.contains("default") { return .benchDefault }
        return nil
    }

    public static func starterTemplate(named raw: String) -> StarterTemplate? {
        let key = DiscAgentText.key(raw)
        if let exact = StarterTemplate.allCases.first(where: {
            DiscAgentText.key($0.rawValue) == key || DiscAgentText.key($0.label) == key
        }) { return exact }
        if key.contains("cat") || key.contains("kitsune") || key.contains("moonlit") { return .moonlitCat }
        if key.contains("valkyrie") || key.contains("android") || key.contains("cyber") || key.contains("mech") || key.contains("robot") {
            return .cyberValkyrie
        }
        if key.contains("dragon") || key.contains("wyrm") { return .celestialDragon }
        if key.contains("koi") || key.contains("fish") || key.contains("yinyang") { return .twinKoi }
        if key.contains("phoenix") || key.contains("tilt") || key.contains("emblem") || key.contains("wing") {
            return .animatedTiltEmblem
        }
        if key.contains("merkaba") || key.contains("flower") || key.contains("portal") { return .merkabaMandala }
        if key.contains("metatron") || key.contains("cube") || key.contains("sacred") || key.contains("geometry") {
            return .metatronCube
        }
        if key.contains("lotus") || key.contains("torus") || key.contains("mandala") || key.contains("celestial") {
            return .celestialMandala
        }
        if key.contains("rotating") || key.contains("depth") { return .rotating3DDepth }
        if key.contains("stereo") || key.contains("showcase") { return .trueStereoV2 }
        if key.contains("vinyl") || key.contains("saturn") { return .merkabaMandala }
        return nil
    }

    // MARK: Executor

    private enum AddedKind { case text, shape, svg, depth, meshy, prism }

    private struct Settings: Equatable {
        var title: String
        var renderStyle: HologramRenderStyle
        var stereoViewPreset: StereoViewPreset?
        var stereoProjectionMode: StereoProjectionMode
        var discSpan: DiscSpan
        var mediaPreset: BluRayMediaPreset
        var lightElevationDeg: Double
        var lightAzimuthDeg: Double
        var mode: DiscAnimationMode
        var preset: MotionPreset?
        var frameCount: Int

        init(_ project: DiscProject) {
            title = project.title
            renderStyle = project.renderStyle
            stereoViewPreset = project.stereoViewPreset
            stereoProjectionMode = project.stereoProjectionMode
            discSpan = project.discSpan
            mediaPreset = project.mediaPreset
            lightElevationDeg = project.lightElevationDeg
            lightAzimuthDeg = project.lightAzimuthDeg
            mode = project.animation.mode
            preset = project.animation.preset
            frameCount = project.animation.frameCount
        }
    }

    private struct PlacementDefaults {
        var radiusMm = 41.0
        /// Nil scatters new layers around the disc like the Design dock does.
        var angleDeg: Double?
        var scale = 9.0
        var depthScale = 1.0
        var carrierPeriodUm = 1.19
        var fillMode: LayerFillMode = .ring
    }

    private struct Run {
        var project: DiscProject
        let options: Options
        let calibrationLookup: @Sendable (BluRayMediaPreset) -> Double
        /// Layers that were on the disc before this plan.
        let preexisting: Set<UUID>
        var added: [(id: UUID, kind: AddedKind)] = []
        var updated: [UUID] = []
        /// Layers changed by `updateLayer` (the "updated N" badge).
        var patched: Set<UUID> = []
        var removedByOperation = 0
        var clearedCount = 0
        var arrangedCount = 0
        var settingsChanged = false
        var viewingPreset: ViewingConfigurationPreset?
        var deferred: [DeferredAssetRequest] = []
        var warnings: [String] = []

        init(project: DiscProject, options: Options, calibrationLookup: @escaping @Sendable (BluRayMediaPreset) -> Double) {
            self.project = project
            self.options = options
            self.calibrationLookup = calibrationLookup
            preexisting = Set(project.layers.map(\.id))
        }

        mutating func warn(_ message: String) {
            if warnings.last != message { warnings.append(message) }
        }

        mutating func apply(_ operation: DiscDesignOperation) {
            switch operation {
            case .setProject(let op): setProject(op)
            case .addCurvedText(let op): addCurvedText(op)
            case .addShape(let op): addShape(op)
            case .addCustomSVG(let op): addCustomSVG(op)
            case .generateDepth3D(let op): generateDepth3D(op)
            case .generateMeshy3D(let op): generateMeshy3D(op)
            case .generatePrismLayers(let op): generatePrismLayers(op)
            case .updateLayer(let op): updateLayer(op)
            case .duplicateLayer(let op): duplicateLayer(op)
            case .mirrorLayer(let op): mirrorLayer(op)
            case .reorderLayer(let op): reorderLayer(op)
            case .removeLayer(let op): removeLayer(op)
            case .arrangeRing(let op): arrangeRing(op)
            case .applyTemplate(let op): applyTemplate(op)
            case .unsupported(let name): warn("Skipped an unsupported operation (“\(name)”).")
            }
        }

        // MARK: Project settings

        mutating func setProject(_ op: DiscDesignOperation.SetProject) {
            let before = Settings(project)
            if op.clearExisting == true { clearExisting() }
            let title = DiscAgentText.clean(op.title, limit: DiscDesignBounds.maxTitleLength)
            if !title.isEmpty { project.title = title }
            if let raw = op.renderStyle, !DiscAgentText.key(raw).isEmpty {
                if let style = DiscDesignEngine.renderStyle(named: raw) {
                    project.renderStyle = style
                    if style == .stereoParallax3D && project.stereoViewPreset == nil {
                        project.stereoViewPreset = .continuousFullBand8
                    }
                } else {
                    warn("Unknown render style “\(raw)”: kept \(project.renderStyle.label).")
                }
            }
            if let raw = op.stereoViewPreset, !DiscAgentText.key(raw).isEmpty {
                if let preset = DiscDesignEngine.stereoViewPreset(named: raw) {
                    project.stereoViewPreset = preset
                } else {
                    warn("Unknown stereo preset “\(raw)”.")
                }
            }
            if let raw = op.stereoProjectionMode, !DiscAgentText.key(raw).isEmpty {
                if let projMode = DiscDesignEngine.stereoProjectionMode(named: raw) {
                    project.stereoProjectionMode = projMode
                } else {
                    warn("Unknown stereo projection “\(raw)”.")
                }
            }
            if let raw = op.discSpan, !DiscAgentText.key(raw).isEmpty {
                if let span = DiscDesignEngine.discSpan(named: raw) {
                    project.discSpan = span
                } else {
                    warn("Unknown disc span “\(raw)”.")
                }
            }
            if let raw = op.mediaPreset, !DiscAgentText.key(raw).isEmpty {
                if let preset = DiscDesignEngine.mediaPreset(named: raw) {
                    project.mediaPreset = preset
                    project.spiralShearTrimDeg = calibrationLookup(preset)
                } else {
                    warn("Unknown media preset “\(raw)”.")
                }
            }
            if let raw = op.viewingPreset, !DiscAgentText.key(raw).isEmpty {
                if let vp = DiscDesignEngine.viewingPreset(named: raw) {
                    viewingPreset = vp
                } else {
                    warn("Unknown viewing setup “\(raw)”.")
                }
            }
            if let elevation = op.lightElevationDeg {
                project.lightElevationDeg = elevation.clamped(to: DiscDesignBounds.lightElevationDeg)
            }
            if let azimuth = op.lightAzimuthDeg { project.lightAzimuthDeg = DiscLayer.normalizedAngle(azimuth) }
            var modeGiven = false
            if let raw = op.animationMode, !DiscAgentText.key(raw).isEmpty {
                if let mode = DiscDesignEngine.animationMode(named: raw) {
                    project.animation.mode = mode
                    modeGiven = true
                } else {
                    warn("Unknown animation mode “\(raw)”: kept \(project.animation.mode.label).")
                }
            }
            if let raw = op.animationPreset, !["", "none", "off"].contains(DiscAgentText.key(raw)) {
                if let preset = MotionPreset.named(raw) {
                    project.animation.preset = preset
                    // A motion preset only plays in an animated mode.
                    if !modeGiven, project.animation.mode == .static3D {
                        project.animation.mode = .tiltFlipbook
                        warn("Switched to \(DiscAnimationMode.tiltFlipbook.label) so the \(preset.label) motion plays.")
                    }
                } else {
                    warn("Unknown animation preset “\(raw)”: left the motion unchanged.")
                }
            }
            if let frames = op.animationFrames {
                project.animation.frameCount = frames.clamped(to: DiscAnimation.frameRange)
            }
            if Settings(project) != before { settingsChanged = true }
        }

        /// Removes the layers that were on the disc before this plan (never ones the plan
        /// itself added, wherever `clearExisting` appears in it).
        private mutating func clearExisting() {
            let doomed = Set(project.layers.map(\.id)).intersection(preexisting)
            guard !doomed.isEmpty else { return }
            project.layers.removeAll { doomed.contains($0.id) }
            clearedCount += doomed.count
            forget(doomed)
        }

        /// Drops every trace of removed layers from the bookkeeping and the animation.
        private mutating func forget(_ ids: Set<UUID>) {
            updated.removeAll { ids.contains($0) }
            patched.subtract(ids)
            added.removeAll { ids.contains($0.id) }
            deferred.removeAll { $0.placeholderLayerID.map(ids.contains) ?? false }
            if let book = project.animation.flipbook, ids.contains(book.layerID) { project.animation.flipbook = nil }
        }

        // MARK: Shared placement

        private var scatterAngle: Double { Double((project.layers.count * 67 + 270) % 360) }

        private static func rotation(_ degrees: Double) -> Double {
            var turned = degrees.truncatingRemainder(dividingBy: 360)
            if turned > 180 { turned -= 360 } else if turned <= -180 { turned += 360 }
            return turned
        }

        /// 0…1; values above 1 are read as percent.
        private static func strength(_ value: Double) -> Double {
            (value > 1 ? value / 100 : value).clamped(to: DiscDesignBounds.curveStrength)
        }

        private mutating func namedSymmetry(_ raw: String?, on label: String, fallback: SymmetryMode) -> SymmetryMode? {
            guard let raw, !DiscAgentText.key(raw).isEmpty else { return nil }
            if let mode = DiscDesignEngine.symmetryMode(named: raw) { return mode }
            warn("Unknown symmetry “\(raw)” on “\(label)”: \(fallback == .none ? "placed a single copy" : "kept \(fallback.label)").")
            return nil
        }

        private mutating func namedFillMode(_ raw: String?, on label: String, fallback: LayerFillMode) -> LayerFillMode? {
            guard let raw, !DiscAgentText.key(raw).isEmpty else { return nil }
            if let mode = DiscDesignEngine.fillMode(named: raw) { return mode }
            warn("Unknown fillMode “\(raw)” on “\(label)”: kept \(fallback.label).")
            return nil
        }

        private mutating func namedFraming(_ raw: String?, on label: String) -> ImageFramingMode {
            guard let raw, !DiscAgentText.key(raw).isEmpty else { return .subject }
            if let mode = DiscDesignEngine.imageFramingMode(named: raw) { return mode }
            warn("Unknown framing “\(raw)” on “\(label)”: used \(ImageFramingMode.subject.label).")
            return .subject
        }

        private mutating func resolve(_ placement: DiscDesignPlacement, defaults: PlacementDefaults,
                                      label: String) -> DeferredAssetRequest.Placement {
            let named = namedSymmetry(placement.symmetryMode, on: label, fallback: .none)
            let symmetry = DiscDesignEngine.symmetry(mode: named, count: placement.repeatCount)
            let curved = placement.curveAroundDisc ?? ((placement.curveStrength ?? 0) > 0)
            let fill = namedFillMode(placement.fillMode, on: label, fallback: defaults.fillMode) ?? defaults.fillMode
            let zoom = (placement.coverZoom ?? 1.0).clamped(to: DiscDesignBounds.coverZoom)
            let coverX = (placement.coverOffsetXMm ?? 0.0).clamped(to: DiscDesignBounds.coverOffsetMm)
            let coverY = (placement.coverOffsetYMm ?? 0.0).clamped(to: DiscDesignBounds.coverOffsetMm)
            let tint: LayerSpectralTint
            if let rawTint = placement.spectralTint, !DiscAgentText.key(rawTint).isEmpty {
                if let parsed = DiscDesignEngine.spectralTint(named: rawTint) {
                    tint = parsed
                } else {
                    warn("Unknown spectralTint “\(rawTint)” on “\(label)”: used neutral.")
                    tint = .neutral
                }
            } else {
                tint = .neutral
            }
            let viewMask = UInt8(clamping: placement.stereoViewMask ?? 0xFF)
            var resolved = DeferredAssetRequest.Placement(
                radiusMm: (placement.radiusMm ?? defaults.radiusMm).clamped(to: DiscDesignBounds.radiusMm),
                angleDeg: DiscLayer.normalizedAngle(placement.angleDeg ?? defaults.angleDeg ?? scatterAngle),
                scale: (placement.scale ?? defaults.scale).clamped(to: DiscDesignBounds.scale),
                rotationDeg: Self.rotation(placement.rotationDeg ?? 0),
                yaw3DDeg: Self.rotation(placement.yaw3DDeg ?? 0),
                pitch3DDeg: Self.rotation(placement.pitch3DDeg ?? 0),
                roll3DDeg: Self.rotation(placement.roll3DDeg ?? 0),
                depthScale: (placement.depthScale ?? defaults.depthScale).clamped(to: DiscDesignBounds.depthScale),
                zOffsetMm: (placement.zOffsetMm ?? 0).clamped(to: DiscDesignBounds.zOffsetMm),
                curveAroundDisc: curved,
                curveStrength: Self.strength(placement.curveStrength ?? 1),
                symmetryMode: symmetry.mode, repeatCount: symmetry.count,
                carrierPeriodUm: (placement.carrierPeriodUm ?? defaults.carrierPeriodUm)
                    .clamped(to: DiscDesignBounds.carrierPeriodUm),
                spectralTint: tint, stereoViewMask: viewMask,
                fillMode: fill, coverZoom: zoom,
                coverOffsetXMm: coverX, coverOffsetYMm: coverY)
            resolved.fitDepth = placement.depthScale == nil
            return resolved
        }

        private func cleanName(_ raw: String?, fallback: String) -> String {
            let name = DiscAgentText.clean(raw, limit: DiscDesignBounds.maxNameLength)
            return name.isEmpty ? fallback : name
        }

        private mutating func hasRoom(for name: String) -> Bool {
            guard project.layers.count >= DiscDesignBounds.maxLayers else { return true }
            warn("The disc already has \(DiscDesignBounds.maxLayers) layers: skipped “\(name)”.")
            return false
        }

        private mutating func insert(_ layer: DiscLayer, as kind: AddedKind) {
            var layer = layer
            moveOffMirrorAxis(&layer)
            if layer.kind != .curvedText3D { noteIfCropped(layer) }
            project.layers.append(layer)
            added.append((layer.id, kind))
        }

        /// A mirrored layer sitting on its own mirror axis hides its reflection: nudge it
        /// off the axis exactly as the inspector's symmetry buttons do.
        private mutating func moveOffMirrorAxis(_ layer: inout DiscLayer) {
            guard layer.fillMode == .ring,
                  [.mirrorX, .mirrorY, .quad, .kaleidoscope].contains(layer.symmetryMode) else { return }
            let before = layer.angleDeg
            layer.setSymmetryMode(layer.symmetryMode, nudgeOffAxis: true)
            if layer.angleDeg != before {
                warn(String(format: "Moved “%@” off its mirror axis (%.0f° → %.0f°) so the reflection shows.",
                            layer.name, before, layer.angleDeg))
            }
        }

        private mutating func noteIfCropped(_ layer: DiscLayer) {
            guard layer.fillMode == .ring else { return }
            let band = DiscDesignBounds.radiusMm
            let slack = layer.scale * 0.35
            if layer.radiusMm - layer.scale < band.lowerBound - slack || layer.radiusMm + layer.scale > band.upperBound + slack {
                warn(String(format: "“%@” reaches past the %.0f–%.0f mm band and is cropped there.", layer.name,
                            band.lowerBound, band.upperBound))
            }
        }

        // MARK: Curved text

        mutating func addCurvedText(_ op: DiscDesignOperation.AddCurvedText) {
            let text = DiscAgentText.clean(op.text, limit: DiscDesignBounds.maxTextLength)
            guard !text.isEmpty else {
                warn("Skipped a text layer with no text.")
                return
            }
            let name = cleanName(op.name, fallback: text)
            guard hasRoom(for: name) else { return }
            let placement = op.placement
            var arc: TextArcPlacement?
            if let raw = op.arc, !DiscAgentText.key(raw).isEmpty {
                arc = DiscDesignEngine.textArc(named: raw)
                if arc == nil { warn("Unknown text arc “\(raw)” on “\(name)”: chose it from the angle.") }
            }
            if arc == nil, let angle = placement.angleDeg {
                let normalised = DiscLayer.normalizedAngle(angle)
                arc = normalised > 180 && normalised < 360 ? .bottom : .top
            }
            let resolvedArc = arc ?? .top
            let bottom = resolvedArc == .bottom
            let spec = CurvedTextSpec(
                text: text,
                fontSizeMm: (op.fontSizeMm ?? 5.2).clamped(to: DiscDesignBounds.fontSizeMm),
                trackingEm: (op.trackingEm ?? 0.1).clamped(to: DiscDesignBounds.trackingEm),
                extrusionDepthMm: (op.extrusionDepthMm ?? 1.4).clamped(to: DiscDesignBounds.extrusionDepthMm),
                flipForBottomArc: bottom)
            var resolved = resolve(placement, defaults: PlacementDefaults(radiusMm: bottom ? 48 : 50,
                                                                         angleDeg: bottom ? 270 : 90,
                                                                         scale: DiscDesignBounds.scale.lowerBound,
                                                                         carrierPeriodUm: 1.02), label: name)
            // Text is sized by its font and wraps the ring unless told otherwise.
            resolved.scale = 1
            resolved.fillMode = .ring
            resolved.curveAroundDisc = placement.curveAroundDisc ?? true
            var layer = resolved.layer(name: name, content: .curvedText3D(spec))
            Self.keepTextInBand(&layer)
            moveOffMirrorAxis(&layer)
            fitText(&layer)
            project.layers.append(layer)
            added.append((layer.id, .text))
        }

        /// Glyphs straddle their ring: keep the whole cap height inside the band.
        private static func keepTextInBand(_ layer: inout DiscLayer) {
            guard let spec = layer.textSpec else { return }
            let inset = min(6, spec.fontSizeMm * 0.36)
            let band = DiscDesignBounds.radiusMm
            layer.radiusMm = layer.radiusMm.clamped(to: (band.lowerBound + inset)...(band.upperBound - inset))
        }

        /// Keeps text inside its share of the ring: shrink the font first, then squeeze the arc.
        private mutating func fitText(_ layer: inout DiscLayer) {
            guard var spec = layer.textSpec, spec.arcSpanDeg == nil else { return }
            let minimum = DiscDesignBounds.fontSizeMm.lowerBound
            let used: Double, room: Double
            let wraps = layer.curveAroundDisc && layer.curveStrength > 0.01
            if wraps {
                let copies = max(1, layer.symmetryInstances.count)
                used = CurvedText3D.autoArcSpanDeg(spec, radiusMm: layer.radiusMm)
                room = copies > 1 ? min(340, 360 / Double(copies) * 0.9) : 340
            } else {
                // Flat text is a chord: it must end before the rim.
                let outer = DiscDesignBounds.radiusMm.upperBound
                used = CurvedText3D.advanceWidthMm(spec)
                room = max(10, 2 * max(0, outer * outer - layer.radiusMm * layer.radiusMm).squareRoot() * 0.92)
            }
            guard used > room, used > 0 else { return }
            let fitted = (spec.fontSizeMm * room / used * 10).rounded(.down) / 10
            if fitted >= minimum {
                spec.fontSizeMm = fitted
                warn(String(format: "Shrunk “%@” to %.1f mm so it fits its ring.", layer.name, fitted))
            } else {
                spec.fontSizeMm = minimum
                if wraps { spec.arcSpanDeg = max(20, room) }
                warn("“\(layer.name)” is long for its ring: set it at the smallest size and tightened its spacing.")
            }
            layer.content = .curvedText3D(spec)
            Self.keepTextInBand(&layer)
        }

        // MARK: Shapes & artwork

        mutating func addShape(_ op: DiscDesignOperation.AddShape) {
            guard let shape = [op.shape, op.name].compactMap({ $0 }).lazy.compactMap(ParametricShape.named).first else {
                let known = ParametricShape.allCases.map(\.rawValue).joined(separator: ", ")
                warn("Skipped an unknown shape (“\(op.shape ?? op.name ?? "none")”). Shapes: \(known).")
                return
            }
            let name = cleanName(op.name, fallback: shape.label)
            guard hasRoom(for: name) else { return }
            let placement = resolve(op.placement, defaults: PlacementDefaults(depthScale: 0.6), label: name)
            let layer = placement.layer(name: name, content: .model3D(shape.mesh))
            let fitted = placement.fitDepth ? project.fittingParallax(layer) : layer
            insert(fitted, as: .shape)
        }

        mutating func addCustomSVG(_ op: DiscDesignOperation.AddCustomSVG) {
            let name = cleanName(op.name, fallback: "SVG Artwork")
            guard hasRoom(for: name) else { return }
            var settings = ReliefSettings(
                threshold: (op.threshold ?? 0.5).clamped(to: DiscDesignBounds.reliefThreshold),
                invert: op.invert ?? false,
                reliefHeight: (op.reliefHeight ?? 0.22).clamped(to: DiscDesignBounds.reliefHeight),
                resolution: (op.resolution ?? 120).clamped(to: DiscDesignBounds.reliefResolution))
            let bitmap: DesignBitmap
            do {
                let svg = try DiscAgentSVG.sanitized(op.svgMarkup)
                bitmap = try DesignReliefImporter.loadBitmap(data: Data(svg.utf8))
            } catch let rejection as DiscAgentSVG.Rejection {
                warn("Skipped “\(name)”: \(rejection.reason).")
                return
            } catch {
                warn("Skipped “\(name)”: its SVG markup could not be drawn.")
                return
            }
            if !DiscAgentSVG.hasInk(bitmap, settings) {
                // White-on-clear artwork: emboss the light strokes rather than dropping it.
                settings.invert.toggle()
                guard DiscAgentSVG.hasInk(bitmap, settings) else {
                    warn("Skipped “\(name)”: its SVG drew nothing visible.")
                    return
                }
                warn("“\(name)” had no \(settings.invert ? "dark" : "light") ink, so its \(settings.invert ? "light" : "dark") strokes were embossed instead.")
            }
            let placement = resolve(op.placement, defaults: PlacementDefaults(scale: 10), label: name)
            insert(placement.layer(name: name, content: .design2D(bitmap, settings)), as: .svg)
        }

        // MARK: Generated assets

        mutating func generateDepth3D(_ op: DiscDesignOperation.GenerateDepth3D) {
            guard let (name, prompt) = generatedSubject(name: op.name, prompt: op.prompt, kind: "depth 3D") else { return }
            let framing = namedFraming(op.framing, on: name)
            let defaultFill: LayerFillMode = framing == .discMandala ? .cover : .ring
            let placement = resolve(op.placement, defaults: PlacementDefaults(angleDeg: 270, scale: 13, fillMode: defaultFill),
                                    label: name)
            guard let placeholder = reserve(name, placement, stand: .sealRing, as: .depth) else { return }
            deferred.append(.depth3D(.init(
                id: UUID(), name: name, prompt: prompt, studioHologramFraming: op.studioHologramFraming ?? true,
                framing: framing,
                reliefDepth: (op.reliefDepth ?? 0.45).clamped(to: DiscDesignBounds.depthReliefDepth),
                backgroundCutoff: (op.backgroundCutoff ?? 0.18).clamped(to: DiscDesignBounds.depthBackgroundCutoff),
                placement: placement, placeholderLayerID: placeholder.id)))
        }

        mutating func generateMeshy3D(_ op: DiscDesignOperation.GenerateMeshy3D) {
            guard let (name, prompt) = generatedSubject(name: op.name, prompt: op.prompt, kind: "Meshy 3D") else { return }
            let framing = namedFraming(op.framing, on: name)
            let defaultFill: LayerFillMode = framing == .discMandala ? .cover : .ring
            let placement = resolve(op.placement,
                                    defaults: PlacementDefaults(angleDeg: 270, scale: 12, depthScale: 0.7, fillMode: defaultFill),
                                    label: name)
            guard let placeholder = reserve(name, placement, stand: .crystal, as: .meshy) else { return }
            deferred.append(.meshy3D(.init(id: UUID(), name: name, prompt: prompt, framing: framing,
                                           placement: placement, placeholderLayerID: placeholder.id)))
        }

        mutating func generatePrismLayers(_ op: DiscDesignOperation.GeneratePrismLayers) {
            guard let (name, prompt) = generatedSubject(name: op.name, prompt: op.prompt, kind: "Prism Layers") else { return }
            let framing = namedFraming(op.framing, on: name)
            let defaultFill: LayerFillMode = framing == .discMandala ? .cover : .ring
            let placement = resolve(op.placement,
                                    defaults: PlacementDefaults(angleDeg: 90, scale: 14, depthScale: 0.75, fillMode: defaultFill),
                                    label: name)
            guard let placeholder = reserve(name, placement, stand: .star, as: .prism) else { return }
            deferred.append(.prismLayers(.init(
                id: UUID(), name: name, prompt: prompt, studioHologramFraming: op.studioHologramFraming ?? true,
                framing: framing,
                reliefDepth: (op.reliefDepth ?? 0.5).clamped(to: DiscDesignBounds.depthReliefDepth),
                backgroundCutoff: (op.backgroundCutoff ?? 0.16).clamped(to: DiscDesignBounds.depthBackgroundCutoff),
                placement: placement, placeholderLayerID: placeholder.id
            )))
        }

        private mutating func generatedSubject(name: String?, prompt: String?, kind: String) -> (name: String, prompt: String)? {
            let prompt = DiscAgentText.clean(prompt ?? name, limit: DiscDesignBounds.maxPromptLength)
            guard !prompt.isEmpty else {
                warn("Skipped a \(kind) request with no prompt.")
                return nil
            }
            // Unnamed: the first few words of the prompt make a readable layer name.
            let words = prompt.split(separator: ",").first.map { $0.split(separator: " ").prefix(4).joined(separator: " ") }
            let name = cleanName(name, fallback: (words ?? prompt).capitalized)
            guard deferred.count < DiscDesignBounds.maxDeferredAssets else {
                warn("Only \(DiscDesignBounds.maxDeferredAssets) generated assets fit in one turn: skipped “\(name)”.")
                return nil
            }
            return (name, prompt)
        }

        /// Reserves the asset's spot. Returns the stand-in's id (nil id when stand-ins are
        /// off), or nil when the disc is full.
        private mutating func reserve(_ name: String, _ placement: DeferredAssetRequest.Placement, stand: ParametricShape,
                                      as kind: AddedKind) -> (id: UUID?, Void)? {
            guard options.insertPlaceholders else { return (nil, ()) }
            guard hasRoom(for: name) else { return nil }
            let layer = placement.layer(name: name, content: .model3D(stand.mesh))
            insert(layer, as: kind)
            return (layer.id, ())
        }

        // MARK: Targeting

        private func indexByID(_ raw: String) -> Int? {
            let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { return nil }
            if let exact = project.layers.firstIndex(where: { $0.id.uuidString.lowercased() == key }) { return exact }
            guard key.count >= 4 else { return nil }
            let prefixed = project.layers.indices.filter { project.layers[$0].id.uuidString.lowercased().hasPrefix(key) }
            return prefixed.count == 1 ? prefixed[0] : nil
        }

        /// Case-insensitive exact name, then substring, then a name contained in the query.
        private func indexByName(_ raw: String, excluding taken: Set<Int> = []) -> Int? {
            let key = DiscAgentText.folded(raw)
            guard !key.isEmpty else { return nil }
            let names = project.layers.map { DiscAgentText.folded($0.name) }
            let open = names.indices.filter { !taken.contains($0) }
            return open.first { names[$0] == key }
                ?? open.first { names[$0].contains(key) }
                ?? open.first { names[$0].count >= 3 && key.contains(names[$0]) }
        }

        private func index(id: String?, name: String?) -> Int? {
            if let id, let hit = indexByID(id) { return hit }
            if let name, let hit = indexByName(name) { return hit }
            // Models mix the two up: an id in the name field, or a name in the id field.
            if let id, let hit = indexByName(id) { return hit }
            if let name, let hit = indexByID(name) { return hit }
            return nil
        }

        private mutating func markUpdated(_ id: UUID, patched isPatch: Bool) {
            guard preexisting.contains(id) else { return }
            if !updated.contains(id) { updated.append(id) }
            if isPatch { patched.insert(id) }
        }

        // MARK: Update / remove / arrange

        mutating func updateLayer(_ op: DiscDesignOperation.UpdateLayer) {
            guard let index = index(id: op.layerId, name: op.layerName) else {
                warn("No layer matches “\(op.layerName ?? op.layerId ?? "?")”: nothing was updated.")
                return
            }
            let before = project.layers[index]
            var layer = before
            let placement = op.placement
            var refit = false

            let touchesText = op.text != nil || op.arc != nil || op.fontSizeMm != nil || op.trackingEm != nil
                || op.extrusionDepthMm != nil
            if touchesText {
                if var spec = layer.textSpec {
                    let text = DiscAgentText.clean(op.text, limit: DiscDesignBounds.maxTextLength)
                    if !text.isEmpty, text != spec.text {
                        // Text layers are named after their text unless they were renamed.
                        if layer.name == spec.text { layer.name = text }
                        spec.text = text
                        refit = true
                    }
                    if let size = op.fontSizeMm {
                        spec.fontSizeMm = size.clamped(to: DiscDesignBounds.fontSizeMm)
                        refit = true
                    }
                    if let tracking = op.trackingEm {
                        spec.trackingEm = tracking.clamped(to: DiscDesignBounds.trackingEm)
                        refit = true
                    }
                    if let extrusion = op.extrusionDepthMm {
                        spec.extrusionDepthMm = extrusion.clamped(to: DiscDesignBounds.extrusionDepthMm)
                    }
                    layer.content = .curvedText3D(spec)
                    if let raw = op.arc, !DiscAgentText.key(raw).isEmpty {
                        if let arc = DiscDesignEngine.textArc(named: raw) {
                            layer.setTextArc(arc)
                        } else {
                            warn("Unknown text arc “\(raw)” on “\(layer.name)”: left it where it was.")
                        }
                    }
                } else {
                    warn("“\(layer.name)” is not a text layer: its text settings were ignored.")
                }
            }
            let renamed = DiscAgentText.clean(op.name, limit: DiscDesignBounds.maxNameLength)
            if !renamed.isEmpty { layer.name = renamed }

            if let radius = placement.radiusMm {
                layer.radiusMm = radius.clamped(to: DiscDesignBounds.radiusMm)
                refit = true
            }
            if let angle = placement.angleDeg { layer.angleDeg = DiscLayer.normalizedAngle(angle) }
            if let scale = placement.scale {
                if layer.kind == .curvedText3D {
                    warn("“\(layer.name)” is text: its size is set with fontSizeMm, not scale.")
                } else {
                    layer.scale = scale.clamped(to: DiscDesignBounds.scale)
                }
            }
            if let rotation = placement.rotationDeg { layer.rotationDeg = Self.rotation(rotation) }
            if let yaw = placement.yaw3DDeg { layer.yaw3DDeg = Self.rotation(yaw) }
            if let pitch = placement.pitch3DDeg { layer.pitch3DDeg = Self.rotation(pitch) }
            if let roll = placement.roll3DDeg { layer.roll3DDeg = Self.rotation(roll) }
            if let depth = placement.depthScale { layer.depthScale = depth.clamped(to: DiscDesignBounds.depthScale) }
            if let zOff = placement.zOffsetMm { layer.zOffsetMm = zOff.clamped(to: DiscDesignBounds.zOffsetMm) }
            if let rawTint = placement.spectralTint, !DiscAgentText.key(rawTint).isEmpty {
                if let tint = DiscDesignEngine.spectralTint(named: rawTint) {
                    layer.spectralTint = tint
                } else {
                    warn("Unknown spectralTint “\(rawTint)” on “\(layer.name)”.")
                }
            }
            if let mask = placement.stereoViewMask {
                layer.stereoViewMask = UInt8(clamping: mask)
            }
            if let strength = placement.curveStrength {
                layer.curveStrength = Self.strength(strength)
                if placement.curveAroundDisc == nil, layer.curveStrength > 0 { layer.curveAroundDisc = true }
                refit = true
            }
            if let curved = placement.curveAroundDisc {
                layer.curveAroundDisc = curved
                refit = true
            }
            if let carrier = placement.carrierPeriodUm {
                layer.carrierPeriodUm = carrier.clamped(to: DiscDesignBounds.carrierPeriodUm)
            }
            if let rawFill = placement.fillMode, let fill = namedFillMode(rawFill, on: layer.name, fallback: layer.fillMode) {
                if layer.kind == .curvedText3D && fill == .cover {
                    warn("“\(layer.name)” is text: full-disc cover mode only applies to 2D designs and 3D models.")
                } else {
                    layer.fillMode = fill
                }
            }
            if let zoom = placement.coverZoom {
                layer.coverZoom = zoom.clamped(to: DiscDesignBounds.coverZoom)
            }
            if let ox = placement.coverOffsetXMm {
                layer.coverOffsetXMm = ox.clamped(to: DiscDesignBounds.coverOffsetMm)
            }
            if let oy = placement.coverOffsetYMm {
                layer.coverOffsetYMm = oy.clamped(to: DiscDesignBounds.coverOffsetMm)
            }
            if let visible = op.isVisible { layer.isVisible = visible }
            if placement.symmetryMode != nil || placement.repeatCount != nil {
                let named = namedSymmetry(placement.symmetryMode, on: layer.name, fallback: layer.symmetryMode)
                let symmetry = DiscDesignEngine.symmetry(mode: named, count: placement.repeatCount,
                                                         current: layer.symmetryMode, currentCount: layer.repeatCount)
                layer.setSymmetryMode(symmetry.mode, nudgeOffAxis: false)
                if symmetry.mode.usesCount { layer.repeatCount = symmetry.count }
                moveOffMirrorAxis(&layer)
                refit = true
            }
            if layer.kind == .curvedText3D {
                Self.keepTextInBand(&layer)
                if refit { fitText(&layer) }
            } else if layer.scale != before.scale || layer.radiusMm != before.radiusMm {
                noteIfCropped(layer)
            }
            guard layer != before else { return }
            project.layers[index] = layer
            markUpdated(layer.id, patched: true)
        }

        mutating func removeLayer(_ op: DiscDesignOperation.RemoveLayer) {
            guard let index = index(id: op.layerId, name: op.layerName) else {
                warn("No layer matches “\(op.layerName ?? op.layerId ?? "?")”: nothing was removed.")
                return
            }
            let id = project.layers.remove(at: index).id
            if preexisting.contains(id) { removedByOperation += 1 }
            forget([id])
        }

        mutating func duplicateLayer(_ op: DiscDesignOperation.DuplicateLayer) {
            guard let srcIndex = index(id: op.layerId, name: op.layerName) else {
                warn("No layer matches “\(op.layerName ?? op.layerId ?? "?")” to duplicate.")
                return
            }
            var copy = project.layers[srcIndex]
            copy.group = nil
            copy.id = UUID()
            let desiredName = DiscAgentText.clean(op.name, limit: DiscDesignBounds.maxNameLength)
            copy.name = desiredName.isEmpty ? "\(copy.name) Copy" : desiredName
            guard hasRoom(for: copy.name) else { return }
            let p = op.placement
            if let r = p.radiusMm { copy.radiusMm = r.clamped(to: DiscDesignBounds.radiusMm) }
            if let a = p.angleDeg { copy.angleDeg = DiscLayer.normalizedAngle(a) }
            else if copy.fillMode == .ring { copy.angleDeg = DiscLayer.normalizedAngle(copy.angleDeg + 30) }
            if let s = p.scale, copy.kind != .curvedText3D { copy.scale = s.clamped(to: DiscDesignBounds.scale) }
            if let rot = p.rotationDeg { copy.rotationDeg = Self.rotation(rot) }
            if let yaw = p.yaw3DDeg { copy.yaw3DDeg = Self.rotation(yaw) }
            if let pitch = p.pitch3DDeg { copy.pitch3DDeg = Self.rotation(pitch) }
            if let roll = p.roll3DDeg { copy.roll3DDeg = Self.rotation(roll) }
            if let d = p.depthScale { copy.depthScale = d.clamped(to: DiscDesignBounds.depthScale) }
            if let z = p.zOffsetMm { copy.zOffsetMm = z.clamped(to: DiscDesignBounds.zOffsetMm) }
            if let c = p.carrierPeriodUm { copy.carrierPeriodUm = c.clamped(to: DiscDesignBounds.carrierPeriodUm) }
            if let rawTint = p.spectralTint, let tint = DiscDesignEngine.spectralTint(named: rawTint) { copy.spectralTint = tint }
            if let mask = p.stereoViewMask { copy.stereoViewMask = UInt8(clamping: mask) }
            insert(copy, as: copy.kind == .curvedText3D ? .text : .shape)
        }

        mutating func mirrorLayer(_ op: DiscDesignOperation.MirrorLayer) {
            guard let idx = index(id: op.layerId, name: op.layerName) else {
                warn("No layer matches “\(op.layerName ?? op.layerId ?? "?")” to mirror.")
                return
            }
            var layer = project.layers[idx].mirrored(axis: .vertical)
            layer.rotationDeg = Self.rotation(layer.rotationDeg)
            project.layers[idx] = layer
            markUpdated(layer.id, patched: true)
        }

        mutating func reorderLayer(_ op: DiscDesignOperation.ReorderLayer) {
            guard let idx = index(id: op.layerId, name: op.layerName) else {
                warn("No layer matches “\(op.layerName ?? op.layerId ?? "?")” to reorder.")
                return
            }
            let count = project.layers.count
            guard count > 1 else { return }
            let target: Int
            if let explicit = op.index {
                target = max(0, min(count - 1, explicit))
            } else {
                switch DiscAgentText.key(op.position ?? "") {
                case "front", "top", "last": target = count - 1
                case "back", "bottom", "first": target = 0
                case "up", "forward": target = min(count - 1, idx + 1)
                case "down", "backward": target = max(0, idx - 1)
                default: target = idx
                }
            }
            guard target != idx else { return }
            let moved = project.layers.remove(at: idx)
            project.layers.insert(moved, at: target)
            markUpdated(moved.id, patched: true)
        }

        mutating func applyTemplate(_ op: DiscDesignOperation.ApplyTemplate) {
            guard let raw = op.template, let tpl = DiscDesignEngine.starterTemplate(named: raw) else {
                let names = StarterTemplate.allCases.map(\.rawValue).joined(separator: ", ")
                warn("Unknown starter template “\(op.template ?? "")”. Options: \(names).")
                return
            }
            clearExisting()
            let built = tpl.project()
            project.title = built.title
            project.renderStyle = built.renderStyle
            project.stereoViewPreset = built.stereoViewPreset
            project.stereoProjectionMode = built.stereoProjectionMode
            project.lightElevationDeg = built.lightElevationDeg
            project.lightAzimuthDeg = built.lightAzimuthDeg
            project.animation = built.animation
            for layer in built.layers {
                project.layers.append(layer)
                added.append((layer.id, layer.kind == .curvedText3D ? .text : .shape))
            }
            settingsChanged = true
        }

        mutating func arrangeRing(_ op: DiscDesignOperation.ArrangeRing) {
            let requested = (op.layerNames ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            var targets: [Int] = []
            if requested.isEmpty {
                targets = project.layers.indices.filter {
                    project.layers[$0].isVisible && project.layers[$0].kind != .curvedText3D
                        && project.layers[$0].fillMode == .ring
                }
            } else {
                var missing: [String] = []
                for entry in requested {
                    let taken = Set(targets)
                    if let byID = indexByID(entry), !taken.contains(byID) {
                        targets.append(byID)
                    } else if let byName = indexByName(entry, excluding: taken) {
                        targets.append(byName)
                    } else if indexByID(entry) == nil, indexByName(entry) == nil {
                        missing.append("“\(entry)”")
                    }
                }
                if !missing.isEmpty { warn("No layer matches \(missing.joined(separator: ", ")) for the ring.") }
            }
            guard !targets.isEmpty else {
                warn("There was nothing to arrange in a ring.")
                return
            }
            let count = Double(targets.count)
            let mean = targets.reduce(0) { $0 + project.layers[$1].radiusMm } / count
            let radius = (op.radiusMm ?? mean).clamped(to: DiscDesignBounds.radiusMm)
            let start = op.startAngleDeg ?? 90
            // Largest half-size that keeps neighbours on this ring from touching.
            let fit = targets.count > 1 ? radius * sin(.pi / count) * 0.92 : Double.infinity
            var shrunk = 0
            for (position, index) in targets.enumerated() {
                let before = project.layers[index]
                var layer = before
                layer.radiusMm = radius
                layer.angleDeg = DiscLayer.normalizedAngle(start + 360 * Double(position) / count)
                if case .curvedText3D(var spec) = layer.content {
                    // Keep text reading right side up wherever it lands.
                    spec.flipForBottomArc = layer.angleDeg > 180 && layer.angleDeg < 360
                    layer.content = .curvedText3D(spec)
                    Self.keepTextInBand(&layer)
                } else if let scale = op.scale {
                    layer.scale = scale.clamped(to: DiscDesignBounds.scale)
                } else if layer.scale > fit {
                    layer.scale = max(DiscDesignBounds.scale.lowerBound, fit)
                    shrunk += 1
                }
                guard layer != before else { continue }
                project.layers[index] = layer
                markUpdated(layer.id, patched: false)
            }
            arrangedCount += targets.count
            if shrunk > 0 {
                warn("Shrunk \(shrunk) layer\(shrunk == 1 ? "" : "s") so neighbours on the ring do not overlap.")
            }
        }

        // MARK: Report

        func report(summary: String, original: DiscProject) -> DiscDesignApplyReport {
            func count(_ kind: AddedKind) -> Int { added.filter { $0.kind == kind }.count }
            var badges: [String] = []
            if clearedCount > 0 { badges.append("cleared \(clearedCount)") }
            if count(.text) > 0 { badges.append("+\(count(.text)) text") }
            if count(.shape) > 0 { badges.append("+\(count(.shape)) shape\(count(.shape) == 1 ? "" : "s")") }
            if count(.svg) > 0 { badges.append("+\(count(.svg)) SVG") }
            let meshy = deferred.filter { if case .meshy3D = $0 { true } else { false } }.count
            let prism = deferred.filter { if case .prismLayers = $0 { true } else { false } }.count
            let depth = deferred.count - meshy - prism
            if meshy > 0 { badges.append("+\(meshy) Meshy 3D") }
            if depth > 0 { badges.append("+\(depth) depth 3D") }
            if prism > 0 { badges.append("+\(prism) prism 3-layer") }
            if !patched.isEmpty { badges.append("updated \(patched.count)") }
            if removedByOperation > 0 { badges.append("removed \(removedByOperation)") }
            if arrangedCount > 0 { badges.append("arranged \(arrangedCount)") }
            if settingsChanged || viewingPreset != nil { badges.append("disc settings") }

            var text = String(summary.trimmingCharacters(in: .whitespacesAndNewlines).prefix(800))
            if text.isEmpty {
                text = badges.isEmpty ? "No changes were needed." : "Applied \(badges.joined(separator: ", "))."
            }
            var notes = warnings
            if notes.count > DiscDesignBounds.maxWarnings {
                let extra = notes.count - DiscDesignBounds.maxWarnings
                notes = Array(notes.prefix(DiscDesignBounds.maxWarnings)) + ["…and \(extra) more note\(extra == 1 ? "" : "s")."]
            }
            return DiscDesignApplyReport(
                summary: text, addedLayerIDs: added.map(\.id), updatedLayerIDs: updated,
                removedCount: clearedCount + removedByOperation, deferredAssets: deferred, warnings: notes,
                badges: badges, didChange: project != original || viewingPreset != nil,
                viewingPreset: viewingPreset)
        }
    }
}

// MARK: - SVG artwork

/// Validates and normalises agent-drawn SVG before AppKit rasterises it.
enum DiscAgentSVG {
    struct Rejection: Error, Equatable {
        let reason: String
    }

    private static let blocked: [(needle: String, reason: String)] = [
        ("<script", "scripts are not allowed in SVG artwork"),
        ("javascript:", "scripts are not allowed in SVG artwork"),
        ("<foreignobject", "embedded HTML is not allowed in SVG artwork"),
        ("<!doctype", "document type declarations are not allowed in SVG artwork"),
        ("<!entity", "entity declarations are not allowed in SVG artwork"),
        ("<?xml-stylesheet", "external stylesheets are not allowed in SVG artwork"),
        ("@import", "external stylesheets are not allowed in SVG artwork"),
        ("<image", "embedded images are not allowed in SVG artwork"),
        ("<iframe", "embedded documents are not allowed in SVG artwork"),
        ("<embed", "embedded documents are not allowed in SVG artwork"),
        ("<object", "embedded documents are not allowed in SVG artwork"),
        ("<video", "embedded media is not allowed in SVG artwork"),
        ("<audio", "embedded media is not allowed in SVG artwork"),
        ("<filter", "SVG filters are not supported"),
        ("<pattern", "SVG pattern fills are not supported"),
    ]

    /// The `<svg>…</svg>` element of `raw`, ready to rasterise: namespaces and a view box
    /// are filled in when missing. Throws a `Rejection` for empty, unclosed, oversized or
    /// active (scripts, event handlers, external references) markup.
    static func sanitized(_ raw: String?) throws -> String {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Rejection(reason: "its SVG markup was empty")
        }
        guard raw.utf8.count <= DiscDesignBounds.maxSVGBytes else { throw Rejection(reason: "its SVG markup was too large") }
        guard let open = raw.range(of: "<svg", options: .caseInsensitive) else {
            throw Rejection(reason: "it had no <svg> element")
        }
        guard let close = raw.range(of: "</svg>", options: [.caseInsensitive, .backwards]),
              close.lowerBound >= open.upperBound else {
            throw Rejection(reason: "its <svg> element was never closed")
        }
        var svg = String(raw[open.lowerBound..<close.upperBound])
        let lowerRaw = raw[..<close.upperBound].lowercased()
        for entry in blocked where lowerRaw.contains(entry.needle) { throw Rejection(reason: entry.reason) }
        let lower = svg.lowercased()
        if lower.range(of: ##"\son[a-z]+\s*="##, options: .regularExpression) != nil {
            throw Rejection(reason: "event handlers are not allowed in SVG artwork")
        }
        // Only same-document references (href="#id", url(#id)) may stay.
        if lower.range(of: ##"(href|src)\s*=\s*["']\s*[^#"'\s]"##, options: .regularExpression) != nil
            || lower.range(of: ##"url\(\s*["']?\s*[^#"'\s)]"##, options: .regularExpression) != nil {
            throw Rejection(reason: "external references are not allowed in SVG artwork")
        }
        if lower.components(separatedBy: "<use").count - 1 > DiscDesignBounds.maxSVGUseElements {
            throw Rejection(reason: "its SVG reused elements too many times")
        }
        guard let rootEnd = svg.firstIndex(of: ">") else { throw Rejection(reason: "its <svg> element was malformed") }
        let root = svg[..<rootEnd].lowercased()
        var attributes = ""
        if !root.contains("xmlns=") { attributes += " xmlns=\"http://www.w3.org/2000/svg\"" }
        if lower.contains("xlink:"), !root.contains("xmlns:xlink") {
            attributes += " xmlns:xlink=\"http://www.w3.org/1999/xlink\""
        }
        let sized = root.range(of: ##"\swidth\s*="##, options: .regularExpression) != nil
            && root.range(of: ##"\sheight\s*="##, options: .regularExpression) != nil
        if !root.contains("viewbox"), !sized { attributes += " viewBox=\"0 0 256 256\"" }
        if !attributes.isEmpty { svg.insert(contentsOf: attributes, at: svg.index(svg.startIndex, offsetBy: 4)) }
        return svg
    }

    /// True when the artwork embosses to a non-empty relief at these settings.
    static func hasInk(_ bitmap: DesignBitmap, _ settings: ReliefSettings) -> Bool {
        (try? DesignReliefImporter.reliefMesh(bitmap, settings: settings))?.isEmpty == false
    }
}
