import AppKit
import HoloDiscCore
import SwiftUI
import UniformTypeIdentifiers

enum HomeViewMode: String, CaseIterable, Identifiable {
    case grid
    case list

    var id: String { rawValue }
    var symbol: String { self == .grid ? "square.grid.2x2" : "list.bullet" }
    var label: String { self == .grid ? "Grid View" : "List View" }
}

/// Minimal starting Home menu showing live 3D Metal disc thumbnail previews
/// for saved `.holodisc` projects in Grid or List mode, plus Open and New Disc actions.
struct HomeView: View {
    @Bindable var model: StudioModel
    @State private var thumbnails = ProjectThumbnailStore.shared
    @State private var hoveredID: String?
    @State private var hoveredTemplateID: String?
    @State private var confirmingRemoveID: String?
    @State private var isDropTargeted = false
    @AppStorage("HoloDisc.homeViewMode.v1") private var viewMode: HomeViewMode = .grid
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openSettings) private var openSettings
    @Namespace private var headerGlassNamespace

    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    private let gridColumns = [
        GridItem(.adaptive(minimum: 200, maximum: 240), spacing: 16)
    ]

    private let templateGridColumns = [
        GridItem(.adaptive(minimum: 250, maximum: 320), spacing: 16)
    ]

    var body: some View {
        ZStack {
            Theme.homeCanvas
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 26) {
                headerRow
                projectGridSection
            }
            .frame(maxWidth: 780, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 36)
            .padding(.top, 52)
            .padding(.bottom, 32)

            if isDropTargeted {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(20)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            model.refreshSavedProjects()
            thumbnails.prefetch(model.savedProjects)
            thumbnails.prefetchTemplates()
        }
        .onChange(of: model.savedProjects) { _, entries in
            thumbnails.prefetch(entries)
            if let id = confirmingRemoveID, !entries.contains(where: { $0.id == id }) {
                confirmingRemoveID = nil
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(spacing: 12) {
            Text("HoloDisc")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.primary)
            #if HOLODISC_NIGHTLY
            NightlyBadge()
            #endif

            Spacer()

            headerControls
        }
    }

    @ViewBuilder
    private var headerControls: some View {
        let row = HStack(spacing: 8) {
            if !model.savedProjects.isEmpty {
                homeViewModeGlassToggle
            }

            HomeGlassActionButton(
                title: "Get Hardware",
                systemImage: nil,
                prominent: false,
                reduceTransparency: reduceTransparency
            ) {
                NSWorkspace.shared.open(HoloDiscLinks.hardwareGuide)
            }

            HomeGlassActionButton(
                title: "Open…",
                systemImage: nil,
                prominent: false,
                reduceTransparency: reduceTransparency
            ) {
                model.openProject()
            }

            HomeGlassActionButton(
                title: "New Disc",
                systemImage: "plus",
                prominent: true,
                reduceTransparency: reduceTransparency
            ) {
                model.newProject()
            }

            HomeGlassActionButton(
                title: nil,
                systemImage: "gearshape",
                prominent: false,
                reduceTransparency: reduceTransparency,
                accessibilityLabel: "Settings"
            ) {
                openSettings()
            }
        }

        if #available(macOS 26.0, *), !reduceTransparency {
            GlassEffectContainer(spacing: 8) {
                row
            }
        } else {
            row
        }
    }

    @ViewBuilder
    private var homeViewModeGlassToggle: some View {
        let buttons = HStack(spacing: 2) {
            ForEach(HomeViewMode.allCases) { mode in
                let active = viewMode == mode
                Button {
                    if reduceMotion {
                        viewMode = mode
                    } else {
                        withAnimation(.spring(duration: 0.24, bounce: 0.14)) {
                            viewMode = mode
                        }
                    }
                    HapticManager.shared.detent()
                } label: {
                    Image(systemName: mode.symbol)
                        .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? .primary : .secondary)
                        .frame(width: 30, height: 26)
                        .background {
                            if active {
                                if #available(macOS 26.0, *), !reduceTransparency {
                                    Capsule()
                                        .fill(Theme.surfaceElevated)
                                        .glassEffect(.regular.tint(Theme.surfaceHover).interactive(), in: .capsule)
                                        .glassEffectID("home-view-mode", in: headerGlassNamespace)
                                } else {
                                    Capsule()
                                        .fill(Theme.surfaceHover)
                                        .overlay(Capsule().strokeBorder(Theme.lineStrong, lineWidth: 0.75))
                                }
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mode.label)
            }
        }
        .padding(3)

        if #available(macOS 26.0, *), !reduceTransparency {
            buttons
                .glassEffect(.regular, in: .capsule)
                .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.75))
        } else {
            buttons
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 0.75))
        }
    }

    // MARK: - Saved Files & Starter Templates Gallery

    @ViewBuilder
    private var projectGridSection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if model.savedProjects.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "opticaldisc")
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("No saved discs yet")
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(.primary)
                        Text("Pick a 3D starter template below, start a new disc, or drop a .holodisc file here.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .padding(.horizontal, 20)
                    .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Theme.hairline, style: StrokeStyle(lineWidth: 1, dash: [6, 5]))
                    )
                } else {
                    if viewMode == .grid {
                        LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 16) {
                            ForEach(model.savedProjects) { entry in
                                savedCard(entry)
                            }
                        }
                        .padding(.vertical, 2)
                    } else {
                        LazyVStack(spacing: 6) {
                            ForEach(model.savedProjects) { entry in
                                savedListRow(entry)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                starterTemplatesSection
            }
            .padding(.bottom, 16)
        }
        .scrollIndicators(.automatic)
    }

    private var starterTemplatesSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Starter Templates")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Text("\(StarterTemplate.galleryCases.count) templates")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: templateGridColumns, alignment: .leading, spacing: 16) {
                ForEach(StarterTemplate.galleryCases) { template in
                    starterTemplateCard(template)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func starterTemplateCard(_ template: StarterTemplate) -> some View {
        let isHovered = hoveredTemplateID == template.id
        let thumb = thumbnails.thumbnail(for: template)

        return Button {
            HapticManager.shared.detent()
            model.openTemplate(template)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    Color.black.opacity(0.86)
                    if let thumb {
                        Image(nsImage: thumb)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .padding(8)
                            .transition(.opacity.animation(.easeOut(duration: 0.18)))
                    } else {
                        Image(systemName: template.symbol)
                            .font(.system(size: 30, weight: .light))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                }
                .frame(maxWidth: .infinity)
                .aspectRatio(1.18, contentMode: .fit)
                .clipped()

                Divider()
                    .opacity(0.45)

                Text(template.label)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(
                isHovered ? Theme.surfaceHover : Theme.surfaceSubtle,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isHovered ? Theme.lineStrong : Theme.hairlineSubtle,
                        lineWidth: 0.75
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(TactilePressButtonStyle(pressedScale: 0.985))
        .onHover { on in
            if on { hoveredTemplateID = template.id }
            else if hoveredTemplateID == template.id { hoveredTemplateID = nil }
        }
    }

    private func savedListRow(_ entry: SavedProjectSummary) -> some View {
        let isHovered = hoveredID == entry.id
        let isConfirmingRemove = confirmingRemoveID == entry.id
        let thumb = thumbnails.thumbnail(for: entry)
        let layers = "\(entry.layerCount) layer\(entry.layerCount == 1 ? "" : "s")"
        let meta = entry.isAutosave ? "\(layers) · Autosave" : "\(layers) · \(entry.renderStyle.creativeLabel)"
        let relativeDate = Self.relativeDateFormatter.localizedString(for: entry.savedAt, relativeTo: Date())

        return HStack(spacing: 12) {
            Button {
                if isConfirmingRemove {
                    confirmingRemoveID = nil
                } else {
                    model.openSavedProject(entry)
                }
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        Color.black.opacity(0.86)
                        if let thumb {
                            Image(nsImage: thumb)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .padding(3)
                        } else {
                            Image(systemName: "opticaldisc")
                                .font(.system(size: 18, weight: .ultraLight))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                    }
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Theme.hairline, lineWidth: 0.5)
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(meta)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isConfirmingRemove {
                HStack(spacing: 8) {
                    Text("Remove?")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.danger)
                    Button("Cancel") {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                            confirmingRemoveID = nil
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Remove", role: .destructive) {
                        confirmingRemoveID = nil
                        model.removeSavedProjectFromHome(entry)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.danger)
                    .controlSize(.small)
                }
            } else {
                Text(relativeDate)
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(1)

                Menu {
                    Button { model.openSavedProject(entry) } label: {
                        Label("Open", systemImage: "folder")
                    }
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([entry.url])
                    } label: {
                        Label("Reveal in Finder", systemImage: "arrow.up.forward.square")
                    }
                    Divider()
                    Button(role: .destructive) {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                            confirmingRemoveID = entry.id
                        }
                    } label: {
                        DestructiveMenuLabel("Remove")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(isHovered ? Theme.surfaceHover : .clear, in: Circle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .opacity(isHovered ? 1 : 0)
                .allowsHitTesting(isHovered)
                .accessibilityLabel("More actions")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            isHovered || isConfirmingRemove ? Theme.surfaceHover : Theme.surfaceSubtle,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isHovered || isConfirmingRemove ? Theme.lineStrong : Theme.hairlineSubtle,
                    lineWidth: 0.75
                )
        )
        .onHover { on in
            if on { hoveredID = entry.id }
            else if hoveredID == entry.id { hoveredID = nil }
        }
        .contextMenu {
            Button { model.openSavedProject(entry) } label: {
                Label("Open", systemImage: "folder")
            }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([entry.url])
            } label: {
                Label("Reveal in Finder", systemImage: "arrow.up.forward.square")
            }
            Divider()
            Button(role: .destructive) {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                    confirmingRemoveID = entry.id
                }
            } label: {
                DestructiveMenuLabel("Remove")
            }
        }
    }

    private func savedCard(_ entry: SavedProjectSummary) -> some View {
        let isHovered = hoveredID == entry.id
        let isConfirmingRemove = confirmingRemoveID == entry.id
        let thumb = thumbnails.thumbnail(for: entry)
        let layers = "\(entry.layerCount) layer\(entry.layerCount == 1 ? "" : "s")"
        let meta = entry.isAutosave ? "\(layers) · Autosave" : layers
        let relativeDate = Self.relativeDateFormatter.localizedString(for: entry.savedAt, relativeTo: Date())

        return VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                Button {
                    if isConfirmingRemove {
                        confirmingRemoveID = nil
                    } else {
                        model.openSavedProject(entry)
                    }
                } label: {
                    ZStack {
                        Color.black.opacity(0.86)
                        if let thumb {
                            Image(nsImage: thumb)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .padding(10)
                                .transition(.opacity.animation(.easeOut(duration: 0.18)))
                        } else {
                            Image(systemName: "opticaldisc")
                                .font(.system(size: 34, weight: .ultraLight))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .aspectRatio(1.18, contentMode: .fit)
                    .clipped()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if !isConfirmingRemove {
                    Menu {
                        Button { model.openSavedProject(entry) } label: {
                            Label("Open", systemImage: "folder")
                        }
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([entry.url])
                        } label: {
                            Label("Reveal in Finder", systemImage: "arrow.up.forward.square")
                        }
                        Divider()
                        Button(role: .destructive) {
                            withAnimation(.easeOut(duration: 0.15)) {
                                confirmingRemoveID = entry.id
                            }
                        } label: {
                            DestructiveMenuLabel("Remove")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 24, height: 24)
                            .background(Color.black.opacity(0.58), in: Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .padding(8)
                    .opacity(isHovered ? 1 : 0)
                    .allowsHitTesting(isHovered)
                    .accessibilityLabel("More actions")
                }
            }

            Divider()
                .opacity(0.45)

            if isConfirmingRemove {
                HStack(spacing: 8) {
                    Text("Remove?")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.danger)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("Cancel") {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                            confirmingRemoveID = nil
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Remove", role: .destructive) {
                        confirmingRemoveID = nil
                        model.removeSavedProjectFromHome(entry)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.danger)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(minHeight: 50)
            } else {
                Button {
                    model.openSavedProject(entry)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(meta)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(relativeDate)
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(Theme.textFaint)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .background(
            isHovered || isConfirmingRemove ? Theme.surfaceHover : Theme.surfaceSubtle,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isHovered || isConfirmingRemove ? Theme.lineStrong : Theme.hairlineSubtle,
                    lineWidth: 0.75
                )
        )
        .onHover { on in
            if on { hoveredID = entry.id }
            else if hoveredID == entry.id { hoveredID = nil }
        }
        .contextMenu {
            Button("Open") { model.openSavedProject(entry) }
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([entry.url])
            }
            Divider()
            Button(role: .destructive) {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                    confirmingRemoveID = entry.id
                }
            } label: {
                DestructiveMenuLabel("Remove")
            }
        }
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !matching.isEmpty else { return false }
        Task {
            let urls = await StudioModel.urls(from: matching)
            guard !urls.isEmpty else { return }
            if let package = urls.first(where: { ProjectStore.isProjectPackage($0) }) {
                model.openProject(at: package)
            } else {
                model.showHome = false
                model.importFiles(urls)
            }
        }
        return true
    }
}

/// Capsule button styled in native macOS 26+ Liquid Glass (tinted for primary CTA)
/// with crisp translucent material fallbacks on macOS 14–15 and Reduce Transparency.
private struct HomeGlassActionButton: View {
    let title: String?
    let systemImage: String?
    let prominent: Bool
    let reduceTransparency: Bool
    var accessibilityLabel: String? = nil
    let action: () -> Void
    @State private var hovered = false

    private var isIconOnly: Bool { title == nil && systemImage != nil }

    var body: some View {
        Button {
            HapticManager.shared.detent()
            action()
        } label: {
            glassBody
        }
        .buttonStyle(TactilePressButtonStyle())
        .accessibilityLabel(accessibilityLabel ?? title ?? "")
        .onHover { hovered = $0 }
    }

    @ViewBuilder
    private var glassBody: some View {
        let label = HStack(spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: isIconOnly ? 13 : 12, weight: isIconOnly ? .medium : .semibold))
            }
            if let title {
                Text(title)
                    .font(.system(size: 13, weight: prominent ? .semibold : .medium))
            }
        }
        .foregroundStyle(prominent ? Color.white : (isIconOnly ? Color.secondary : Color.primary))
        .padding(.horizontal, isIconOnly ? 0 : (prominent ? 14 : 12))
        .frame(width: isIconOnly ? 32 : nil, height: 32)
        .contentShape(Capsule())

        if reduceTransparency {
            if prominent {
                label
                    .background(Theme.accent.opacity(hovered ? 0.96 : 0.88), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75))
            } else {
                label
                    .background(hovered ? Theme.surfaceHover : Theme.panel, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.lineStrong, lineWidth: 0.75))
            }
        } else if #available(macOS 26.0, *) {
            if prominent {
                label
                    .glassEffect(.regular.tint(Theme.accent.opacity(hovered ? 0.84 : 0.70)).interactive(), in: .capsule)
            } else {
                label
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.75))
            }
        } else {
            if prominent {
                label
                    .background(Theme.accent.opacity(hovered ? 0.96 : 0.88), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75))
            } else {
                label
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 0.75))
            }
        }
    }
}
