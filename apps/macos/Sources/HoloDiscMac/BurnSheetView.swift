import AppKit
import HoloDiscCore
import SwiftUI
import UniformTypeIdentifiers

/// Native macOS Burn Disc sheet: pre-burn setup + immersive real-time Metal 405 nm
/// laser-scan burn visualizer that can be closed into the floating print queue.
struct BurnSheetView: View {
    @Bindable var model: StudioModel
    @Environment(\.dismiss) private var dismiss
    @State private var confettiTrigger = 0
    @State private var copiedDetails = false
    @State private var showingHistory = false

    var burning: Bool { model.isBurnActive }
    private var drive: OpticalDrive { model.displayedBurnDrive }
    private var progress: BurnProgress? { model.burnProgress }
    private var completed: Bool { model.isBurnCompleted }
    private var sessionActive: Bool { model.hasBurnSession }
    /// Preserve the requested speed while the final probe clears after ejection.
    private var speed: BurnSpeed { sessionActive ? (model.burnedSpeed ?? model.burnSpeed) : effectiveBurnSpeed(probe: model.driveProbe) }
    /// A background job keeps the medium it started with when the user switches projects.
    private var burnFormat: DiscFormat {
        (sessionActive ? model.burnedDiscFormat : nil) ?? model.project.discFormat
    }
    private var laserReadoutText: String {
        let wavelength = "\(burnFormat.laserWavelengthNm) nm"
        let mode = drive.isVirtual ? "Dry-Run" : "Laser"
        return "\(wavelength) \(mode) · \(speedDisplayLabel(speed))"
    }
    private static let progressAnchor = "burn-progress"

    private var activeMap: DiscRadialMap {
        if let burned = model.burnedMap, sessionActive {
            return burned
        }
        let activeOuter = model.cachedActiveOuterRadiusMm
        return burnProject.radialMap(
            activeOuterRadiusMm: model.project.trimUnusedOuterMargin ? activeOuter : nil
        )
    }

    private var preflightIssue: String? {
        BurnPreflight.issue(burnProject, drive: drive, probe: model.driveProbe)
    }

    private var canStartBurn: Bool {
        guard !model.isProbingDrive, !model.isEjecting, let probe = model.driveProbe, probe.ready else { return false }
        return model.project.discFormat == probe.detectedDiscFormat
    }

    @State private var showFullParallax = false
    #if HOLODISC_NIGHTLY
    @AppStorage("Nightly.DriveCalibration.v1") private var calibrationData = Data()
    #else
    @AppStorage("DriveCalibration.v1") private var calibrationData = Data()
    #endif
    @State private var manualKey: DriveCalibrationKey?
    private enum Inspection { case look, rings, compare }
    @State private var inspection: Inspection = .look
    @State private var selectedBars = 0
    @State private var photo: DrivePhoto?
    @State private var trial: DriveCalibration?
    @State private var pendingFit: DrivePhoto.Trial?
    private struct TestPreparation: Sendable {
        let id = UUID()
        let key: DriveCalibrationKey
        let driveID: UInt64
        let progress = Progress(totalUnitCount: 0)
    }
    @State private var preparation: TestPreparation?
    @State private var readyTest: PreparedDriveTest?
    @State private var showingTest = false
    @State private var guidance: DrivePhoto.Guidance?
    @State private var guidePage = "start"
    @State private var guideEntry: BurnHistory.Entry?
    @State private var photoIssue: String?
    @State private var enteredFromBurn = false
    @State private var photoRequest: UUID?

    private var calibrationKey: DriveCalibrationKey? {
        guard model.project.discFormat == .bdr25 else { return nil }
        return DriveCalibrationKey(probe: model.driveProbe, isVirtual: model.selectedDrive.isVirtual, speed: speed)
    }

    private var activeTrial: DriveCalibration? {
        guard let trial, trial.key == calibrationKey, trial.preset == model.project.mediaPreset else { return nil }
        return trial
    }

    private var activeCalibration: DriveCalibration? {
        if let activeTrial { return activeTrial }
        guard let key = calibrationKey, key != manualKey else { return nil }
        return DriveCalibration.lookup(key, in: calibrationData, for: model.project.mediaPreset) ?? DriveCalibration.edgeCorrection(key, project: model.project)
    }

    private var usesCalibration: Bool {
        return activeCalibration != nil
    }

    private var burnProject: DiscProject {
        return activeCalibration?.applying(to: model.project) ?? model.project
    }

