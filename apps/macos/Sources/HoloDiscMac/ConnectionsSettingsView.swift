import AppKit
import HoloDiscCore
import SwiftUI

// MARK: - Native macOS Two-Column Settings Scene (⌘,)

enum SettingsCategory: String, CaseIterable, Identifiable {
    case agents
    case mcpServer
    case aiServices
    case models
    case opticalDrive
    case appearance
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .agents: "Agents"
        case .mcpServer: "MCP Server"
        case .aiServices: "AI & APIs"
        case .models: "Depth Models"
        case .opticalDrive: "Optical Drive"
        case .appearance: "Appearance"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .agents: "sparkles"
        case .mcpServer: "cable.connector"
        case .aiServices: "key"
        case .models: "cube.transparent"
        case .opticalDrive: "opticaldisc"
        case .appearance: "paintbrush"
        case .about: "info.circle"
        }
    }
}

/// Native two-column macOS Settings window (`⌘,`) with left-hand category tabs
/// and a grouped `Form` detail column for Agents, AI & APIs, Depth Models,
/// Optical Drive preferences, and App Icon appearance.
struct ConnectionsSettingsView: View {
    @Bindable var model: StudioModel
    private let initialCategory: SettingsCategory?
    @State private var showingBurnHistory = false
    @State private var meshyKey = ""
    @State private var gatewayKey = ""
    @State private var geminiKey = ""

    init(model: StudioModel, initialCategory: SettingsCategory? = nil) {
        self.model = model
        self.initialCategory = initialCategory
    }

