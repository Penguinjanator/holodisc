import AppKit
import HoloDiscCore
import SwiftUI
import UniformTypeIdentifiers

/// Native collapsible left studio sidebar (`NavigationSplitView` sidebar column):
/// Pinned Disc Overview & Quick Add bar on top, independently scrolling Layers list in the middle
/// (with zero hover layout shift, drag-to-reorder, inline rename, context menus), and pinned
/// Starter Looks + Saved 3D Assets controls at the bottom so adding many layers never pushes tools off-screen.
struct SidebarView: View {
    @Bindable var model: StudioModel
    @Environment(\.openSettings) private var openSettings
    @State private var renamingTitle = false
    @State private var titleDraft = ""
    @FocusState private var titleFocused: Bool
    @State private var renamingLayerID: UUID?
    @State private var renameDraft = ""
    @State private var showStarterLooks = false
    @State private var draggingLayerID: UUID?
    @State private var dropInsertionIndex: Int?
    @FocusState private var renameFocused: Bool

    /// Layers displayed front-to-back (topmost layer first).
    private var displayLayers: [DiscLayer] {
        model.displayLayers
    }

    var body: some View {
        VStack(spacing: 0) {
            pinnedTopControls
            Divider()
            layersList
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            sidebarFooter
        }
    }

    // MARK: - Pinned Top Controls (Disc Overview + Quick Add)

    private var pinnedTopControls: some View {
        VStack(alignment: .leading, spacing: 13) {
            discOverviewButton
            pinnedQuickAddBar
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 14)
    }

    private var discOverviewButton: some View {
        let isSelected = !model.hasSelection && model.mode == .design
        return HStack(spacing: 8) {
            if renamingTitle {
                TextField("Disc title", text: $titleDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focused($titleFocused)
                    .onSubmit { commitTitleRename() }
                    .onExitCommand { cancelTitleRename() }
                    .onChange(of: titleFocused) { _, focused in
                        if !focused { commitTitleRename() }
                    }
            } else {
                Text(model.project.title.isEmpty ? "Untitled Disc" : model.project.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 9)
        .background(
            isSelected ? Theme.accent.opacity(0.16) : Theme.surfaceSubtle,
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            beginTitleRename()
        }
        .onTapGesture(count: 1) {
            guard !renamingTitle else { return }
            model.clearSelection()
            model.mode = .design
            if !model.showInspector { model.toggleInspector() }
        }
        .contextMenu {
            Button("Rename") { beginTitleRename() }
            Button("Disc Settings") {
                model.clearSelection()
                model.mode = .design
                if !model.showInspector { model.toggleInspector() }
            }
        }
    }

    private var pinnedQuickAddBar: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Add Element")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 5) {
                SidebarQuickTile(
                    title: "Text",
                    symbol: "textformat",
                    help: "Add curved 3D text (⇧⌘T)"
                ) {
                    model.addCurvedText()
                }

                Menu {
                    ForEach(ParametricShape.standardShapes) { shape in
                        Button { model.addShape(shape) } label: {
                            Label(shape.label, systemImage: shape.symbol)
                        }
                    }
                    Divider()
                    Section("Platonic Solids") {
                        ForEach(ParametricShape.platonicSolids) { shape in
                            Button { model.addShape(shape) } label: {
                                Label(shape.label, systemImage: shape.symbol)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "star")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 14)
                        Text("Shape")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Theme.textFaint)
                    }
                    .padding(.horizontal, 7)
                    .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26)
                    .background(Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .tint(.primary)
            }

            HStack(spacing: 5) {
                SidebarQuickTile(
                    title: "Photo",
                    symbol: "wand.and.stars",
                    disabled: model.meshy.isWorking,
                    help: "Turn a prompt or photo into a 3D hologram with Depth Anything V2 (⇧⌘D)"
                ) {
                    model.openDepthStudio()
                }

                SidebarQuickTile(
                    title: "3D",
                    symbol: "cube.transparent",
                    disabled: model.depth.isWorking,
                    help: "Generate a 3D model with Meshy (⇧⌘G)"
                ) {
                    model.openMeshyStudio()
                }
            }

            SidebarQuickTile(
                title: "Import File…",
                symbol: "square.and.arrow.down",
                help: "Import 3D models, Gaussian splats, images, GIFs, or disc media (⌘I)"
            ) {
                model.chooseImport()
            }
        }
    }

