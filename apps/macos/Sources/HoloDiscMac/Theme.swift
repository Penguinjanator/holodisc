import AppKit
import HoloDiscCore
import SwiftUI

/// Centralized external product URLs so links stay consistent across Home, Sidebar, Settings, and Burn sheets.
enum HoloDiscLinks {
    static let site = URL(string: "https://www.holodisc.app")!
    static let compatibility = URL(string: "https://www.holodisc.app/#compatibility")!
    static let hardwareGuide = URL(string: "https://www.holodisc.app/#hardware")!
    static let sourceRepo = URL(string: "https://github.com/blosmo/holodisc")!
    static let issues = URL(string: "https://github.com/blosmo/holodisc/issues/new/choose")!
}

/// Native macOS Pro Studio palette and typography tokens for HoloDisc.
/// Optical stage uses deep obsidian depth so BD-R spectral diffraction stands out;
/// chrome uses native macOS materials, Liquid Glass (macOS 26+), and restrained accent color.
enum Theme {
    /// Dynamic color that resolves cleanly in both macOS Light Mode and Dark Mode.
    static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    // Stage & semantic colors (the 3D Metal optical stage stays deep obsidian so diffraction pops;
    // chrome surfaces, hairlines, Home screen, and muted text adapt cleanly to Light & Dark Mode)
    static let canvas = Color(hex: 0x06070A)
    static let homeCanvas = adaptive(
        light: NSColor.windowBackgroundColor,
        dark: NSColor(srgbRed: 24 / 255, green: 26 / 255, blue: 32 / 255, alpha: 1)
    )
    static let stageGlow = Color(hex: 0x161E2C)
    static let surfaceElevated = adaptive(
        light: NSColor.black.withAlphaComponent(0.05),
        dark: NSColor.white.withAlphaComponent(0.055)
    )
    static let surfaceSubtle = adaptive(
        light: NSColor.black.withAlphaComponent(0.03),
        dark: NSColor.white.withAlphaComponent(0.035)
    )
    static let surfaceHover = adaptive(
        light: NSColor.black.withAlphaComponent(0.085),
        dark: NSColor.white.withAlphaComponent(0.09)
    )
    static let hairline = adaptive(
        light: NSColor.black.withAlphaComponent(0.12),
        dark: NSColor.white.withAlphaComponent(0.10)
    )
    static let hairlineSubtle = adaptive(
        light: NSColor.black.withAlphaComponent(0.075),
        dark: NSColor.white.withAlphaComponent(0.065)
    )

    // Back-compat aliases mapped to refined studio surfaces (no flat web-CSS navy boxes)
    static let panel = adaptive(
        light: NSColor.windowBackgroundColor,
        dark: NSColor(srgbRed: 18 / 255, green: 21 / 255, blue: 28 / 255, alpha: 1)
    )
    static let panelRaised = surfaceElevated
    static let panelHover = surfaceHover
    static let line = hairline
    static let lineStrong = adaptive(
        light: NSColor.black.withAlphaComponent(0.16),
        dark: NSColor.white.withAlphaComponent(0.15)
    )
    static let lineHover = adaptive(
        light: NSColor.black.withAlphaComponent(0.24),
        dark: NSColor.white.withAlphaComponent(0.24)
    )

    // Text hierarchy (calibrated for both Light & Dark native macOS surfaces)
    static let text = Color.primary
    static let textDim = Color.secondary
    static let textFaint = adaptive(
        light: NSColor.black.withAlphaComponent(0.42),
        dark: NSColor.white.withAlphaComponent(0.45)
    )

