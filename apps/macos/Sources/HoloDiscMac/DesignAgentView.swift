import AppKit
import HoloDiscCore
import Observation
import SwiftUI

/// Top-level trailing inspector panel switch (`Inspector` / `Designer`).
enum InspectorPanelTab: String, CaseIterable, Identifiable {
    case inspector, agent
    var id: String { rawValue }
    var label: String {
        switch self {
        case .inspector: "Inspector"
        case .agent: "Designer"
        }
    }
    var symbol: String {
        switch self {
        case .inspector: "slider.horizontal.3"
        case .agent: "sparkles"
        }
    }
}

// MARK: - Observable agent controller

@MainActor
@Observable
final class DesignAgentStudio {
    struct DeferredJob: Identifiable, Equatable {
        enum State: Equatable {
            case queued
            case running(String)
            case done
            case failed(String)
        }

        let request: DeferredAssetRequest
        var state: State = .queued

        var id: UUID { request.id }

        var kindLabel: String {
            switch request {
            case .depth3D: "Depth 3D"
            case .meshy3D: "Meshy 3D"
            case .prismLayers: "Prism 3-Layer"
            }
        }

        var symbol: String {
            switch request {
            case .depth3D: "square.3.layers.3d.down.forward"
            case .meshy3D: "cube.transparent"
            case .prismLayers: "sparkles.rectangle.stack"
            }
        }
    }

    struct Entry: Identifiable, Equatable {
        let id: UUID
        let role: DiscDesignMessage.Role
        var text: String
        var badges: [String]
        var warnings: [String]
        var backendLabel: String?
        var didChange: Bool
        var error: String?
        var jobs: [DeferredJob]

        init(id: UUID = UUID(), role: DiscDesignMessage.Role, text: String, badges: [String] = [],
             warnings: [String] = [], backendLabel: String? = nil, didChange: Bool = false, error: String? = nil,
             jobs: [DeferredJob] = []) {
            self.id = id
            self.role = role
            self.text = text
            self.badges = badges
            self.warnings = warnings
            self.backendLabel = backendLabel
            self.didChange = didChange
            self.error = error
            self.jobs = jobs
        }
    }

    var prompt = ""
    var preferredBackend: DiscDesignBackend = .auto
    /// Always renders optical multi-angle & anaglyph/depth PNGs when the disc has layers
    /// so the Designer assistant always sees the live hologram before editing.
    var attachVisualAnalysis = true
    private(set) var entries: [Entry] = []
    private(set) var history: [DiscDesignMessage] = []
    private(set) var busy = false
    private(set) var busyStage = "Designing…"
    private(set) var busyStartedAt: Date?
    private(set) var streamedCharacters = 0
    private(set) var geminiSource: GeminiCredentialSource = GeminiCredentialStore.shared.cachedSource
    var keyError: String?

    private var planTask: Task<Void, Never>?
    private var jobTasks: [UUID: Task<Void, Never>] = [:]

    var hasActiveJobs: Bool {
        entries.contains { entry in
            entry.jobs.contains { job in
                switch job.state {
                case .queued, .running: true
                case .done, .failed: false
                }
            }
        }
    }

    func isConfigured(account: ChatGPTAccount, subscriptions: AgentSubscriptionsStudio? = nil) -> Bool {
        switch preferredBackend {
        case .antigravity: subscriptions?.isConnected(.antigravity) ?? false
        case .codex: (subscriptions?.isConnected(.codex) ?? false) || account.connected
        case .claude: subscriptions?.isConnected(.claude) ?? false
        case .chatGPT: account.connected || (subscriptions?.isConnected(.codex) ?? false)
        case .gemini: geminiSource != .missing
        case .auto:
            !(subscriptions?.connectedProviders.isEmpty ?? true)
                || account.connected
                || geminiSource != .missing
        }
    }

    func activeBackendLabel(account: ChatGPTAccount, subscriptions: AgentSubscriptionsStudio? = nil) -> String {
        switch preferredBackend {
        case .antigravity: return (subscriptions?.isConnected(.antigravity) ?? false) ? "Antigravity" : "Antigravity · Connect"
        case .codex, .chatGPT:
            return ((subscriptions?.isConnected(.codex) ?? false) || account.connected) ? "Codex" : "Codex · Connect"
        case .claude: return (subscriptions?.isConnected(.claude) ?? false) ? "Claude" : "Claude · Connect"
        case .gemini: return geminiSource != .missing ? "Gemini" : "Gemini · Add key"
        case .auto:
            if let first = subscriptions?.connectedProviders.first { return first.displayName }
            if account.connected { return "Codex" }
            if geminiSource != .missing { return "Gemini" }
            return "Connect AI"
        }
    }

