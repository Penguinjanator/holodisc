import AppKit
import HoloDiscCore
import SwiftUI

// MARK: - Shared Agent Connection Row (Settings + Onboarding)

/// Unified connection row for Antigravity, Codex (consolidating Codex CLI + built-in ChatGPT OAuth),
/// and Claude. No subtitles; shows clean provider name, live status pill, model picker when connected,
/// and one-click Sign In / Install actions.
struct AgentProviderRow: View {
    @Bindable var model: StudioModel
    let provider: AgentSubscriptionProvider
    var showReviewToggle: Bool = true
    var showCustomPathDisclosure: Bool = true

    private var status: AgentSubscriptionStatus {
        model.subscriptions.status(for: provider)
    }

    private var config: AgentSubscriptionConfig {
        model.subscriptions.config(for: provider)
    }

    /// Codex unifies local Codex CLI and built-in ChatGPT OAuth into a single sign-in.
    private var isConnected: Bool {
        if provider == .codex {
            return status.isConnected || model.account.connected
        }
        return status.isConnected
    }

    private var isConnectedViaOAuthOnly: Bool {
        provider == .codex && !status.isConnected && model.account.connected
    }

    private var badgeText: String {
        if isConnectedViaOAuthOnly {
            return "Connected"
        }
        if provider == .codex, case .notInstalled = status.state {
            return model.account.busy ? "Signing in…" : "Not signed in"
        }
        return status.badgeText
    }

    private var statusDotColor: Color {
        if isConnected { return Theme.ok }
        if case .checking = status.state { return .secondary }
        return Theme.warn
    }

