import AppKit
import HoloDiscCore
import SwiftUI

/// Native trailing macOS inspector pane (hosted inside `.inspector(isPresented:)`).
/// Switches cleanly between context-aware Inspector controls and the AI Disc Designer.
struct InspectorView: View {
    @Bindable var model: StudioModel

    var body: some View {
        VStack(spacing: 0) {
            InspectorPanelSwitch(selection: $model.inspectorTab)
            Divider()
            switch model.inspectorTab {
            case .inspector:
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        switch model.mode {
                        case .design: DesignInspector(model: model)
                        case .animate: AnimateInspector(model: model)
                        case .mixtape: MixtapeInspector(model: model)
                        }
                    }
                    .padding(16)
                }
                .scrollIndicators(.automatic)
            case .agent:
                DesignAgentView(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Design Inspector

struct DesignInspector: View {
    @Bindable var model: StudioModel
    @State private var handledCurvedTextFocusToken = 0
    @FocusState private var curvedTextFocused: Bool

    var body: some View {
        if model.selectedLayerIDs.count > 1 {
            multiSelectionView(model.selectedLayers)
        } else if let id = model.selection, let layer = model.binding(for: id) {
            selectedLayerView(layer)
        } else {
            discSettingsView
        }
    }

    @ViewBuilder
    private var groupControls: some View {
        if let group = model.selectedGroup {
            InspectorSection("Group symmetry") {
                SegmentedRow(
                    title: "Group symmetry",
                    selection: Binding(
                        get: { group.repeatCount > 1 },
                        set: { model.editGroup(group.id, count: $0 ? 6 : 1) }
                    ),
                    options: [(false, "None"), (true, "Radial")]
                )
                if group.repeatCount > 1 {
                    Stepper(value: Binding(
                        get: { group.repeatCount },
                        set: { model.editGroup(group.id, count: $0) }
                    ), in: 2...16) {
                        HStack {
                            Text("Copies").font(Theme.label)
                            Spacer()
                            Text("×\(group.repeatCount)").font(Theme.readout).foregroundStyle(.secondary)
                        }
                    }
                    .controlSize(.small)
                    InstrumentSlider(
                        label: "Spacing",
                        value: Binding(
                            get: { group.spacing },
                            set: { model.editGroup(group.id, spacing: $0) }
                        ),
                        range: 0.15...1.0,
                        help: "Adjusts how close together or far apart symmetry copies sit.",
                        defaultValue: 1.0
                    ) { String(format: "%.0f%%", $0 * 100) }
                }
                Button("Ungroup") { model.ungroup(group.id) }
            }
        } else if model.canGroupSelection {
            Button { model.groupSelection() } label: {
                Label("Group", systemImage: "square.stack.3d.up")
            }
        }
    }

    // MARK: Multi-Layer Selection

    @ViewBuilder
    private func multiSelectionView(_ layers: [DiscLayer]) -> some View {
        let anyVisible = layers.contains(where: \.isVisible)
        let hasNonCover = layers.contains { $0.kind == .curvedText3D || $0.fillMode != .cover }
        let orderedSelection = model.displayLayers.filter { model.isLayerSelected($0.id) }

        // 1-click breadcrumb back to Disc Settings
        Button {
            model.clearSelection()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 10, weight: .semibold))
                Text("Disc Settings")
                    .font(.system(size: 11.5, weight: .medium))
                Spacer()
            }
            .foregroundStyle(Theme.accent)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        // Multi-selection identity header
        HStack(spacing: 8) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 18)
            Text("\(layers.count) Layers Selected")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            InspectorIconButton(
                symbol: anyVisible ? "eye" : "eye.slash",
                help: anyVisible ? "Hide Selected Layers" : "Show Selected Layers"
            ) {
                model.toggleSelectionVisibility()
            }
            InspectorIconButton(symbol: "trash", help: "Delete Selected Layers (⌘⌫)") {
                model.deleteSelection()
            }
        }

        groupControls

        let primaryRow = HStack(spacing: 6) {
            InspectorActionButton(
                title: "Duplicate",
                symbol: "plus.square.on.square",
                help: "Duplicate Selected Layers (⌘D)"
            ) {
                model.duplicateSelection()
            }

            if hasNonCover {
                InspectorActionButton(
                    title: "Mirror",
                    symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                    help: "Mirror Selected Layers (⌥⌘M)"
                ) {
                    model.mirrorSelection()
                }

                InspectorActionButton(
                    title: "Snap",
                    symbol: "scope",
                    help: "Snap Selected Layers to Nearest Guide Ring (⌥⌘R)"
                ) {
                    model.snapSelectionToRing()
                }
            }
        }