    func activeLogoKind(account: ChatGPTAccount, subscriptions: AgentSubscriptionsStudio? = nil) -> AIProviderLogoKind? {
        switch preferredBackend {
        case .antigravity: return .antigravity
        case .codex, .chatGPT: return .codex
        case .claude: return .claude
        case .gemini: return .gemini
        case .auto:
            if let first = subscriptions?.connectedProviders.first { return AIProviderLogoKind(subscription: first) }
            if account.connected { return .codex }
            if geminiSource != .missing { return .gemini }
            return nil
        }
    }

    func checkCredentials(meshy: MeshyStudio, subscriptions: AgentSubscriptionsStudio? = nil) {
        meshy.checkCredential()
        subscriptions?.refreshAll()
        Task {
            let source = await Task.detached(priority: .utility) {
                (try? GeminiCredentialStore.shared.resolve())?.source ?? .missing
            }.value
            geminiSource = source
        }
    }

    func saveGeminiKey(_ key: String) {
        keyError = nil
        do {
            try GeminiCredentialStore.shared.save(key)
            geminiSource = .saved
        } catch {
            keyError = (error as? LocalizedError)?.errorDescription ?? "Could not save Gemini key."
        }
    }

    func forgetGeminiKey() {
        keyError = nil
        GeminiCredentialStore.shared.forget()
        geminiSource = .missing
    }

    func send(_ overridePrompt: String? = nil, model: StudioModel) {
        let raw = (overridePrompt ?? prompt).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !busy else { return }
        if overridePrompt == nil { prompt = "" }

        entries.append(Entry(role: .user, text: raw))
        busy = true
        busyStartedAt = Date()
        let backendLabel = activeBackendLabel(account: model.account, subscriptions: model.subscriptions)
            .split(separator: "·").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? "AI"
        busyStage = (attachVisualAnalysis && !model.project.layers.isEmpty)
            ? "Rendering disc preview…"
            : "Thinking with \(backendLabel)…"
        streamedCharacters = 0

        let projectCopy = model.project
        let fieldCopy = model.field
        let useVision = attachVisualAnalysis && !projectCopy.layers.isEmpty
        let historySnapshot = history
        let preferred = preferredBackend
        let client = makeClient(model: model)
        let capabilities = DiscDesignCapabilities(
            depth3D: geminiSource != .missing || model.depth.gatewayCredentialSource != .missing,
            meshy3D: model.meshy.credentialSource != .missing
        )

        let docToken = model.currentDocumentToken
        planTask?.cancel()
        planTask = Task {
            defer {
                busy = false
                busyStartedAt = nil
                busyStage = "Designing…"
                streamedCharacters = 0
                planTask = nil
            }
            var visualPack: HologramReviewPack?
            defer {
                if let dir = visualPack?.directoryURL {
                    try? FileManager.default.removeItem(at: dir)
                }
            }
            do {
                if useVision {
                    visualPack = await Task.detached(priority: .userInitiated) {
                        let resolvedField: HologramField
                        if fieldCopy.radialBins >= 120 && fieldCopy.angularBins >= 512 {
                            resolvedField = fieldCopy
                        } else {
                            resolvedField = MultiviewProjector.project(
                                projectCopy,
                                options: MultiviewProjector.Options(radialBins: 160, angularBins: 768, rasterSize: 384)
                            )
                        }
                        return try? HologramReviewRenderer.renderReviewPack(
                            project: projectCopy, field: resolvedField, panelSize: 320
                        )
                    }.value
                    try Task.checkCancellation()
                    busyStage = "Thinking with \(backendLabel)…"
                }
                let snapshot = DiscProjectSnapshot(projectCopy, opticalMetrics: visualPack?.metrics)
                let turn = try await client.plan(
                    prompt: raw,
                    snapshot: snapshot,
                    history: historySnapshot,
                    backend: preferred,
                    capabilities: capabilities,
                    visualPack: visualPack
                ) { delta in
                    await MainActor.run { self.streamedCharacters += delta.count }
                }
                try Task.checkCancellation()
                guard model.currentDocumentToken == docToken else { return }
                geminiSource = GeminiCredentialStore.shared.cachedSource
                let report = model.applyDesignPlan(turn.plan)
                appendHistory(user: raw, assistant: turn.plan.historyJSON(engineNotes: report.warnings))
                let jobs = report.deferredAssets.map { DeferredJob(request: $0) }
                var badges = report.badges
                if visualPack != nil { badges.insert("visual analysis", at: 0) }
                let entry = Entry(
                    role: .assistant,
                    text: report.summary,
                    badges: badges,
                    warnings: report.warnings,
                    backendLabel: turn.backend.label,
                    didChange: report.didChange,
                    jobs: jobs
                )
                entries.append(entry)
                for request in report.deferredAssets {
                    startJob(entryID: entry.id, request: request, model: model)
                }
            } catch is CancellationError {
            } catch {
                if error is ChatGPTPlanError { model.account.noteFailure(error) }
                geminiSource = GeminiCredentialStore.shared.cachedSource
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                entries.append(Entry(role: .assistant, text: "", error: message))
            }
        }
    }

