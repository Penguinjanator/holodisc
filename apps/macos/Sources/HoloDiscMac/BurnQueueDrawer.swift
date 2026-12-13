import AppKit
import HoloDiscCore
import SwiftUI

/// Floating queue pill & expandable drawer shown when a burn or dry-run continues in the
/// background after closing `BurnSheetView`. Clicking opens the full Metal visualizer.
struct BurnQueueDrawer: View {
    @Bindable var model: StudioModel
    @State private var expanded = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isCompleted: Bool { model.isBurnCompleted }
    private var isActive: Bool { model.isBurnActive }
    private var drive: OpticalDrive { model.burnedDrive ?? model.selectedDrive }
    private var fraction: Double {
        if isCompleted { return 1.0 }
        return min(1, max(0, model.burnProgress?.fraction ?? 0))
    }

    private var statusTitle: String {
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
                    expandedPanel(now: context.date)
                }
            }
            .frame(width: expanded ? 308 : 268)

            Group {
                if reduceTransparency {
                    let shape = RoundedRectangle(cornerRadius: expanded ? 18 : 22, style: .continuous)
                    drawerContent
                        .background(Theme.panel, in: shape)
                        .overlay(shape.strokeBorder(isCompleted ? Theme.ok.opacity(0.42) : Theme.lineStrong, lineWidth: 0.9))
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
                        .overlay(shape.strokeBorder(isCompleted ? Theme.ok.opacity(0.42) : Theme.hairline, lineWidth: 0.9))
                }
            }
            .shadow(color: .black.opacity(0.24), radius: 16, y: 6)
            .animation(reduceMotion ? nil : .snappy(duration: 0.22, extraBounce: 0.04), value: expanded)
        }
    }

    private func collapsedHeader(now: Date) -> some View {
        HStack(spacing: 10) {
            Button {
                model.showBurnSheet = true
            } label: {
                HStack(spacing: 10) {
                    miniLaserGauge

                    VStack(alignment: .leading, spacing: 2) {
                        Text(statusTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if let subtitle = compactSubtitle(now: now) {
                            Text(subtitle)
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open live Metal laser burn visualizer")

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
            .accessibilityLabel(expanded ? "Collapse burn queue" : "Expand burn queue")

            if !isActive {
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

    private func expandedPanel(now: Date) -> some View {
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
                        .contentTransition(.numericText())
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
                    .disabled(model.burnCancelling)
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