    // Restrained accent & semantic states
    static let accent = adaptive(
        light: NSColor(srgbRed: 2 / 255, green: 132 / 255, blue: 199 / 255, alpha: 1),
        dark: NSColor(srgbRed: 56 / 255, green: 189 / 255, blue: 248 / 255, alpha: 1)
    )
    static let plus = accent
    static let minus = Color(hex: 0xF472B6)
    static let tir = Color(hex: 0x030407)
    static let ok = adaptive(
        light: NSColor(srgbRed: 5 / 255, green: 150 / 255, blue: 105 / 255, alpha: 1),
        dark: NSColor(srgbRed: 52 / 255, green: 211 / 255, blue: 153 / 255, alpha: 1)
    )
    static let warn = adaptive(
        light: NSColor(srgbRed: 217 / 255, green: 119 / 255, blue: 6 / 255, alpha: 1),
        dark: NSColor(srgbRed: 251 / 255, green: 191 / 255, blue: 36 / 255, alpha: 1)
    )
    static let danger = adaptive(
        light: NSColor(srgbRed: 220 / 255, green: 38 / 255, blue: 38 / 255, alpha: 1),
        dark: NSColor(srgbRed: 248 / 255, green: 113 / 255, blue: 113 / 255, alpha: 1)
    )
    static let media = adaptive(
        light: NSColor(srgbRed: 124 / 255, green: 58 / 255, blue: 237 / 255, alpha: 1),
        dark: NSColor(srgbRed: 167 / 255, green: 139 / 255, blue: 250 / 255, alpha: 1)
    )
    static let metadata = Color(hex: 0x64748B)

    // Native macOS typography (sentence-case headings, readable labels, tabular digits)
    static let sectionHeader = Font.system(size: 13, weight: .semibold)
    static let subsectionHeader = Font.system(size: 12, weight: .semibold)
    static let label = Font.system(size: 12, weight: .regular)
    static let labelMedium = Font.system(size: 12, weight: .medium)
    static let caption = Font.system(size: 11, weight: .regular)
    static let readout = Font.system(size: 11.5, weight: .regular).monospacedDigit()
    static let mono = Font.system(size: 11, weight: .regular, design: .monospaced)
    static let monoSmall = Font.system(size: 10.5, weight: .regular, design: .monospaced)
    static let section = Font.system(size: 12, weight: .semibold)

    static let inspectorWidth: CGFloat = 308
    static let sidebarWidth: CGFloat = 244
    static let glassStroke = Color.white.opacity(0.12)
    static let backlight = Color(hex: 0x161E2C)

    /// Optical-studio backdrop that adapts cleanly between Dark Mode (deep obsidian) and Light Mode (gallery studio).
    static var studioBackdrop: some View {
        StudioBackdropView()
    }
}

private struct StudioBackdropView: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if colorScheme == .light {
            ZStack {
                Color(hex: 0xECEFF5)
                RadialGradient(
                    colors: [
                        Color(hex: 0xFAFBFD),
                        Color(hex: 0xEFF2F7),
                        Color(hex: 0xE2E6EF),
                    ],
                    center: .center,
                    startRadius: 24,
                    endRadius: 640
                )
            }
        } else {
            ZStack {
                Theme.canvas
                RadialGradient(
                    colors: [
                        Theme.stageGlow.opacity(0.70),
                        Color(hex: 0x0A0D14).opacity(0.45),
                        Theme.canvas.opacity(0),
                    ],
                    center: .center,
                    startRadius: 24,
                    endRadius: 560
                )
                RadialGradient(
                    colors: [.clear, Color.black.opacity(0.45)],
                    center: .center,
                    startRadius: 240,
                    endRadius: 720
                )
            }
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double(hex >> 16 & 0xFF) / 255,
            green: Double(hex >> 8 & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

/// Red destructive menu label that preserves true red text and red SF Symbol icon inside
/// native macOS `NSMenu` dropdowns and context menus (where plain `.foregroundStyle` is ignored).
struct DestructiveMenuLabel: View {
    let title: String
    let systemImage: String

    init(_ title: String, systemImage: String = "trash") {
        self.title = title
        self.systemImage = systemImage
    }

    private var redAttributedTitle: AttributedString {
        var str = AttributedString(title)
        str.foregroundColor = NSColor.systemRed
        return str
    }

    private var redSymbolImage: NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.systemRed]))
        guard let base = NSImage(systemSymbolName: systemImage, accessibilityDescription: title)?
            .withSymbolConfiguration(config) else { return nil }
        base.isTemplate = false
        return base
    }

    var body: some View {
        Label {
            Text(redAttributedTitle)
        } icon: {
            if let img = redSymbolImage {
                Image(nsImage: img)
            } else {
                Image(systemName: systemImage)
            }
        }
    }
}

