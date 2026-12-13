import AppKit
import HoloDiscCore
import SwiftUI
import UniformTypeIdentifiers

/// Clean, progressive-disclosure studio sheet for turning a prompt or photo into a 3D hologram relief.
/// Keeps the hero input front and center; advanced model/engine controls tuck into `Options`,
/// and previews + relief tuning appear once an image or depth map exists.
struct DepthHologramSheet: View {
    @Bindable var model: StudioModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var photoTargeted = false
    @State private var showOptions = false
    @FocusState private var promptFocused: Bool

    static let photoTypes: [UTType] = [.png, .jpeg, .heic, .heif, .tiff, .webP, .bmp, .gif]
    static let photoExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "webp", "bmp", "gif"]

    private var showsWorkspaceResults: Bool {
        let studio = model.depth
        return studio.sourceImage != nil || studio.hasDepth || studio.isWorking
    }

    var body: some View {
        let studio = model.depth
        VStack(spacing: 0) {
            header
            Divider()

            if studio.source == .saved {
                ScrollView(.vertical) {
                    SavedAssetsList(model: model)
                        .padding(20)
                }
            } else {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 14) {
                        if studio.source == .prompt {
                            promptInput
                        } else {
                            photoInput
                        }

                        compactControlsRow

                        depthEngineRow

                        if showOptions && studio.source == .prompt {
                            advancedOptionsCard
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }

                        activity

                        if showsWorkspaceResults {
                            previews
                        }

                        if studio.hasDepth {
                            tuning
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Divider()
            footerBar
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
        }
        .frame(width: 580, height: 560)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: showOptions)
        .onAppear {
            studio.refreshModels()
            studio.checkCredential()
            if studio.source == .prompt { promptFocused = true }
        }
        .onDisappear { studio.sheetClosed() }
    }

    // MARK: Header

    private var header: some View {
        let studio = model.depth
        return HStack(spacing: 12) {
            Text("Create 3D Hologram")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)

            Spacer()

            Picker("Mode", selection: Bindable(studio).source) {
                Text("Prompt").tag(DepthStudio.Source.prompt)
                Text("Photo").tag(DepthStudio.Source.photo)
                Text("Saved").tag(DepthStudio.Source.saved)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 210)
            .disabled(studio.isWorking)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: Hero Inputs

    private var promptInput: some View {
        let studio = Bindable(model.depth)
        let isMandala = model.depth.framing == .discMandala
        return TextField(
            isMandala
                ? "Describe a full-disc mandala — sacred lotus filigree, celestial astrolabe…"
                : "Describe a sculptural subject — a chrome koi leaping, a marble bust, a bonsai tree…",
            text: studio.prompt,
            axis: .vertical
        )
        .font(.system(size: 13))
        .lineLimit(2...8)
        .textFieldStyle(.plain)
        .padding(12)
        .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(promptFocused ? Theme.accent.opacity(0.75) : Theme.hairline, lineWidth: 1)
        )
        .focused($promptFocused)
        .onSubmit {
            if model.depth.canGenerate && model.depth.isSelectedDepthBackendSupported {
                model.depth.generateFromPrompt()
            }
        }
        .disabled(model.depth.isWorking)
        .accessibilityLabel("Prompt")
    }

    private var photoInput: some View {
        let studio = model.depth
        let hasImage = studio.sourceImage != nil
        return HStack(spacing: 8) {
            Button { choosePhoto() } label: {
                Group {
                    if hasImage {
                        HStack(spacing: 10) {
                            Image(systemName: "photo")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.accent)
                            Text("Drop or choose another photo…")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.primary)
                            Spacer()
                            Text("Replace")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.leading, 12)
                        .padding(.vertical, 10)
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "photo.badge.plus")
                                .font(.system(size: 28, weight: .light))
                                .foregroundStyle(photoTargeted ? Theme.accent : .secondary)
                            Text("Drop a photo or click to choose")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.primary)
                            Text("PNG, JPEG, HEIC, WebP, or TIFF")
                                .font(Theme.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 128)
                    }
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(studio.isWorking)

            if hasImage {
                Button {
                    studio.clearPhoto()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(studio.isWorking)
                .padding(.trailing, 8)
                .accessibilityLabel("Remove photo")
            }
        }
        .frame(maxWidth: .infinity)
        .background(
            photoTargeted ? Theme.accent.opacity(0.12) : Theme.surfaceSubtle,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    photoTargeted ? Theme.accent : Theme.hairline,
                    style: StrokeStyle(lineWidth: 1, dash: hasImage ? [] : [5, 4])
                )
        )
        .onDrop(of: [.fileURL], isTargeted: $photoTargeted) { providers in
            Task {
                let urls = await StudioModel.urls(from: providers)
                if let url = urls.first(where: { Self.photoExtensions.contains($0.pathExtension.lowercased()) })
                    ?? urls.first { studio.usePhoto(url) }
            }
            return true
        }
    }

    private func choosePhoto() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Photo"
        panel.allowedContentTypes = Self.photoTypes
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { model.depth.usePhoto(url) }
    }

    // MARK: Compact Single-Row Controls + Progressive Options

    private var compactControlsRow: some View {
        let studio = model.depth
        return HStack(spacing: 10) {
            Picker("Framing", selection: Bindable(studio).framing) {
                Text("Subject").tag(ImageFramingMode.subject)
                Text("Full Disc").tag(ImageFramingMode.discMandala)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 176)
            .disabled(studio.isWorking)

            Spacer()

            if studio.canReestimate {
                Button("Re-run Depth") { studio.reestimate() }
                    .controlSize(.small)
                    .disabled(studio.isWorking)
            } else if studio.canRetryDepth {
                Button("Estimate Depth") { studio.reestimate() }
                    .controlSize(.small)
                    .disabled(studio.isWorking)
            }

            if studio.source == .prompt {
                Button {
                    if reduceMotion {
                        showOptions.toggle()
                    } else {
                        withAnimation(.easeOut(duration: 0.16)) {
                            showOptions.toggle()
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .medium))
                        Text("Options")
                            .font(.system(size: 12, weight: .medium))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(showOptions ? Theme.accent : .secondary)
                            .rotationEffect(.degrees(showOptions ? 90 : 0))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: showOptions)
                    }
                    .foregroundStyle(showOptions ? Theme.accent : .secondary)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(
                        showOptions ? Theme.accent.opacity(0.14) : Theme.surfaceElevated,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(TactilePressButtonStyle())
                .accessibilityValue(showOptions ? "Expanded" : "Collapsed")
            }
        }
    }

    private var depthEngineRow: some View {
        let studio = model.depth
        let bindable = Bindable(studio)
        let isNB3 = studio.depthBackend == .nanoBanana3
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Text("Depth Engine")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    HelpInfoIcon("Chooses whether 3D depth is estimated via cloud AI or locally on-device with Apache-2.0 Depth Anything V2.")
                }
                Spacer(minLength: 8)
                Picker("Depth Engine", selection: bindable.depthBackend) {
                    ForEach(DepthEstimationBackend.allCases) { backend in
                        Text(backend.label).tag(backend)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 210)
            }
            .helpHoverContainer()

            if !isNB3 {
                HStack(spacing: 10) {
                    Text("Local Model")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Picker("Local Model", selection: bindable.variant) {
                        ForEach(DepthPro2Variant.allCases) { v in
                            Text(v.sizeLabel).tag(v)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 210)
                }
                if !DepthPro2Engine.isSupported {
                    Text("On-device Depth Anything V2 requires Apple silicon and macOS 15 or later.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.warn)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .studioGroupSurface(cornerRadius: 10)
        .disabled(studio.isWorking)
    }

    private var advancedOptionsCard: some View {
        let studio = model.depth
        let bindable = Bindable(studio)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Image Model")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("Image Model", selection: bindable.imageModel) {
                    ForEach(ImageGenModel.allCases) { m in
                        Text(m.label).tag(m)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 210)
            }
            .helpHoverContainer()

            if studio.framing == .subject {
                Toggle("Dark studio backdrop for cleaner cutouts", isOn: bindable.hologramFraming)
                    .font(.system(size: 12))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
            }
        }
        .padding(12)
        .studioGroupSurface(cornerRadius: 10)
        .disabled(studio.isWorking)
    }

    // MARK: Activity & Errors

    @ViewBuilder private var activity: some View {
        let studio = model.depth
        switch studio.phase {
        case .generatingImage:
            activityRow("Generating image…", fraction: nil)
        case .preparing(let fraction, let status):
            activityRow(status, fraction: fraction)
        case .estimatingDepth:
            activityRow(
                studio.depthBackend == .nanoBanana3
                    ? "Estimating depth & 3D normals…"
                    : "Estimating depth locally…",
                fraction: nil
            )
        case .failed(let message):
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.warn)
                    .padding(.top, 1)
                Text(message)
                    .font(Theme.label)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if studio.canRetryDepth {
                    Button("Try Again") { studio.reestimate() }
                        .controlSize(.small)
                } else if !studio.hasAnyImageCredential {
                    Button("Open AI & APIs Settings") {
                        model.settingsCategory = .aiServices
                        openSettings()
                    }
                    .controlSize(.small)
                }
            }
            .padding(12)
            .background(Theme.warn.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Theme.warn.opacity(0.32), lineWidth: 0.75))
        case .idle, .ready:
            EmptyView()
        }
    }

    private func activityRow(_ text: String, fraction: Double?) -> some View {
        HStack(spacing: 10) {
            if let fraction {
                ProgressView(value: min(1, max(0, fraction))).tint(Theme.accent).frame(width: 130)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(text)
                .font(Theme.label)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button("Cancel") { model.depth.cancel() }
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .studioGroupSurface(cornerRadius: 10)
    }

    // MARK: Previews (Shown Once Generated / Loaded)

    private var previews: some View {
        let studio = model.depth
        let estimating: Bool = {
            switch studio.phase {
            case .preparing, .estimatingDepth: studio.sourceImage != nil
            default: false
            }
        }()
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                previewCard(
                    "Source",
                    image: studio.sourceImage,
                    placeholder: "photo",
                    busy: studio.phase == .generatingImage
                )
                previewCard(
                    "Depth",
                    image: studio.depthPreview,
                    placeholder: "square.3.layers.3d",
                    busy: estimating
                )
                if studio.normalPreview != nil {
                    previewCard(
                        "Normals",
                        image: studio.normalPreview,
                        placeholder: "cube.transparent",
                        busy: estimating
                    )
                }
            }
            if let problem = studio.cacheProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.warn)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func previewCard(_ title: String, image: NSImage?, placeholder: String, busy: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surfaceSubtle)
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .padding(6)
                        .accessibilityLabel(title)
                } else if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: placeholder)
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(Theme.textFaint)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 164)
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Theme.hairlineSubtle, lineWidth: 0.75))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Relief Tuning (Shown Once Depth Exists)

    private var tuning: some View {
        let studio = model.depth
        let settings = Bindable(studio).settings
        let percent: (Double) -> String = { "\(Int(($0 * 100).rounded()))%" }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 18) {
                InstrumentSlider(
                    label: "Depth Relief",
                    value: settings.reliefDepth,
                    range: DepthReliefSettings.reliefDepthRange,
                    help: "Controls how tall the 3D relief rises from the disc surface.",
                    format: percent
                )
                InstrumentSlider(
                    label: "Background Cutoff",
                    value: settings.backgroundCutoff,
                    range: DepthReliefSettings.backgroundCutoffRange,
                    help: "Trims distant background pixels so only the main subject stays raised.",
                    format: percent
                )
            }
            HStack(alignment: .top, spacing: 18) {
                InstrumentSlider(
                    label: "Surface Smooth",
                    value: settings.smoothing,
                    range: DepthReliefSettings.smoothingRange,
                    help: "Softens noisy depth edges for smoother diffraction gradients.",
                    format: percent
                )
                InstrumentSlider(
                    label: "Mesh Detail",
                    value: Binding(
                        get: { Double(studio.settings.resolution) },
                        set: { studio.settings.resolution = Int($0.rounded()) }
                    ),
                    range: Double(DepthReliefSettings.resolutionRange.lowerBound)...Double(DepthReliefSettings.resolutionRange.upperBound),
                    step: 8,
                    help: "Grid resolution of the generated 3D relief mesh.",
                    format: { "\(Int($0))" }
                )
            }
            HStack(spacing: 6) {
                if let problem = studio.reliefProblem {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.warn)
                    Text(problem)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.warn)
                } else if let count = studio.triangleCount {
                    Text("\(count.formatted()) triangles")
                        .font(Theme.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text("Updating relief…")
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                let defaultSettings = DepthReliefSettings(annularMask: studio.framing == .discMandala)
                if studio.settings != defaultSettings {
                    Button("Reset") { studio.settings = defaultSettings }
                        .controlSize(.small)
                }
            }
            .frame(minHeight: 18)
        }
        .padding(14)
        .studioGroupSurface(cornerRadius: 10)
    }

    // MARK: Footer Actions

    private var returnGenerates: Bool {
        let studio = model.depth
        return studio.source == .prompt && (!studio.hasDepth || promptFocused || studio.promptEdited)
    }

    private var footerBar: some View {
        let studio = model.depth
        let generates = returnGenerates
        return HStack(spacing: 10) {
            if studio.source == .prompt, studio.hasDepth {
                Button { studio.generateFromPrompt() } label: {
                    Label("Regenerate", systemImage: "arrow.clockwise")
                }
                .modifier(PrimaryAction(isPrimary: generates))
                .disabled(!studio.canGenerate || !studio.isSelectedDepthBackendSupported)
            }

            Spacer()

            Button(studio.source == .saved ? "Done" : "Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)

            if studio.source != .saved {
                if studio.hasDepth {
                    Button { model.addDepthHologram() } label: {
                        Label("Add to Disc", systemImage: "plus.circle.fill")
                    }
                    .modifier(PrimaryAction(isPrimary: !generates))
                    .disabled(studio.isWorking || studio.reliefProblem != nil)
                } else if studio.source == .prompt {
                    Button { studio.generateFromPrompt() } label: {
                        Label("Generate", systemImage: "wand.and.stars")
                    }
                    .modifier(PrimaryAction(isPrimary: true))
                    .disabled(!studio.canGenerate || !studio.isSelectedDepthBackendSupported)
                } else {
                    Button { choosePhoto() } label: {
                        Label("Choose Photo…", systemImage: "photo")
                    }
                    .modifier(PrimaryAction(isPrimary: true))
                    .disabled(studio.isWorking || !studio.isSelectedDepthBackendSupported)
                }
            }
        }
    }
}

private struct PrimaryAction: ViewModifier {
    let isPrimary: Bool

    func body(content: Content) -> some View {
        if isPrimary {
            content
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .keyboardShortcut(.defaultAction)
        } else {
            content
        }
    }
}

