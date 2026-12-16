import CoreImage
import CoreImage.CIFilterBuiltins
import HoloDiscCore
import SwiftUI

/// The history record, not today's selected drive or project, owns the report.
struct BurnReportButton: View {
    var entry: BurnHistory.Entry?
    var fallback = ""
    var failed = false
    var rings = false
    var candidates: [BurnHistory.Entry] = []
    @State private var reviewing = false

    var body: some View {
        Button(entry == nil && fallback.isEmpty ? "Report a burn…" : "Report this burn…") {
            reviewing = true
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .sheet(isPresented: $reviewing) {
            BurnReportReview(draft: BurnReportDraft(
                entry: entry, fallback: fallback, failed: failed, rings: rings
            ), format: entry?.format, candidates: candidates)
        }
    }
}

private struct BurnReportReview: View {
    @State var draft: BurnReportDraft
    let format: DiscFormat?
    let candidates: [BurnHistory.Entry]
    @State private var selection: UUID?
    @State private var openFailed = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var includeDetails = true
    @State private var showPhone = false
    @State private var showDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Burn report").font(.title.bold())
                Text("Nothing is sent until you submit the form. You can add a photo or video there.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !candidates.isEmpty {
                Picker("Choose the matching burn", selection: $selection) {
                    Text("No matching burn").tag(nil as UUID?)
                    ForEach(candidates) { entry in
                        Text("\(entry.date.formatted()) · \(entry.summary)").tag(Optional(entry.id))
                    }
                }
                .onChange(of: selection) { _, selected in
                    let details = candidates.first { $0.id == selected }?.details ?? ""
                    draft = BurnReportDraft(details: details, feedback: draft.feedback, failed: draft.failed)
                    showDetails = false
                }
            }
            if draft.failed {
                Label("Burn failed", systemImage: "exclamationmark.triangle")
                    .font(.headline).foregroundStyle(Theme.warn)
            } else {
                results
            }
            if !draft.details.isEmpty { diagnostics }
            if openFailed {
                Text("Couldn’t open your browser. Copy the details and visit holodisc.app/report.")
                    .foregroundStyle(Theme.warn).textSelection(.enabled)
            }
            Divider()
            actions
        }
        .padding(24)
        .frame(width: 638)
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What do you see?").font(.headline)
            HStack(spacing: 8) {
                ForEach([BurnHistory.Feedback.clear, .rings, .noneVisible, .curved, .ghosting], id: \.self) { result in
                    BurnResultTile(result: result, selected: draft.feedback == result) {
                        draft.feedback = draft.feedback == result ? nil : result
                    }
                }
            }
            if let feedback = draft.feedback,
               let discFormat = format ?? candidates.first(where: { $0.id == selection })?.format {
                Text(feedback.guidance(for: discFormat))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var diagnostics: some View {
        HStack(spacing: 12) {
            Toggle(isOn: $includeDetails) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Include burn details").font(.headline)
                    if includeDetails, !draft.setupSummary.isEmpty {
                        Text(draft.setupSummary)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .toggleStyle(.switch)
            Spacer(minLength: 0)
            if includeDetails {
                Button("Review details") { showDetails = true }
                    .fixedSize()
                    .popover(isPresented: $showDetails) {
                        ScrollView {
                            Text(draft.details)
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                        }
                        .frame(width: 450, height: 260)
                    }
            }
        }
        .padding(14)
        .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 12))
    }