    // MARK: - Scrolling Layers List

    private var layersList: some View {
        let totalCount = model.project.layers.count
        let selectedCount = model.selectedLayerIDs.count
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("Layers")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                if totalCount > 0 {
                    Text(selectedCount > 1 ? "\(selectedCount) of \(totalCount)" : "\(totalCount)")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(selectedCount > 1 ? Theme.accent : Theme.textFaint)
                }
                Spacer()
                if model.canGroupSelection {
                    Button("Group") { model.groupSelection() }
                        .controlSize(.small)
                } else if let group = model.selectedGroup {
                    Button("Ungroup") { model.ungroup(group.id) }
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 14)
            .padding(.bottom, 6)

            ScrollView {
                if displayLayers.isEmpty {
                    VStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(Theme.surfaceElevated)
                                .frame(width: 34, height: 34)
                                .overlay(
                                    Circle()
                                        .strokeBorder(Theme.line, lineWidth: 0.75)
                                )
                            Image(systemName: "square.3.layers.3d")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.secondary)
                        }

                        VStack(spacing: 3) {
                            Text("No layers yet")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)
                            Text("Add an element above or start from a template.")
                                .font(Theme.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Button {
                            showStarterLooks = true
                        } label: {
                            Label("Browse Templates", systemImage: "sparkles")
                                .font(.system(size: 11.5, weight: .medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .padding(.top, 2)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 18)
                    .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Theme.line, lineWidth: 0.75)
                    )
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                    .padding(.bottom, 10)
                } else {
                    let layers = displayLayers
                    let selected = model.selectedLayers
                    let anySelectedVisible = selected.contains(where: \.isVisible)
                    let hasNonCoverSelection = selected.contains { $0.kind == .curvedText3D || $0.fillMode != .cover }
                    let canMoveSelectionForward = model.canMoveSelection(by: 1)
                    let canMoveSelectionBackward = model.canMoveSelection(by: -1)
                    LazyVStack(spacing: 2) {
                        ForEach(Array(layers.enumerated()), id: \.element.id) { idx, layer in
                            SidebarLayerRow(
                                layer: layer,
                                icon: layerIcon(layer),
                                isSelected: model.isLayerSelected(layer.id),
                                selectedCount: selectedCount,
                                anySelectedVisible: anySelectedVisible,
                                hasNonCoverSelection: hasNonCoverSelection,
                                canMoveSelectionForward: canMoveSelectionForward,
                                canMoveSelectionBackward: canMoveSelectionBackward,
                                isTopmost: idx == 0,
                                isBottommost: idx == layers.count - 1,
                                isRenaming: renamingLayerID == layer.id,
                                renameDraft: $renameDraft,
                                renameFocused: $renameFocused,
                                onSelect: { modifiers in
                                    draggingLayerID = nil
                                    dropInsertionIndex = nil
                                    model.selectLayer(layer.id, modifiers: modifiers)
                                    if model.mode != .design { model.mode = .design }
                                },
                                onSelectGroup: { model.selectGroup($0) },
                                onToggleVisibility: { model.toggleVisibility(layer.id) },
                                onBeginRename: { beginRename(layer) },
                                onCommitRename: { commitRename(layer.id) },
                                onDuplicate: { model.duplicateLayer(layer.id) },
                                onMirror: { model.mirrorLayer(layer.id) },
                                onSnapToRing: { model.snapLayerToRing(layer.id) },
                                onBringForward: { model.move(layer.id, by: 1) },
                                onSendBackward: { model.move(layer.id, by: -1) },
                                onDelete: { model.delete(layer.id) },
                                onDuplicateSelection: { model.duplicateSelection() },
                                onMirrorSelection: { model.mirrorSelection() },
                                onSnapSelectionToRing: { model.snapSelectionToRing() },
                                onToggleSelectionVisibility: { model.toggleSelectionVisibility() },
                                onBringSelectionForward: { model.moveSelection(by: 1) },
                                onSendSelectionBackward: { model.moveSelection(by: -1) },
                                onDeleteSelection: { model.deleteSelection() }
                            )
                            .opacity(draggingLayerID == layer.id ? 0.42 : 1.0)
                            .overlay(alignment: .top) {
                                if dropInsertionIndex == idx {
                                    LayerDropInsertionLine()
                                        .offset(y: -1)
                                }
                            }
                            .overlay(alignment: .bottom) {
                                if idx == layers.count - 1, dropInsertionIndex == layers.count {
                                    LayerDropInsertionLine()
                                        .offset(y: 1)
                                }
                            }
                            .onDrag {
                                draggingLayerID = layer.id
                                return NSItemProvider(object: layer.id.uuidString as NSString)
                            } preview: {
                                HStack(spacing: 6) {
                                    Image(systemName: layerIcon(layer))
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(Theme.accent)
                                    Text(layer.name)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(Theme.accent.opacity(0.5), lineWidth: 1)
                                )
                            }
                            .onDrop(
                                of: [UTType.plainText, UTType.text],
                                delegate: LayerRowDropDelegate(
                                    rowIndex: idx,
                                    rowHeight: 30,
                                    layers: layers,
                                    selectedLayerIDs: model.selectedLayerIDs,
                                    draggingLayerID: $draggingLayerID,
                                    dropInsertionIndex: $dropInsertionIndex,
                                    onMove: { sourceIndex, destination in
                                        model.moveLayers(fromDisplayOffsets: IndexSet(integer: sourceIndex), toDisplayOffset: destination)
                                    }
                                )
                            )
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 2)
                }
            }
            .onHover { hovering in
                if hovering && draggingLayerID != nil && NSEvent.pressedMouseButtons == 0 {
                    draggingLayerID = nil
                    dropInsertionIndex = nil
                }
            }
            .onDrop(
                of: [UTType.plainText, UTType.text],
                delegate: LayerListTailDropDelegate(
                    layers: displayLayers,
                    selectedLayerIDs: model.selectedLayerIDs,
                    draggingLayerID: $draggingLayerID,
                    dropInsertionIndex: $dropInsertionIndex,
                    onMove: { sourceIndex, destination in
                        model.moveLayers(fromDisplayOffsets: IndexSet(integer: sourceIndex), toDisplayOffset: destination)
                    }
                )
            )
        }
    }

    // MARK: - Pinned Footer (Starter Looks + Saved 3D Assets)

    private var sidebarFooter: some View {
        VStack(spacing: 0) {
            Divider()
            VStack(spacing: 5) {
                SidebarFooterButton(
                    title: "Templates",
                    symbol: "sparkles",
                    showsChevron: true,
                    help: "Load a ready-to-customize holographic disc template"
                ) {
                    showStarterLooks.toggle()
                }
                .popover(isPresented: $showStarterLooks, arrowEdge: .trailing) {
                    StarterLooksPopover { template in
                        showStarterLooks = false
                        model.applyTemplate(template)
                    }
                }

                SidebarFooterButton(
                    title: "Saved 3D Assets",
                    symbol: "tray.full",
                    disabled: model.isGenerating,
                    help: "Browse previously generated depth holograms and 3D models"
                ) {
                    model.openSavedAssets()
                }

                SidebarFooterButton(
                    title: "Hardware Guide",
                    symbol: "opticaldisc",
                    trailingSymbol: "arrow.up.right",
                    help: "Recommended USB BD-R burners, blank discs & viewing lights (holodisc.app/#hardware)"
                ) {
                    NSWorkspace.shared.open(HoloDiscLinks.hardwareGuide)
                }

                SidebarFooterButton(
                    title: "Send Feedback",
                    symbol: "bubble.left.and.text.bubble.right",
                    help: "Send feedback, ideas, or bug reports"
                ) {
                    model.openFeedback()
                }

                SidebarFooterButton(
                    title: "Settings",
                    symbol: "gearshape",
                    help: "Open Settings (⌘,)"
                ) {
                    openSettings()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 12)
        }
    }

    // MARK: - Helpers

    private func layerIcon(_ layer: DiscLayer) -> String {
        switch layer.kind {
        case .model3D: "cube"
        case .design2D: model.project.animation.flipbook?.layerID == layer.id ? "film" : "photo"
        case .curvedText3D: "textformat"
        }
    }

    private func beginTitleRename() {
        titleDraft = model.project.title
        renamingTitle = true
        Task { @MainActor in
            await Task.yield()
            if renamingTitle { titleFocused = true }
        }
    }

    private func commitTitleRename() {
        guard renamingTitle else { return }
        let trimmed = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed != model.project.title {
            model.checkpoint()
            model.project.title = trimmed
        }
        renamingTitle = false
        titleFocused = false
    }

    private func cancelTitleRename() {
        renamingTitle = false
        titleFocused = false
    }

    private func beginRename(_ layer: DiscLayer) {
        renamingLayerID = layer.id
        renameDraft = layer.name
        Task { @MainActor in
            await Task.yield()
            if renamingLayerID == layer.id { renameFocused = true }
        }
    }

    private func commitRename(_ id: UUID) {
        guard renamingLayerID == id else { return }
        model.renameLayer(id, to: renameDraft)
        renamingLayerID = nil
        renameFocused = false
    }
}