    private var isDriveTest: Bool {
        return model.burnedDriveTest != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.showingDriveCalibration && !sessionActive && burnFormat == .bdr25 {
                driveCalibrationView
                    .controlSize(.large)
                    .onAppear { model.guideFirstDisc = false }
            } else {
                burnView
                    .controlSize(sessionActive && model.burnedDriveTest?.kind == .calibration ? .large : .regular)
            }
        }
        .frame(minWidth: 560, idealWidth: 600, minHeight: 500, idealHeight: 580, maxHeight: 740)
        .overlay {
            if confettiTrigger > 0 {
                ConfettiCannonView(trigger: confettiTrigger)
                    .allowsHitTesting(false)
            }
        }
        .clipped()
        .onChange(of: calibrationKey) { _, _ in trial = nil }
        .onChange(of: model.project.mediaPreset) { _, _ in trial = nil }
        .onChange(of: sessionActive) { _, active in
            if active {
                copiedDetails = false
                model.showingDriveCalibration = false
                trial = nil
                photoRequest = nil
                pendingFit = nil
                showingTest = false
            }
        }
        .onChange(of: completed) { _, isCompleted in
            if isCompleted { confettiTrigger += 1 }
        }
        .onChange(of: model.driveProbe, initial: true) { _, _ in
            if !sessionActive { coerceUnavailableBurnSpeed() }
        }
        .onChange(of: burnFormat) { _, format in
            model.showingDriveCalibration = false
            pendingFit = nil
            photoRequest = nil
            showingTest = false
            if !sessionActive, model.selectedDrive.isVirtual {
                model.selectDrive(.virtualDrive(for: format))
            }
        }
        .onChange(of: model.burnedDriveTest?.url) { _, _ in
            inspection = .look
            selectedBars = 0
            photo = nil
            photoRequest = nil
        }
        .task {
            if !burning {
                model.refreshDrives(probe: true)
            }
        }
    }

    private var burnView: some View {
        let map = activeMap
        let probe = model.driveProbe
        let estSize = formatBytes(Int64(map.totalClusters) * Int64(BD.payloadBytesPerCluster))

        return VStack(spacing: 0) {
            HStack(spacing: 16) {
                if sessionActive {
                    sessionHeader(size: estSize)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Burn Disc")
                            .font(.title2.weight(.semibold))
                        HStack(spacing: 6) {
                            Text(model.project.title)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("· \(burnFormat.shortLabel)").fixedSize()
                        }
                        .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(Self.durationText(map.estimatedBurnSeconds(speed: speed, probe: probe)))
                            .font(.title3.weight(.semibold))
                        Text(estSize).foregroundStyle(.secondary)
                    }
                    .monospacedDigit()
                    .fixedSize()
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .helpHoverContainer()

            Divider()

            if completed, let progress, let test = model.burnedDriveTest, test.kind == .calibration {
                ScrollView {
                    inspectionView(test, progress: progress)
                        .padding(20)
                }
            } else if sessionActive {
                if model.burnedDriveTest?.kind == .calibration { CalibrationSteps(current: 1).padding(.horizontal, 20) }
                activeBurnStage(map: map)
            } else {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 20) {
                        VStack(alignment: .leading, spacing: 10) {
                            drivePickerRow
                            readinessBanner
                            if canStartBurn, let issue = preflightIssue {
                                NativeBanner(text: issue, symbol: "exclamationmark.triangle.fill", tone: .warn)
                            }
                            if let report = model.field.parallax, report.warning {
                                NativeBanner(text: report.summary, symbol: "exclamationmark.triangle.fill", tone: .warn)
                            }
                        }
                        coverageAndSpeedSection(map: map, probe: probe)
                        advancedOptionsDisclosure(map: map, probe: probe)
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Divider()

            footerBar
                .controlSize(sessionActive && model.burnedDriveTest?.kind != .calibration ? .regular : .large)
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
    }

    private func sessionHeader(size: String) -> some View {
        let calibration = model.burnedDriveTest?.kind == .calibration
        let title = model.burnProjectTitle.isEmpty ? model.project.title : model.burnProjectTitle
        let style = model.burnedRenderStyle ?? model.project.renderStyle
        let effect = burnFormat == .cdr700 ? CD.effectLabel : style.creativeLabel
        let label = calibration && completed ? "Burn Complete" : isDriveTest ? title : "\(title) · \(effect)"
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(calibration ? "Drive Calibration" : completed ? (drive.isVirtual ? "Virtual Dry-Run Complete" : "Burn Complete") : (drive.isVirtual ? "Virtual Laser Dry-Run" : "Burning Hologram Disc"))
                    .font(.system(size: 17, weight: .semibold))
                HStack(spacing: 5) {
                    Text("\(label) · \(size)")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HelpInfoIcon(viewingGuideText)
                }
            }
            Spacer(minLength: 8)
            historyButton
                .controlSize(calibration ? .large : .small)
                .labelStyle(.iconOnly)
        }
    }

    private var historyButton: some View {
        Button {
            showingHistory = true
        } label: {
            Label("Burn History", systemImage: "clock.arrow.circlepath")
        }
        .help("Burn History")
        .sheet(isPresented: $showingHistory) { BurnHistoryView(model: model) }
    }

    // MARK: Immersive Metal Laser-Scan Stage (Active / Completed Burn)

    private func activeBurnStage(map: DiscRadialMap) -> some View {
        let fieldToRender = model.burnField ?? model.field
        let versionToRender = model.burnField != nil ? model.burnFieldVersion : model.fieldVersion
        return VStack(alignment: .leading, spacing: 12) {
            ZStack {
                if let test = model.burnedDriveTest {
                    if test.kind == .calibration {
                        FiveRingDiagram(extraBars: test.verificationTrim != nil)
                            .padding(28)
                            .background(Color.black)
                    } else {
                        Text(test.url.lastPathComponent)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.black)
                    }
                } else {
                    LaserBurnMetalView(
                        field: fieldToRender,
                        fieldVersion: versionToRender,
                        progress: progress,
                        radialMap: map,
                        isPreparing: model.burnPreparing,
                        isVirtual: drive.isVirtual,
                        format: burnFormat
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                // Minimal corner optical readouts directly inside the dark chamber
                VStack {
                    HStack(alignment: .top) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(completed ? Theme.ok : (burning ? Color(red: 0.48, green: 0.56, blue: 1.0) : Theme.warn))
                                .frame(width: 7, height: 7)
                            Text(laserReadoutText)
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.88))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.48), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.75))

                        Spacer()

                        let currentR = progress?.radiusMm ?? map.coveredRadiusMm.lowerBound
                        Text(String(format: "r %.1f / %.1f mm", currentR, map.coveredRadiusMm.upperBound))
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.88))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.48), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.75))
                    }
                    Spacer()
                    HStack(alignment: .bottom) {
                        let pct = Int(((completed ? 1.0 : (progress?.fraction ?? 0)) * 100).rounded())
                        Text(model.burnPreparing ? "Building optical master…" : "\(pct)%")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.92))
                            .contentTransition(.numericText())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.48), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.75))
                        Spacer()
                    }
                }
                .padding(12)
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, minHeight: 220, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Theme.lineStrong.opacity(0.75), lineWidth: 0.9)
            )

            if completed, let progress {
                completionCard(progress)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let progress {
                progressView(progress)
                    .id(Self.progressAnchor)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Synthesizing full-resolution 1-7PP diffraction master…")
                        .font(Theme.labelMedium)
                        .foregroundStyle(.primary)
                    Spacer()
                }
                .padding(12)
                .studioGroupSurface(cornerRadius: 12)
                .fixedSize(horizontal: false, vertical: true)
            }
            if !drive.isVirtual, let progress, progress.stage.isTerminal, progress.stage != .cancelled {
                if let stage = progress.failedDuring {
                    Text("Stopped during \(stage.label). Check the drive report before trying another disc.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.warn)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    copyBurnDetailsButton(progress)
                    Spacer()
                    if let id = model.activeHistoryID, completed {
                        Button("Rate image…") { showingHistory = true }
                            .controlSize(.small)
                            .disabled(model.burnHistory.entries.first?.id != id)
                    }
                    reportButton(progress)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Readiness Banner & Drive Selector

    private var compatibilityHint: String {
        switch burnFormat {
        case .bdr25:
            if !drive.isVirtual, let probe = model.driveProbe, probe.isBDRSRM, probe.bdPolarity == nil {
                return "The drive didn’t report polarity. Check the package for a single-layer 25 GB HTL BD-R. LTH is unsupported."
            }
            return "Use a single-layer 25 GB HTL BD-R for 3D. LTH is unsupported."
        case .dvdr47: return "Use a 4.7 GB DVD-R or DVD+R for softer relief."
        case .cdr700: return "Use a CD-R or CD-RW for flat line art."
        }
    }

    private var viewingGuideText: String {
        if burnFormat == .cdr700 { return CD.effectDescription }
        if burnFormat == .dvdr47 { return ViewingConfigurationPreset.dvdStereo.viewingGuide }
        let viewingPreset: ViewingConfigurationPreset = model.viewingPreset == .benchDefault
            ? (model.project.renderStyle == .stereoParallax3D ? .bdWideStereo : .benchDefault)
            : model.viewingPreset
        return "Viewing tip (\(viewingPreset.shortLabel)): \(viewingPreset.viewingGuide)"
    }

    private var reviewButton: some View {
        let consensus = model.review.lastRunProjectTitle == model.project.title ? model.review.consensus : nil
        return HStack(spacing: 6) {
            if let consensus {
                Text("\(consensus.decision.label) \(String(format: "%.1f/10", consensus.averageScore))")
                    .font(Theme.caption.monospacedDigit())
                    .foregroundStyle(consensus.decision == .go ? Theme.ok : Theme.warn)
            }
            Button(consensus == nil ? "Run Review…" : "View Report") {
                model.showBurnSheet = false
                model.openReviewPanel()
            }
            .help("Inspects optical diffraction and stereo depth sheets with your connected AI agents before burning.")
            .disabled(burning)
        }
        .fixedSize()
    }

    // A detected blank alone is not enough to mark the whole job ready.
    static func readySummary(_ probe: DiscProbe, format: DiscFormat, issue: String?) -> String? {
        guard probe.ready, probe.detectedDiscFormat == format, issue == nil else { return nil }
        return "Ready · Blank \(probe.profileName)" + (probe.mediaID.map { " (\($0))" } ?? "")
    }

    @ViewBuilder
    private var readinessBanner: some View {
        if model.isProbingDrive {
            NativeBanner(
                text: "Checking \(drive.displayName) for a blank disc…",
                symbol: "hourglass",
                tone: .accent
            )
        } else if drive.isVirtual {
            HStack {
                Label("This simulation won’t write to a disc.", systemImage: "play.circle")
                    .foregroundStyle(.secondary)
                Spacer()
                Link("Hardware Guide", destination: HoloDiscLinks.hardwareGuide)
            }
            .font(model.showingDriveCalibration ? Theme.caption : .body)
        } else if model.isEjecting {
            // The drive picker already shows progress in place of its eject button.
            EmptyView()
        } else if let probe = model.driveProbe, probe.ready, probe.detectedDiscFormat != burnFormat {
            NativeBanner(text: "This project needs \(burnFormat.shortLabel). The drive contains \(probe.profileName). Choose a matching blank disc or change the project format.",
                         symbol: "opticaldisc", tone: .warn)
            if let detected = probe.detectedMediaPreset {
                Button("Match \(Self.mediaLabel(detected))") { model.setMediaPreset(detected) }
                    .controlSize(model.showingDriveCalibration ? .small : .regular)
                    .disabled(burning || model.isEjecting)
            }
        } else if let probe = model.driveProbe, probe.ready {
            HStack(spacing: 8) {
                if let summary = Self.readySummary(probe, format: burnFormat,
                                                   issue: model.showingDriveCalibration ? nil : preflightIssue) {
                    Label(summary, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Theme.ok)
                }
                if !model.showingDriveCalibration, let activeCalibration {
                    Text(activeTrial != nil
                         ? "This burn only · \(Int(activeCalibration.trim))°"
                         : "Drive calibration · \(Int(activeCalibration.trim))°")
                        .foregroundStyle(Theme.accent)
                }
                Spacer(minLength: 0)
                Link(destination: HoloDiscLinks.compatibility) {
                    Label("Disc compatibility", systemImage: "questionmark.circle").labelStyle(.iconOnly)
                }
                    .help(compatibilityHint)
                    .fixedSize()
            }
            .font(model.showingDriveCalibration ? Theme.caption : .body)
            if probe.isBDRSRM, probe.bdPolarity == nil {
                Text(compatibilityHint)
                    .font(model.showingDriveCalibration ? Theme.caption : .body)
                    .foregroundStyle(Theme.warn)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !usesCalibration, let warning = probe.opticalWarning {
                NativeBanner(text: warning, symbol: "exclamationmark.triangle.fill", tone: .warn)
            }
            if !usesCalibration, let detected = probe.detectedMediaPreset, detected != model.project.mediaPreset {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warn)
                    Text("Media stock mismatch: disc is \(probe.mediaID ?? detected.label), but project uses \(model.project.mediaPreset.label). A different preset can shift the image.")
                        .font(model.showingDriveCalibration ? Theme.caption : .body)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    Button("Match \(Self.mediaLabel(detected))") {
                        model.setMediaPreset(detected)
                    }
                    .controlSize(model.showingDriveCalibration ? .small : .regular)
                    .disabled(burning)
                }
                .padding(10)
                .background(Theme.warn.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.warn.opacity(0.35), lineWidth: 0.75))
            }
        } else {
            let rawIssue = model.driveProbeError
                ?? model.driveProbe?.notReadyReason.map { "\(drive.displayName): \($0)" }
            let issue = Self.humanReadableProbeIssue(rawIssue, driveName: drive.displayName, format: burnFormat)
            NativeBanner(
                text: issue,
                symbol: "exclamationmark.triangle.fill",
                tone: .warn
            )
            Link("Disc compatibility", destination: HoloDiscLinks.compatibility)
                .font(model.showingDriveCalibration ? Theme.caption : .body)
        }

        if !burning, !model.showingDriveCalibration,
           model.project.discFormat != .cdr700,
           model.project.renderStyle == .stereoParallax3D,
           model.project.animation.mode == .static3D,
           model.project.stereoProjectionMode == .uprightTopArc,
           model.project.layers.contains(where: {
               $0.isVisible && $0.fillMode == .ring
                   && $0.radialArrayCount >= 3
           }) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.warn)
                Text("Radial 3D array uses Top-Arc projection — side copies will nod up–down instead of tilting left–right.")
                    .font(model.showingDriveCalibration ? Theme.caption : .body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Button("Use 360° Radial") {
                    model.setStereoProjectionMode(.tangential)
                }
                .controlSize(model.showingDriveCalibration ? .small : .regular)
            }
            .padding(10)
            .background(Theme.warn.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Theme.warn.opacity(0.35), lineWidth: 0.75))
        }

        if !burning, !model.showingDriveCalibration,
           model.project.discFormat != .cdr700,
           model.project.title != DiscProject.calibrationDiagnosticTitle,
           model.project.title != "CALIBRATION",
           model.project.renderStyle != .stereoParallax3D,
           model.project.animation.mode == .static3D,
           model.project.layers.contains(where: { $0.isVisible && $0.kind == .model3D }) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "cube.transparent")
                    .foregroundStyle(Theme.warn)
                Text("Render style is \(model.project.renderStyle.label) — burns flat rainbow shading with no binocular 3D stereo parallax.")
                    .font(model.showingDriveCalibration ? Theme.caption : .body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Button("Use 3D Stereo") {
                    model.setRenderStyle(.stereoParallax3D)
                }
                .controlSize(model.showingDriveCalibration ? .small : .regular)
            }
            .padding(10)
            .background(Theme.warn.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Theme.warn.opacity(0.35), lineWidth: 0.75))
        }

        if !burning, !drive.isVirtual, speed == .max, (model.driveProbe?.maxWriteSpeedX ?? Int.max) > 4 {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "gauge.with.dots.needle.100percent")
                    .foregroundStyle(Theme.warn)
                Text("\(speedDisplayLabel(.max)) write speed increases laser mark bloom and softens fine 3D diffraction gratings. 2× or 4× gives the sharpest holograms.")
                    .font(model.showingDriveCalibration ? Theme.caption : .body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                if let sharp = sharpFallbackSpeed(probe: model.driveProbe) {
                    Button("Use \(sharp.label)") {
                        model.requestedBurnSpeed = sharp
                        model.burnSpeed = sharp
                    }
                    .controlSize(model.showingDriveCalibration ? .small : .regular)
                }
            }
            .padding(10)
            .background(Theme.warn.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Theme.warn.opacity(0.35), lineWidth: 0.75))
        }
    }

    static func humanReadableProbeIssue(_ raw: String?, driveName: String, format: DiscFormat) -> String {
        let lower = raw?.lowercased() ?? ""
        if lower.isEmpty || lower.contains("medium not present") || lower.contains("no medium") {
            let blank = switch format {
            case .bdr25: "single-layer 25 GB HTL BD-R"
            case .dvdr47: "4.7 GB DVD-R or DVD+R"
            case .cdr700: "CD-R or CD-RW"
            }
            return "Insert a blank \(blank) in \(driveName)."
        }
        if lower.contains("becoming ready") || lower.contains("in process of becoming ready") {
            return "The drive is reading the disc. Wait a few seconds, then click Refresh."
        }
        return raw ?? ""
    }

    private var drivePickerRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !model.showingDriveCalibration, let tg = model.project.tileGrid?.normalized, tg.isActive {
                tileWallBurnSection(tg)
            }
            Text("Drive").font(.headline)
            HStack(spacing: 8) {
                Picker("Optical Drive", selection: Binding(
                    get: { model.selectedDrive.isVirtual ? .virtualDrive(for: burnFormat) : model.selectedDrive },
                    set: { model.selectDrive($0) }
                )) {
                    ForEach(model.drives.filter { !$0.isVirtual } + [.virtualDrive(for: burnFormat)]) { d in
                        Text(d.displayName).tag(d)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity)
                .disabled(burning)

                Button {
                    model.refreshDrives(probe: true)
                } label: {
                    Label("Refresh drives", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }
                .help("Refresh drives")
                .disabled(burning || model.isProbingDrive)

                if !drive.isVirtual {
                    Button { model.ejectDisc(drive: drive) } label: {
                        if model.isEjecting {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Eject", systemImage: "eject.fill")
                        }
                    }
                    .disabled(burning || model.isEjecting)
                }
                if burnFormat == .bdr25 && !model.showingDriveCalibration {
                    Button("Calibrate…") {
                        enteredFromBurn = true
                        model.showingDriveCalibration = true
                    }
                }
            }
            .controlSize(.large)
        }
    }

    @ViewBuilder
    private func tileWallBurnSection(_ tg: TileGridConfig) -> some View {
        let tiles = model.wallTiles
        let activeLbl = TileWall.label(col: tg.activeCol, row: tg.activeRow)
        let activeInfo = tiles.first { $0.col == tg.activeCol && $0.row == tg.activeRow }
        let activeCount = tiles.filter(\.hasContent).count
        let burnedCount = tiles.filter { $0.status == .burned }.count
        let columns = Array(repeating: GridItem(.flexible(), spacing: tg.cols > 8 ? 2 : 4), count: tg.cols)

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Tile \(activeLbl) · \(tg.cols)×\(tg.rows) Wall")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("\(burnedCount)/\(activeCount) active burned")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(activeInfo?.status == .burned ? "Unmark" : "Mark Burned") {
                    model.toggleTileBurnStatus(label: activeLbl)
                }
                .controlSize(.small)
                .disabled(burning)
                Button("Assembly Map") {
                    model.exportTileWallAssemblyMap()
                }
                .controlSize(.small)
            }

            ScrollView {
                LazyVGrid(columns: columns, spacing: tg.cols > 8 ? 2 : 4) {
                    ForEach(tiles) { tile in
                        let isSel = tile.col == tg.activeCol && tile.row == tg.activeRow
                        Button {
                            model.selectWallTile(col: tile.col, row: tile.row)
                        } label: {
                            Text(tile.label)
                                .font(.system(size: tg.cols > 8 ? 8.5 : 10, weight: isSel ? .bold : .medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, tg.cols > 8 ? 2 : 4)
                                .background(
                                    tile.status == .burned
                                        ? Theme.ok.opacity(0.24)
                                        : (tile.status == .empty ? Color.secondary.opacity(0.10) : Theme.accent.opacity(0.14)),
                                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(isSel ? Theme.accent : Color.white.opacity(0.08), lineWidth: isSel ? 1.5 : 0.75)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(burning)
                    }
                }
            }
            .frame(maxHeight: 150)
        }
        .padding(10)
        .studioGroupSurface(cornerRadius: 10)
    }

    // MARK: Coverage & Radial Map

    private var coverageOptions: [DiscSpan] {
        let presets: [DiscSpan] = [.quickRing, .halfDisc, .full]
        return presets.contains(model.project.discSpan) ? presets : presets + [model.project.discSpan]
    }

    static func coverageLabel(_ span: DiscSpan, format: DiscFormat) -> String {
        switch span {
        case .quickRing: "Quick 7 mm"
        case .halfDisc: "Half 20 mm"
        case .full: format.fullCoverageLabel
        case .band: "Lab 0.15 mm"
        default: span.label
        }
    }

    static func mediaLabel(_ preset: BluRayMediaPreset) -> String {
        switch preset {
        case .cmcmagBA5: "CMC BA5"
        case .ritekHTL: "Ritek"
        case .dvdR47: "DVD-R 4.7 GB"
        case .cdR700: "CD-R / CD-RW"
        default: preset.label
        }
    }

    static func durationText(_ seconds: Double) -> String {
        if seconds < 90 { return "~\(max(1, Int(seconds.rounded()))) sec" }
        guard seconds < 600 else { return "~\(Int((seconds / 60).rounded())) min" }
        let halves = (seconds / 30).rounded() / 2
        return halves == halves.rounded() ? "~\(Int(halves)) min" : String(format: "~%.1f min", halves)
    }

    private func speedDisplayLabel(_ speed: BurnSpeed) -> String {
        if speed == .max, model.driveProbe?.detectedDiscFormat == burnFormat, let maxX = model.driveProbe?.maxWriteSpeedX {
            return "Max (\(maxX)×)"
        }
        return speed.label
    }

    private func writeSpeedOptions(probe: DiscProbe?) -> [(BurnSpeed, String)] {
        let fixed = [BurnSpeed.x2, .x4, .x6].filter { option in
            guard let probe else { return option == .x2 }
            if probe.isBDRSRM { return probe.offersFixedSpeed(option) }
            return option.rawValue < (probe.maxWriteSpeedX ?? Int.max)
        }
        let options = fixed.map { ($0, $0.label) }
        if let probe, probe.isBDRSRM, let maximum = probe.maxWriteSpeedX,
           fixed.contains(where: { $0.rawValue == maximum }) { return options }
        return options + [(.max, speedDisplayLabel(.max))]
    }

    /// Keep unavailable selections from silently jumping to maximum speed.
    private func effectiveBurnSpeed(probe: DiscProbe?) -> BurnSpeed {
        let options = writeSpeedOptions(probe: probe).map { $0.0 }
        return options.contains(model.requestedBurnSpeed) ? model.requestedBurnSpeed : (options.first ?? .x2)
    }

    /// Sharpest speed the drive still offers below its max (4×, else 2×) for the bloom banner shortcut.
    private func sharpFallbackSpeed(probe: DiscProbe?) -> BurnSpeed? {
        let available = writeSpeedOptions(probe: probe).map { $0.0 }
        return [BurnSpeed.x4, .x2].first { available.contains($0) }
    }

    private func coerceUnavailableBurnSpeed() {
        let next = effectiveBurnSpeed(probe: model.driveProbe)
        if model.burnSpeed != next { model.burnSpeed = next }
    }

    private func startBurnAtEffectiveSpeed(expectedDrive: OpticalDrive, overrideProject: DiscProject? = nil) {
        guard expectedDrive == model.selectedDrive else { return }
        coerceUnavailableBurnSpeed()
        model.startBurn(overrideProject: overrideProject ?? (usesCalibration ? burnProject : nil),
                        expectedDrive: expectedDrive, calibrationRing: overrideProject != nil, photoTrial: activeTrial)
    }

    private func speedControls(probe: DiscProbe?) -> some View {
        let speeds = writeSpeedOptions(probe: probe)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Write speed").font(.headline)
            Picker("Write speed", selection: Binding(
                get: { speed },
                set: {
                    model.requestedBurnSpeed = $0
                    model.burnSpeed = $0
                }
            )) {
                ForEach(speeds, id: \.0) { option in
                    Text(option.1).tag(option.0)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.large)
            .disabled(burning)
            .help("Start at 2×. Compare the same design at higher speeds before saving a profile.")
        }
    }

    // Draw the written band, including the current stock’s hub and any smart trim.
    private func coverageChoice(_ span: DiscSpan, map: DiscRadialMap) -> some View {
        let selected = model.project.discSpan == span
        let label = Self.coverageLabel(span, format: burnFormat)
        var candidate = burnProject
        candidate.discSpan = span
        let radii = selected ? map.coveredRadiusMm : candidate.radialMap(
            activeOuterRadiusMm: candidate.trimUnusedOuterMargin ? model.cachedActiveOuterRadiusMm : nil
        ).coveredRadiusMm
        let scale = CGFloat(16.0 / BD.outerRadiusMm)
        let inner = CGFloat(radii.lowerBound) * scale
        let outer = CGFloat(radii.upperBound) * scale
        return Button {
            if !selected { model.setDiscSpan(span) }
        } label: {
            VStack(spacing: 8) {
                ZStack {
                    Circle().fill(Color.secondary.opacity(0.12))
                    Circle().strokeBorder(Color.secondary.opacity(0.3))
                    Circle()
                        .stroke(selected ? Theme.accent : Color.secondary, lineWidth: max(1, outer - inner))
                        .frame(width: outer + inner, height: outer + inner)
                    Circle().strokeBorder(Color.secondary).frame(width: 6, height: 6)
                }
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)
                Text(label)
                    .font(.body.weight(selected ? .semibold : .regular))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(selected ? Theme.accent.opacity(0.1) : Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(selected ? Theme.accent : Color.secondary.opacity(0.25), lineWidth: selected ? 2 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(burning)
    }

    private func coverageAndSpeedSection(map: DiscRadialMap, probe: DiscProbe?) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Coverage").font(.headline)
                HStack(spacing: 10) {
                    ForEach(coverageOptions) { span in
                        coverageChoice(span, map: map)
                    }
                }
                .help("How wide a ring of the disc gets written. \(burnFormat.fullCoverageLabel) gives true 1:1 proportions.")
                if model.project.discSpan == .quickRing {
                    Text("The design fits inside the test ring. Choose Full for true proportions.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            speedControls(probe: probe)

            if map.coveredWidthMm < 3.0 && !drive.isVirtual {
                NativeBanner(
                    text: "Written band is only \(String(format: "%.2f", map.coveredWidthMm)) mm wide — too narrow to spot cleanly on the disc. Pick Quick 7 mm, Half 20 mm, or \(burnFormat.fullCoverageLabel).",
                    symbol: "exclamationmark.triangle.fill",
                    tone: .warn
                )
            }
        }
    }

    // MARK: Progressive Disclosure — Advanced Burn, Speed, Trim, Calibration & SCSI

    @ViewBuilder
    private func imageDetails(map: DiscRadialMap) -> some View {
        HStack(spacing: 10) {
            if model.field.parallax != nil {
                Button("Full parallax preview") { showFullParallax = true }
                    .sheet(isPresented: $showFullParallax) { FullParallaxPreview(project: model.project) }
            }
            Spacer()
            Button { model.exportISO() } label: {
                Label("Export .iso…", systemImage: "square.and.arrow.down")
            }
            .disabled(burning)
            .fixedSize()
        }
        .controlSize(.small)
        if let report = model.field.parallax, !report.warning {
            Text(report.summary)
                .font(Theme.caption)
                .foregroundStyle(.secondary)
        }
        RadialDiscMapView(map: map)
            .frame(maxWidth: .infinity, alignment: .leading)
        if drive.isVirtual || model.driveProbe?.bdPolarity != nil || burnFormat != .bdr25 {
            Text(compatibilityHint)
                .font(Theme.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func advancedOptionsDisclosure(map: DiscRadialMap, probe: DiscProbe?) -> some View {
        let activeOuter = model.cachedActiveOuterRadiusMm
        let shear = burnProject.spiralShearTrimDeg
        let shearLimit = !usesCalibration ? 45.0 : max(45.0, abs(shear))
        let shearInt = Int(shear.rounded())
        let warpText = shearInt > 0 ? "+\(shearInt)°" : "\(shearInt)°"
        let cal = BluRaySpiralGeometry.solvedCalibration(preset: burnProject.mediaPreset, shearTrimDeg: shear)
        let shearBinding = Binding<Double>(
            get: { burnProject.spiralShearTrimDeg },
            set: { model.setSpiralShearTrimDeg($0) }
        )

        return QuietDisclosure("Advanced") {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    historyButton
                    Spacer()
                    reviewButton
                }
                Text(viewingGuideText)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                imageDetails(map: map)
                Divider()
                Text("This Mac streams the image to the writer. Queued files need space for a local copy.")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                Toggle("Auto-eject disc when burn completes", isOn: $model.autoEjectAfterBurn)
                    .font(Theme.caption)
                    .disabled(burning)
                Divider()

                // Smart Outer Trim (when Full)
                if model.project.discSpan == .full {
                    smartTrimRow(activeOuter: activeOuter, probe: probe)
                    Divider()
                }

                // Media stock & spiral shear calibration
                FieldGroup("Media Stock") {
                    MediaStockPicker(selection: Binding(
                        get: { burnProject.mediaPreset },
                        set: { model.setMediaPreset($0) }
                    ))
                    .disabled(burning || usesCalibration)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Spiral Straightness Trim: \(warpText)")
                            .font(Theme.labelMedium.monospacedDigit())
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(String(format: "Δr₁ %+.3f µm", cal.deltaR1Um))
                            .font(Theme.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: shearBinding, in: -shearLimit...shearLimit, step: 1)
                        .controlSize(.small)
                        .tint(Theme.accent)
                        .disabled(burning || usesCalibration)
                        .accessibilityLabel("Observed spiral warp in degrees")
                    HStack(spacing: 6) {
                        calibrationStepButton("-5°") { model.setSpiralShearTrimDeg(shear - 5) }
                        calibrationStepButton("-1°") { model.setSpiralShearTrimDeg(shear - 1) }
                        calibrationStepButton("0°") { model.setSpiralShearTrimDeg(0) }
                        calibrationStepButton("+1°") { model.setSpiralShearTrimDeg(shear + 1) }
                        calibrationStepButton("+5°") { model.setSpiralShearTrimDeg(shear + 5) }
                        Spacer()
                        Button {
                            model.previewCalibrationSpokes()
                            dismiss()
                        } label: {
                            Label(model.project.discFormat == .cdr700 ? DiscProject.cdRWCalibrationSpokeTitle : "Preview Spokes", systemImage: "rays")
                        }
                        .controlSize(.small)
                        .disabled(burning)
                        Button { [expectedDrive = drive] in
                            startBurnAtEffectiveSpeed(expectedDrive: expectedDrive, overrideProject: burnProject.calibrationProject())
                        } label: {
                            Label(drive.isVirtual ? "Simulate Spokes" : "Burn Spokes", systemImage: "opticaldisc")
                        }
                        .controlSize(.small)
                        .disabled(burning || !canStartBurn)
                    }
                    .disabled(burning)
                    calibrationCaption(probe: probe)
                    if !usesCalibration {
                        Text("Dial positive trim if radial spokes curve clockwise toward the rim. Saved per media stock.")
                            .font(Theme.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Divider()

                // SCSI & Probe details + Linux fallback
                technicalSection
            }
            .padding(14)
            .studioGroupSurface(cornerRadius: 10)
        }
    }

    private func calibrationCaption(probe: DiscProbe?) -> some View {
        let caption: String
        if drive.isVirtual {
            caption = "Simulate the calibration spokes without writing a disc."
        } else {
            let map = burnProject.calibrationProject().radialMap()
            let size = formatBytes(Int64(map.totalClusters) * Int64(BD.payloadBytesPerCluster))
            let time = Self.durationText(map.estimatedBurnSeconds(speed: speed, probe: probe))
            caption = "Burn calibration spokes only. This uses a blank disc. Your project and files are excluded. \(size) (\(time) to write at \(speedDisplayLabel(speed)))."
        }
        return Text(caption)
            .font(Theme.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func calibrationStepButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(Theme.monoSmall)
            .controlSize(.small)
            .buttonStyle(.bordered)
            .disabled(usesCalibration)
    }

    private func smartTrimRow(activeOuter: Double?, probe: DiscProbe?) -> some View {
        var fullCopy = model.project
        fullCopy.trimUnusedOuterMargin = false
        let untrimmed = fullCopy.radialMap()
        var trimmedCopy = model.project
        trimmedCopy.trimUnusedOuterMargin = true
        let trimmed = trimmedCopy.radialMap(activeOuterRadiusMm: activeOuter)
        let savedClusters = max(0, untrimmed.totalClusters - trimmed.totalClusters)
        let savedGB = Double(Int64(savedClusters) * Int64(BD.payloadBytesPerCluster)) / 1_000_000_000.0
        let savedSec = max(0, untrimmed.estimatedBurnSeconds(speed: speed, probe: probe)
                           - trimmed.estimatedBurnSeconds(speed: speed, probe: probe))

        return VStack(alignment: .leading, spacing: 4) {
            Toggle("Smart Trim Outer Blank Ring", isOn: Binding(
                get: { model.project.trimUnusedOuterMargin },
                set: { model.setTrimUnusedOuterMargin($0) }
            ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(Theme.labelMedium)
                .disabled(burning)
            if savedClusters > 0 {
                Text(String(format: "Stops at r %.1f mm · saves %.1f GB (%@) with exact 1:1 proportions",
                            trimmed.coveredRadiusMm.upperBound, savedGB, Self.durationText(savedSec)))
                    .font(Theme.caption.monospacedDigit())
                    .foregroundStyle(Theme.ok)
            } else {
                Text("Artwork fills to r 58.0 mm · full disc written with exact 1:1 proportions")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var technicalSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SCSI Drive Diagnostics & CLI Fallback")
                .font(Theme.subsectionHeader)
                .foregroundStyle(.secondary)

            Text(drive.detail)
                .font(Theme.monoSmall)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            if model.project.discFormat == .cdr700 {
                NativeBanner(text: CD.effectDescription, symbol: "opticaldisc", tone: .accent)
            } else if model.project.mediaPreset.isDVD {
                NativeBanner(
                    text: "DVD-R uses 0.74 µm tracks (radial rainbow background and softer depth vs BD-R’s jet-black 0.32 µm field). Rotate the disc ~90° under a point LED for best contrast.",
                    symbol: "opticaldisc",
                    tone: .accent
                )
            }

            if let probe = model.driveProbe {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    chip(probe.profileName, ok: probe.isSupportedWritableProfile)
                    chip(probe.isBlank ? "Blank" : "Not blank", ok: probe.isBlank)
                    if probe.isBDRSRM {
                        chip(probe.zeroSpareAreas ? "Zero Spare" : "Spare areas", ok: probe.zeroSpareAreas)
                    }
                    chip("LBA \(probe.trackStartLBA)", ok: probe.trackStartLBA == 0)
                    chip(probe.nwaValid ? "NWA \(probe.nextWritableAddress)" : "No NWA",
                         ok: probe.nwaValid && probe.nextWritableAddress == 0)
                    chip(probe.isSingleLayerCapacity ? (probe.detectedDiscFormat?.shortLabel ?? probe.profileName) : "\(probe.freeBlocks) free sectors",
                         ok: probe.isSingleLayerCapacity)
                    chip(probe.supportsStreamingWrite ? "WRITE(12)" : "WRITE(10)", ok: true)
                    if let maxX = probe.maxWriteSpeedX {
                        chip("Max \(maxX)×", ok: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let p = progress {
                Readout(label: "Laser Radius", value: String(format: "%.3f mm", p.radiusMm))
            }

            let commands = OpticalBurner.linuxFallbackCommands(isoPath: "holodisc.iso", format: model.project.discFormat)
            ForEach([commands.findDrive, commands.xorriso, commands.cdrskin], id: \.self) { line in
                HStack(alignment: .top, spacing: 8) {
                    Text(line)
                        .font(Theme.monoSmall)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(line, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Copy command")
                }
                .padding(8)
                .background(Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
    }

    private func chip(_ text: String, ok: Bool) -> some View {
        StatusPill(text: text, tone: ok ? .ok : .warn)
    }

    // MARK: Footer

    private var footerBar: some View {
        HStack(spacing: 10) {
            if !sessionActive {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer(minLength: 8)
                Button("Add to Queue") {
                    coerceUnavailableBurnSpeed()
                    model.enqueuePrint(useCalibration: manualKey == nil || manualKey != calibrationKey)
                    dismiss()
                }
                .disabled(!model.canEnqueuePrint || activeTrial != nil)
            } else if burning {
                Button(model.burnCancelling ? "Cancelling…" : (drive.isVirtual ? "Cancel Dry Run" : "Cancel Burn"), role: .destructive) {
                    model.cancelBurn()
                }
                .disabled(!model.canCancelBurn)
            }

            if sessionActive { Spacer(minLength: 8) }

            if completed {
                let d = model.burnedDrive ?? drive
                if !d.isVirtual {
                    Button { model.ejectDisc(drive: d) } label: {
                        HStack(spacing: 6) {
                            if model.isEjecting { ProgressView().controlSize(.small) }
                            Label("Eject Disc", systemImage: "eject.fill")
                        }
                    }
                    .disabled(model.isEjecting)
                }
                if model.canAdvanceBurnedTile, let tg = model.project.tileGrid?.normalized, tg.isActive,
                   let next = TileWall.nextPendingTile(in: model.wallTiles, afterCol: tg.activeCol, row: tg.activeRow, cols: tg.cols) {
                    Button("Next Tile (\(next.label))") {
                        model.selectWallTile(col: next.col, row: next.row)
                        model.clearBurnSession()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                }
                Button("Done") {
                    model.clearBurnSession()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .keyboardShortcut(.defaultAction)
            } else if burning {
                Button("Show Queue") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .keyboardShortcut(.cancelAction)
            } else if sessionActive {
                // Cancelled or failed terminal state
                Button("Back to Setup") { model.clearBurnSession() }
                Button("Close") {
                    model.clearBurnSession()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .keyboardShortcut(.cancelAction)
            } else {
                Button { [expectedDrive = drive] in startBurnAtEffectiveSpeed(expectedDrive: expectedDrive) } label: {
                    let tileTag = (model.project.tileGrid?.isActive == true)
                        ? " Tile \(TileWall.label(col: model.project.tileGrid!.activeCol, row: model.project.tileGrid!.activeRow))"
                        : ""
                    Label(drive.isVirtual ? "Simulate\(tileTag)" : "Burn\(tileTag.isEmpty ? " Disc" : tileTag)",
                          systemImage: drive.isVirtual ? "play.circle.fill" : "opticaldisc")
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(!canStartBurn || preflightIssue != nil)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: Completion & Progress

    private func completionCard(_ p: BurnProgress) -> some View {
        let d = model.burnedDrive ?? drive
        let map = model.burnedMap ?? model.project.radialMap()
        return VStack(alignment: .leading, spacing: 8) {
            Readout(label: "Drive", value: d.displayName)
            Readout(label: d.isVirtual ? "Simulated band" : "Physical Band", value: String(format: "r %.1f–%.1f mm (%@)",
                                                          map.coveredRadiusMm.lowerBound,
                                                          map.coveredRadiusMm.upperBound,
                                                          RadialDiscMapView.widthText(map.coveredWidthMm)))
            Readout(label: d.isVirtual ? "Dry run time" : "Burn Time", value: BurnETATracker.formatElapsed(p.elapsedSeconds)
                    + String(format: " · %.1f MB/s avg", p.throughputMBs))
            Text(d.isVirtual
                 ? "Nothing was written to a disc."
                 : (model.burnedViewingInstruction ?? model.project.viewingInstruction))
                .font(Theme.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
            if p.verifiedSectorCount > 0 {
                Readout(label: "Verified sectors", value: String(p.verifiedSectorCount))
            }
            if let result = model.burnedCalibration {
                saveProfileButton(result)
            }
        }
        .padding(14)
        .background(Theme.ok.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Theme.ok.opacity(0.35), lineWidth: 0.75))
    }

    static func etaText(_ p: BurnProgress, receivedAt: Date = Date(), now: Date = Date()) -> String? {
        switch p.stage {
        case .probing, .settingSpeed, .calibrating:
            return "Preparing…"
        case .writing:
            let gap = max(0, now.timeIntervalSince(receivedAt))
            if gap >= BurnETATracker.windowSeconds { return "Waiting for drive…" }
            guard let eta = p.estimatedRemainingSeconds else { return "Estimating ETA…" }
            return BurnETATracker.formatRemaining(gap >= 2 ? eta + gap : eta)
        case .synchronizing, .closingTrack, .finalizing:
            return "Finalizing…"
        case .completed, .cancelled, .failed:
            return nil
        }
    }

    static func statsText(_ p: BurnProgress, receivedAt: Date, now: Date) -> String {
        var elapsed = p.elapsedSeconds
        if [.writing, .synchronizing, .closingTrack, .finalizing].contains(p.stage) {
            elapsed += max(0, now.timeIntervalSince(receivedAt))
        }
        let speed = p.stage == .writing && p.recentThroughputMBs > 0 ? p.recentThroughputMBs : p.throughputMBs
        return String(format: "%d / %d clusters · %.1f MB/s · Elapsed %@", p.clustersWritten, p.totalClusters, speed,
                      BurnETATracker.formatElapsed(elapsed))
    }

    private func progressView(_ p: BurnProgress) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let frac = min(1, max(0, p.fraction))
            let pct = Int((frac * 100).rounded())
            let elapsed: Double = {
                var e = p.elapsedSeconds
                if [.writing, .synchronizing, .closingTrack, .finalizing].contains(p.stage) {
                    e += max(0, context.date.timeIntervalSince(model.burnProgressReceivedAt))
                }
                return e
            }()
            let speed = p.stage == .writing && p.recentThroughputMBs > 0 ? p.recentThroughputMBs : p.throughputMBs

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(p.stage.label)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 8)
                    let rightLabel = Self.etaText(p, receivedAt: model.burnProgressReceivedAt, now: context.date) ?? "\(pct)%"
                    Text(rightLabel)
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .contentTransition(.numericText())
                }
                ProgressView(value: frac).tint(Theme.accent)
                HStack {
                    Text(String(format: "%.1f MB/s", speed))
                    Spacer()
                    Text("\(BurnETATracker.formatElapsed(elapsed)) elapsed")
                }
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                if let start = p.nominalStartKBs, let end = p.nominalEndKBs {
                    Text("Nominal write rates · \(start)–\(end) kB/s").font(Theme.caption)
                }
                if p.usedWrite10Fallback {
                    Text("Drive has no WRITE(12) streaming; using WRITE(10).")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.warn)
                }
            }
        }
        .padding(.top, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension BurnSheetView {
    private var trialKey: DriveCalibrationKey? {
        guard canStartBurn, model.driveProbe?.isBlank == true else { return nil }
        return calibrationKey
    }

    private var setupHint: String {
        if speed == .max { return "Choose a fixed write speed." }
        if trialKey != nil { return "Match the project’s media preset to the test disc first." }
        return "Select your burner and load a matching blank BD-R."
    }

    var driveCalibrationView: some View {
        VStack(spacing: 0) {
            Text("Drive Calibration")
                .font(.system(size: 17, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            CalibrationSteps(current: readyTest != nil ? 1 : (pendingFit != nil || activeTrial != nil ? 3 : (guidance != nil || photoRequest != nil ? 2 : 0)))
                .padding(.horizontal, 20).padding(.bottom, 12)
            Divider()
            if let readyTest {
                testConfirmation(readyTest)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if preparation == nil && (showingTest || pendingFit != nil || activeTrial != nil) {
                            Text(showingTest ? "Prepare the five-ring test" : "Review the correction")
                                .font(.headline)
                            Text(showingTest
                                 ? "Select your burner, insert a blank 25 GB HTL BD-R and choose a fixed speed."
                                 : "Use the same drive, disc stock and speed as the test.")
                            Group {
                                drivePickerRow
                                if !drive.isVirtual { readinessBanner }
                                speedControls(probe: model.driveProbe)
                            }
                            .disabled(preparation != nil)
                        }
                        calibrationPanel
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                if showingTest && preparation == nil {
                    prepareTestAction
                        .padding(.horizontal, 20)
                        .padding(.top, 14)
                }
                HStack {
                    Spacer()
                    Button(enteredFromBurn ? "Back to Burn Disc" : "Done") {
                        preparation = nil
                        if enteredFromBurn { model.showingDriveCalibration = false }
                        else { dismiss() }
                    }
                    .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            }
        }
        .task(id: preparation?.id) {
            if let preparation { await prepareDriveTest(preparation) }
        }
        .onChange(of: calibrationKey) { _, _ in preparation = nil; readyTest = nil }
        .onChange(of: model.selectedDrive.id) { _, _ in preparation = nil; readyTest = nil }
        .onDisappear { preparation = nil; readyTest = nil }
    }

    @ViewBuilder
    var calibrationPanel: some View {
        if model.project.discFormat == .bdr25 {
            VStack(alignment: .leading, spacing: 12) {
                if let activeTrial {
                    Text("This burn only · \(Int(activeTrial.trim))°").foregroundStyle(Theme.accent)
                    Text("Check the print before saving. Your project stays unchanged.")
                    Button("Remove correction") { trial = nil }
                } else {
                    if let guidance {
                        guidePanel(guidance)
                    } else if showingTest {
                        calibrationTestGuide
                        if preparation == nil {
                            Button("Back") { showingTest = false }.buttonStyle(.bordered)
                        }
                    } else if let fit = pendingFit {
                        Text(fit.summary)
                        Text("Suggested correction · \(fit.degrees)°").font(Theme.labelMedium)
                        if let key = trialKey,
                           let choice = DriveCalibration(key: key, stock: model.project.mediaPreset, trial: fit) {
                            Text("\(key.product) · \(key.mediaID) · \(key.speedX)×")
                            Text("Use only if these match your test.")
                            Button("Use \(fit.degrees)° for this burn") {
                                guard key == trialKey, choice.preset == model.project.mediaPreset else { return }
                                trial = choice
                                pendingFit = nil
                                model.showingDriveCalibration = false
                            }
                        } else {
                            Text(setupHint)
                        }
                        Button("Import another photo…") { chooseTrialPhoto() }
                        Button("Back") { pendingFit = nil }.buttonStyle(.bordered)
                    } else if photoRequest != nil {
                        ProgressView("Reading photo…")
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Find the straightest bars").font(.title2.bold())
                            Text("The test writes five groups of bars on one BD-R. The straightest group tells you which setting to use.")
                        }
                        FiveRingDiagram().frame(height: 172).padding(.vertical, 4)
                        HStack(spacing: 12) {
                            Button { showingTest = true } label: {
                                Text("Start with a blank disc").frame(maxWidth: .infinity, minHeight: 28)
                            }.buttonStyle(.borderedProminent)
                            Button { guideTo("start") } label: {
                                Text("I already burned a disc").frame(maxWidth: .infinity, minHeight: 28)
                            }.buttonStyle(.bordered)
                        }
                    }
                }
                if let key = trialKey, activeTrial == nil, !showingTest, guidance == nil, pendingFit == nil, photoRequest == nil {
                    calibrationProfiles(key)
                }
            }
            .font(.body)
            .fixedSize(horizontal: false, vertical: true)
            .padding(18)
            .background(Theme.panelRaised, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    @ViewBuilder
    func calibrationProfiles(_ key: DriveCalibrationKey) -> some View {
        if let profile = DriveCalibration.lookup(key, in: calibrationData, for: model.project.mediaPreset) {
            HStack {
                Text("\(profile.preset.label) · \(Int(profile.trim))° · \(key.speedX)× · \(key.mediaID)")
                    .font(Theme.labelMedium)
                Spacer()
                Button(usesCalibration ? "Use project settings" : "Use saved settings") {
                    manualKey = usesCalibration ? key : nil
                }
                Button("Forget profile") {
                    calibrationData = profile.updating(calibrationData, confirmedVisible: false)
                    manualKey = nil
                }
            }
            if usesCalibration {
                Text("Settings apply only to this burn. Your project is unchanged.")
            }
        }
        if DriveCalibration.lookup(key, in: calibrationData, for: model.project.mediaPreset) == nil,
           DriveCalibration.edgeCorrection(key, project: model.project) != nil {
            HStack {
                Text("Camera suggestion · −10° · BP71N · 2×")
                Spacer()
                Button(usesCalibration ? "Use project settings" : "Camera suggestion") {
                    manualKey = usesCalibration ? key : nil
                }
            }
        }
    }

    private var prepareTestAction: some View {
        let key = trialKey
        let stock = key.flatMap { BluRayMediaPreset.matching(mediaID: $0.mediaID) }
        return VStack(spacing: 8) {
            if let key, let stock {
                Text("\(stock.label) · \(key.speedX)× · 9 GiB free space required")
            } else if let key {
                Text(BluRayMediaPreset.batchHint(mediaID: key.mediaID) ?? "No verified preset for this disc.")
            } else {
                Text(setupHint)
            }
            Button {
                guard let key, key == trialKey, stock != nil, preparation == nil else { return }
                preparation = TestPreparation(key: key, driveID: model.selectedDrive.id)
            } label: {
                Label("Prepare five-ring test…", systemImage: "opticaldisc")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(stock == nil)
            Text("Preparation won’t write to the disc. You’ll confirm before burning.")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    var calibrationTestGuide: some View {
        if let preparation {
            FiveRingDiagram().frame(height: 190)
            HStack {
                ProgressView(preparation.progress)
                Button("Cancel") { self.preparation = nil }
            }
            Text("Preparing the five-ring test. Your disc is untouched.")
        } else if let key = trialKey {
            Text("After the burn, tilt the disc under one white LED. Look for five groups of spokes.")
            QuietDisclosure("Advanced") {
                VStack(alignment: .leading, spacing: 8) {
                    Button("Choose test ISO…") { chooseDriveTest(key) }
                    #if HOLODISC_NIGHTLY
                    QuietDisclosure("Reference lines") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("node holodisc-nightly.mjs reference-lines --out reference.iso").textSelection(.enabled)
                            Text("Burn this ISO to a blank HTL BD-R. Open the photo in Reference Lines.html.")
                        }.font(Theme.labelMedium)
                    }
                    #endif
                    if key.mediaID == "CMCMAG BA5" {
                        QuietDisclosure("Full parallax · CMCMAG BA5") {
                            VStack(alignment: .leading, spacing: 8) {
                                #if HOLODISC_NIGHTLY
                                Text("node holodisc-nightly.mjs experimental-ba5 --calibration --out controls.iso")
                                Text("node holodisc-nightly.mjs experimental-ba5 --input recipe.json --slip-um-per-turn N --shear \(burnProject.spiralShearTrimDeg) --light radial --out radial.iso")
                                #else
                                Text("npm run holodisc -- full-parallax --calibration --out controls.iso")
                                Text("npm run holodisc -- full-parallax --input recipe.json --slip-um-per-turn N --shear \(burnProject.spiralShearTrimDeg) --out full.iso")
                                #endif
                                Button("Choose full parallax ISO…") { chooseDriveTest(key, fullParallax: true) }
                            }
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let stock = BluRayMediaPreset.matching(mediaID: key.mediaID) {
                        QuietDisclosure("Create ISO in Terminal") {
                            Text("npm run holodisc -- drive-test --stock \(stock.rawValue) --out test.iso")
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }

    private func prepareDriveTest(_ request: TestPreparation) async {
        defer { if preparation?.id == request.id { preparation = nil } }
        let worker = Task.detached(priority: .userInitiated) {
            try PreparedDriveTest.prepare(key: request.key, driveID: request.driveID, progress: request.progress)
        }
        do {
            let prepared = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, preparation?.id == request.id else { return }
            guard model.showingDriveCalibration, !sessionActive,
                  request.key == trialKey, request.driveID == model.selectedDrive.id else { return }
            readyTest = prepared
        } catch {
            guard !Task.isCancelled, preparation?.id == request.id else { return }
            NSAlert(error: error).runModal()
        }
    }

    private func reportButton(_ progress: BurnProgress, rings: Bool = false) -> some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        return BurnReportButton(
            entry: model.burnHistory.entries.first { $0.id == model.activeHistoryID },
            fallback: progress.compatibilityReport(version: version, speed: speed),
            failed: progress.stage != .completed, rings: rings
        )
    }

    private func copyBurnDetailsButton(_ progress: BurnProgress) -> some View {
        Button(copiedDetails ? "Copied" : "Copy burn details") {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
            let report = model.burnHistory.entries.first(where: { $0.id == model.activeHistoryID })?.report
                ?? progress.compatibilityReport(version: version, speed: speed)
            NSPasteboard.general.clearContents()
            copiedDetails = NSPasteboard.general.setString(report, forType: .string)
        }
        .controlSize(.large)
        .help("Copies drive, disc, speed and status. No project names or file paths.")
    }

    private func inspectionView(_ test: DriveTestImage, progress: BurnProgress) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            CalibrationSteps(current: selectedBars == 0 ? 2 : 3)
            if inspection == .compare {
                Text("Choose the straightest group").font(.title2.bold())
                InspectionExamples(compare: true)
                Text("Count the bars in that group, not the rings. If every group bends, leave the profile unsaved.")
                if test.verificationTrim != nil {
                    Text("Check the six extra bars between groups 1 and 2. Leave the profile unsaved if they curve.")
                }
                HStack(spacing: 8) {
                    ForEach(1...(test.verificationTrim == nil ? 5 : 6), id: \.self) { count in
                        Button {
                            selectedBars = count
                        } label: {
                            VStack {
                                CalibrationBars(count: count, bent: false).frame(width: 42, height: 32)
                                Text(count == 1 ? "1 bar" : "\(count) bars")
                            }.frame(maxWidth: .infinity).padding(.vertical, 5)
                        }
                        .buttonStyle(.bordered)
                        .tint(selectedBars == count ? Theme.accent : Color.secondary)
                        .accessibilityAddTraits(selectedBars == count ? .isSelected : [])
                    }
                }.disabled(photoRequest != nil)
                if test.verificationTrim == nil {
                    DisclosureGroup("Or import a photo") { photoPanel.padding(.top, 6) }
                }
                if let result = test.result(after: progress.stage, bars: selectedBars == -1 ? (photo?.bars ?? 0) : selectedBars,
                                            photo: selectedBars == -1 ? photo : nil) {
                    Divider()
                    Text("Group \(selectedBars == -1 ? (photo?.bars ?? 0) : selectedBars) · \(Int(result.trim))°").font(.headline)
                    saveProfileButton(result, sixBars: selectedBars == 6)
                }
            } else {
                Text("Check the shiny side").font(.title2.bold())
                Text("Take the disc out. Tilt it under one small white LED and rotate it slowly.")
                InspectionExamples(extraBars: test.verificationTrim != nil)
                if inspection == .rings {
                    Text("Move the light to one side and tilt the same disc again. Still only circles? Keep this disc. Don’t save or burn again.")
                    if !drive.isVirtual {
                        HStack(spacing: 12) {
                            reportButton(progress, rings: true)
                            copyBurnDetailsButton(progress)
                        }
                    }
                } else {
                    Text("Look for five groups of short bars, like spokes on a wheel.")
                }
                HStack(spacing: 12) {
                    Button { inspection = .compare } label: {
                        Text("I see the bars").frame(maxWidth: .infinity, minHeight: 28)
                    }.buttonStyle(.borderedProminent)
                    if inspection == .look {
                        Button { inspection = .rings } label: {
                            Text("I only see circles").frame(maxWidth: .infinity, minHeight: 28)
                        }.buttonStyle(.bordered)
                    }
                }.controlSize(.large)
            }
            if inspection != .look {
                Button("Back") {
                    photoRequest = nil
                    photo = nil
                    selectedBars = 0
                    inspection = .look
                }.buttonStyle(.bordered)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    var photoPanel: some View {
        Button("Import photo…") { chooseDiscPhoto() }
            .disabled(photoRequest != nil)
        Text("Straight-on, square photo · 640 px minimum · Crop to rim")
            .font(Theme.caption).fixedSize(horizontal: false, vertical: true)
        if let photo {
            Text("Camera suggestion · \(photo.bars) · \(Int((photo.confidence * 100).rounded()))%")
            Text("Check the suggested group under a light before saving.").font(Theme.caption)
        }
    }

    private func guideTo(_ page: String, issue: String? = nil) {
        pendingFit = nil
        showingTest = false
        photoIssue = issue
        guidePage = page
        guideEntry = model.burnHistory.entries.first {
            (page == "failed" && $0.summary.hasPrefix("Failed ·")) ||
            (page == "still" && $0.format == .bdr25 && $0.summary.hasPrefix("Completed ·"))
        }
        guidance = DrivePhoto.guide(page, report: guideEntry?.report ?? "")
        if guidance == nil {
            NSAlert(error: BurnError.sourceUnreadable("Calibration guide unavailable.")).runModal()
        }
    }

    private func guidePanel(_ step: DrivePhoto.Guidance) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if let entry = guideEntry {
                QuietDisclosure((guidePage == "failed" ? "Last failed burn" : "Last completed BD-R") + " · " + entry.date.formatted()) {
                    Text(entry.report).textSelection(.enabled)
                }
            }
            if let photoIssue { Text(photoIssue) }
            if guidePage == "start" || guidePage == "rings" {
                InspectionExamples()
                if guidePage == "start" { Text("Tilt the shiny side under one small white LED. Rotate the disc slowly.") }
            } else if guidePage == "spokes" || guidePage == "retake" {
                FiveRingDiagram().frame(height: 155)
                    .overlay { Image(systemName: "viewfinder").resizable().frame(width: 165, height: 165).foregroundStyle(Theme.accent) }
                    .padding(.vertical, 8)
            }
            Text(step.prompt).font(.headline)
            if guidePage == "still" || guidePage == "failed" {
                BurnReportButton(entry: nil, failed: guidePage == "failed", rings: guidePage == "still",
                                 candidates: model.burnHistory.entries.filter { entry in
                    guidePage == "failed" ? entry.summary.hasPrefix("Failed ·")
                        : entry.format == .bdr25 && entry.summary.hasPrefix("Completed ·")
                })
            }
            ForEach(step.actions.filter { guidePage != "start" || $0.id != "check" }, id: \.id) { action in
                Button(action.label) {
                    switch action.id {
                    case "photo": chooseTrialPhoto()
                    case "check": guidance = nil; showingTest = true
                    default: guideTo(action.id)
                    }
                }
            }
            Button("Back") {
                if guidePage == "start" { guidance = nil } else { guideTo("start") }
            }.buttonStyle(.bordered)
        }
    }

    func chooseTrialPhoto() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.image]
        picker.allowsMultipleSelection = false
        guard picker.runModal() == .OK, let url = picker.url else { return }
        let request = UUID()
        guidance = nil
        showingTest = false
        pendingFit = nil
        photoRequest = request
        Task { @MainActor in
            defer { if photoRequest == request { photoRequest = nil } }
            do {
                let fit = try await Task.detached(priority: .userInitiated) { try DrivePhoto.trial(url) }.value
                guard request == photoRequest, !sessionActive, model.project.discFormat == .bdr25 else { return }
                pendingFit = fit
            } catch {
                if request == photoRequest { guideTo("retake", issue: error.localizedDescription) }
            }
        }
    }

    func chooseDiscPhoto() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.allowedContentTypes = [.image]
        guard picker.runModal() == .OK, let url = picker.url else { return }
        let request = UUID()
        photoRequest = request
        photo = nil
        selectedBars = 0
        Task { @MainActor in
            defer { if photoRequest == request { photoRequest = nil } }
            do {
                let suggestion = try await Task.detached(priority: .userInitiated) {
                    try DrivePhoto.analyze(url)
                }.value
                guard photoRequest == request, completed else { return }
                photo = suggestion
                selectedBars = -1
            } catch let report as DrivePhoto.OutsideSweep where report.trial != nil {
                guard photoRequest == request, let fit = report.trial else { return }
                let alert = NSAlert()
                alert.messageText = "Outside the test range · \(fit.degrees)°"
                alert.informativeText = "In Burn Disc, select the same stock and speed, then choose Import photo to try the correction once."
                alert.runModal()
            } catch {
                if photoRequest == request { NSAlert(error: error).runModal() }
            }
        }
    }

    func chooseDriveTest(_ key: DriveCalibrationKey, fullParallax: Bool = false) {
        let driveID = model.selectedDrive.id
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.allowedContentTypes = [UTType(filenameExtension: "iso") ?? .data]
        guard picker.runModal() == .OK, let url = picker.url else { return }
        do {
            let image = try DriveTestImage(url: url, key: key, driveID: driveID, fullParallax: fullParallax)
            confirmDriveTest(image)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func testConfirmation(_ prepared: PreparedDriveTest) -> some View {
        let image = prepared.image
        let key = image.key
        return VStack(spacing: 14) {
            FiveRingDiagram().frame(maxHeight: 230)
            Text("Burn calibration disc?").font(.title2.bold())
            Text("Five-ring test · 8 GiB · \(image.stock.label)")
            Text("\(key.vendor) \(key.product) · \(key.revision) · \(key.mediaID) · \(key.speedX)×")
            Text("This permanently uses one blank BD-R. Your project will not be burned.")
            Button {
                guard readyTest === prepared, model.showingDriveCalibration, !sessionActive,
                      key == trialKey, image.driveID == model.selectedDrive.id else { return }
                readyTest = nil
                model.startDriveTest(image, prepared: prepared)
            } label: {
                Label("Burn test disc", systemImage: "opticaldisc")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(key != trialKey || image.driveID != model.selectedDrive.id)
            Button("Cancel") { readyTest = nil }.keyboardShortcut(.cancelAction)
        }
        .multilineTextAlignment(.center)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    func confirmDriveTest(_ image: DriveTestImage) {
        let key = image.key
        let url = image.url
        guard model.showingDriveCalibration, !sessionActive, key == trialKey,
              image.driveID == model.selectedDrive.id else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch image.kind {
        case .calibration: alert.messageText = "Burn calibration disc?"
        case .registration: alert.messageText = "Burn registration test?"
        case .parallax: alert.messageText = "Burn full parallax disc?"
        #if HOLODISC_NIGHTLY
        case .reference: alert.messageText = "Burn reference lines?"
        case .radial: alert.messageText = "Burn full parallax disc?"
        #endif
        }
        let size = ByteCountFormatter.string(fromByteCount: Int64(image.clusters * BD.payloadBytesPerCluster),
                                             countStyle: .binary)
        alert.informativeText = """
        \(url.lastPathComponent) · \(size) · \(image.stock.label)
        \(key.vendor) \(key.product) · \(key.revision) · \(key.mediaID) · \(key.speedX)×

        This writes the selected image to one blank BD-R. Your project will not be burned.
        """
        if let check = image.verificationTrim {
            alert.informativeText += "\n\nSix check bars at \(check)°"
        }
        #if HOLODISC_NIGHTLY
        if let tip = image.kind.viewingInstruction { alert.informativeText += "\n\n" + tip }
        #endif
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Burn ISO")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        guard !Task.isCancelled, model.showingDriveCalibration, !sessionActive,
              key == trialKey, image.driveID == model.selectedDrive.id else { return }
        model.startDriveTest(image, prepared: nil)
    }

    @ViewBuilder
    func saveProfileButton(_ profile: DriveCalibration, sixBars: Bool = false) -> some View {
        if profile == DriveCalibration.lookup(profile.key, in: calibrationData) {
            Label("Saved for this drive, firmware, disc stock and speed.", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.ok)
            Text("Use a fresh matching disc for your artwork.")
        } else {
            Button("Save profile") {
                let alert = NSAlert()
                alert.messageText = "Save profile"
                alert.informativeText = "\(profile.key.product) · \(profile.key.revision) · \(profile.key.mediaID) · \(profile.key.speedX)×\n\(profile.preset.label) · \(Int(profile.trim))°"
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: sixBars ? "All six bars are straight" : "I saw a clear image with these settings")
                guard alert.runModal() == .alertSecondButtonReturn else { return }
                calibrationData = profile.updating(calibrationData, confirmedVisible: true)
                manualKey = nil
            }
        }
    }
}


// Diagram of the expected test layout, independent of the user's artwork.
private struct FiveRingDiagram: View {
    var extraBars = false
    var ringsOnly = false

    var body: some View {
        Canvas { context, size in
            let radius = min(size.width, size.height) * 0.49
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: radius / 60, y: radius / 60)
            func circle(_ r: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r))
            }
            let surface = Gradient(colors: [.cyan, .indigo, .pink, .orange, .cyan])
            context.stroke(circle(34), with: .conicGradient(surface, center: .zero), lineWidth: 51)
            context.stroke(circle(34), with: .color(.black.opacity(0.79)), lineWidth: 50)
            context.stroke(circle(8), with: .color(.white.opacity(0.6)), lineWidth: 0.7)
            for i in 0..<5 {
                context.stroke(circle(24.4 + CGFloat(i) * 0.8), with: .color(.white.opacity(0.85)), lineWidth: 0.45)
            }
            guard !ringsOnly else { return }
            for group in 0..<(extraBars ? 6 : 5) {
                let center = (group == 5 ? 0.5 : Double(group)) * 2 * Double.pi / 5
                for bar in 0...group {
                    var beam = context
                    beam.rotate(by: .radians(center + (Double(bar) - Double(group) / 2) * 0.075))
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: -30.4))
                    path.addLine(to: CGPoint(x: 0, y: -39.5))
                    beam.stroke(path, with: .color(.white), lineWidth: 1.15)
                }
            }
        }
        .accessibilityLabel(ringsOnly ? "Only circles" : "Five-ring BD-R test")
    }
}

private struct CalibrationSteps: View {
    let current: Int
    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<4, id: \.self) { i in
                VStack(spacing: 6) {
                    Text(["Prepare", "Burn", "Inspect", "Save"][i])
                        .fontWeight(current == i ? .bold : .regular)
                    Capsule().fill(current == i ? Theme.accent : Color.secondary.opacity(0.2)).frame(height: 3)
                }.frame(maxWidth: .infinity)
                    .accessibilityAddTraits(current == i ? .isSelected : [])
            }
        }
    }
}

private struct CalibrationBars: View {
    let count: Int
    let bent: Bool
    var body: some View {
        Canvas { context, size in
            let unit = min(size.width / 7, size.height / 6)
            for i in 0..<count {
                let x = size.width / 2 + (CGFloat(i) - CGFloat(count - 1) / 2) * unit
                var line = Path()
                line.move(to: CGPoint(x: x, y: size.height * 0.9))
                line.addQuadCurve(to: CGPoint(x: x, y: size.height * 0.1),
                                  control: CGPoint(x: x + (bent ? unit * 2.7 : 0), y: size.height / 2))
                context.stroke(line, with: .foreground, lineWidth: unit * 0.42)
            }
        }.accessibilityHidden(true)
    }
}

private struct InspectionExamples: View {
    var compare = false
    var extraBars = false
    var body: some View {
        HStack(spacing: 10) {
            ForEach([false, true], id: \.self) { second in
                VStack(spacing: 6) {
                    if compare {
                        CalibrationBars(count: 3, bent: second).frame(height: 78)
                    } else {
                        FiveRingDiagram(extraBars: extraBars, ringsOnly: second).frame(height: 135)
                    }
                    Text(compare ? (second ? "Curved" : "Straight") : (second ? "Only circles" : "Bars visible"))
                        .font(.headline)
                }.padding(10).frame(maxWidth: .infinity)
                    .foregroundStyle(.white)
                    .background(Color(red: 0.055, green: 0.075, blue: 0.13), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}
