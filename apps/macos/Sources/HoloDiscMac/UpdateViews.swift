import SwiftUI

struct UpdateMonitor: ViewModifier {
    let model: StudioModel
    @Bindable private var updater = AppUpdater.shared

    init(model: StudioModel) { self.model = model }

    func body(content: Content) -> some View {
        content
            .task(id: updater.enabled && updater.daily && !model.updatesPaused) {
                guard updater.enabled, updater.daily, !model.updatesPaused else { return }
                while !Task.isCancelled {
                    updater.check(model: model, automatic: true)
                    try? await Task.sleep(for: .seconds(3600))
                }
            }
            .onChange(of: model.updatesPaused) { _, paused in
                if paused { updater.cancel() }
            }
            .alert(updater.message ?? "", isPresented: $updater.showResult) {
                if updater.release != nil {
                    Button("Update and restart") { updater.install(model: model, reportFailure: true) }
                        .disabled(model.updateAdvice != nil)
                }
                Button("OK", role: .cancel) {}
            } message: {
                if let advice = model.updateAdvice { Text(advice) }
            }
    }
}

struct UpdateButton: View {
    let model: StudioModel
    private let updater = AppUpdater.shared

    var body: some View {
        if updater.enabled, let release = updater.release {
            let advice = model.updateAdvice
            let help = advice ?? (updater.working ? updater.title : "Update to HoloDisc \(release.version) and restart")
            Button {
                updater.install(model: model, reportFailure: true)
            } label: {
                Group {
                    if let percent = updater.percent {
                        ProgressView(value: Double(percent), total: 100)
                            .progressViewStyle(.circular)
                            .controlSize(.mini)
                    } else if updater.working {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 17))
                    }
                }
                .foregroundStyle(Color.accentColor)
                .frame(width: 30, height: 28)
                .contentShape(Rectangle())
            }
            .tint(Color.accentColor)
            .disabled(updater.working || advice != nil)
            .accessibilityLabel(updater.title)
            .accessibilityHint(help == updater.title ? "" : help)
            .help(help)
        }
    }
}

struct UpdateSettings: View {
    let model: StudioModel
    @Bindable private var updater = AppUpdater.shared

    init(model: StudioModel) { self.model = model }

    var body: some View {
        if updater.enabled {
            Section {
                HStack {
                    Button("Check for Updates") { updater.check(model: model) }
                    if let percent = updater.percent {
                        ProgressView(value: Double(percent), total: 100).frame(width: 72)
                        Text(updater.title).monospacedDigit()
                    } else if updater.working {
                        ProgressView().controlSize(.small)
                        Text(updater.verifying ? "Verifying…" : "Checking for updates…")
                    } else if updater.release != nil {
                        Button("Update and restart") { updater.install(model: model) }
                            .disabled(model.updateAdvice != nil)
                    }
                }
                .disabled(updater.working || model.updatesPaused)
                if let advice = model.updateAdvice {
                    Text(advice).foregroundStyle(.secondary)
                } else if !updater.working, let message = updater.message {
                    Text(message).foregroundStyle(.secondary)
                }
                Toggle("Check for updates daily", isOn: $updater.daily)
            }
        }
    }
}