// MARK: - Sidebar Layer Row (Zero Hover Layout Shift)

private struct SidebarLayerRow: View {
    let layer: DiscLayer
    let icon: String
    let isSelected: Bool
    let selectedCount: Int
    let anySelectedVisible: Bool
    let hasNonCoverSelection: Bool
    let canMoveSelectionForward: Bool
    let canMoveSelectionBackward: Bool
    let isTopmost: Bool
    let isBottommost: Bool
    let isRenaming: Bool
    @Binding var renameDraft: String
    var renameFocused: FocusState<Bool>.Binding

    let onSelect: (SelectionModifiers) -> Void
    let onSelectGroup: (UUID) -> Void
    let onToggleVisibility: () -> Void
    let onBeginRename: () -> Void
    let onCommitRename: () -> Void
    let onDuplicate: () -> Void
    let onMirror: () -> Void
    let onSnapToRing: () -> Void
    let onBringForward: () -> Void
    let onSendBackward: () -> Void
    let onDelete: () -> Void
    let onDuplicateSelection: () -> Void
    let onMirrorSelection: () -> Void
    let onSnapSelectionToRing: () -> Void
    let onToggleSelectionVisibility: () -> Void
    let onBringSelectionForward: () -> Void
    let onSendSelectionBackward: () -> Void
    let onDeleteSelection: () -> Void

