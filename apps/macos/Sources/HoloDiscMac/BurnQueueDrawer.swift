import Accessibility
import AppKit
import HoloDiscCore
import SwiftUI

/// Keeps the next print and its cancellation control visible while editing.
struct BurnQueueDrawer: View {
    @Bindable var model: StudioModel
    @State private var expanded = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isCompleted: Bool { model.isBurnCompleted }
    private var isActive: Bool { model.isBurnActive }
    private var drive: OpticalDrive { model.displayedBurnDrive }
    private var fraction: Double {
        if isCompleted { return 1.0 }
        return min(1, max(0, model.burnProgress?.fraction ?? 0))
    }

    private var showsSession: Bool {
        model.hasBurnSession && model.printCountdown == nil && (isActive || model.printQueue.isEmpty)
    }

    private var statusTitle: String {
        if !showsSession, let next = model.printQueue.first { return next.title }
        let title = model.burnProjectTitle.isEmpty ? model.project.title : model.burnProjectTitle
        if isCompleted {
            return drive.isVirtual ? "Dry-Run Done · \(title)" : "Burn Done · \(title)"
        }
        if model.burnCancelling {
            return "Cancelling · \(title)"
        }
        if model.burnPreparing {
            return "Preparing · \(title)"
        }
        if case .failed = model.burnProgress?.stage {
            return "Burn Failed · \(title)"
        }
        if case .cancelled = model.burnProgress?.stage {
            return "Burn Cancelled · \(title)"
        }
        return drive.isVirtual ? "Dry-Run · \(title)" : "Burning · \(title)"
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0, paused: !isActive)) { context in
            let drawerContent = VStack(alignment: .leading, spacing: 0) {
                collapsedHeader(now: context.date)
                if expanded {
                    Divider().opacity(0.35)
                    if model.hasBurnSession && model.printCountdown == nil {
                        sessionPanel(now: context.date)
                        Divider().opacity(0.35)
                    }
                    queuePanel
                }
            }
            .frame(width: expanded ? 324 : 300)

            Group {
                if reduceTransparency {
                    let shape = RoundedRectangle(cornerRadius: expanded ? 18 : 22, style: .continuous)
                    drawerContent
                        .background(Theme.panel, in: shape)
                        .overlay(shape.strokeBorder(isCompleted && showsSession ? Theme.ok.opacity(0.42) : Theme.lineStrong, lineWidth: 0.9))
                } else if #available(macOS 26.0, *) {
                    GlassEffectContainer {
                        if expanded {
                            drawerContent
                                .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        } else {
                            drawerContent
                                .glassEffect(.regular.interactive(), in: .capsule)
                        }
                    }
                } else {
                    let shape = RoundedRectangle(cornerRadius: expanded ? 18 : 22, style: .continuous)
                    drawerContent
                        .background(.ultraThinMaterial, in: shape)
                        .overlay(shape.strokeBorder(isCompleted && showsSession ? Theme.ok.opacity(0.42) : Theme.hairline, lineWidth: 0.9))
                }
            }
            .shadow(color: .black.opacity(0.24), radius: 16, y: 6)
            .animation(reduceMotion ? nil : .snappy(duration: 0.22, extraBounce: 0.04), value: expanded)
        }
        .background { QueueWindowObserver(model: model) }
        .onDisappear { model.printQueueVisible = false }
        .onChange(of: model.printCountdown != nil) { _, counting in
            if counting, let seconds = model.printCountdown {
                AccessibilityNotification.Announcement("\(statusTitle). Prints in \(seconds) seconds.").post()
            }
        }
    }

    private func collapsedHeader(now: Date) -> some View {
        HStack(spacing: 10) {
            Button {
                if showsSession {
                    model.showBurnSheet = true
                } else {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    if showsSession {
                        miniLaserGauge
                    } else {
                        Image(systemName: model.printCountdown == nil ? "square.stack" : "timer")
                            .font(.title3)
                            .foregroundStyle(Theme.accent)
                            .frame(width: 26, height: 26)
                            .accessibilityHidden(true)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(statusTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Text(subtitle(now: now))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(model.printCountdown == nil ? Color.secondary : Theme.accent)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(statusTitle), \(subtitle(now: now))")
            .accessibilityHint(showsSession ? "Open Visualizer" : (expanded ? "Collapse print queue" : "Expand print queue"))

            if model.printCountdown != nil {
                Button("Cancel") { model.cancelPrintCountdown() }
                    .controlSize(.small)
                    .fixedSize()
                    .help("Cancel countdown and turn off Auto")
                    .accessibilityHint("Cancel countdown and turn off Auto")
            }

            Button {
                expanded.toggle()
            } label: {
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(Theme.surfaceSubtle, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded ? "Collapse print queue" : "Expand print queue")

            if !isActive && showsSession {
                Button {
                    model.clearBurnSession()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(Theme.surfaceSubtle, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss burn notification")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func subtitle(now: Date) -> String {
        let count = "\(model.printQueue.count) queued"
        if showsSession {
            let progress = compactSubtitle(now: now)
            if model.printQueue.isEmpty { return progress ?? "" }
            return [count, progress].compactMap { $0 }.joined(separator: " · ")
        }
        if let seconds = model.printCountdown { return "Prints in \(seconds) s · \(count)" }
        if model.automaticPauseReason != nil { return count + " · Auto paused" }
        if expanded { return count }
        return count + " · " + (model.autoPrint ? "Auto on" : "Auto off") + " · " + model.printQueueStatus
    }

    private var queuePanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !model.printQueue.isEmpty {
                HStack {
                    Toggle("Auto", isOn: $model.autoPrint)
                        .toggleStyle(.switch)
                        .disabled(!model.autoPrint && !model.canAutoPrint)
                        .help("Print the next design 10 seconds after a compatible blank disc is detected.")
                        .fixedSize()
                    Spacer(minLength: 4)
                    if model.printCountdown == nil && !isActive && model.automaticPauseReason == nil {
                        Text(model.printQueueStatus)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                if !isActive, let reason = model.automaticPauseReason {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(Theme.warn)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.printQueue) { item in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).fontWeight(.medium)
                                    Text("\(item.format.shortLabel) · \(item.speed.label) · \(item.drive.displayName)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .help(item.drive.displayName)
                                }
                                .lineLimit(1)
                                .accessibilityElement(children: .combine)
                                Spacer(minLength: 4)
                                Button {
                                    model.removePrint(item.id)
                                } label: {
                                    Image(systemName: "minus.circle").frame(width: 24, height: 24)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Remove \(item.title) from queue")
                            }
                            .frame(height: 40)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: CGFloat(min(3, model.printQueue.count)) * 40)
            }
            HStack {
                Button("Add Current Design") { model.enqueuePrint() }
                    .disabled(model.showHome || !model.canEnqueuePrint)
                    .help(model.project.title)
                Spacer(minLength: 4)
                if let next = model.printQueue.first, !isActive, model.printCountdown == nil {
                    Button(next.drive.isVirtual ? "Dry Run Next" : "Print Next") { model.startNextPrint() }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                        .disabled(!model.canStartNextPrint)
                }
            }
        }
        .font(.callout)
        .controlSize(.small)
        .padding(12)
    }

    private func sessionPanel(now: Date) -> some View {
        let p = model.burnProgress
        let map = model.burnedMap ?? model.project.radialMap()
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(model.burnPreparing ? "Building full-res hologram…" : (p?.stage.label ?? "Preparing…"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Spacer(minLength: 6)
                if let p, let eta = BurnSheetView.etaText(p, receivedAt: model.burnProgressReceivedAt, now: now) {
                    Text(eta)
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.accent)
                        .contentTransition(reduceMotion ? .identity : .numericText())
                }
            }

            ProgressView(value: fraction)
                .tint(isCompleted ? Theme.ok : Color(red: 0.42, green: 0.48, blue: 1.0))

            HStack(spacing: 8) {
                let radiusMm = p?.radiusMm ?? map.coveredRadiusMm.lowerBound
                Text(String(format: "r %.1f / %.1f mm", radiusMm, map.coveredRadiusMm.upperBound))
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                if let p {
                    let speed = p.stage == .writing && p.recentThroughputMBs > 0 ? p.recentThroughputMBs : p.throughputMBs
                    Text(String(format: "%.1f MB/s · %@", speed, BurnETATracker.formatElapsed(p.elapsedSeconds)))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                Button {
                    model.showBurnSheet = true
                } label: {
                    Label("Open Visualizer", systemImage: "laser.burst")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)

                if isActive {
                    Button(model.burnCancelling ? "Stopping…" : "Stop", role: .destructive) {
                        model.cancelBurn()
                    }
                    .controlSize(.small)
                    .disabled(!model.canCancelBurn)
                } else if isCompleted && !drive.isVirtual {
                    Button {
                        model.ejectDisc(drive: drive)
                    } label: {
                        Label("Eject", systemImage: "eject.fill")
                    }
                    .controlSize(.small)
                    .disabled(model.isEjecting)
                }
            }
        }
        .padding(12)
    }

    private var miniLaserGauge: some View {
        ZStack {
            Circle()
                .stroke(Theme.lineStrong, lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(isActive ? 0.06 : 0, fraction))
                .stroke(
                    isCompleted ? Theme.ok : Color(red: 0.45, green: 0.52, blue: 1.0),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
            if isCompleted {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.ok)
            } else {
                Image(systemName: "opticaldisc")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(red: 0.56, green: 0.62, blue: 1.0))
            }
        }
        .frame(width: 26, height: 26)
    }

    private func compactSubtitle(now: Date) -> String? {
        if isCompleted {
            if let p = model.burnProgress {
                return BurnETATracker.formatElapsed(p.elapsedSeconds)
            }
            return nil
        }
        if model.burnPreparing {
            return "Generating optical master…"
        }
        guard let p = model.burnProgress else { return "Starting…" }
        let pct = Int((fraction * 100).rounded())
        if let eta = BurnSheetView.etaText(p, receivedAt: model.burnProgressReceivedAt, now: now) {
            return "\(pct)% · \(eta)"
        }
        return "\(pct)% · \(p.stage.label)"
    }
}

/// Only count down when the user can reach Cancel in the studio window.
/// AppKit also covers native save panels, alerts and sheets outside SwiftUI.
private struct QueueWindowObserver: NSViewRepresentable {
    let model: StudioModel

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.model = model
        return view
    }

    func updateNSView(_ view: ObserverView, context: Context) {}

    final class ObserverView: NSView {
        weak var model: StudioModel?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            let center = NotificationCenter.default
            let resumeEvents = [NSWindow.didBecomeKeyNotification, NSWindow.didEndSheetNotification,
                                NSWindow.didChangeOcclusionStateNotification]
            let pauseEvents = [NSWindow.didResignKeyNotification, NSWindow.willBeginSheetNotification,
                               NSWindow.willCloseNotification]
            if let window {
                for name in resumeEvents + pauseEvents {
                    center.removeObserver(self, name: name, object: window)
                }
            }
            guard let newWindow else { return }
            for name in resumeEvents {
                center.addObserver(self, selector: #selector(refresh(_:)), name: name, object: newWindow)
            }
            for name in pauseEvents {
                center.addObserver(self, selector: #selector(pause(_:)), name: name, object: newWindow)
            }
            refresh(nil)
        }

        @objc private func pause(_ notification: Notification) {
            model?.printQueueVisible = false
        }

        @objc private func refresh(_ notification: Notification?) {
            // Let AppKit finish attaching/detaching the sheet before reading the window.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window else { return }
                model?.printQueueVisible = window.isKeyWindow &&
                    window.occlusionState.contains(.visible) && window.attachedSheet == nil
            }
        }
    }
}