    private var actions: some View {
        let url = draft.url(includingDetails: includeDetails)
        return HStack(spacing: 10) {
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Spacer()
            Button("Open on phone", systemImage: "qrcode") { showPhone = true }
                .popover(isPresented: $showPhone) {
                    VStack(spacing: 12) {
                        if let code = Self.qrCode(url) {
                            Image(decorative: code, scale: 1)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 296, height: 296)
                                .padding(20)
                                .background(.white, in: RoundedRectangle(cornerRadius: 10))
                            Text("Scan to open this draft on your phone.")
                        } else {
                            Text("Continue in browser")
                        }
                    }.padding(16)
                }
            Button("Continue in browser") {
                openURL(url) { opened in
                    if opened { dismiss() } else { openFailed = true }
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
        .controlSize(.large)
    }

    private static func qrCode(_ url: URL) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "L"
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}

extension BurnHistory.Feedback {
    var reportLabel: String {
        switch self {
        case .clear: "Clear image"
        case .curved: "Distorted image"
        case .ghosting: "Double image"
        case .noneVisible, .rings: rawValue
        }
    }
}

private struct BurnResultTile: View {
    let result: BurnHistory.Feedback
    let selected: Bool
    let choose: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        Button(action: choose) {
            VStack(spacing: 9) {
                BurnResultDisc(result: result)
                Text(result.reportLabel).font(.body.weight(.medium))
            }
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity)
            .background(selected ? Theme.accent.opacity(0.10) : hovered ? Theme.surfaceHover : Theme.surfaceSubtle, in: shape)
            .overlay(shape.strokeBorder(selected ? Theme.accent : Theme.hairline, lineWidth: selected ? 2 : 1))
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.accent).padding(6)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(TactilePressButtonStyle())
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Keep the etched pattern and spindle centered in the same square optical surface.
private struct BurnResultDisc: View {
    let result: BurnHistory.Feedback

    var body: some View {
        ZStack {
            Circle().fill(AngularGradient(colors: [
                Color(hex: 0x171C29), Color(hex: 0x526181), Color(hex: 0xB4CBE0),
                Color(hex: 0x876AAF), Color(hex: 0x293144), Color(hex: 0x151928),
                Color(hex: 0x375369), Color(hex: 0x72C5CB), Color(hex: 0x584F94),
                Color(hex: 0x1B2231), Color(hex: 0x171C29)
            ], center: .center, angle: .degrees(25)))
            Circle().strokeBorder(.white.opacity(0.35), lineWidth: 0.8)
            switch result {
            case .noneVisible:
                EmptyView()
            case .rings:
                ForEach(0..<5, id: \.self) { index in
                    Circle().inset(by: 4 + CGFloat(index) * 4).stroke(.white.opacity(0.82), lineWidth: 0.8)
                }
            case .clear:
                square
            case .curved:
                Path { path in
                    path.move(to: CGPoint(x: 13.5, y: 13.5))
                    path.addQuadCurve(to: CGPoint(x: 46.5, y: 13.5), control: CGPoint(x: 30, y: 26.25))
                    path.addQuadCurve(to: CGPoint(x: 46.5, y: 46.5), control: CGPoint(x: 33.75, y: 30))
                    path.addQuadCurve(to: CGPoint(x: 13.5, y: 46.5), control: CGPoint(x: 30, y: 33.75))
                    path.addQuadCurve(to: CGPoint(x: 13.5, y: 13.5), control: CGPoint(x: 26.25, y: 30))
                    path.closeSubpath()
                }
                .stroke(.white, style: StrokeStyle(lineWidth: 2.6, lineJoin: .round))
            case .ghosting:
                square.offset(x: 3, y: 3).opacity(0.7)
                square.offset(x: -3, y: -3)
            }
            Circle().fill(Theme.stageGlow).frame(width: 16, height: 16)
                .overlay(Circle().strokeBorder(.white.opacity(0.45), lineWidth: 0.7))
            Circle().fill(Theme.canvas).frame(width: 9, height: 9)
                .overlay(Circle().strokeBorder(.white.opacity(0.75), lineWidth: 1))
        }
        .frame(width: 60, height: 60)
        .shadow(color: .black.opacity(0.18), radius: 3, y: 2)
        .accessibilityHidden(true)
    }

    private var square: some View {
        RoundedRectangle(cornerRadius: 2.25)
            .stroke(.white, lineWidth: 2.6)
            .frame(width: 33, height: 33)
    }
}