// MARK: - Plain-English Creative Copy for Hologram Styles

extension HologramRenderStyle {
    /// Human-friendly creative order: 3D Stereo first, then Sculpted Relief, then Crisp 2D.
    static let creativeOrder: [HologramRenderStyle] = [.stereoParallax3D, .sculpted3D, .crispHologram]

    var creativeLabel: String {
        switch self {
        case .stereoParallax3D: "3D Stereo"
        case .sculpted3D: "Sculpted Relief"
        case .crispHologram: "Crisp 2D"
        }
    }

    var creativeSymbol: String {
        switch self {
        case .stereoParallax3D: "eyeglasses"
        case .sculpted3D: "cube.transparent"
        case .crispHologram: "sparkles.rectangle.stack"
        }
    }

    /// Plain-English explanation of how the burned disc looks in your hand.
    var creativeDescription: String {
        switch self {
        case .stereoParallax3D:
            "True binocular depth. Hold the disc under a single point light and watch each layer float in space."
        case .sculpted3D:
            "Carved 3D metallic sheen with smooth sculptural highlights that shimmer as you tilt."
        case .crispHologram:
            "High-contrast flat diffraction for sharp logos, emblems, and clean rim lettering."
        }
    }
}

// MARK: - Native Liquid Glass & Studio Surfaces

/// Floating studio control bar surface: macOS 26 Liquid Glass with `.ultraThinMaterial`
/// fallback on macOS 14–15, and solid contrast surface when Reduce Transparency is enabled.
struct StudioGlassSurface: ViewModifier {
    var radius: CGFloat = 16
    var capsule: Bool = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        let isLight = colorScheme == .light
        let solidFill = isLight ? Color(hex: 0xF7F8FB) : Color(hex: 0x1A1E28)
        let solidStroke = isLight ? Color.black.opacity(0.14) : Color.white.opacity(0.18)
        let fallbackBacking = isLight ? Color.white.opacity(0.52) : Color(hex: 0x161B24).opacity(0.55)
        let glassStroke = isLight ? Color.black.opacity(0.10) : Color.white.opacity(0.14)
        if reduceTransparency {
            if capsule {
                content
                    .background(solidFill, in: Capsule())
                    .overlay(Capsule().strokeBorder(solidStroke, lineWidth: 1))
            } else {
                content
                    .background(solidFill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(solidStroke, lineWidth: 1))
            }
        } else if #available(macOS 26.0, *) {
            if capsule {
                GlassEffectContainer {
                    content
                        .glassEffect(.regular.interactive(), in: .capsule)
                }
            } else {
                GlassEffectContainer {
                    content
                        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                }
            }
        } else {
            if capsule {
                content
                    .background(.ultraThinMaterial, in: Capsule())
                    .background(fallbackBacking, in: Capsule())
                    .overlay(Capsule().strokeBorder(glassStroke, lineWidth: 0.75))
            } else {
                content
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .background(fallbackBacking, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(glassStroke, lineWidth: 0.75))
            }
        }
    }
}

extension View {
    /// Floating native glass surface (macOS 26 Liquid Glass / macOS 14–15 `.ultraThinMaterial`).
    func glass(_ radius: CGFloat = 14) -> some View {
        modifier(StudioGlassSurface(radius: radius, capsule: false))
    }

    /// Floating native glass capsule.
    func glassCapsule() -> some View {
        modifier(StudioGlassSurface(radius: 999, capsule: true))
    }

    /// Quiet, translucent grouped surface for sheet sections (no heavy CSS box borders).
    func studioGroupSurface(cornerRadius: CGFloat = 10) -> some View {
        background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Theme.hairlineSubtle, lineWidth: 0.75))
    }
}

// MARK: - Native Inspector & Sheet Building Blocks

private struct HelpContainerHoveredKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    var helpContainerHovered: Bool {
        get { self[HelpContainerHoveredKey.self] }
        set { self[HelpContainerHoveredKey.self] = newValue }
    }
}