    @State private var hovered = false
    @State private var lastPlainTapAt: Date = .distantPast

    private var isCover: Bool {
        layer.kind != .curvedText3D && layer.fillMode == .cover
    }

    private var showsVisibilityToggle: Bool {
        hovered || !layer.isVisible
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(
                    !layer.isVisible ? Theme.textFaint
                    : (isSelected ? Theme.accent : .secondary)
                )
                .frame(width: 16, height: 20)

            if isRenaming {
                TextField("Layer name", text: $renameDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focused(renameFocused)
                    .onSubmit { onCommitRename() }
                    .onChange(of: renameFocused.wrappedValue) { _, focused in
                        if !focused { onCommitRename() }
                    }
            } else {
                Text(layer.name)
                    .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(layer.isVisible ? .primary : Theme.textFaint)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let group = layer.group {
                    Button { onSelectGroup(group.id) } label: {
                        HStack(spacing: 2) {
                            Image(systemName: "square.stack.3d.up")
                            if group.repeatCount > 1 { Text("×\(group.repeatCount)") }
                        }
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .fixedSize()
                    }
                    .buttonStyle(.plain)
                    .help("Group")
                }
                if isCover {
                    Text("Full")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(isSelected ? Theme.accent : .secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Theme.surfaceElevated, in: Capsule())
                        .fixedSize()
                } else if let badge = layer.symmetryBadge {
                    Text(badge)
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(Theme.textFaint)
                        .fixedSize()
                }

                // Always reserve the 20×20 visibility slot so hovering never shifts row height or text width.
                Button(action: onToggleVisibility) {
                    Image(systemName: layer.isVisible ? "eye" : "eye.slash")
                        .font(.system(size: 11))
                        .foregroundStyle(layer.isVisible ? .secondary : Theme.textFaint)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(showsVisibilityToggle ? 1 : 0)
                .allowsHitTesting(showsVisibilityToggle)
                .accessibilityLabel(layer.isVisible ? "Hide \(layer.name)" : "Show \(layer.name)")
            }
        }
        .frame(height: 22)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(
            isSelected
                ? Theme.accent.opacity(0.18)
                : (hovered ? Theme.surfaceSubtle : .clear),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .contentShape(Rectangle())
        .focusEffectDisabled()
        .onHover { hovered = $0 }
        .onTapGesture {
            guard !isRenaming else { return }
            let event = NSApp.currentEvent
            let flags = event?.modifierFlags ?? NSEvent.modifierFlags
            let modifiers = SelectionModifiers(eventFlags: flags)
            let now = Date()
            let isDoubleClick = modifiers.isEmpty
                && ((event?.clickCount ?? 1) >= 2 || now.timeIntervalSince(lastPlainTapAt) <= NSEvent.doubleClickInterval)
            if isDoubleClick {
                lastPlainTapAt = .distantPast
                onSelect([])
                onBeginRename()
            } else {
                lastPlainTapAt = modifiers.isEmpty ? now : .distantPast
                onSelect(modifiers)
            }
        }
        .contextMenu {
            if isSelected && selectedCount > 1 {
                Button { onDuplicateSelection() } label: {
                    Label("Duplicate \(selectedCount) Layers", systemImage: "plus.square.on.square")
                }
                if hasNonCoverSelection {
                    Button { onMirrorSelection() } label: {
                        Label("Mirror \(selectedCount) Layers", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    }
                    Button { onSnapSelectionToRing() } label: {
                        Label("Snap \(selectedCount) Layers to Ring", systemImage: "scope")
                    }
                }
                Divider()
                Button { onToggleSelectionVisibility() } label: {
                    Label(
                        anySelectedVisible ? "Hide \(selectedCount) Layers" : "Show \(selectedCount) Layers",
                        systemImage: anySelectedVisible ? "eye.slash" : "eye"
                    )
                }
                Button { onBringSelectionForward() } label: {
                    Label("Bring Forward", systemImage: "arrow.up")
                }
                .disabled(!canMoveSelectionForward)
                Button { onSendSelectionBackward() } label: {
                    Label("Send Backward", systemImage: "arrow.down")
                }
                .disabled(!canMoveSelectionBackward)
                Divider()
                Button(role: .destructive) { onDeleteSelection() } label: {
                    DestructiveMenuLabel("Delete \(selectedCount) Layers")
                }
            } else {
                Button { onBeginRename() } label: {
                    Label("Rename", systemImage: "pencil")
                }
                Button { onDuplicate() } label: {
                    Label("Duplicate", systemImage: "plus.square.on.square")
                }
                if !isCover {
                    Button { onMirror() } label: {
                        Label("Mirror", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    }
                    Button { onSnapToRing() } label: {
                        Label("Snap to Ring", systemImage: "scope")
                    }
                }
                Divider()
                Button { onToggleVisibility() } label: {
                    Label(layer.isVisible ? "Hide" : "Show", systemImage: layer.isVisible ? "eye.slash" : "eye")
                }
                Button { onBringForward() } label: {
                    Label("Bring Forward", systemImage: "arrow.up")
                }
                .disabled(isTopmost)
                Button { onSendBackward() } label: {
                    Label("Send Backward", systemImage: "arrow.down")
                }
                .disabled(isBottommost)
                Divider()
                Button(role: .destructive) { onDelete() } label: {
                    DestructiveMenuLabel("Delete")
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(layer.name), \(layer.isVisible ? "visible" : "hidden")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Pinned Quick Add Tile & Footer Controls

private struct SidebarQuickTile: View {
    let title: String
    let symbol: String
    var accentIcon = false
    var disabled = false
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(accentIcon ? Theme.accent : .secondary)
                    .frame(width: 14)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26)
            .background(
                hovered ? Theme.surfaceHover : Theme.surfaceElevated,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .onHover { hovered = $0 }
        .accessibilityHint(help)
    }
}

private struct SidebarFooterButton: View {
    let title: String
    let symbol: String
    var accentIcon = false
    var showsChevron = false
    var trailingSymbol: String? = nil
    var disabled = false
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(accentIcon ? Theme.accent : .secondary)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(accentIcon ? .primary : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let trailing = trailingSymbol {
                    Image(systemName: trailing)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Theme.textFaint)
                } else if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.textFaint)
                }
            }
            .padding(.horizontal, 7)
            .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26)
            .background(
                hovered ? Theme.surfaceSubtle : .clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .onHover { hovered = $0 }
        .accessibilityHint(help)
    }
}

private struct StarterLooksPopover: View {
    let onPick: (StarterTemplate) -> Void
    @State private var thumbnails = ProjectThumbnailStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Starter Templates")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 6)
                .padding(.top, 2)

            ScrollView {
                VStack(spacing: 4) {
                    ForEach(StarterTemplate.galleryCases) { template in
                        StarterLookRow(template: template, thumbnail: thumbnails.thumbnail(for: template)) {
                            onPick(template)
                        }
                    }
                }
            }
            .frame(maxHeight: 460)
        }
        .padding(10)
        .frame(width: 308)
        .onAppear {
            thumbnails.prefetchTemplates()
        }
    }
}

private struct StarterLookRow: View {
    let template: StarterTemplate
    let thumbnail: NSImage?
    let action: () -> Void
    @State private var hovered = false

    private var accentTint: Color {
        switch template {
        case .moonlitCat: .purple
        case .cyberValkyrie: .blue
        case .celestialDragon: .green
        case .twinKoi: .yellow
        case .animatedTiltEmblem: .orange
        case .merkabaMandala: .mint
        case .metatronCube: .cyan
        case .celestialMandala: .teal
        case .rotating3DDepth: .cyan
        case .trueStereoV2: .indigo
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.black.opacity(0.86))
                    if let thumbnail {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .padding(2)
                    } else {
                        Image(systemName: template.symbol)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(accentTint)
                    }
                }
                .frame(width: 36, height: 36)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(hovered ? accentTint.opacity(0.55) : Theme.hairline, lineWidth: 0.75)
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(template.label)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(template.subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .frame(height: 44)
            .padding(.vertical, 2)
            .padding(.horizontal, 6)
            .background(hovered ? Theme.surfaceSubtle : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

// MARK: - Layer Drag-to-Reorder Insertion Line & Drop Delegates

/// Crisp horizontal insertion bar shown between layer rows during drag-to-reorder.
private struct LayerDropInsertionLine: View {
    var body: some View {
        HStack(spacing: 0) {
            Circle()
                .fill(Theme.accent)
                .frame(width: 5, height: 5)
            Rectangle()
                .fill(Theme.accent)
                .frame(height: 2)
        }
        .shadow(color: Theme.accent.opacity(0.45), radius: 3)
        .allowsHitTesting(false)
    }
}

private struct LayerRowDropDelegate: DropDelegate {
    let rowIndex: Int
    let rowHeight: CGFloat
    let layers: [DiscLayer]
    let selectedLayerIDs: Set<UUID>
    @Binding var draggingLayerID: UUID?
    @Binding var dropInsertionIndex: Int?
    let onMove: (Int, Int) -> Void

    private func targetIndex(for info: DropInfo) -> Int {
        info.location.y < rowHeight * 0.5 ? rowIndex : rowIndex + 1
    }

    private func isNoOp(sourceIndex: Int, destination: Int) -> Bool {
        guard layers.indices.contains(sourceIndex) else { return true }
        let draggedID = layers[sourceIndex].id
        let movingMulti = selectedLayerIDs.contains(draggedID) && selectedLayerIDs.count > 1
        if movingMulti { return false }
        return destination == sourceIndex || destination == sourceIndex + 1
    }

    func validateDrop(info: DropInfo) -> Bool {
        draggingLayerID != nil
    }

    func dropEntered(info: DropInfo) {
        updateIndicator(info: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard draggingLayerID != nil else { return DropProposal(operation: .forbidden) }
        updateIndicator(info: info)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if dropInsertionIndex == rowIndex || dropInsertionIndex == rowIndex + 1 {
            dropInsertionIndex = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            draggingLayerID = nil
            dropInsertionIndex = nil
        }
        guard let draggedID = draggingLayerID,
              let sourceIndex = layers.firstIndex(where: { $0.id == draggedID }) else {
            return false
        }
        let destination = dropInsertionIndex ?? targetIndex(for: info)
        if !isNoOp(sourceIndex: sourceIndex, destination: destination) {
            onMove(sourceIndex, destination)
        }
        return true
    }

    private func updateIndicator(info: DropInfo) {
        guard let draggedID = draggingLayerID,
              let sourceIndex = layers.firstIndex(where: { $0.id == draggedID }) else {
            dropInsertionIndex = nil
            return
        }
        let candidate = targetIndex(for: info)
        dropInsertionIndex = isNoOp(sourceIndex: sourceIndex, destination: candidate) ? nil : candidate
    }
}

private struct LayerListTailDropDelegate: DropDelegate {
    let layers: [DiscLayer]
    let selectedLayerIDs: Set<UUID>
    @Binding var draggingLayerID: UUID?
    @Binding var dropInsertionIndex: Int?
    let onMove: (Int, Int) -> Void

    private func isNoOp(sourceIndex: Int) -> Bool {
        guard layers.indices.contains(sourceIndex) else { return true }
        let draggedID = layers[sourceIndex].id
        let movingMulti = selectedLayerIDs.contains(draggedID) && selectedLayerIDs.count > 1
        if movingMulti { return false }
        return sourceIndex == layers.count - 1
    }

    func validateDrop(info: DropInfo) -> Bool {
        draggingLayerID != nil
    }

    func dropEntered(info: DropInfo) {
        updateTailIndicator()
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard draggingLayerID != nil else { return DropProposal(operation: .forbidden) }
        updateTailIndicator()
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if dropInsertionIndex == layers.count {
            dropInsertionIndex = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            draggingLayerID = nil
            dropInsertionIndex = nil
        }
        guard let draggedID = draggingLayerID,
              let sourceIndex = layers.firstIndex(where: { $0.id == draggedID }) else {
            return false
        }
        let destination = layers.count
        if !isNoOp(sourceIndex: sourceIndex) {
            onMove(sourceIndex, destination)
        }
        return true
    }

    private func updateTailIndicator() {
        guard let draggedID = draggingLayerID,
              let sourceIndex = layers.firstIndex(where: { $0.id == draggedID }) else {
            dropInsertionIndex = nil
            return
        }
        dropInsertionIndex = isNoOp(sourceIndex: sourceIndex) ? nil : layers.count
    }
}