        let orderRow = HStack(spacing: 6) {
            InspectorActionButton(
                title: "Bring Forward",
                symbol: "square.3.layers.3d.top.filled",
                disabled: !model.canMoveSelection(by: 1),
                help: "Bring Selected Layers Forward"
            ) {
                model.moveSelection(by: 1)
            }

            InspectorActionButton(
                title: "Send Backward",
                symbol: "square.3.layers.3d.bottom.filled",
                disabled: !model.canMoveSelection(by: -1),
                help: "Send Selected Layers Backward"
            ) {
                model.moveSelection(by: -1)
            }
        }

        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 6) {
                VStack(alignment: .leading, spacing: 6) {
                    primaryRow
                    orderRow
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                primaryRow
                orderRow
            }
        }

        if model.project.renderStyle == .stereoParallax3D {
            Divider()
            InspectorSection("3D Depth") {
                let uniqueTints = Set(layers.map(\.spectralTint))
                let commonTint: LayerSpectralTint? = uniqueTints.count == 1 ? uniqueTints.first : nil
                HoverResetRow(
                    isModified: commonTint != .neutral,
                    help: "Reset Shimmer Tint to Default",
                    onReset: { model.setSpectralTintForSelection(.neutral) }
                ) {
                    Text("Shimmer Tint")
                        .font(Theme.label)
                        .foregroundStyle(.primary)
                    HelpInfoIcon("Shifts diffraction color balance while keeping smooth 3D parallax.")
                    Spacer(minLength: 4)
                    Picker("Shimmer Tint", selection: Binding<LayerSpectralTint?>(
                        get: { commonTint },
                        set: { if let tint = $0 { model.setSpectralTintForSelection(tint) } }
                    )) {
                        if commonTint == nil {
                            Text("Mixed").tag(Optional<LayerSpectralTint>.none)
                        }
                        ForEach(LayerSpectralTint.allCases) { tint in
                            Text(tint.label).tag(Optional(tint))
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(Color(nsColor: .systemGray))
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: 136)
                }
            }
        }

        Divider()

        InspectorSection("Selected Layers") {
            VStack(spacing: 4) {
                ForEach(orderedSelection) { layer in
                    SelectedLayerCompactRow(
                        name: layer.name,
                        symbol: icon(layer),
                        isVisible: layer.isVisible
                    ) {
                        model.selectLayer(layer.id, modifiers: [])
                    }
                }
            }
        }
    }

    // MARK: Selected Layer

    @ViewBuilder
    private func selectedLayerView(_ layer: Binding<DiscLayer>) -> some View {
        // 1-click breadcrumb back to Disc Settings
        Button {
            model.clearSelection()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 10, weight: .semibold))
                Text("Disc Settings")
                    .font(.system(size: 11.5, weight: .medium))
                Spacer()
            }
            .foregroundStyle(Theme.accent)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        // Layer identity row
        HStack(spacing: 8) {
            Image(systemName: icon(layer.wrappedValue))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 18)
            TextField("Layer Name", text: layer.name)
                .textFieldStyle(.plain)
                .font(.system(size: 14, weight: .semibold))
            InspectorIconButton(
                symbol: layer.wrappedValue.isVisible ? "eye" : "eye.slash",
                help: layer.wrappedValue.isVisible ? "Hide Layer" : "Show Layer"
            ) {
                model.toggleVisibility(layer.wrappedValue.id)
            }
            InspectorIconButton(symbol: "trash", help: "Delete Layer (⌘⌫)") {
                model.deleteSelection()
            }
        }

        groupControls

        let isCover = layer.wrappedValue.kind != .curvedText3D && layer.wrappedValue.fillMode == .cover
        let actionsRow = HStack(spacing: 6) {
            InspectorActionButton(
                title: "Duplicate",
                symbol: "plus.square.on.square",
                help: "Duplicate Layer (⌘D)"
            ) {
                model.duplicateSelection()
            }

            if !isCover {
                InspectorActionButton(
                    title: "Mirror",
                    symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                    help: "Mirror Layer (⌥⌘M)"
                ) {
                    model.mirrorSelection()
                }

                InspectorActionButton(
                    title: "Snap",
                    symbol: "scope",
                    help: "Snap to Nearest Guide Ring (⌥⌘R)"
                ) {
                    model.snapSelectionToRing()
                }
            }
        }
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 6) {
                actionsRow
            }
        } else {
            actionsRow
        }

        Divider()

        if let spec = textSpec(layer) {
            let style = Binding<String>(
                get: { spec.wrappedValue.fontStyle ?? "" },
                set: { spec.wrappedValue.fontStyle = $0.isEmpty ? nil : $0 }
            )
            InspectorSection("Text") {
                TextField("Curved text", text: spec.text)
                    .textFieldStyle(.roundedBorder)
                    .focused($curvedTextFocused)
                    .onAppear {
                        focusCurvedTextFieldIfRequested()
                    }
                    .onChange(of: model.focusCurvedTextToken) { _, _ in
                        focusCurvedTextFieldIfRequested()
                    }
                HoverResetRow(
                    isModified: spec.wrappedValue.fontFamily != "Helvetica Neue" || spec.wrappedValue.fontStyle != "Bold",
                    help: "Reset Font to Default",
                    onReset: {
                        var next = spec.wrappedValue
                        next.fontFamily = "Helvetica Neue"
                        next.fontStyle = "Bold"
                        spec.wrappedValue = next
                    }
                ) {
                    HStack(spacing: 6) {
                        FontPickerPopoverButton(selection: spec.fontFamily)
                        Menu {
                            Button {
                                style.wrappedValue = ""
                            } label: {
                                if style.wrappedValue.isEmpty {
                                    Label("Regular", systemImage: "checkmark")
                                } else {
                                    Text("Regular")
                                }
                            }
                            ForEach(["Bold", "Heavy", "Black", "Medium", "Light"], id: \.self) { weight in
                                Button {
                                    style.wrappedValue = weight
                                } label: {
                                    if style.wrappedValue == weight {
                                        Label(weight, systemImage: "checkmark")
                                    } else {
                                        Text(weight)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(style.wrappedValue.isEmpty ? "Regular" : style.wrappedValue)
                                    .font(Theme.label)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer(minLength: 2)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 8)
                            .frame(width: 86, height: 24)
                            .background(Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Theme.hairline, lineWidth: 0.75)
                            )
                            .contentShape(Rectangle())
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                    }
                }
                HoverResetRow(
                    isModified: (layer.wrappedValue.textArc ?? .top) != .top,
                    help: "Reset Arc Placement to Top",
                    onReset: { model.setTextArc(layer.wrappedValue.id, .top) }
                ) {
                    SegmentedRow(
                        title: "Arc Placement",
                        selection: Binding(
                            get: { layer.wrappedValue.textArc ?? .top },
                            set: { model.setTextArc(layer.wrappedValue.id, $0) }
                        ),
                        options: TextArcPlacement.allCases.map { ($0, $0.label) }
                    )
                }
                InstrumentSlider(
                    label: "Font Size",
                    value: spec.fontSizeMm,
                    range: 2...12,
                    defaultValue: 5.0
                ) {
                    String(format: "%.1f mm", $0)
                }
            }
            Divider()
        }

        InspectorSection("Placement") {
            if layer.wrappedValue.kind != .curvedText3D && layer.wrappedValue.group == nil {
                SegmentedRow(
                    title: "Fill Mode",
                    selection: Binding(
                        get: { layer.wrappedValue.fillMode },
                        set: { model.setFillMode(layer.wrappedValue.id, $0) }
                    ),
                    options: LayerFillMode.allCases.map { ($0, $0.label) }
                )
            }
            if isCover {
                let layerID = layer.wrappedValue.id
                let document = model.previewDocument
                CoverPanPad(
                    offsetX: layer.wrappedValue.coverOffsetXMm,
                    offsetY: layer.wrappedValue.coverOffsetYMm,
                    range: DiscLayer.coverOffsetRange,
                    snapEnabled: model.snapEnabled,
                    onPanStart: {
                        if model.previewDocument == document { model.checkpoint() }
                    },
                    onPan: { nx, ny in
                        guard model.previewDocument == document else { return }
                        model.setCoverOffset(layerID: layerID, x: nx, y: ny, debounce: true)
                    },
                    onPanEnd: {
                        if model.previewDocument == document { model.commitCoverPan() }
                    },
                    onReset: {
                        if model.previewDocument == document { model.resetCoverOffset(layerID: layerID) }
                    }
                )
                .id(document)
                InstrumentSlider(
                    label: "Offset X",
                    value: layer.coverOffsetXMm,
                    range: DiscLayer.coverOffsetRange,
                    defaultValue: 0
                ) {
                    String(format: "%+.1f mm", $0)
                }
                InstrumentSlider(
                    label: "Offset Y",
                    value: layer.coverOffsetYMm,
                    range: DiscLayer.coverOffsetRange,
                    defaultValue: 0
                ) {
                    String(format: "%+.1f mm", $0)
                }
                InstrumentSlider(
                    label: "Zoom",
                    value: layer.coverZoom,
                    range: DiscLayer.coverZoomRange,
                    defaultValue: 1.0
                ) {
                    String(format: "%.2f×", $0)
                }
                InstrumentSlider(
                    label: "Rotation",
                    value: layer.rotationDeg,
                    range: -180...180,
                    defaultValue: 0
                ) {
                    String(format: "%.0f°", $0)
                }
            } else {
                InstrumentSlider(
                    label: "Ring Radius",
                    value: layer.radiusMm,
                    range: layer.wrappedValue.kind == .curvedText3D ? 26...56 : 20...58,
                    defaultValue: layer.wrappedValue.kind == .curvedText3D ? 50 : 41
                ) {
                    String(format: "%.1f mm", $0)
                }
                InstrumentSlider(
                    label: "Angle",
                    value: layer.angleDeg,
                    range: 0...360,
                    defaultValue: 90
                ) {
                    String(format: "%.0f°", $0)
                }
                if layer.wrappedValue.kind != .curvedText3D {
                    InstrumentSlider(
                        label: "Size",
                        value: layer.scale,
                        range: 2...48,
                        defaultValue: 9
                    ) {
                        String(format: "%.1f mm", $0)
                    }
                    InstrumentSlider(
                        label: "Rotation",
                        value: layer.rotationDeg,
                        range: -180...180,
                        defaultValue: 0
                    ) {
                        String(format: "%.0f°", $0)
                    }
                }
            }
        }

        if model.project.renderStyle == .stereoParallax3D {
            Divider()
            InspectorSection("3D Depth") {
                if model.project.discFormat == .bdr25 && model.project.animation.mode == .static3D && layer.wrappedValue.kind == .model3D {
                    Button("Optimize depth for 3D") {
                        var fitted = model.project.fittingParallax(layer.wrappedValue)
                        fitted.spectralTint = .neutral
                        fitted.stereoViewMask = 255
                        layer.wrappedValue = fitted
                    }
                }
                if layer.wrappedValue.kind != .curvedText3D {
                    InstrumentSlider(
                        label: "Depth Relief",
                        value: layer.depthScale,
                        range: DiscLayer.depthScaleRange,
                        help: "Controls how tall the 3D surface rises off the disc.",
                        defaultValue: 1.0
                    ) {
                        String(format: "%.2f×", $0)
                    }
                }
                InstrumentSlider(
                    label: "Float Depth",
                    value: layer.zOffsetMm,
                    range: DiscLayer.zOffsetRange,
                    help: "Moves the hologram forward in front of the disc (+) or recessed behind it (−).",
                    defaultValue: 0.0
                ) {
                    String(format: "%+.1f mm", $0)
                }
                if model.project.discFormat == .bdr25 && model.project.animation.mode == .static3D &&
                    model.project.stereoViewPreset == .continuousFullBand8 &&
                    layer.wrappedValue.kind == .model3D && layer.wrappedValue.isVisible {
                    Button("Focus front face") {
                        let focused = model.project.focusingFrontFace(layer.wrappedValue)
                        if focused.zOffsetMm != layer.wrappedValue.zOffsetMm {
                            layer.wrappedValue = focused
                        }
                    }
                    .help("Move the front of the model toward the disc surface. This can reduce colored edges on flat logos. The model stays just as thick.")
                }
                if model.project.stereoViewPreset == .continuousFullBand8 {
                    HoverResetRow(
                        isModified: layer.wrappedValue.spectralTint != .neutral,
                        help: "Reset Shimmer Tint to Default",
                        onReset: { layer.spectralTint.wrappedValue = .neutral }
                    ) {
                        Text("Shimmer Tint")
                            .font(Theme.label)
                            .foregroundStyle(.primary)
                        HelpInfoIcon("Shifts diffraction color balance while keeping smooth 3D parallax.")
                        Spacer(minLength: 4)
                        Picker("Shimmer Tint", selection: layer.spectralTint) {
                            ForEach(LayerSpectralTint.allCases) { tint in
                                Text(tint.label).tag(tint)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(Color(nsColor: .systemGray))
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(maxWidth: 136)
                    }
                }
            }
        }

        if !isCover {
            Divider()
            symmetrySection(layer)
        }

        Divider()

        QuietDisclosure("Layer Details & Grating") {
            fineTune(layer)
            Divider()
            carrier(layer)
        }
    }

    private func focusCurvedTextFieldIfRequested() {
        let token = model.focusCurvedTextToken
        guard token > 0, token != handledCurvedTextFocusToken else { return }
        handledCurvedTextFocusToken = token
        Task { @MainActor in
            await Task.yield()
            curvedTextFocused = true
            await Task.yield()
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
        }
    }

    @ViewBuilder
    private func symmetrySection(_ layer: Binding<DiscLayer>) -> some View {
        let current = layer.wrappedValue.symmetryMode
        InspectorSection(
            "Symmetry",
            isModified: current != .none,
            resetHelp: "Reset Symmetry to Off",
            onReset: { model.setSymmetryMode(layer.wrappedValue.id, .none) }
        ) {
            let grid = LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(SymmetryMode.allCases) { mode in
                    SymmetryModeButton(mode: mode, selected: mode == current) {
                        model.setSymmetryMode(layer.wrappedValue.id, mode)
                    }
                }
            }
            if #available(macOS 26.0, *) {
                GlassEffectContainer(spacing: 6) {
                    grid
                }
            } else {
                grid
            }
            if current.usesCount {
                let pills = HStack(spacing: 4) {
                    ForEach(current.countPresets, id: \.self) { n in
                        CountPresetPill(count: n, selected: layer.wrappedValue.repeatCount == n) {
                            model.setSymmetryCount(layer.wrappedValue.id, n)
                        }
                    }
                }
                if #available(macOS 26.0, *) {
                    GlassEffectContainer(spacing: 4) {
                        pills
                    }
                } else {
                    pills
                }
                let count = Binding<Int>(
                    get: { layer.wrappedValue.repeatCount },
                    set: { model.setSymmetryCount(layer.wrappedValue.id, $0) }
                )
                HoverResetRow(
                    isModified: layer.wrappedValue.repeatCount != 6,
                    help: "Reset \(current == .kaleidoscope ? "Folds" : "Copies") to Default",
                    onReset: { model.setSymmetryCount(layer.wrappedValue.id, 6) }
                ) {
                    Stepper(value: count, in: current.countRange) {
                        HStack {
                            Text(current == .kaleidoscope ? "Folds" : "Copies")
                                .font(Theme.label)
                            Spacer()
                            Text(
                                current == .kaleidoscope
                                    ? "\(layer.wrappedValue.repeatCount) folds (\(layer.wrappedValue.symmetryInstances.count))"
                                    : "×\(layer.wrappedValue.repeatCount)"
                            )
                            .font(Theme.readout)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .controlSize(.small)
                }
            }
            if current != .none {
                InstrumentSlider(
                    label: "Spacing",
                    value: layer.symmetrySpacing,
                    range: current == .radial ? 0.15...1.0 : DiscLayer.symmetrySpacingRange,
                    help: "Adjusts how close together or far apart symmetry copies sit.",
                    defaultValue: 1.0
                ) {
                    String(format: "%.0f%%", $0 * 100)
                }
            }
        }
    }

    @ViewBuilder
    private func fineTune(_ layer: Binding<DiscLayer>) -> some View {
        if let spec = textSpec(layer) {
            let autoSpan = Binding<Bool>(
                get: { spec.wrappedValue.arcSpanDeg == nil },
                set: { auto in
                    spec.wrappedValue.arcSpanDeg = auto ? nil
                        : min(340, max(20, CurvedText3D.autoArcSpanDeg(spec.wrappedValue, radiusMm: layer.wrappedValue.radiusMm)))
                }
            )
            InstrumentSlider(
                label: "Tracking",
                value: spec.trackingEm,
                range: -0.1...0.6,
                help: "Adds or removes space between letters along the arc.",
                defaultValue: 0.08
            ) {
                String(format: "%.2f em", $0)
            }
            InstrumentSlider(
                label: "Curvature",
                value: layer.curveStrength,
                range: 0...1,
                help: "Bends flat text to follow the circular disc track.",
                defaultValue: 1.0
            ) {
                String(format: "%.0f%%", $0 * 100)
            }
            InstrumentSlider(
                label: "Extrusion",
                value: spec.extrusionDepthMm,
                range: 0.2...6,
                help: "Thickness of the carved 3D letters in millimeters.",
                defaultValue: 1.6
            ) {
                String(format: "%.1f mm", $0)
            }
            if model.project.renderStyle != .stereoParallax3D {
                InstrumentSlider(
                    label: "Float Depth",
                    value: layer.zOffsetMm,
                    range: DiscLayer.zOffsetRange,
                    help: "Moves the hologram forward in front of the disc (+) or recessed behind it (−).",
                    defaultValue: 0.0
                ) {
                    String(format: "%+.1f mm", $0)
                }
            }
            HoverResetRow(
                isModified: !autoSpan.wrappedValue,
                help: "Reset to Auto Arc Span",
                onReset: { autoSpan.wrappedValue = true }
            ) {
                Toggle("Auto Arc Span", isOn: autoSpan)
                    .toggleStyle(.checkbox)
                    .font(Theme.label)
                Spacer(minLength: 0)
            }
            if !autoSpan.wrappedValue {
                let autoDeg = min(340, max(20, CurvedText3D.autoArcSpanDeg(spec.wrappedValue, radiusMm: layer.wrappedValue.radiusMm)))
                InstrumentSlider(
                    label: "Arc Span",
                    value: Binding(get: { spec.wrappedValue.arcSpanDeg ?? 120 }, set: { spec.wrappedValue.arcSpanDeg = $0 }),
                    range: 20...340,
                    help: "Angular width of the curved text around the disc.",
                    defaultValue: autoDeg
                ) {
                    String(format: "%.0f°", $0)
                }
            }
        } else {
            if model.project.renderStyle != .stereoParallax3D {
                InstrumentSlider(
                    label: "Depth Relief",
                    value: layer.depthScale,
                    range: DiscLayer.depthScaleRange,
                    help: "Controls how tall the 3D surface rises off the disc.",
                    defaultValue: 1.0
                ) {
                    String(format: "%.2f×", $0)
                }
                InstrumentSlider(
                    label: "Float Depth",
                    value: layer.zOffsetMm,
                    range: DiscLayer.zOffsetRange,
                    help: "Moves the hologram forward in front of the disc (+) or recessed behind it (−).",
                    defaultValue: 0.0
                ) {
                    String(format: "%+.1f mm", $0)
                }
            }
            if layer.wrappedValue.kind == .model3D {
                InstrumentSlider(
                    label: "3D Yaw",
                    value: layer.yaw3DDeg,
                    range: -180...180,
                    help: "Rotates the 3D model left or right around its vertical axis.",
                    defaultValue: 0.0
                ) {
                    String(format: "%.0f°", $0)
                }
                InstrumentSlider(
                    label: "3D Pitch",
                    value: layer.pitch3DDeg,
                    range: -90...90,
                    help: "Tilts the 3D model forward or backward.",
                    defaultValue: 0.0
                ) {
                    String(format: "%.0f°", $0)
                }
                InstrumentSlider(
                    label: "3D Roll",
                    value: layer.roll3DDeg,
                    range: -180...180,
                    help: "Rotates the 3D model clockwise or counterclockwise.",
                    defaultValue: 0.0
                ) {
                    String(format: "%.0f°", $0)
                }

                Button {
                    model.openMeshPrep(for: layer.wrappedValue.id)
                } label: {
                    Label("Trim & Straighten…", systemImage: "crop.rotate")
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 3)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
            if layer.wrappedValue.fillMode == .ring {
                HoverResetRow(
                    isModified: layer.wrappedValue.curveAroundDisc,
                    help: "Reset Curve Around Disc to Default",
                    onReset: { layer.curveAroundDisc.wrappedValue = false }
                ) {
                    Toggle("Curve Around Disc", isOn: layer.curveAroundDisc)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(Theme.label)
                    HelpInfoIcon("Wraps a ring layer along the circular track instead of keeping it flat.")
                    Spacer(minLength: 0)
                }
                if layer.wrappedValue.curveAroundDisc {
                    InstrumentSlider(
                        label: "Curvature",
                        value: layer.curveStrength,
                        range: 0...1,
                        help: "How strongly the layer bends along the circular disc track.",
                        defaultValue: 1.0
                    ) {
                        String(format: "%.0f%%", $0 * 100)
                    }
                }
            }
            if let relief = relief(layer) {
                InstrumentSlider(
                    label: "Relief Threshold",
                    value: relief.threshold,
                    range: 0.05...0.95,
                    help: "Brightness cutoff separating foreground artwork from the background.",
                    defaultValue: 0.5
                ) {
                    String(format: "%.2f", $0)
                }
                InstrumentSlider(
                    label: "Relief Height",
                    value: relief.reliefHeight,
                    range: 0.02...0.8,
                    help: "Maximum embossed height of the 2D artwork relief.",
                    defaultValue: 0.22
                ) {
                    String(format: "%.2f", $0)
                }
                HoverResetRow(
                    isModified: relief.wrappedValue.invert,
                    help: "Reset Invert Polarity to Default",
                    onReset: { relief.invert.wrappedValue = false }
                ) {
                    Toggle("Invert Polarity", isOn: relief.invert)
                        .toggleStyle(.checkbox)
                        .font(Theme.label)
                    HelpInfoIcon("Swaps dark and bright areas so dark shapes rise instead of bright ones.")
                    Spacer(minLength: 0)
                }
            }
        }
    }

    @ViewBuilder
    private func carrier(_ layer: Binding<DiscLayer>) -> some View {
        if model.project.renderStyle == .stereoParallax3D {
            VStack(alignment: .leading, spacing: 6) {
                if let preset = model.project.stereoViewPreset {
                    Readout(label: "Carriers", value: preset.carrierSummary)
                    Readout(label: "Dark Field", value: "\(preset.darkFieldSummary) (auto)")
                } else {
                    Readout(label: "Carriers", value: "Legacy 5-View FISTA")
                    Readout(label: "Dark Field", value: "TIR dark filler")
                }
                Text("Per-layer grating periods are tuned automatically in 3D Stereo mode.")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            let cell = solveGratingCell(targetPeriodUm: layer.wrappedValue.carrierPeriodUm, brilliance: 1)
            let lobes = lobeGeometry(lightElevationDeg: model.project.lightElevationDeg, periodUm: cell.carrier.periodUm)
            VStack(alignment: .leading, spacing: 6) {
                InstrumentSlider(
                    label: "Carrier Period",
                    value: layer.carrierPeriodUm,
                    range: 0.5...1.4,
                    help: "Micro-grating spacing (µm) that sets rainbow angle and color spread.",
                    defaultValue: 1.19
                ) {
                    String(format: "%.3f µm", $0)
                }
                Readout(label: "Q Carrier", value: "\(cell.carrier.label) · \(String(format: "%.4f µm", cell.carrier.periodUm))")
                Readout(label: "Dark Filler", value: cell.filler.label)
                Readout(label: "+1 Order", value: lobes.plusOneDeg.map { String(format: "%.1f°", $0) } ?? "TIR trapped")
                Readout(label: "±1 Separation", value: lobes.twinSeparationDeg.map { String(format: "%.1f°", $0) } ?? "—")
            }
        }
    }

    // MARK: Disc Settings (Nothing Selected)

    private var discSettingsView: some View {
        let style = model.project.renderStyle
        return VStack(alignment: .leading, spacing: 20) {
            InspectorSection("Disc") {
                TextField("Disc title", text: $model.project.title)
                    .textFieldStyle(.roundedBorder)

                HStack(spacing: 12) {
                    Label("\(model.project.layers.count) layer\(model.project.layers.count == 1 ? "" : "s")",
                          systemImage: "square.3.layers.3d")
                    if model.project.mediaBytes > 0 {
                        Label(formatBytes(model.project.mediaBytes), systemImage: "folder")
                    }
                }
                .font(Theme.caption)
                .foregroundStyle(.secondary)
            }

            Divider()

            InspectorSection(
                "Disc Style",
                isModified: model.project.renderStyle != .sculpted3D,
                resetHelp: "Reset Disc Style to Default",
                onReset: { model.setRenderStyle(.sculpted3D) }
            ) {
                SegmentedRow(
                    title: "Disc Style",
                    selection: Binding(
                        get: { model.project.renderStyle },
                        set: { model.setRenderStyle($0) }
                    ),
                    options: HologramRenderStyle.creativeOrder.map { ($0, $0.creativeLabel) }
                )

                Text(style.creativeDescription)
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if style == .stereoParallax3D {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "eyeglasses")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                            .padding(.top, 1)
                        Text(model.project.viewingInstruction)
                            .font(Theme.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .studioGroupSurface(cornerRadius: 8)
                }
            }

            Divider()

            InspectorSection("Multi-Disc Wall", help: "Tile one hologram across an N×M grid of 120 mm discs (up to 12×12 = 144 discs) for gallery framing.") {
                Toggle("Tile Across Multiple Discs", isOn: Binding(
                    get: { model.project.tileGrid?.enabled == true },
                    set: { on in
                        model.updateTileGrid { g in
                            g.enabled = on
                            if on && g.cols == 1 && g.rows == 1 { g.cols = 3; g.rows = 3 }
                        }
                        if on { model.wallViewMode = .wall }
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)

                if let tg = model.project.tileGrid?.normalized, tg.enabled {
                    let wm = TileWall.metrics(for: tg)
                    let tiles = model.wallTiles
                    let activeCount = tiles.filter(\.hasContent).count
                    let burnedCount = tiles.filter { $0.status == .burned }.count

                    HStack(spacing: 4) {
                        ForEach([2, 3, 4, 6, 8, 12], id: \.self) { n in
                            Button("\(n)×\(n)") {
                                model.updateTileGrid { g in
                                    g.cols = n
                                    g.rows = n
                                    g.activeCol = min(n - 1, g.activeCol)
                                    g.activeRow = min(n - 1, g.activeRow)
                                }
                            }
                            .buttonStyle(.bordered)
                            .tint(tg.cols == n && tg.rows == n ? Theme.accent : .secondary)
                            .controlSize(.small)
                        }
                    }

                    InstrumentSlider(
                        label: "Columns",
                        value: Binding(
                            get: { Double(tg.cols) },
                            set: { v in model.updateTileGrid { $0.cols = Int(v.rounded()) } }
                        ),
                        range: 1...12,
                        step: 1,
                        defaultValue: 3
                    ) { "\(Int($0.rounded()))" }

                    InstrumentSlider(
                        label: "Rows",
                        value: Binding(
                            get: { Double(tg.rows) },
                            set: { v in model.updateTileGrid { $0.rows = Int(v.rounded()) } }
                        ),
                        range: 1...12,
                        step: 1,
                        defaultValue: 3
                    ) { "\(Int($0.rounded()))" }

                    InstrumentSlider(
                        label: "Disc Gap",
                        value: Binding(
                            get: { tg.gapMm },
                            set: { v in model.updateTileGrid { $0.gapMm = v } }
                        ),
                        range: 0...24,
                        step: 1,
                        defaultValue: 6
                    ) { String(format: "%.0f mm", $0) }

                    Picker("Tile Labels", selection: Binding(
                        get: { tg.registrationMarks },
                        set: { val in model.updateTileGrid { $0.registrationMarks = val } }
                    )) {
                        ForEach(TileRegistrationPlacement.allCases) { p in
                            Text(p.label).tag(p)
                        }
                    }
                    .controlSize(.small)

                    Toggle("Spotlight Convergence", isOn: Binding(
                        get: { tg.spotlightConvergence },
                        set: { val in model.updateTileGrid { $0.spotlightConvergence = val } }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    if tg.spotlightConvergence {
                        InstrumentSlider(
                            label: "Spotlight Distance",
                            value: Binding(
                                get: { tg.spotlightDistanceMm },
                                set: { v in model.updateTileGrid { $0.spotlightDistanceMm = v } }
                            ),
                            range: 600...4000,
                            step: 100,
                            defaultValue: 1800
                        ) { String(format: "%.1f m", $0 / 1000.0) }
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(String(format: "%.1f × %.1f cm (%.1f × %.1f in)",
                                    wm.wallWidthMm / 10, wm.wallHeightMm / 10,
                                    wm.wallWidthMm / 25.4, wm.wallHeightMm / 25.4))
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("\(activeCount) active / \(wm.totalTiles) discs (\(burnedCount) burned) · Tile \(TileWall.label(col: tg.activeCol, row: tg.activeRow))")
                            .font(Theme.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .studioGroupSurface(cornerRadius: 8)

                    HStack(spacing: 6) {
                        Button(model.wallViewMode == .wall
                               ? "Inspect Tile \(TileWall.label(col: tg.activeCol, row: tg.activeRow))"
                               : "Show Full Wall") {
                            model.wallViewMode = model.wallViewMode == .wall ? .tile : .wall
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("Assembly Map") {
                            model.exportTileWallAssemblyMap()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }

            Divider()

            InspectorSection("Reference Photo", help: "Overlays a translucent tracing guide on the disc. Never burned onto the hologram.") {
                if let guideImage = model.referenceGuideImage {
                    HStack(spacing: 8) {
                        Image(nsImage: guideImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 30, height: 30)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Theme.lineStrong, lineWidth: 0.75)
                            )

                        VStack(alignment: .leading, spacing: 1) {
                            Text(model.referenceGuideName ?? "Reference Photo")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("Guide only · not burned")
                                .font(Theme.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 4)

                        InspectorIconButton(
                            symbol: model.showReferenceGuide ? "eye" : "eye.slash",
                            help: model.showReferenceGuide ? "Hide Reference Photo" : "Show Reference Photo"
                        ) {
                            HapticManager.shared.detent()
                            model.showReferenceGuide.toggle()
                        }

                        InspectorIconButton(symbol: "xmark", help: "Remove Reference Photo") {
                            model.clearReferenceGuidePhoto()
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .studioGroupSurface(cornerRadius: 8)

                    InstrumentSlider(
                        label: "Opacity",
                        value: $model.referenceGuideOpacity,
                        range: 0.05...1.0,
                        defaultValue: 0.42,
                        format: { "\(Int(($0 * 100).rounded()))%" }
                    )

                    InstrumentSlider(
                        label: "Rotation",
                        value: $model.referenceGuideRotationDeg,
                        range: -180...180,
                        defaultValue: 0,
                        format: { String(format: "%.0f°", $0) }
                    )

                    Button {
                        model.chooseReferenceGuidePhoto()
                    } label: {
                        Label("Replace Photo…", systemImage: "photo")
                            .frame(maxWidth: .infinity)
                            .frame(height: 28)
                    }
                    .controlSize(.large)
                } else {
                    Button {
                        model.chooseReferenceGuidePhoto()
                    } label: {
                        Label("Import Reference Photo…", systemImage: "photo.badge.plus")
                            .frame(maxWidth: .infinity)
                            .frame(height: 28)
                    }
                    .controlSize(.large)
                }
            }

            Divider()

            opticalPhysicsDisclosure
        }
    }

    /// All optical metrology, carrier preset, projection math, shear calibration,
    /// lighting angles, and radial disc map tucked cleanly into one collapsible disclosure.
    private var opticalPhysicsDisclosure: some View {
        let style = model.project.renderStyle
        let activePreset = model.project.stereoViewPreset
        let projectionChoice = StereoProjectionChoice(mode: model.project.stereoProjectionMode)
        let sectorCount: Int = {
            if case .sectorUpright(let n) = model.project.stereoProjectionMode { return max(1, n) }
            return 6
        }()
        let viewsBinding = Binding<Double>(
            get: { Double(model.project.views) },
            set: { model.project.views = Int($0.rounded()) }
        )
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
        let shearBinding = Binding<Double>(
            get: { model.project.spiralShearTrimDeg },
            set: { model.setSpiralShearTrimDeg($0) }
        )
        let map = model.project.radialMap()
        let showViews = style != .stereoParallax3D && model.project.animation.mode != .tiltFlipbook

        return QuietDisclosure("Optical Physics & Calibration") {
            if style == .stereoParallax3D {
                FieldGroup(
                    "Stereo Carrier Preset",
                    help: "Chooses how many viewing angles and grating carriers encode the 3D depth.",
                    isModified: activePreset != .continuousFullBand8,
                    onReset: { model.setStereoViewPreset(.continuousFullBand8) }
                ) {
                    SegmentedRow<StereoViewPreset?>(
                        title: "Stereo Carrier Preset",
                        selection: Binding(
                            get: { activePreset },
                            set: { if let preset = $0 { model.setStereoViewPreset(preset) } }
                        ),
                        options: StereoViewPreset.allCases.map { preset in
                            let short: String = switch preset {
                            case .continuousFullBand8: "Smooth 8"
                            case .ultraBrightPair: "2-View"
                            case .balancedStereo4: "4-View"
                            case .narrowband8: "532 nm"
                            }
                            return (preset, short)
                        }
                    )
                }

                FieldGroup(
                    "Stereo Projection",
                    help: "Sets how 3D parallax aligns across the disc as you tilt or rotate it.",
                    isModified: projectionChoice != .uprightTopArc,
                    onReset: { model.setStereoProjectionMode(.uprightTopArc) }
                ) {
                    SegmentedRow(
                        title: "Stereo Projection",
                        selection: Binding(
                            get: { projectionChoice },
                            set: { model.setStereoProjectionMode($0.mode(sectorCount: sectorCount)) }
                        ),
                        options: StereoProjectionChoice.allCases.map {
                            ($0, $0.label(sectorCount: sectorCount))
                        }
                    )
                }

                if let preset = activePreset {
                    Readout(label: "Carriers", value: "\(preset.carrierSummary) · \(preset.darkFieldSummary)")
                } else {
                    Readout(label: "Carriers", value: "Legacy 5-View 1-7PP")
                }
                Divider()
            }

            if showViews {
                InstrumentSlider(
                    label: "Parallax Views",
                    value: viewsBinding,
                    range: 8...36,
                    step: 1,
                    help: "Number of perspective angles baked into the hologram across the disc.",
                    defaultValue: 16
                ) {
                    "\(Int($0))"
                }
            }

            InstrumentSlider(
                label: "Light Elevation",
                value: elevation,
                range: 5...85,
                help: "Vertical angle of the viewing lamp above the disc surface.",
                defaultValue: 35
            ) {
                String(format: "%.0f°", $0)
            }
            InstrumentSlider(
                label: "Light Azimuth",
                value: azimuth,
                range: 0...360,
                help: "Compass direction of the viewing lamp around the disc.",
                defaultValue: 225
            ) {
                String(format: "%.0f°", $0)
            }

            HoverResetRow(
                isModified: model.render.twinOrders || model.render.dvdGlare,
                help: "Reset Optical Toggles to Default",
                onReset: {
                    model.render.twinOrders = false
                    model.render.dvdGlare = false
                }
            ) {
                HStack(spacing: 10) {
                    HStack(spacing: 3) {
                        Toggle("Twin ±1 Orders", isOn: $model.render.twinOrders).toggleStyle(.checkbox)
                        HelpInfoIcon("Simulates both +1 and −1 diffraction reflections seen under a bright lamp.")
                    }
                    .helpHoverContainer()
                    HStack(spacing: 3) {
                        Toggle("DVD Glare", isOn: $model.render.dvdGlare).toggleStyle(.checkbox)
                        HelpInfoIcon("Simulates subtle surface reflection off the polycarbonate disc layer.")
                    }
                    .helpHoverContainer()
                }
                .font(Theme.label)
                Spacer(minLength: 0)
            }

            Divider()

            FieldGroup(
                "Media Stock & Spiral Shear",
                help: "Compensates for track pitch and spiral twist on your BD-R brand.",
                isModified: model.project.mediaPreset != .verbatimHTL,
                onReset: { model.setMediaPreset(.verbatimHTL) }
            ) {
                MediaStockPicker(selection: Binding(
                    get: { model.project.mediaPreset },
                    set: { model.setMediaPreset($0) }
                ))

                InstrumentSlider(
                    label: "Spiral Shear Trim",
                    value: shearBinding,
                    range: -45...45,
                    step: 1,
                    help: "Fine rotational trim to straighten vertical hologram lines on burned discs.",
                    defaultValue: 0
                ) {
                    let v = Int($0.rounded())
                    return v > 0 ? "+\(v)°" : "\(v)°"
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 5) {
                Readout(label: "TIR Dark-Field", value: String(format: "%.1f%%", model.field.darkFieldRatio * 100))
                Readout(label: "Active Radii", value: String(format: "%.0f–%.0f mm", model.field.rMinMm, model.field.rMaxMm))
                Readout(label: "Clusters", value: "\(map.totalClusters) · \(formatBytes(Int64(map.totalClusters) * 65536))")
                Readout(
                    label: "Hologram Band",
                    value: String(format: "%.1f–%.1f mm", map.hologramRadiusMm.lowerBound, map.hologramRadiusMm.upperBound)
                )
                Readout(label: "PSN / LBA 0", value: String(format: "0x%08X", BD.firstLayer0PSN))
                Readout(label: "Track Pitch", value: String(format: "%.3f µm", BD.trackPitchUm))
            }

            RadialDiscMapView(map: map, compact: true)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .studioGroupSurface(cornerRadius: 8)
        }
    }

    // MARK: Helpers

    private func icon(_ layer: DiscLayer) -> String {
        switch layer.kind {
        case .model3D: "cube"
        case .design2D: model.project.animation.flipbook?.layerID == layer.id ? "film" : "photo"
        case .curvedText3D: "textformat"
        }
    }

    private func textSpec(_ layer: Binding<DiscLayer>) -> Binding<CurvedTextSpec>? {
        guard layer.wrappedValue.textSpec != nil else { return nil }
        return Binding(
            get: { layer.wrappedValue.textSpec ?? CurvedTextSpec(text: "") },
            set: { spec in
                var updated = layer.wrappedValue
                updated.content = .curvedText3D(spec)
                updated.name = spec.text.isEmpty ? "Curved Text" : spec.text
                layer.wrappedValue = updated
            }
        )
    }

    private func relief(_ layer: Binding<DiscLayer>) -> Binding<ReliefSettings>? {
        guard case .design2D(let bitmap, _) = layer.wrappedValue.content else { return nil }
        return Binding(
            get: {
                if case .design2D(_, let s) = layer.wrappedValue.content { return s }
                return ReliefSettings()
            },
            set: { layer.wrappedValue.content = .design2D(bitmap, $0) }
        )
    }
}

// MARK: - Animate Inspector

struct AnimateInspector: View {
    @Bindable var model: StudioModel

    var body: some View {
        let anim = $model.discAnimation
        InspectorSection(
            "Motion",
            isModified: model.project.animation.mode != .static3D,
            resetHelp: "Turn Motion Off",
            onReset: {
                model.checkpoint()
                model.project.animation.mode = .static3D
            }
        ) {
            SegmentedRow(
                title: "Motion Mode",
                selection: anim.mode,
                options: DiscAnimationMode.allCases.map { ($0, $0.label) },
                equalWidth: true
            )
            Text(modeCaption)
                .font(Theme.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if model.project.renderStyle == .stereoParallax3D && model.project.animation.mode != .static3D {
                NativeBanner(
                    text: "Motion overrides straight-on 3D Stereo. Switch back to Off for binocular depth.",
                    symbol: "info.circle.fill",
                    tone: .warn
                )
            }
        }

        if model.project.animation.mode != .static3D {
            Divider()
            InspectorSection(
                "Style",
                isModified: model.project.animation.preset != .spin,
                resetHelp: "Reset Motion Style to Default",
                onReset: {
                    model.checkpoint()
                    model.project.animation.preset = .spin
                }
            ) {
                if let book = model.project.animation.flipbook {
                    HStack {
                        StatusPill(text: "\(book.name) · \(book.frames.count) frames", symbol: "film", tone: .accent)
                        Spacer()
                        Button("Clear") { model.clearFlipbook() }
                            .controlSize(.small)
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 6)], alignment: .leading, spacing: 6) {
                        ForEach(MotionPreset.allCases) { preset in
                            ChipButton(
                                title: preset.label,
                                symbol: preset.symbol,
                                selected: model.project.animation.preset == preset
                            ) {
                                model.checkpoint()
                                model.project.animation.preset = preset
                            }
                        }
                    }
                    HoverResetRow(
                        isModified: model.project.animation.frameCount != 4,
                        help: "Reset Frames to Default",
                        onReset: {
                            model.checkpoint()
                            model.project.animation.frameCount = 4
                        }
                    ) {
                        Stepper(value: anim.frameCount, in: DiscAnimation.frameRange) {
                            HStack {
                                Text("Frames").font(Theme.label)
                                Spacer()
                                Text("\(model.project.animation.frameCount)")
                                    .font(Theme.readout)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .controlSize(.small)
                    }
                }

                Button { model.chooseFlipbook() } label: {
                    Label("Import GIF or Frame Sequence…", systemImage: "film.stack")
                }
                .controlSize(.small)
            }
        }

        if model.project.animation.mode == .tiltFlipbook {
            Divider()
            InspectorSection("Frame Clarity") { clarity }
        }

        Divider()
        QuietDisclosure("Optical Solver Details") { technical }
    }

    private var modeCaption: String {
        switch model.project.animation.mode {
        case .static3D: "No animation — renders as a static 3D hologram with normal depth parallax."
        case .tiltFlipbook: "Frames play left to right as you tilt the disc between −25° and +25° under one light."
        case .turntable: "Keyframes are laid around the clock face and replay as the disc spins."
        }
    }

    @ViewBuilder private var clarity: some View {
        let light = model.project.animation.illuminant
        if let report = model.separation {
            HStack(alignment: .firstTextBaseline) {
                Text("\(report.percent)%")
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(report.isClean ? Theme.ok : Theme.warn)
                Text("separation")
                    .font(Theme.label)
                    .foregroundStyle(.secondary)
                Spacer()
                StatusPill(text: report.badge, tone: report.isClean ? .ok : .warn)
            }
        } else {
            ProgressView().controlSize(.small)
        }
        let clean = model.cleanFrames[light] ?? light.cleanFrames.upperBound
        Text("\(light.label): clean up to \(clean) frames. " + advice(light))
            .font(Theme.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        if model.project.animation.resolvedFrameCount > clean {
            Button("Use \(clean) Frames") {
                model.checkpoint()
                model.project.animation.frameCount = clean
            }
            .controlSize(.small)
            .disabled(model.project.animation.flipbook != nil)
        }
    }

    private func advice(_ light: Illuminant) -> String {
        switch light {
        case .whiteFlashlight: "Broadband light illuminates each grating over a wide angle, so frames blend past ~6."
        case .phoneLED: "Phone LED phosphor peaks sharpen frame transitions slightly over plain white light."
        case .narrowband532: "A narrowband green source isolates each grating sharply, keeping 12–16 frames crisp."
        }
    }

    @ViewBuilder private var technical: some View {
        let book = GratingCodebook.bdr
        Readout(label: "Codebook", value: "1-7PP 4T–16T · \(book.entries.count) gratings")
        Readout(label: "Periods", value: String(format: "%.3f–%.3f µm", book.periodRangeUm.lowerBound, book.periodRangeUm.upperBound))
        Readout(label: "Tilt Poses", value: "\(TiltResponseModel.poseCount) · −25°…+25°")
        Readout(label: "Lamp Offset", value: String(format: "%.0f°", TiltResponseModel.lampOffsetDeg))
        Readout(label: "Solver", value: "FISTA · w ≥ 0, Σw ≤ 1")
        Readout(label: "Band-Limit", value: "Zwicker Gaussian")
        if let anim = model.field.animation {
            Readout(label: "Patterns Solved", value: "\(anim.patternWeights.count - 1)")
            Readout(label: "Brightness", value: String(format: "%.0f%%", anim.separation.brightness * 100))
        }
    }
}

// MARK: - Mixtape Inspector

struct MixtapeInspector: View {
    @Bindable var model: StudioModel
    @Environment(\.openSettings) private var openSettings
    @State private var showPresetsPopover = false

    var body: some View {
        let account = model.account
        let studio = model.mixtape

        InspectorSection("Disc Files") {
            HStack {
                Label(
                    "\(model.project.mediaFiles.count) file\(model.project.mediaFiles.count == 1 ? "" : "s") · \(formatBytes(model.project.mediaBytes))",
                    systemImage: "folder"
                )
                .font(Theme.caption)
                .foregroundStyle(.secondary)
                Spacer()
                Button("Add Files…") { model.chooseMedia(for: nil) }
                    .controlSize(.small)
            }

            if model.project.mediaFiles.isEmpty {
                Text("Drop audio, video, artwork, or 3D files anywhere on the canvas to burn a playable hybrid disc.")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 4) {
                    ForEach(model.project.mediaFiles) { file in
                        HStack(spacing: 8) {
                            Image(systemName: "doc")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.media)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(file.discPath)
                                    .font(Theme.label)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(formatBytes(file.sizeBytes))
                                    .font(Theme.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            InspectorIconButton(symbol: "xmark", help: "Remove \(file.discPath)") {
                                model.removeMedia(file.id)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .studioGroupSurface(cornerRadius: 8)
                    }
                }
            }
        }

        Divider()

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Mixtape Curator")
                    .font(Theme.sectionHeader)
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                Button {
                    showPresetsPopover.toggle()
                } label: {
                    Label("Presets", systemImage: "sparkles")
                        .font(.system(size: 11, weight: .medium))
                }
                .controlSize(.small)
                .popover(isPresented: $showPresetsPopover, arrowEdge: .leading) {
                    MixtapePresetsPopover(currentPrompt: studio.prompt) { selected in
                        studio.prompt = selected
                        HapticManager.shared.detent()
                        showPresetsPopover = false
                    }
                }
            }

            let canCurate = account.connected || !model.subscriptions.connectedProviders.isEmpty
            if !canCurate {
                Text("Connect an agent to generate a themed disc — title, rim text, liner notes, and crate ideas.")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Button { model.showOnboardingSheet = true } label: {
                        Label("Connect Agents…", systemImage: "sparkles")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .controlSize(.small)

                    Button("Settings") { openSettings() }
                        .controlSize(.small)
                }
                if let error = account.error {
                    Text(error).font(Theme.caption).foregroundStyle(Theme.warn)
                }
            }

            TextEditor(text: Bindable(studio).prompt)
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 76)
                .studioGroupSurface(cornerRadius: 8)
                .accessibilityLabel("Mixtape prompt")

            Button { studio.curate(account: account, subscriptions: model.subscriptions) } label: {
                HStack(spacing: 6) {
                    if studio.busy { ProgressView().controlSize(.small) }
                    Text(studio.busy ? "Curating… \(studio.streamedCharacters) chars" : "Curate Mixtape")
                }
                .frame(maxWidth: .infinity)
                .frame(height: 28)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .controlSize(.large)
            .disabled(!canCurate || studio.busy || studio.prompt.trimmingCharacters(in: .whitespaces).isEmpty)

            if let error = studio.error {
                Text(error).font(Theme.caption).foregroundStyle(Theme.warn)
            }
        }

        if let bp = studio.blueprint {
            BlueprintCards(model: model, blueprint: bp)
        }

        Divider()

        InspectorSection(
            "Band Position",
            help: "Places playable data files on the inner or outer ring, leaving the rest for holograms.",
            isModified: model.project.mediaPosition != .inner,
            resetHelp: "Reset Band Position to Default",
            onReset: { model.setMediaPosition(.inner) }
        ) {
            SegmentedRow(
                title: "Band Position",
                selection: Binding(
                    get: { model.project.mediaPosition },
                    set: { model.setMediaPosition($0) }
                ),
                options: MediaPosition.allCases.map { ($0, $0.label) }
            )
        }
    }
}

private struct MixtapePresetsPopover: View {
    let currentPrompt: String
    let onSelect: (String) -> Void
    @State private var hoveredTheme: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Mixtape Presets")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 6)
                .padding(.top, 2)

            VStack(spacing: 3) {
                ForEach(MixtapeCurator.starterThemes, id: \.self) { theme in
                    let parts = theme.split(separator: "—", maxSplits: 1).map {
                        $0.trimmingCharacters(in: .whitespaces)
                    }
                    let title = parts.first ?? theme
                    let detail = parts.count > 1 ? parts[1] : ""
                    let isSelected = currentPrompt.trimmingCharacters(in: .whitespacesAndNewlines) == theme
                    let isHovered = hoveredTheme == theme

                    Button {
                        onSelect(theme)
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.primary)
                                if !detail.isEmpty {
                                    Text(detail)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer(minLength: 4)
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Theme.accent)
                                    .padding(.top, 2)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            isSelected
                                ? Theme.accent.opacity(0.14)
                                : (isHovered ? Theme.surfaceSubtle : Color.clear),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hoveredTheme = $0 ? theme : (hoveredTheme == theme ? nil : hoveredTheme) }
                }
            }
        }
        .padding(10)
        .frame(width: 286)
    }
}

struct BlueprintCards: View {
    @Bindable var model: StudioModel
    let blueprint: MixtapeBlueprint

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                Text(blueprint.volumeName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                if !blueprint.subtitle.isEmpty {
                    Text(blueprint.subtitle).font(Theme.caption).foregroundStyle(.secondary)
                }
                Divider()
                Label(blueprint.topArcText, systemImage: "arrow.up.circle").font(Theme.label)
                Label(blueprint.bottomArcText, systemImage: "arrow.down.circle").font(Theme.label)
                Label(
                    "\(blueprint.recommendedAnimation.motion.label) · \(blueprint.recommendedAnimation.frames) frames",
                    systemImage: blueprint.recommendedAnimation.motion.symbol
                )
                .font(Theme.label)
                Button { model.applyBlueprint(blueprint) } label: {
                    Text("Apply to Disc").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .controlSize(.small)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .studioGroupSurface(cornerRadius: 10)

            VStack(alignment: .leading, spacing: 8) {
                Text("Centerpiece")
                    .font(Theme.subsectionHeader)
                    .foregroundStyle(.secondary)
                Text(blueprint.hero3DPrompt)
                    .font(Theme.label)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button { model.generateCenterpiece(prompt: blueprint.hero3DPrompt) } label: {
                        Label("Generate with Meshy", systemImage: "sparkles")
                    }
                    .controlSize(.small)
                    .disabled(blueprint.hero3DPrompt.isEmpty || model.meshy.isWorking)
                    Spacer()
                    Button { model.addShape(blueprint.centerShape) } label: {
                        Label(blueprint.centerShape.label, systemImage: blueprint.centerShape.symbol)
                    }
                    .controlSize(.small)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .studioGroupSurface(cornerRadius: 10)

            if !blueprint.tracklistText.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Tracklist")
                        .font(Theme.subsectionHeader)
                        .foregroundStyle(.secondary)
                    Text(blueprint.tracklistText)
                        .font(Theme.monoSmall)
                        .foregroundStyle(.secondary)
                        .lineLimit(8)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .studioGroupSurface(cornerRadius: 10)
            }

            ForEach(blueprint.mediaCrates) { crate in
                if !crate.items.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(
                            "/\(crate.crate?.folder ?? crate.folder.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/",
                            systemImage: crate.crate?.symbol ?? "folder"
                        )
                        .font(Theme.subsectionHeader)
                        .foregroundStyle(Theme.media)
                        ForEach(crate.items.prefix(4)) { item in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title).font(Theme.label)
                                if !item.detail.isEmpty {
                                    Text(item.detail).font(Theme.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .studioGroupSurface(cornerRadius: 10)
                }
            }
        }
    }
}

// MARK: - Compact Native Inspector Controls

private struct SelectedLayerCompactRow: View {
    let name: String
    let symbol: String
    let isVisible: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(isVisible ? Theme.accent : Theme.textFaint)
                    .frame(width: 16)
                Text(name)
                    .font(Theme.label)
                    .foregroundStyle(isVisible ? .primary : Theme.textFaint)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if !isVisible {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textFaint)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                hovered ? Theme.surfaceHover : Theme.surfaceSubtle,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Theme.hairlineSubtle, lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel("Select only \(name)")
    }
}

private struct InspectorIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .frame(width: 24, height: 24)
                .background(hovered ? Theme.surfaceHover : .clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .foregroundStyle(hovered ? .primary : .secondary)
        .onHover { hovered = $0 }
        .accessibilityLabel(help)
    }
}

private enum StereoProjectionChoice: String, CaseIterable, Hashable {
    case uprightTopArc, sectorUpright, tangential

    init(mode: StereoProjectionMode) {
        switch mode {
        case .uprightTopArc: self = .uprightTopArc
        case .sectorUpright: self = .sectorUpright
        case .tangential: self = .tangential
        }
    }

    func mode(sectorCount: Int) -> StereoProjectionMode {
        switch self {
        case .uprightTopArc: .uprightTopArc
        case .sectorUpright: .sectorUpright(sectorCount: max(1, sectorCount))
        case .tangential: .tangential
        }
    }

    func label(sectorCount: Int) -> String {
        switch self {
        case .uprightTopArc: "Top Arc"
        case .sectorUpright: "\(max(1, sectorCount))-Sector"
        case .tangential: "360° Radial"
        }
    }
}

private struct InspectorActionButton: View {
    let title: String
    let symbol: String
    var disabled = false
    let help: String
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .medium))
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(disabled ? Color.secondary.opacity(0.5) : .primary)
            .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30)
            .padding(.horizontal, 6)
            .modifier(SymmetryLiquidGlassModifier(
                selected: false,
                isActiveAccent: false,
                hovered: hovered && !disabled,
                reduceTransparency: reduceTransparency,
                shape: shape
            ))
            .contentShape(shape)
        }
        .buttonStyle(TactilePressButtonStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
        .onHover { hovered = $0 }
        .accessibilityLabel(help)
    }
}

private struct SymmetryModeButton: View {
    let mode: SymmetryMode
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var isActiveAccent: Bool { selected && mode != .none }
    private let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: mode.symbol)
                    .font(.system(size: 13, weight: .medium))
                Text(mode.shortLabel)
                    .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
            }
            .foregroundStyle(
                isActiveAccent ? Color.white
                : (selected ? .primary : (hovered ? .primary : .secondary))
            )
            .frame(maxWidth: .infinity, minHeight: 42)
            .padding(.vertical, 4)
            .modifier(SymmetryLiquidGlassModifier(
                selected: selected,
                isActiveAccent: isActiveAccent,
                hovered: hovered,
                reduceTransparency: reduceTransparency,
                shape: shape
            ))
            .contentShape(shape)
        }
        .buttonStyle(TactilePressButtonStyle())
        .onHover { hovered = $0 }
        .accessibilityLabel(mode.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SymmetryLiquidGlassModifier<S: InsettableShape>: ViewModifier {
    let selected: Bool
    let isActiveAccent: Bool
    let hovered: Bool
    let reduceTransparency: Bool
    let shape: S

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(
                    isActiveAccent ? Theme.accent
                    : (selected ? Theme.surfaceHover : (hovered ? Theme.surfaceHover : Theme.surfaceElevated)),
                    in: shape
                )
                .overlay(
                    shape.strokeBorder(
                        isActiveAccent ? Color.white.opacity(0.28)
                        : (selected ? Theme.lineHover : Theme.hairline),
                        lineWidth: 0.75
                    )
                )
        } else if #available(macOS 26.0, *) {
            let tint: Color = isActiveAccent
                ? Theme.accent.opacity(0.62)
                : (selected ? Theme.surfaceHover : (hovered ? Theme.surfaceSubtle : Color.clear))
            content
                .background(isActiveAccent ? Theme.accent.opacity(0.55) : Color.clear, in: shape)
                .glassEffect(
                    tint == .clear ? .regular.interactive() : .regular.tint(tint).interactive(),
                    in: shape
                )
                .overlay(
                    shape.strokeBorder(
                        isActiveAccent ? Color.white.opacity(0.32)
                        : (selected ? Theme.lineStrong : Theme.hairline),
                        lineWidth: 0.75
                    )
                )
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background(
                    isActiveAccent ? Theme.accent.opacity(0.75)
                    : (selected ? Theme.surfaceHover : (hovered ? Theme.surfaceSubtle : Color.clear)),
                    in: shape
                )
                .overlay(
                    shape.strokeBorder(
                        isActiveAccent ? Color.white.opacity(0.30)
                        : (selected ? Theme.lineStrong : Theme.hairline),
                        lineWidth: 0.75
                    )
                )
        }
    }
}

private struct CountPresetPill: View {
    let count: Int
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Button(action: action) {
            Text("\(count)")
                .font(.system(size: 11, weight: selected ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(selected ? Color.white : (hovered ? .primary : .secondary))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .modifier(SymmetryLiquidGlassModifier(
                    selected: selected,
                    isActiveAccent: selected,
                    hovered: hovered,
                    reduceTransparency: reduceTransparency,
                    shape: Capsule()
                ))
                .contentShape(Capsule())
        }
        .buttonStyle(TactilePressButtonStyle())
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Interactive circular 2D pan pad for Full Disc (`.cover`) placement: drag to pan
/// the artwork across the disc in X/Y mm, double-click or click the hover reset icon to recenter.
private struct CoverPanPad: View {
    let offsetX: Double
    let offsetY: Double
    let range: ClosedRange<Double>
    let snapEnabled: Bool
    let onPanStart: () -> Void
    let onPan: (Double, Double) -> Void
    let onPanEnd: () -> Void
    let onReset: () -> Void

    @State private var hovered = false
    @State private var isDragging = false

    private var isCentered: Bool {
        abs(offsetX) < 0.05 && abs(offsetY) < 0.05
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Position")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%+.1f, %+.1f mm", offsetX, offsetY))
                    .font(Theme.mono)
                    .foregroundStyle(isCentered ? Color.secondary : Color.primary)
                if !isCentered && hovered {
                    Button {
                        HapticManager.shared.detent()
                        onReset()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Reset Position")
                }
            }

            GeometryReader { geo in
                let padSize = min(geo.size.width, geo.size.height)
                let radius = padSize * 0.5
                let maxMm = max(1.0, range.upperBound)
                let normX = CGFloat(offsetX / maxMm)
                let normY = CGFloat(-offsetY / maxMm)
                let dotX = geo.size.width * 0.5 + normX * (radius - 10)
                let dotY = geo.size.height * 0.5 + normY * (radius - 10)

                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.surfaceSubtle)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(hovered ? Theme.lineStrong : Theme.hairline, lineWidth: 0.75)
                        )

                    // Outer disc rim & center hub guide rings
                    Circle()
                        .strokeBorder(Theme.hairline, lineWidth: 0.75)
                        .frame(width: padSize - 12, height: padSize - 12)
                    Circle()
                        .strokeBorder(Theme.hairlineSubtle, style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
                        .frame(width: (padSize - 12) * 0.41, height: (padSize - 12) * 0.41)

                    // Center crosshairs
                    Path { p in
                        p.move(to: CGPoint(x: geo.size.width * 0.5, y: 8))
                        p.addLine(to: CGPoint(x: geo.size.width * 0.5, y: geo.size.height - 8))
                        p.move(to: CGPoint(x: 8, y: geo.size.height * 0.5))
                        p.addLine(to: CGPoint(x: geo.size.width - 8, y: geo.size.height * 0.5))
                    }
                    .stroke(Theme.hairlineSubtle, lineWidth: 0.75)

                    // Offset tether from spindle center to puck
                    if !isCentered {
                        Path { p in
                            p.move(to: CGPoint(x: geo.size.width * 0.5, y: geo.size.height * 0.5))
                            p.addLine(to: CGPoint(x: dotX, y: dotY))
                        }
                        .stroke(Theme.accent.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                    }

                    // Draggable position puck
                    Circle()
                        .fill(Theme.accent)
                        .frame(width: 10, height: 10)
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5))
                        .shadow(color: Theme.accent.opacity(0.35), radius: 3)
                        .position(x: dotX, y: dotY)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { value in
                            if !isDragging {
                                isDragging = true
                                onPanStart()
                            }
                            let cx = geo.size.width * 0.5
                            let cy = geo.size.height * 0.5
                            let span = max(1, radius - 10)
                            var nx = Double((value.location.x - cx) / span) * maxMm
                            var ny = Double(-(value.location.y - cy) / span) * maxMm
                            nx = min(range.upperBound, max(range.lowerBound, nx))
                            ny = min(range.upperBound, max(range.lowerBound, ny))
                            if snapEnabled {
                                let wasZeroX = abs(offsetX) < 1e-6
                                let wasZeroY = abs(offsetY) < 1e-6
                                if abs(nx) <= 2.0 { nx = 0 }
                                if abs(ny) <= 2.0 { ny = 0 }
                                if (nx == 0 && !wasZeroX) || (ny == 0 && !wasZeroY) {
                                    HapticManager.shared.alignment(throttled: true)
                                }
                            }
                            onPan(nx, ny)
                        }
                        .onEnded { _ in
                            if isDragging {
                                isDragging = false
                                onPanEnd()
                            }
                        }
                )
                .onTapGesture(count: 2) {
                    HapticManager.shared.detent()
                    onReset()
                }
            }
            .frame(height: 112)
        }
        .onHover { hovered = $0 }
        .onDisappear {
            if isDragging {
                isDragging = false
                onPanEnd()
            }
        }
    }
}

/// Keep the measured endpoints together. Never apply a partially edited pair.
struct MediaStockPicker: View {
    @Binding var selection: BluRayMediaPreset
    @State private var editing = false
    @State private var inner = ""
    @State private var outer = ""

    var body: some View {
        HStack {
            Picker("Media Stock", selection: $selection) {
                ForEach(selection.options) { preset in
                    Text(preset.label).tag(preset)
                }
            }
            .labelsHidden()
            if selection.discFormat == .bdr25 {
                Button("Radii…") {
                    let locale = Locale(identifier: "en_US_POSIX")
                    inner = String(format: "%.9f", locale: locale, selection.innerRadiusMm)
                    outer = String(format: "%.9f", locale: locale, selection.outerRadiusMm)
                    editing = true
                }
                .popover(isPresented: $editing) {
                    let custom = BluRayMediaPreset(rawValue: inner + "," + outer)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Measured BD-R radii").font(.headline)
                        TextField("Inner (mm)", text: $inner)
                        TextField("Outer (mm)", text: $outer)
                        Text("Inner 23.9–24.1 · Outer 57.9–58.1 mm · 9 decimals max")
                            .font(Theme.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Spacer()
                            Button("Cancel") { editing = false }
                            Button("Apply") {
                                if let custom { selection = custom }
                                editing = false
                            }
                            .disabled(custom == nil)
                        }
                    }
                    .frame(width: 264)
                    .padding(14)
                }
            }
        }
        .controlSize(.small)
    }
}