    private var selectedModelBinding: Binding<String> {
        Binding(
            get: { provider.normalizedModelOverride(config.modelOverride) },
            set: { model.subscriptions.setModelOverride($0, for: provider) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isConnected ? Theme.accent.opacity(0.14) : Theme.surfaceElevated)
                    Image(systemName: provider.symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isConnected ? Theme.accent : .secondary)
                }
                .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 1) {
                    Text(provider.displayName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(statusDotColor)
                            .frame(width: 6, height: 6)
                        Text(badgeText)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if isConnected {
                    HStack(spacing: 10) {
                        Picker("Model", selection: selectedModelBinding) {
                            ForEach(provider.modelChoices, id: \.id) { choice in
                                Text(choice.label).tag(choice.id)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 146, alignment: .trailing)

                        if showReviewToggle {
                            HStack(spacing: 5) {
                                Text("Review")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                                Toggle("Include \(provider.displayName) in Review", isOn: Binding(
                                    get: { config.enabledForReview },
                                    set: { model.subscriptions.setEnabledForReview($0, for: provider) }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                            }
                        }

                        if isConnectedViaOAuthOnly {
                            Button("Sign Out") {
                                model.account.signOut()
                            }
                            .controlSize(.small)
                        }
                    }
                } else if case .checking = status.state {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    if provider == .codex, case .notInstalled = status.state {
                        Button(model.account.busy ? "Waiting…" : "Sign In…") {
                            model.account.signIn()
                        }
                        .controlSize(.small)
                        .disabled(model.account.busy)
                    } else if case .notInstalled = status.state {
                        Button("Install…") {
                            model.subscriptions.openInstallPage(for: provider)
                        }
                        .controlSize(.small)
                    } else {
                        Button("Sign In…") {
                            model.subscriptions.launchSignIn(for: provider)
                        }
                        .controlSize(.small)
                    }
                }
            }

            if provider == .codex, let error = model.account.error, !isConnected {
                Text(error)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.warn)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !isConnected, showCustomPathDisclosure {
                QuietDisclosure("Custom \(provider.executableName) CLI path") {
                    HStack(spacing: 6) {
                        TextField(
                            "/usr/local/bin/\(provider.executableName)",
                            text: Binding(
                                get: { config.customExecutablePath },
                                set: { model.subscriptions.setCustomExecutablePath($0, for: provider) }
                            )
                        )
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)

                        if provider == .codex, case .notInstalled = status.state {
                            Button("Install CLI…") {
                                model.subscriptions.openInstallPage(for: .codex)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - First-Launch Agent Onboarding Sheet

struct AgentOnboardingSheet: View {
    @Bindable var model: StudioModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings

    private var connectedCount: Int {
        AgentSubscriptionProvider.allCases.filter { provider in
            if provider == .codex {
                return model.subscriptions.isConnected(.codex) || model.account.connected
            }
            return model.subscriptions.isConnected(provider)
        }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            // Calm hero header
            VStack(spacing: 12) {
                if let iconImage = AppIconManager.shared.previewImage(for: AppIconManager.shared.selected, pointSize: 72) {
                    let squircle = RoundedRectangle(cornerRadius: 16.2, style: .continuous)
                    Image(nsImage: iconImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 72, height: 72)
                        .clipShape(squircle)
                        .overlay(squircle.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
                        .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
                } else {
                    ZStack {
                        Circle()
                            .fill(Theme.accent.opacity(0.14))
                            .frame(width: 60, height: 60)
                        Image(systemName: "opticaldisc")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                    }
                }

                VStack(spacing: 6) {
                    Text("Welcome to HoloDisc")
                        .font(.system(size: 22, weight: .semibold))
                        .tracking(-0.3)
                        .foregroundStyle(.primary)

                    Text("Connect an agent to design 3D holograms, curate mixtapes, and review discs before burning.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 368)
                }
            }
            .padding(.top, 30)
            .padding(.horizontal, 28)
            .padding(.bottom, 22)

            // Unified grouped agent card
            VStack(spacing: 0) {
                let providers = AgentSubscriptionProvider.allCases
                ForEach(Array(providers.enumerated()), id: \.element.id) { idx, provider in
                    AgentProviderRow(
                        model: model,
                        provider: provider,
                        showReviewToggle: false,
                        showCustomPathDisclosure: false
                    )
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)

                    if idx < providers.count - 1 {
                        Divider()
                            .padding(.leading, 58)
                            .opacity(0.6)
                    }
                }
            }
            .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 0.75)
            )
            .padding(.horizontal, 24)

            if let notice = model.subscriptions.actionNotice {
                Text(notice)
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 28)
                    .padding(.top, 10)
            }

            Spacer(minLength: 16)

            // Quiet footer
            HStack(spacing: 12) {
                if connectedCount > 0 {
                    Button("Settings…") {
                        model.completeAgentOnboarding()
                        dismiss()
                        openSettings()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                } else {
                    Button("Not Now") {
                        model.completeAgentOnboarding()
                        dismiss()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                }

                Button {
                    model.subscriptions.refreshAll()
                    Task { await model.account.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .disabled(model.subscriptions.refreshing)
                .accessibilityLabel("Refresh agent status")

                Spacer()

                Button {
                    model.completeAgentOnboarding()
                    dismiss()
                } label: {
                    Text(connectedCount > 0 ? "Continue" : "Get Started")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 14)
                        .frame(minWidth: 112, minHeight: 28)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .controlSize(.regular)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 22)
        }
        .frame(width: 492, height: 452)
        .onAppear {
            model.subscriptions.refreshAll()
            Task { await model.account.refresh() }
        }
    }
}

/// First launch is about the disc. Agent connections remain available in Settings.
struct FirstDiscSheet: View {
    let finish: (Bool) -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "opticaldisc")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text("Welcome to HoloDisc").font(.title2.bold())
            Text("Check your drive and disc before your first burn, or start designing without a drive.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button("Start designing") { finish(false) }.keyboardShortcut(.cancelAction)
                Button("Check my setup") { finish(true) }.keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(32)
        .frame(width: 446)
        .interactiveDismissDisabled()
    }
}