private struct HelpHoverContainerModifier: ViewModifier {
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .environment(\.helpContainerHovered, hovered)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

extension View {
    /// Marks a row/container so any `HelpInfoIcon` inside reveals smoothly on hover (just like reset buttons).
    func helpHoverContainer() -> some View {
        modifier(HelpHoverContainerModifier())
    }
}

/// Compact `?` help icon that reveals on hover of its item container (or while its popover is open)
/// and opens a plain-English explanation popover when clicked.
struct HelpInfoIcon: View {
    let text: String
    var visible: Bool? = nil
    @Environment(\.helpContainerHovered) private var containerHovered
    @State private var hovered = false
    @State private var showingPopover = false

    init(_ text: String, visible: Bool? = nil) {
        self.text = text
        self.visible = visible
    }

    var body: some View {
        let isShown = (visible ?? containerHovered) || showingPopover
        Button {
            showingPopover.toggle()
        } label: {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(showingPopover ? Theme.accent : (hovered ? .secondary : Theme.textFaint))
                .frame(width: 15, height: 15)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel("Help")
        .accessibilityHint(text)
        .opacity(isShown ? 1 : 0)
        .allowsHitTesting(isShown)
        .accessibilityHidden(!isShown)
        .animation(.easeOut(duration: 0.12), value: isShown)
        .popover(isPresented: $showingPopover, arrowEdge: .top) {
            Text(text)
                .font(Theme.caption)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .frame(width: 232, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .fixedSize()
        }
    }
}

/// Subtle icon-only reset button shown on hover over any modified inspector setting.
/// Keeps a fixed compact frame with opacity fade so hovering never causes layout shift.
struct InspectorResetButton: View {
    var visible: Bool
    var help: String = "Reset to Default"
    let action: () -> Void
    @State private var buttonHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.counterclockwise")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(buttonHovered ? .primary : .secondary)
                .frame(width: 16, height: 16)
                .background(
                    buttonHovered ? Theme.surfaceHover : .clear,
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { buttonHovered = $0 }
        .accessibilityLabel(help)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .accessibilityHidden(!visible)
        .animation(.easeOut(duration: 0.12), value: visible)
    }
}

/// Wraps a non-slider inspector row so hovering reveals an icon-only reset button when modified.
struct HoverResetRow<Content: View>: View {
    let isModified: Bool
    var help: String = "Reset to Default"
    let onReset: () -> Void
    @ViewBuilder var content: Content
    @State private var hovered = false

    init(
        isModified: Bool,
        help: String = "Reset to Default",
        onReset: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.isModified = isModified
        self.help = help
        self.onReset = onReset
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 4) {
            content
            InspectorResetButton(visible: hovered && isModified, help: help, action: onReset)
        }
        .environment(\.helpContainerHovered, hovered)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

/// Clean native macOS inspector section with sentence-case 13pt semibold header.
struct InspectorSection<Content: View>: View {
    let title: String
    var help: String? = nil
    var isModified: Bool = false
    var resetHelp: String? = nil
    var onReset: (() -> Void)? = nil
    @ViewBuilder var content: Content
    @State private var hovered = false

    init(
        _ title: String,
        help: String? = nil,
        isModified: Bool = false,
        resetHelp: String? = nil,
        onReset: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.help = help
        self.isModified = isModified
        self.resetHelp = resetHelp
        self.onReset = onReset
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                Text(title)
                    .font(Theme.sectionHeader)
                    .foregroundStyle(.primary)
                if let help {
                    HelpInfoIcon(help, visible: hovered)
                }
                Spacer(minLength: 4)
                if let onReset {
                    InspectorResetButton(
                        visible: hovered && isModified,
                        help: resetHelp ?? "Reset \(title) to Default",
                        action: onReset
                    )
                }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

/// Clean native card for sheet groupings (sentence-case header, subtle translucent fill).
struct Card<Content: View>: View {
    let title: String
    var trailing: AnyView?
    @ViewBuilder var content: Content

    init(_ title: String, trailing: AnyView? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.trailing = trailing
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(Theme.sectionHeader)
                    .foregroundStyle(.primary)
                Spacer()
                if let trailing { trailing }
            }
            content
        }
        .padding(14)
        .studioGroupSurface(cornerRadius: 12)
    }
}

/// Sentence-case caption above a control in a sheet, with optional trailing accessory.
struct FieldGroup<Accessory: View, Content: View>: View {
    let title: String
    var help: String? = nil
    var isModified: Bool = false
    var onReset: (() -> Void)? = nil
    let accessory: Accessory
    let content: Content
    @State private var hovered = false

    init(
        _ title: String,
        help: String? = nil,
        isModified: Bool = false,
        onReset: (() -> Void)? = nil,
        @ViewBuilder accessory: () -> Accessory,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.help = help
        self.isModified = isModified
        self.onReset = onReset
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(title)
                    .font(Theme.subsectionHeader)
                    .foregroundStyle(.secondary)
                if let help {
                    HelpInfoIcon(help, visible: hovered)
                }
                Spacer(minLength: 4)
                if let onReset {
                    InspectorResetButton(
                        visible: hovered && isModified,
                        help: "Reset \(title) to Default",
                        action: onReset
                    )
                }
                accessory
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

extension FieldGroup where Accessory == EmptyView {
    init(
        _ title: String,
        help: String? = nil,
        isModified: Bool = false,
        onReset: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.init(title, help: help, isModified: isModified, onReset: onReset, accessory: { EmptyView() }, content: content)
    }
}

/// Labelled slider with right-aligned tabular readout (restrained styling: accent stays on slider track).
/// When `defaultValue` is provided, hovering a modified slider reveals a quiet icon-only reset button.
struct InstrumentSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double? = nil
    var help: String? = nil
    var defaultValue: Double? = nil
    var format: (Double) -> String = { String(format: "%.1f", $0) }
    @State private var hovered = false

    private var isModified: Bool {
        guard let defaultValue else { return false }
        let tol = max(1e-4, (range.upperBound - range.lowerBound) * 0.002)
        return abs(value - defaultValue) > tol
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 4) {
                Text(label)
                    .font(Theme.label)
                    .foregroundStyle(.primary)
                if let help {
                    HelpInfoIcon(help, visible: hovered)
                }
                Spacer(minLength: 4)
                if let defaultValue {
                    InspectorResetButton(
                        visible: hovered && isModified,
                        help: "Reset \(label) to Default"
                    ) {
                        value = defaultValue
                    }
                }
                Text(format(value))
                    .font(Theme.readout)
                    .foregroundStyle(.secondary)
            }
            if let step {
                Slider(value: $value, in: range, step: step)
                    .controlSize(.small)
            } else {
                Slider(value: $value, in: range)
                    .controlSize(.small)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .tint(Theme.accent)
    }
}

/// Key-value readout row with native typography and tabular digits.
struct Readout: View {
    let label: String
    let value: String
    var color: Color = .primary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(Theme.label)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(Theme.readout)
                .foregroundStyle(color)
                .multilineTextAlignment(.trailing)
        }
    }
}

/// Native macOS inline banner for readiness / warnings / notices.
struct NativeBanner: View {
    enum Tone { case ok, warn, accent, danger }

    let text: String
    let symbol: String
    var tone: Tone = .accent

    private var color: Color {
        switch tone {
        case .ok: Theme.ok
        case .warn: Theme.warn
        case .accent: Theme.accent
        case .danger: Theme.danger
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(color)
                .padding(.top, 1)
            Text(text)
                .font(Theme.label)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(color.opacity(0.30), lineWidth: 0.75))
        .accessibilityElement(children: .combine)
    }
}

/// Tactile press-scale button style (`0.97` on press, `easeOut` 140 ms, disabled under Reduce Motion).
struct TactilePressButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.97
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? pressedScale : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// Collapsed-by-default native disclosure with trailing chevron and full-row clickable hit target.
struct QuietDisclosure<Content: View>: View {
    let title: String
    @State private var expanded: Bool
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewBuilder var content: Content

    init(_ title: String, initiallyExpanded: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title
        self._expanded = State(initialValue: initiallyExpanded)
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if reduceMotion {
                    expanded.toggle()
                } else {
                    withAnimation(.easeOut(duration: 0.16)) {
                        expanded.toggle()
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(title)
                        .font(Theme.subsectionHeader)
                        .foregroundStyle(expanded ? .primary : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(expanded ? Theme.accent : .secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: expanded)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    hovered ? Theme.surfaceSubtle : .clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(TactilePressButtonStyle(pressedScale: 0.985))
            .onHover { hovered = $0 }
            .accessibilityLabel(title)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")

            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    content
                }
                .padding(.top, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Compact semantic status pill (used sparingly for genuine drive/credential readiness).
struct StatusPill: View {
    enum Tone { case ok, warn, neutral, accent }
    let text: String
    var symbol: String?
    var tone: Tone = .neutral

    var color: Color {
        switch tone {
        case .ok: Theme.ok
        case .warn: Theme.warn
        case .neutral: .secondary
        case .accent: Theme.accent
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .foregroundStyle(tone == .neutral ? Color.primary.opacity(0.8) : color)
        .background(
            tone == .neutral ? Theme.surfaceElevated : color.opacity(0.13),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(
                tone == .neutral ? Theme.hairline : color.opacity(0.32),
                lineWidth: 0.75
            )
        )
    }
}

/// Tactile native chip button for presets & quick prompts.
struct ChipButton: View {
    let title: String
    var symbol: String?
    var selected = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .medium))
                }
                Text(title)
                    .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(selected ? Color.black.opacity(0.92) : (hovered ? .primary : .secondary))
            .background(
                selected ? Theme.accent : (hovered ? Theme.surfaceHover : Theme.surfaceElevated),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(selected ? Color.clear : Theme.hairline, lineWidth: 0.75)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(TactilePressButtonStyle())
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Left-to-right flow that wraps onto new lines (probe chips, tags). A child
/// wider than the row is squeezed to the row instead of spilling out.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(subviews, width: bounds.width)
        for (subview, frame) in zip(subviews, rows.frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            if size.width > width { size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (frames, CGSize(width: widest, height: y + rowHeight))
    }
}

/// Native macOS segmented control (`NSSegmentedControl`) whose equal-width segments fill the row.
struct SegmentedRow<Value: Hashable>: NSViewRepresentable {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, label: String)]
    var equalWidth: Bool = false

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: options.map(\.label),
            trackingMode: .selectOne,
            target: context.coordinator,
            action: #selector(Coordinator.changed(_:))
        )
        control.segmentDistribution = (equalWidth || options.count <= 2) ? .fillEqually : .fillProportionally
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        control.setAccessibilityLabel(title)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.parent = self
        if control.segmentCount != options.count { control.segmentCount = options.count }
        control.segmentDistribution = (equalWidth || options.count <= 2) ? .fillEqually : .fillProportionally
        for (index, option) in options.enumerated() where control.label(forSegment: index) != option.label {
            control.setLabel(option.label, forSegment: index)
        }
        control.selectedSegment = options.firstIndex { $0.value == selection } ?? -1
        control.isEnabled = context.environment.isEnabled
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context: Context) -> CGSize? {
        let natural = nsView.fittingSize
        if let width = proposal.width {
            if !width.isFinite { return CGSize(width: natural.width, height: natural.height) }
            // Never report natural fitting width for `.zero` min-width probes, or AppKit widens the inspector column.
            return CGSize(width: max(0, width), height: natural.height)
        }
        return CGSize(width: min(natural.width, 260), height: natural.height)
    }

    @MainActor final class Coordinator: NSObject {
        var parent: SegmentedRow

        init(_ parent: SegmentedRow) { self.parent = parent }

        @objc func changed(_ sender: NSSegmentedControl) {
            let index = sender.selectedSegment
            guard parent.options.indices.contains(index) else { return }
            parent.selection = parent.options[index].value
        }
    }
}