    func retryJob(entryID: UUID, request: DeferredAssetRequest, model: StudioModel) {
        startJob(entryID: entryID, request: request, model: model)
    }

    func cancelJob(_ requestID: UUID) {
        jobTasks[requestID]?.cancel()
        jobTasks[requestID] = nil
        updateJob(requestID, state: .failed("Canceled"))
    }

    func cancel() {
        planTask?.cancel()
        planTask = nil
        busy = false
        for (_, task) in jobTasks { task.cancel() }
        jobTasks.removeAll()
    }

    func clearConversation() {
        cancel()
        entries.removeAll()
        history.removeAll()
    }

    // MARK: Internals

    private func makeClient(model: StudioModel) -> DiscDesignAgentClient {
        let account = model.account
        let subscriptions = model.subscriptions
        let preferGateway = model.depth.preferGateway
        return DiscDesignAgentClient(
            chatGPT: account.client,
            isChatGPTConnected: { await account.session.connected },
            subscriptions: subscriptions.manager,
            isSubscriptionConnected: { provider in
                await MainActor.run { subscriptions.isConnected(provider) }
            },
            geminiAPIKey: {
                try await Task.detached(priority: .userInitiated) {
                    try GeminiCredentialStore.shared.key()
                }.value
            },
            gatewayAPIKey: {
                await Task.detached(priority: .userInitiated) {
                    AIGatewayCredentialStore.shared.optionalKey()
                }.value
            },
            preferGateway: preferGateway,
            meshy: MeshyClient(apiKey: {
                try await Task.detached(priority: .userInitiated) {
                    try MeshyCredentialStore.shared.key()
                }.value
            })
        )
    }

    private func appendHistory(user: String, assistant: String) {
        history.append(DiscDesignMessage(role: .user, content: user))
        history.append(DiscDesignMessage(role: .assistant, content: assistant))
        if history.count > 12 { history.removeFirst(history.count - 12) }
    }

    private func startJob(entryID: UUID, request: DeferredAssetRequest, model: StudioModel) {
        jobTasks[request.id]?.cancel()
        let client = makeClient(model: model)
        let docToken = model.currentDocumentToken
        updateJob(request.id, state: .running(initialStage(for: request)))

        jobTasks[request.id] = Task {
            defer { jobTasks[request.id] = nil }
            do {
                switch request {
                case .depth3D(let depthRequest):
                    let content = try await client.generateDepth3D(depthRequest)
                    try Task.checkCancellation()
                    guard model.currentDocumentToken == docToken else {
                        updateJob(request.id, state: .failed("Project switched before asset finished"))
                        return
                    }
                    model.fulfillDeferredAsset(request, content: content)
                case .meshy3D(let meshyRequest):
                    let (loaded, _) = try await client.generateMeshy3D(meshyRequest) { progress in
                        await MainActor.run {
                            self.updateJob(request.id, state: .running("Sculpting \(progress)%"))
                        }
                    }
                    try Task.checkCancellation()
                    guard model.currentDocumentToken == docToken else {
                        updateJob(request.id, state: .failed("Project switched before asset finished"))
                        return
                    }
                    model.fulfillDeferredAsset(request, content: loaded)
                case .prismLayers(let prismRequest):
                    let layers = try await client.generatePrismLayers(prismRequest)
                    try Task.checkCancellation()
                    guard model.currentDocumentToken == docToken else {
                        updateJob(request.id, state: .failed("Project switched before asset finished"))
                        return
                    }
                    model.fulfillPrismLayers(prismRequest, layers: layers)
                }
                updateJob(request.id, state: .done)
            } catch is CancellationError {
                updateJob(request.id, state: .failed("Canceled"))
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                updateJob(request.id, state: .failed(message))
            }
        }
    }