    var body: some View {
        let account = model.account
        let meshy = model.meshy
        let depth = model.depth
        let subs = model.subscriptions

        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(SettingsCategory.allCases) { category in
                    SettingsCategoryTabRow(
                        category: category,
                        isSelected: model.settingsCategory == category
                    ) {
                        model.settingsCategory = category
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 12)
            .frame(width: 176)
            .frame(maxHeight: .infinity, alignment: .topLeading)

            Divider()

            Form {
                switch model.settingsCategory {
                case .agents:
                    agentsSection
                case .mcpServer:
                    MCPServerSettingsSection()
                case .aiServices:
                    aiServicesSections
                case .models:
                    depthModelsSection
                case .opticalDrive:
                    opticalDriveSection
                case .appearance:
                    AppIconPickerSection()
                case .about:
                    aboutSection
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 700, height: 520)
        .tint(Theme.accent)
        .onAppear {
            if let initialCategory {
                model.settingsCategory = initialCategory
            }
            subs.refreshAll()
            meshy.checkCredential()
            depth.checkCredential()
            depth.checkGatewayCredential()
            depth.refreshModels()
            Task { await account.refresh() }
        }
    }

    @ViewBuilder
    private var agentsSection: some View {
        let account = model.account
        let subs = model.subscriptions
        Section {
            ForEach(AgentSubscriptionProvider.allCases) { provider in
                AgentProviderRow(model: model, provider: provider)
            }
            HStack {
                Button("Connect Agents Guide…") {
                    bringStudioWindowToFront()
                    model.showOnboardingSheet = true
                }
                .controlSize(.small)
                Spacer()
                Button(subs.refreshing ? "Checking…" : "Refresh") {
                    subs.refreshAll()
                    Task { await account.refresh() }
                }
                .controlSize(.small)
                .disabled(subs.refreshing)
            }
            if let notice = subs.actionNotice {
                Text(notice)
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Agents")
        } footer: {
            Text("Powers AI Disc Designer, Mixtape Curator, and Multi-Agent Pre-Burn Review.")
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
        }
    }

    @ViewBuilder
    private var aiServicesSections: some View {
        let meshy = model.meshy
        let depth = model.depth
        Section {
            APIKeySettingsRow(
                label: "Vercel AI Gateway",
                isConfigured: depth.gatewayCredentialSource != .missing,
                isSavedLocally: depth.gatewayCredentialSource == .saved,
                sourceLabel: depth.gatewayCredentialSource.label,
                draft: $gatewayKey,
                error: depth.gatewayKeyError,
                onSave: {
                    if depth.saveGatewayKey(gatewayKey) { gatewayKey = "" }
                },
                onRemove: { depth.forgetGatewayKey() }
            )

            APIKeySettingsRow(
                label: "Gemini",
                isConfigured: depth.credentialSource != .missing,
                isSavedLocally: depth.credentialSource == .saved,
                sourceLabel: depth.credentialSource.label,
                draft: $geminiKey,
                error: depth.keyError,
                onSave: {
                    if depth.saveKey(geminiKey) {
                        geminiKey = ""
                        model.designAgent.checkCredentials(meshy: model.meshy)
                    }
                },
                onRemove: {
                    depth.forgetKey()
                    model.designAgent.checkCredentials(meshy: model.meshy)
                }
            )

            if depth.gatewayCredentialSource != .missing && depth.credentialSource != .missing {
                Toggle("Prefer Vercel AI Gateway", isOn: Bindable(depth).preferGateway)
            }
        } header: {
            Text("Image & Depth")
        } footer: {
            Text("Used by Photo → 3D Hologram and AI Disc Designer. Stored locally on this Mac and never displayed.")
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
        }

        Section {
            APIKeySettingsRow(
                label: "Meshy API Key",
                isConfigured: meshy.credentialSource != .missing,
                isSavedLocally: meshy.credentialSource == .saved,
                sourceLabel: meshy.credentialSource.label,
                draft: $meshyKey,
                error: nil,
                onSave: {
                    meshy.saveKey(meshyKey)
                    meshyKey = ""
                },
                onRemove: { meshy.forgetKey() }
            )
        } header: {
            Text("Meshy 3D")
        } footer: {
            Text("Generates 3D meshes from text or photos. Stored locally on this Mac and never displayed.")
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
        }
    }

    @ViewBuilder
    private var depthModelsSection: some View {
        let depth = model.depth
        Section {
            if DepthPro2Engine.isSupported {
                ForEach(DepthPro2Variant.allCases) { variant in
                    depthModelRow(variant)
                }
            } else {
                StatusPill(
                    text: "Requires Apple silicon and macOS 15 or later",
                    symbol: "exclamationmark.triangle.fill",
                    tone: .warn
                )
            }
            if let error = depth.labError {
                Text(error).font(Theme.caption).foregroundStyle(Theme.warn)
            }
        } header: {
            Text("On-Device Depth Anything V2")
        } footer: {
            Text("Depth Anything V2 (Apache 2.0) estimates 3D depth locally via Core ML. Nothing is uploaded. Weights download on demand from Hugging Face.")
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
        }
    }

    @ViewBuilder
    private var opticalDriveSection: some View {
        Section {
            LabeledContent("Connected Drive") {
                HStack(spacing: 8) {
                    Text(model.connectedDrive?.displayName ?? "No drive detected")
                        .foregroundStyle(.secondary)
                    Button("Refresh") { model.refreshDrives(probe: true) }
                        .controlSize(.small)
                }
            }
            Picker("Default BD-R Media Stock", selection: Binding(
                get: { model.project.mediaPreset },
                set: { model.setMediaPreset($0) }
            )) {
                ForEach(model.project.mediaPreset.options) { preset in
                    Text(preset.label).tag(preset)
                }
            }
            Toggle("Auto-Eject Disc When Burn Completes", isOn: $model.autoEjectAfterBurn)
            Toggle("Smart Trim Outer Blank Ring on Full Discs", isOn: Binding(
                get: { model.project.trimUnusedOuterMargin },
                set: { model.setTrimUnusedOuterMargin($0) }
            ))
            Button("Burn History…") { showingBurnHistory = true }
                .sheet(isPresented: $showingBurnHistory) { BurnHistoryView(model: model) }
            LabeledContent("Disc compatibility") {
                Link("Check drive and disc results", destination: HoloDiscLinks.compatibility)
            }
            LabeledContent("Recommended Hardware") {
                Link("holodisc.app/#hardware", destination: HoloDiscLinks.hardwareGuide)
            }
        } header: {
            Text("Optical Drive")
        }
    }

    @ViewBuilder
    private var aboutSection: some View {
        let shortVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.2.6"
        let buildNumber = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "7"
        Section {
            HStack(alignment: .center, spacing: 14) {
                if let icon = AppIconManager.shared.previewImage(for: AppIconManager.shared.selected, pointSize: 56) {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                } else {
                    Image(systemName: "opticaldisc")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 56, height: 56)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("HoloDisc")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("v\(shortVersion) (\(buildNumber))")
                            .font(Theme.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text("Made by Cosmo Scharf — independent designer, engineer, and artist building creative tools, spatial media, and physical optical artifacts.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 4)

            HStack(spacing: 10) {
                Button {
                    if let url = URL(string: "https://buymeacoffee.com/cosmoscharf") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("Buy Me a Coffee", systemImage: "cup.and.saucer.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 8)
                        .frame(height: 36)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .controlSize(.large)

                Button {
                    bringStudioWindowToFront()
                    model.openFeedback()
                } label: {
                    Label("Send Feedback", systemImage: "bubble.left.and.text.bubble.right")
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 8)
                        .frame(height: 36)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
        } header: {
            Text("About HoloDisc")
        }

        UpdateSettings(model: model)

        Section {
            LabeledContent("Hardware Guide") {
                Link("holodisc.app/#hardware", destination: HoloDiscLinks.hardwareGuide)
            }
            LabeledContent("Source Code") {
                Link("github.com/blosmo/holodisc", destination: HoloDiscLinks.sourceRepo)
            }
            LabeledContent("Portfolio") {
                Link("cosmoscharf.com", destination: URL(string: "https://cosmoscharf.com")!)
            }
            LabeledContent("X") {
                Link("@cosmoscharf", destination: URL(string: "https://x.com/cosmoscharf")!)
            }
        } header: {
            Text("Links")
        } footer: {
            Text("HoloDisc is free, open-source software built for macOS.")
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
        }
    }

    private func depthModelRow(_ variant: DepthPro2Variant) -> some View {
        let depth = model.depth
        let ready = depth.readyVariants.contains(variant)
        return LabeledContent(variant.sizeLabel) {
            HStack(spacing: 8) {
                if let fraction = depth.modelDownloads[variant] {
                    ProgressView(value: min(1, max(0, fraction)))
                        .tint(Theme.accent)
                        .frame(width: 110)
                    Text("\(Int(fraction * 100))%")
                        .font(Theme.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                    Button("Cancel") { depth.cancelDownload(variant) }
                        .controlSize(.small)
                } else if ready {
                    StatusPill(
                        text: "Ready",
                        symbol: "checkmark.circle.fill",
                        tone: .ok
                    )
                    Button("Remove") { depth.removeModel(variant) }
                        .controlSize(.small)
                } else {
                    Button("Download") { depth.downloadModel(variant) }
                        .controlSize(.small)
                }
            }
        }
    }
}

private struct APIKeySettingsRow: View {
    let label: String
    let isConfigured: Bool
    let isSavedLocally: Bool
    let sourceLabel: String
    @Binding var draft: String
    let error: String?
    let onSave: () -> Void
    let onRemove: () -> Void
    @State private var isEditing = false

    private var trimmedEmpty: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(label)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)

                Spacer(minLength: 8)

                if isConfigured && !isEditing {
                    HStack(spacing: 8) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(Theme.ok)
                                .frame(width: 6, height: 6)
                            Text(sourceLabel)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        if isSavedLocally {
                            Button("Replace") { isEditing = true }
                                .controlSize(.small)
                            Button("Remove") { onRemove() }
                                .controlSize(.small)
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        SecureField("", text: $draft, prompt: Text("Paste API key"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .frame(width: 200)
                            .onSubmit {
                                guard !trimmedEmpty else { return }
                                onSave()
                                isEditing = false
                            }
                        Button("Save") {
                            onSave()
                            isEditing = false
                        }
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(trimmedEmpty)
                        if isEditing {
                            Button("Cancel") {
                                draft = ""
                                isEditing = false
                            }
                            .controlSize(.small)
                            .fixedSize()
                        }
                    }
                }
            }

            if let error {
                Text(error)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.warn)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct SettingsCategoryTabRow: View {
    let category: SettingsCategory
    let isSelected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: category.symbol)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Theme.accent : .secondary)
                    .frame(width: 18)
                Text(category.title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected
                    ? Theme.accent.opacity(0.18)
                    : (hovered ? Theme.surfaceSubtle : .clear),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

@MainActor
private func bringStudioWindowToFront() {
    if let studio = NSApp.windows.first(where: { $0.identifier?.rawValue == "studio" || $0.title == "HoloDisc" }) {
        studio.makeKeyAndOrderFront(nil)
    }
    NSApp.activate(ignoringOtherApps: true)
}


struct BurnHistoryView: View {
    @Bindable var model: StudioModel
    @Environment(\.dismiss) private var dismiss
    @State private var expanded: UUID?
    @State private var copied: UUID?
    @State private var confirmClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Burn History").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("Last 50 burns · Stored on this Mac")
                .foregroundStyle(.secondary)
            if model.burnHistory.entries.isEmpty {
                ContentUnavailableView {
                    Label("No burns yet", systemImage: "opticaldisc")
                } description: {
                    EmptyView()
                } actions: {
                    BurnReportButton(entry: nil)
                }
            } else {
                List(model.burnHistory.entries) { entry in
                    DisclosureGroup(isExpanded: Binding(
                        get: { expanded == entry.id },
                        set: { expanded = $0 ? entry.id : nil }
                    )) {
                        details(entry)
                    } label: {
                        HStack {
                            Text(entry.summary).fontWeight(.medium)
                            Spacer()
                            Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
                HStack {
                    Link("Drive directory", destination: HoloDiscLinks.compatibility)
                    Spacer()
                    Button("Clear History…") { confirmClear = true }
                        .confirmationDialog("Clear burn history on this Mac?", isPresented: $confirmClear) {
                            Button("Clear History", role: .destructive) { model.clearBurnHistory() }
                        }
                }
            }
        }
        .padding(20)
        .frame(width: 560, height: 480)
        .onAppear { expanded = model.burnHistory.entries.first?.id }
    }

    private func details(_ entry: BurnHistory.Entry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = entry.details.split(separator: "\n").first(where: { $0.hasPrefix("Error:") }) {
                Text(String(error)).foregroundStyle(Theme.warn).textSelection(.enabled)
            }
            DisclosureGroup("Technical details") {
                Text(entry.details)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Picker("Image", selection: Binding(
                get: { entry.feedback },
                set: { model.rateBurn(entry.id, $0); copied = nil }
            )) {
                Text("Not checked").tag(nil as BurnHistory.Feedback?)
                ForEach(BurnHistory.Feedback.allCases, id: \.self) { result in
                    Text(result.reportLabel).tag(Optional(result))
                }
            }
            if let feedback = entry.feedback {
                Text(feedback.guidance(for: entry.format))
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.secondary)
            }
            HStack {
                BurnReportButton(entry: entry)
                Button(copied == entry.id ? "Copied" : "Copy burn details") {
                    NSPasteboard.general.clearContents()
                    if NSPasteboard.general.setString(entry.report, forType: .string) { copied = entry.id }
                }.buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 8)
    }
}