    private func initialStage(for request: DeferredAssetRequest) -> String {
        switch request {
        case .depth3D: "Generating depth relief…"
        case .meshy3D: "Starting Meshy 3D…"
        case .prismLayers: "Decomposing 3 prism layers…"
        }
    }

    private func updateJob(_ requestID: UUID, state: DeferredJob.State) {
        for eIndex in entries.indices {
            if let jIndex = entries[eIndex].jobs.firstIndex(where: { $0.id == requestID }) {
                entries[eIndex].jobs[jIndex].state = state
                return
            }
        }
    }
}

// MARK: - AI Disc Designer Panel

struct DesignAgentView: View {
    @Bindable var model: StudioModel
    @FocusState private var composerFocused: Bool
    @Environment(\.openSettings) private var openSettings
    @State private var expandedReviewSheet: ExpandedReviewImage?

    private struct ExpandedReviewImage: Identifiable {
        let id = UUID()
        let title: String
        let image: NSImage
    }

    var body: some View {
        let agent = model.designAgent
        let configured = agent.isConfigured(account: model.account, subscriptions: model.subscriptions)
        VStack(spacing: 0) {
            headerBar(agent: agent, configured: configured)
            Divider()
            transcriptArea(agent: agent, configured: configured)
            Divider()
            composerArea(agent: agent, configured: configured)
        }
        .sheet(item: $expandedReviewSheet) { item in
            VStack(spacing: 0) {
                HStack {
                    Text(item.title)
                        .font(.system(size: 13.5, weight: .semibold))
                    Spacer()
                    Button("Done") { expandedReviewSheet = nil }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                Divider()
                Image(nsImage: item.image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(14)
                    .background(Color.black)
            }
            .frame(minWidth: 720, minHeight: 520)
        }
        .onAppear {
            agent.checkCredentials(meshy: model.meshy, subscriptions: model.subscriptions)
            model.depth.checkGatewayCredential()
            Task {
                await model.account.refresh()
                model.review.syncSelectionWithAvailable(model: model)
            }
            if model.inspectorTab == .agent { composerFocused = true }
        }
        .onChange(of: model.subscriptions.statuses) { _, _ in
            model.review.syncSelectionWithAvailable(model: model)
        }
        .onChange(of: model.focusAgentInputToken) { _, _ in
            composerFocused = true
        }
    }

    // MARK: Header

    private func headerBar(agent: DesignAgentStudio, configured: Bool) -> some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(DiscDesignBackend.uiCases) { backend in
                    let isSelected = agent.preferredBackend == backend || (backend == .codex && agent.preferredBackend == .chatGPT)
                    Button {
                        HapticManager.shared.detent()
                        agent.preferredBackend = backend
                    } label: {
                        HStack {
                            if let logo = AIProviderLogoKind(backend: backend) {
                                Image(nsImage: logo.menuTemplateImage(pointSize: 13))
                            }
                            Text(isSelected ? "\(backend.label) ✓" : backend.label)
                        }
                    }
                }
            } label: {
                let toneColor = configured ? Theme.accent : Theme.warn
                HStack(spacing: 5) {
                    if configured, let logo = agent.activeLogoKind(account: model.account, subscriptions: model.subscriptions) {
                        AIProviderLogoView(kind: logo, size: 12)
                    } else {
                        Image(systemName: configured ? "sparkles" : "key")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    Text(agent.activeBackendLabel(account: model.account, subscriptions: model.subscriptions))
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(toneColor)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(toneColor.opacity(0.14), in: Capsule())
                .overlay(Capsule().strokeBorder(toneColor.opacity(0.32), lineWidth: 0.75))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()

            Spacer()

            reviewCouncilButton

            Button { openSettings() } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12))
                    .frame(width: 24, height: 24)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Connections & API Keys")

            Button {
                agent.clearConversation()
                model.review.clearResults()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12))
                    .frame(width: 24, height: 24)
                    .foregroundStyle(agent.entries.isEmpty && model.review.agentStates.isEmpty ? Theme.textFaint : .secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(agent.entries.isEmpty && !agent.busy && model.review.agentStates.isEmpty && !model.review.isRunning)
            .accessibilityLabel("Clear conversation and review")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var reviewCouncilButton: some View {
        let review = model.review
        let verdictTone: Color = switch review.consensus?.decision {
        case .go: Theme.ok
        case .conditional: Theme.warn
        case .noGo: Theme.danger
        case nil: .secondary
        }
        return Button {
            model.review.syncSelectionWithAvailable(model: model)
            model.showReviewCouncilPopover.toggle()
        } label: {
            HStack(spacing: 4) {
                if review.isRunning {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "checklist")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                if let consensus = review.consensus, !review.isRunning {
                    Text(String(format: "%.1f", consensus.averageScore))
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                } else {
                    Text("Review")
                        .font(.system(size: 10.5, weight: .medium))
                }
            }
            .foregroundStyle(review.consensus != nil && !review.isRunning ? verdictTone : (review.isRunning ? Theme.accent : .secondary))
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(
                review.isRunning
                    ? Theme.accent.opacity(0.16)
                    : (review.consensus != nil ? verdictTone.opacity(0.14) : Theme.surfaceSubtle),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
        .popover(isPresented: $model.showReviewCouncilPopover, arrowEdge: .bottom) {
            ReviewCouncilPopover(model: model) {
                model.showReviewCouncilPopover = false
            }
        }
    }

    // MARK: Transcript & Empty State

    private func transcriptArea(agent: DesignAgentStudio, configured: Bool) -> some View {
        let review = model.review
        let hasReviewContent = review.isRunning || review.consensus != nil || !review.agentStates.isEmpty || review.error != nil
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if hasReviewContent {
                        inlineReviewCard(review: review)
                            .id("inline-review")
                    }

                    if agent.entries.isEmpty && !hasReviewContent {
                        emptyState(agent: agent, configured: configured)
                    } else {
                        let latestMutatingID = agent.entries.last(where: { $0.role == .assistant && $0.didChange })?.id
                        ForEach(agent.entries) { entry in
                            entryCard(entry, isLatestMutation: entry.id == latestMutatingID, agent: agent)
                                .id(entry.id)
                        }
                        if agent.busy {
                            streamingCard(agent: agent)
                                .id("streaming")
                        }
                    }
                }
                .padding(14)
            }
            .scrollIndicators(.automatic)
            .onChange(of: agent.entries.count) { _, _ in
                if let last = agent.entries.last {
                    withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            .onChange(of: agent.busy) { _, isBusy in
                if isBusy {
                    withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo("streaming", anchor: .bottom) }
                }
            }
        }
    }

    private func inlineReviewCard(review: MultiAgentReviewStudio) -> some View {
        let toneColor: Color = switch review.consensus?.decision {
        case .go: Theme.ok
        case .conditional: Theme.warn
        case .noGo: Theme.danger
        case nil: Theme.accent
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if review.isRunning {
                    ProgressView().controlSize(.mini)
                    Text(review.isRenderingPack ? "Rendering optical sheets…" : "Council reviewing…")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                } else if let consensus = review.consensus {
                    Text(consensus.decision.label)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(Color.black.opacity(0.9))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(toneColor, in: Capsule())
                    Text(String(format: "%.1f / 10", consensus.averageScore))
                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                    Text("· \(consensus.agreementText)")
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Image(systemName: "checklist")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    Text("Pre-Burn Review")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                Spacer(minLength: 4)
                if review.isRunning {
                    Button("Stop") { review.cancel() }
                        .controlSize(.mini)
                } else {
                    Button {
                        review.clearResults()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss review report")
                }
            }

            if let error = review.error {
                Text(error)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.warn)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let consensus = review.consensus {
                if !consensus.mergedBlockers.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(consensus.mergedBlockers.prefix(4).enumerated()), id: \.offset) { _, blocker in
                            Text("• \(blocker)")
                                .font(Theme.caption)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if consensus.suggestedFixPrompt != nil {
                    Button {
                        review.applyFixesInDesigner(model: model)
                    } label: {
                        Label("Apply Fixes in Designer", systemImage: "wand.and.stars")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                }
            }

            if !review.agentStates.isEmpty {
                QuietDisclosure("Council Verdicts (\(review.agentStates.count))") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(ReviewAgentKind.uiOrdered.filter { review.agentStates[$0] != nil }) { kind in
                            if let state = review.agentStates[kind] {
                                inlineVerdictRow(kind: kind, state: state)
                            }
                        }
                    }
                }
            }

            if review.opticalPreviewImage != nil || review.anaglyphPreviewImage != nil {
                QuietDisclosure("Optical Sheets") {
                    HStack(spacing: 8) {
                        if let img = review.opticalPreviewImage {
                            Button {
                                expandedReviewSheet = ExpandedReviewImage(title: "Multi-Angle Optical Sheet", image: img)
                            } label: {
                                Image(nsImage: img)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(maxWidth: .infinity, maxHeight: 72)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Inspect Multi-Angle Optical Sheet")
                        }
                        if let img = review.anaglyphPreviewImage {
                            Button {
                                expandedReviewSheet = ExpandedReviewImage(title: "Stereo Anaglyph & Z-Depth", image: img)
                            } label: {
                                Image(nsImage: img)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(maxWidth: .infinity, maxHeight: 72)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Inspect Stereo Anaglyph & Z-Depth")
                        }
                    }
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(toneColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(toneColor.opacity(0.32), lineWidth: 0.75)
        )
    }

    private func inlineVerdictRow(kind: ReviewAgentKind, state: MultiAgentReviewStudio.AgentRunState) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(kind.displayName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                switch state {
                case .idle:
                    Text("Queued").font(Theme.caption).foregroundStyle(.secondary)
                case .running:
                    ProgressView().controlSize(.mini)
                case .completed(let v):
                    Text("\(v.decision.label) · \(String(format: "%.1f", v.score))")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(v.decision == .go ? Theme.ok : (v.decision == .conditional ? Theme.warn : Theme.danger))
                case .failed:
                    Text("Failed").font(Theme.caption).foregroundStyle(Theme.warn)
                }
            }
            if case .completed(let v) = state, !v.summary.isEmpty {
                Text(v.summary)
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if case .failed(let msg) = state {
                Text(msg)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.warn)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func emptyState(agent: DesignAgentStudio, configured: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Label("AI Disc Designer", systemImage: "sparkles")
                    .font(Theme.sectionHeader)
                    .foregroundStyle(.primary)
                Text("Describe curved text, 3D sculptures, symmetry layouts, or full-disc reliefs. Every design turn applies as a single undo step.")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !configured {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Connect Antigravity, Codex, Claude, or Gemini to start designing with AI.")
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button {
                            model.showOnboardingSheet = true
                        } label: {
                            Text("Connect Agents…")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                        .controlSize(.small)

                        Button("Settings") { openSettings() }
                            .controlSize(.small)
                    }
                }
                .padding(12)
                .background(Theme.warn.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.warn.opacity(0.28), lineWidth: 0.75))
            }

            InspectorSection("Try a Prompt") {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(DiscDesignAgentPrompt.starterActions) { action in
                        QuickActionTile(action: action) {
                            triggerQuickAction(action, agent: agent, configured: configured)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func entryCard(_ entry: DesignAgentStudio.Entry, isLatestMutation: Bool,
                           agent: DesignAgentStudio) -> some View {
        switch entry.role {
        case .user:
            HStack {
                Spacer(minLength: 28)
                Text(entry.text)
                    .font(Theme.label)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(Theme.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: entry.error != nil ? "exclamationmark.triangle.fill" : "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(entry.error != nil ? Theme.warn : Theme.accent)
                    Text(entry.backendLabel ?? "AI Designer")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if isLatestMutation {
                        Button {
                            model.openReviewPanel()
                        } label: {
                            Label("Review", systemImage: "checklist")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)

                        if model.canUndo {
                            Button {
                                model.undo()
                            } label: {
                                Label("Undo", systemImage: "arrow.uturn.backward")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.accent)
                        }
                    }
                }

                if let error = entry.error {
                    Text(error)
                        .font(Theme.label)
                        .foregroundStyle(Theme.warn)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !entry.text.isEmpty {
                    Text(entry.text)
                        .font(Theme.label)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !entry.badges.isEmpty {
                    FlowLayout(spacing: 5, lineSpacing: 5) {
                        ForEach(entry.badges, id: \.self) { badge in
                            Text(badge)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Theme.surfaceElevated, in: Capsule())
                        }
                    }
                }

                if !entry.jobs.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(entry.jobs) { job in
                            deferredJobRow(entryID: entry.id, job: job, agent: agent)
                        }
                    }
                }

                if !entry.warnings.isEmpty {
                    QuietDisclosure("\(entry.warnings.count) note\(entry.warnings.count == 1 ? "" : "s")") {
                        ForEach(Array(entry.warnings.enumerated()), id: \.offset) { _, warning in
                            Text("• \(warning)")
                                .font(Theme.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .studioGroupSurface(cornerRadius: 12)
        }
    }

    private func deferredJobRow(entryID: UUID, job: DesignAgentStudio.DeferredJob,
                                agent: DesignAgentStudio) -> some View {
        HStack(spacing: 8) {
            Image(systemName: job.symbol)
                .font(.system(size: 11))
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(job.kindLabel) · \(job.request.name)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                switch job.state {
                case .queued:
                    Text("Queued…").font(Theme.caption).foregroundStyle(.secondary)
                case .running(let stage):
                    Text(stage).font(Theme.caption).foregroundStyle(Theme.accent)
                case .done:
                    Text("Placed on disc").font(Theme.caption).foregroundStyle(Theme.ok)
                case .failed(let message):
                    Text(message).font(Theme.caption).foregroundStyle(Theme.warn).lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            switch job.state {
            case .queued, .running:
                ProgressView().controlSize(.mini)
                Button { agent.cancelJob(job.id) } label: {
                    Image(systemName: "xmark.circle").font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Cancel generation")
            case .done:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.ok)
            case .failed:
                Button("Retry") {
                    agent.retryJob(entryID: entryID, request: job.request, model: model)
                }
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func streamingCard(agent: DesignAgentStudio) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let elapsed = agent.busyStartedAt.map { max(0, Int(context.date.timeIntervalSince($0))) } ?? 0
            let statusText: String = if agent.streamedCharacters > 0 {
                "Designing… \(agent.streamedCharacters) chars · \(elapsed)s"
            } else if elapsed > 0 {
                "\(agent.busyStage) · \(elapsed)s"
            } else {
                agent.busyStage
            }
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(statusText)
                    .font(Theme.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("Stop") { agent.cancel() }
                    .controlSize(.mini)
            }
            .padding(10)
            .studioGroupSurface(cornerRadius: 10)
        }
    }

    // MARK: Composer

    private func composerArea(agent: DesignAgentStudio, configured: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !agent.entries.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(DiscDesignAgentPrompt.followUpActions) { action in
                            ChipButton(title: action.title, symbol: action.symbol) {
                                triggerQuickAction(action, agent: agent, configured: configured)
                            }
                            .disabled(agent.busy)
                        }
                    }
                }
                .scrollIndicators(.never)
            }

            HStack(alignment: .bottom, spacing: 8) {
                TextField("Describe a disc design or edit…", text: Bindable(agent).prompt, axis: .vertical)
                    .font(.system(size: 12))
                    .lineLimit(1...4)
                    .textFieldStyle(.plain)
                    .focused($composerFocused)
                    .onSubmit {
                        guard !agent.busy, configured else { return }
                        agent.send(model: model)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(composerFocused ? Theme.accent.opacity(0.65) : Theme.hairline, lineWidth: 0.75)
                    )
                    .accessibilityLabel("AI Disc Designer prompt")

                if agent.busy {
                    Button { agent.cancel() } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 28, height: 28)
                            .background(Theme.surfaceElevated, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop generating")
                } else {
                    let empty = agent.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Button {
                        agent.send(model: model)
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle((empty || !configured) ? Theme.textFaint : Color.black.opacity(0.92))
                            .frame(width: 28, height: 28)
                            .background((empty || !configured) ? Theme.surfaceElevated : Theme.accent, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(empty || !configured)
                    .accessibilityLabel("Send prompt")
                }
            }

            HStack {
                Text("\(model.project.layers.count) layer\(model.project.layers.count == 1 ? "" : "s") on disc")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
                Spacer()
                Text("⌘K · ⌘Z Undo")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
            }
        }
        .padding(14)
    }

    private func triggerQuickAction(_ action: DiscDesignAgentPrompt.QuickAction,
                                    agent: DesignAgentStudio, configured: Bool) {
        if configured {
            agent.send(action.prompt, model: model)
        } else {
            agent.prompt = action.prompt
            composerFocused = true
        }
    }
}

// MARK: - Native Inspector Header Switch

/// Native macOS segmented switch (`Inspector` | `AI Designer`) at the top of the trailing inspector.
struct InspectorPanelSwitch: View {
    @Binding var selection: InspectorPanelTab

    var body: some View {
        Picker("Inspector Mode", selection: $selection) {
            ForEach(InspectorPanelTab.allCases) { tab in
                Text(tab.label).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct QuickActionTile: View {
    let action: DiscDesignAgentPrompt.QuickAction
    let onTap: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 5) {
                Image(systemName: action.symbol)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.accent)
                Text(action.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(hovered ? .primary : .secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(
                hovered ? Theme.surfaceHover : Theme.surfaceSubtle,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(hovered ? Theme.hairline : Theme.hairlineSubtle, lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// Snug popover inside Designer for configuring the Pre-Burn Review Council (Antigravity / Codex / Claude)
/// and running a parallel multi-agent review without leaving the Designer tab.
private struct ReviewCouncilPopover: View {
    @Bindable var model: StudioModel
    let dismiss: () -> Void

    @State private var showFullParallax = false

    var body: some View {
        let review = model.review
        let subs = model.subscriptions
        let count = review.selectedReviewers.count
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text("Review Council")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                Button {
                    subs.refreshAll()
                    Task {
                        await model.account.refresh()
                        review.syncSelectionWithAvailable(model: model)
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .disabled(subs.refreshing)
                .accessibilityLabel("Refresh agent status")
            }
            if let report = model.field.parallax {
                Button("Full parallax preview") { showFullParallax = true }
                    .sheet(isPresented: $showFullParallax) { FullParallaxPreview(project: model.project) }
                Text(report.summary)
                    .foregroundStyle(report.warning ? Theme.warn : Theme.ok)
                    .fixedSize(horizontal: false, vertical: true)
            }

            FlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(ReviewAgentKind.uiOrdered) { kind in
                    let ready = review.isAvailable(kind, model: model)
                    let selected = review.selectedReviewers.contains(kind)
                    Button {
                        if ready {
                            HapticManager.shared.detent()
                            review.toggleReviewer(kind, model: model)
                        } else {
                            dismiss()
                            model.showOnboardingSheet = true
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(ready ? (selected ? Theme.ok : Theme.accent.opacity(0.65)) : Theme.textFaint)
                                .frame(width: 6, height: 6)
                            Text(kind.displayName)
                                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                        }
                        .foregroundStyle(ready ? (selected ? .primary : .secondary) : Theme.textFaint)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            selected ? Theme.accent.opacity(0.20) : Theme.surfaceSubtle,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                selected ? Theme.accent.opacity(0.65) : Theme.hairlineSubtle,
                                lineWidth: 0.75
                            )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            TextField("Optional focus (e.g. check hub gap & contrast)", text: Bindable(review).focusNote)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5))
                .disabled(review.isRunning)

            HStack(spacing: 8) {
                if review.isRunning {
                    Button("Stop Review") {
                        review.cancel()
                        dismiss()
                    }
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
                } else {
                    Button {
                        HapticManager.shared.detent()
                        review.runReview(model: model)
                        dismiss()
                    } label: {
                        Label(
                            count > 1 ? "Run \(count)-Agent Review" : "Run Review",
                            systemImage: "checklist"
                        )
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .controlSize(.large)
                    .disabled(count == 0 || model.project.layers.isEmpty)
                }
            }
        }
        .padding(14)
        .frame(width: 286)
        .fixedSize(horizontal: false, vertical: true)
    }
}
