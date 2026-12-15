import AppKit
#if HOLODISC_MONOREPO_FEEDBACK
import CosmoFeedbackCore
#endif
import HoloDiscCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum CameraAxisLock: String, CaseIterable, Identifiable {
    case free
    case horizontalOnly
    case verticalOnly
    case locked

    var id: String { rawValue }

    var label: String {
        switch self {
        case .free: "Free Orbit"
        case .horizontalOnly: "Horizontal Only (Spin)"
        case .verticalOnly: "Vertical Only (Tilt)"
        case .locked: "Lock Camera"
        }
    }

    var symbol: String {
        switch self {
        case .free: "camera"
        case .horizontalOnly: "arrow.left.and.right"
        case .verticalOnly: "arrow.up.and.down"
        case .locked: "lock.fill"
        }
    }

    var tooltip: String {
        switch self {
        case .free: "Camera Axis"
        case .horizontalOnly: "Horizontal Only"
        case .verticalOnly: "Vertical Only"
        case .locked: "Camera Locked"
        }
    }
}

enum StudioMode: String, CaseIterable, Identifiable {
    case design, animate, mixtape
    var id: String { rawValue }
    var label: String {
        switch self {
        case .design: "Design"
        case .animate: "Motion"
        case .mixtape: "Files"
        }
    }
    var symbol: String {
        switch self {
        case .design: "paintbrush.pointed"
        case .animate: "film.stack"
        case .mixtape: "folder"
        }
    }
}

/// Explicit binocular eye selector for previewing `.stereoParallax3D` on the Metal bench.
enum StereoEyePreview: String, CaseIterable, Identifiable {
    case left, center, right
    var id: String { rawValue }
    var label: String {
        switch self {
        case .left: "L"
        case .center: "0°"
        case .right: "R"
        }
    }
    var help: String {
        switch self {
        case .left: "Preview left-eye stereo view"
        case .center: "Center view (orbit gently to scrub stereo parallax)"
        case .right: "Preview right-eye stereo view"
        }
    }
}

/// Where the open project is in its save cycle (window title and HUD).
enum SaveState: Equatable {
    /// Changed since the last write, or never written.
    case idle
    case saving
    case saved(Date)
    case failed(String)
}

/// App state for the HoloDisc studio. UI-isolated; geometry, field projection
/// and the tilt-animation solve run off the main actor on value snapshots.
@MainActor
@Observable
final class StudioModel {
    static let shared = StudioModel()

    var mode: StudioMode = .design {
        didSet {
            if mode != oldValue {
                inspectorTab = .inspector
            }
            if mode != .design {
                stereoEyePreview = .center
            }
            if mode != .animate {
                rocking = false
                render.tiltDeg = 0
            }
        }
    }

    private static func makeFreshProject() -> DiscProject {
        var p = DiscProject.starter()
        p.discSpan = .full
        p.renderStyle = .stereoParallax3D
        p.stereoViewPreset = .continuousFullBand8
        p.views = 8
        p.layers = p.layers.map { p.fittingParallax($0) }
        p.spiralShearTrimDeg = SpiralCalibrationStore.shearTrimDeg(for: p.mediaPreset)
        return p
    }

    /// Starts on the full 34 mm data zone in True 3D Stereo so a real burn has genuine binocular
    /// depth out of the box (initial value: no didSet, so no spurious undo step).
    var project: DiscProject = StudioModel.makeFreshProject() {
        didSet {
            if !suppressNextEqualityCheck {
                guard project != oldValue else { return }
            }
            // Opening a document is not an edit: no undo step, nothing to save.
            if !adoptingDocument {
                recordHistory(oldValue)
                projectDidChange()
            }
            if !suppressNextRecompute {
                scheduleRecompute()
            }
        }
    }

    @ObservationIgnored private var suppressNextEqualityCheck = false
    @ObservationIgnored private var suppressNextRecompute = false

    // MARK: Document (auto-save, Open / Save, recents)

    /// The `.holodisc` package this session saves into. Nil for an unnamed
    /// project, which auto-saves to `Projects/Autosave.holodisc`.
    private(set) var currentDocumentURL: URL?
    private(set) var lastSavedAt: Date?
    private(set) var saveState: SaveState = .idle
    /// The project has changes that are not on disk yet.
    private(set) var hasUnsavedChanges = false
    /// Open Recent, newest first.
    private(set) var recentProjects: [URL] = []
    /// Saved `.holodisc` projects shown in the Home menu, newest first.
    private(set) var savedProjects: [SavedProjectSummary] = []
    /// Whether the minimal starting Home menu is currently shown.
    var showHome = true

    /// Owns the save rules: one write at a time, the autosave slot, the
    /// archive. The properties above mirror it for the views.
    @ObservationIgnored private let session: ProjectSession
    /// Remembers the last document between launches. Nil when the data
    /// folder is redirected (tests, `--verify`), so such a run never reads
    /// or changes what the real app reopens.
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private nonisolated(unsafe) var autosaveTask: Task<Void, Never>?
    /// Counts the documents shown, so a late "Saving…" notice or async import
    /// of a document that is no longer open is dropped.
    @ObservationIgnored private var documentToken = 0
    /// Counts Open / New requests, so an older slow Open cannot overwrite a
    /// newer Open or New Project.
    @ObservationIgnored private var openRequestID: UInt64 = 0
    @ObservationIgnored private var adoptingDocument = false
    static let lastDocumentKey = "lastDocumentPath"
    static let autosaveDelay: Duration = .milliseconds(600)

    var layerSelection = LayerSelection()
    var selection: UUID? {
        get { layerSelection.primaryID }
        set { layerSelection.selectOnly(newValue) }
    }
    var render = DiscRenderSettings()
    var stereoEyePreview: StereoEyePreview = .center
    private(set) var stereoEyeAngles: (left: Double, center: Double, right: Double) = (5.3, 0.0, -5.3)
    // Only the artwork guides observe the live angle. Keep the saved camera,
    // inspector and project history independent of the Metal frame clock.
    var playbackOffsetDeg = 0.0
    var displayedRender: DiscRenderSettings {
        var pose = render
        pose.spinDeg = (pose.spinDeg + playbackOffsetDeg).truncatingRemainder(dividingBy: 360)
        return pose
    }
    var spinning = false {
        didSet {
            if oldValue && !spinning && playbackOffsetDeg != 0 {
                render.spinDeg = displayedRender.spinDeg
                playbackOffsetDeg = 0
            }
        }
    }
    var rocking = false
    var snapEnabled = true
    var showGuides = true
    var referenceGuideImage: NSImage?
    var referenceGuideName: String?
    var referenceGuideOpacity: Double = 0.42
    var referenceGuideRotationDeg: Double = 0
    var showReferenceGuide = true
    var viewingPreset: ViewingConfigurationPreset = .benchDefault
    var showBowtieGuide = false
    /// Live snap result while a layer is dragged on the disc.
    var activeSnap: PolarSnapResult?
    private(set) var field: HologramField = .blank()
    /// Per-layer placed 3-D overlay meshes with cache identities for zero-copy GPU uploads.
    private(set) var placedPreviewLayers: [MultiviewProjector.PlacedLayerMesh] = []
    /// Merged 3-D preview geometry computed lazily for thumbnails / snapshot QA (never on the hot drag path).
    var preview: TriangleMesh {
        TriangleMesh.merged(placedPreviewLayers.map(\.mesh))
    }
    /// Overlay geometry per animation frame (empty for static 3-D).
    private(set) var framePreviews: [TriangleMesh] = []
    /// Bumped when the 3-D overlay geometry changes (cheap mesh re-upload).
    private(set) var meshVersion = 0
    /// Bumped when the hologram field changes (texture re-upload).
    private(set) var fieldVersion = 0
    var sceneVersion: Int { meshVersion &+ fieldVersion }
    /// True while `field` is the coarse interactive draft.
    private(set) var isFieldDraft = false
    private(set) var isComputing = false
    /// Cached outer active radius of `field`, updated off the main thread whenever `field` changes.
    private(set) var cachedActiveOuterRadiusMm: Double?
    /// Project snapshot the current full-resolution `field` was computed from.
    private var fullFieldSnapshot: DiscProject?

    // MARK: Session print queue

    #if HOLODISC_NIGHTLY
    private static let burnHistoryKey = "Nightly.BurnHistory.v1"
    #else
    private static let burnHistoryKey = "BurnHistory.v1"
    #endif
    private(set) var burnHistory = BurnHistory()
    private(set) var activeHistoryID: UUID?

    func rateBurn(_ id: UUID, _ feedback: BurnHistory.Feedback?) {
        burnHistory.rate(id, feedback)
        defaults?.set(burnHistory.data, forKey: Self.burnHistoryKey)
    }

    func clearBurnHistory() {
        burnHistory = BurnHistory()
        activeHistoryID = nil
        defaults?.removeObject(forKey: Self.burnHistoryKey)
    }

    private var queue = PrintQueue()
    @ObservationIgnored private nonisolated(unsafe) var printCheck: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var filePreparation: Task<Void, Never>?
    private(set) var isCheckingPrint = false
    var printQueueVisible = false {
        didSet {
            guard oldValue != printQueueVisible else { return }
            if !printQueueVisible { invalidatePrintCheck() }
            else { pollQueue() }
        }
    }

    var printQueue: [PrintQueueItem] { queue.items }
    var printCountdown: Int? { queue.seconds }
    var canEnqueuePrint: Bool { queue.canAppend }
    var canAutoPrint: Bool {
        monitoringConnectedDrive && printQueue.first?.matches(selectedDrive) == true
    }
    var autoPrint: Bool {
        get { queue.automatic }
        set {
            invalidatePrintCheck()
            queue.setAutomatic(newValue && canAutoPrint)
            if queue.automatic { pollQueue() }
        }
    }

    var canStartNextPrint: Bool {
        guard !isBurnActive, !isEjecting, !isCheckingPrint, printCountdown == nil,
              !isProbingDrive, let head = printQueue.first, head.prepared else { return false }
        if head.drive.isVirtual { return selectedDrive.isVirtual }
        guard monitoringConnectedDrive, head.matches(selectedDrive), let driveProbe else { return false }
        return head.accepts(driveProbe)
    }

    var automaticPauseReason: String? {
        guard autoPrint, let head = printQueue.first, head.matches(selectedDrive),
              let driveProbe, head.accepts(driveProbe) else { return nil }
        return head.automaticPauseReason(driveProbe, currentCalibration: savedDriveCalibration)
    }

    var printQueueStatus: String {
        guard let head = printQueue.first else { return "Queue empty" }
        guard head.prepared else { return "Preparing files" }
        if isCheckingPrint { return "Checking disc" }
        if head.drive.isVirtual { return selectedDrive.isVirtual ? "Ready" : "Select the queued drive" }
        guard monitoringConnectedDrive, head.matches(selectedDrive) else { return "Select the queued drive" }
        if let reason = driveProbe?.notReadyReason { return reason }
        guard let driveProbe, head.compatible(driveProbe) else {
            return "Insert a blank disc"
        }
        guard head.accepts(driveProbe) else { return "Check write speed" }
        if automaticPauseReason != nil { return "Auto paused" }
        if autoPrint, queue.waitingForReplacement(selectedDrive, probe: driveProbe) { return "Insert another blank disc" }
        return "Ready"
    }

    private var savedDriveCalibration: Data {
        #if HOLODISC_NIGHTLY
        let key = "Nightly.DriveCalibration.v1"
        #else
        let key = "DriveCalibration.v1"
        #endif
        return defaults?.data(forKey: key) ?? Data()
    }

    func enqueuePrint(useCalibration: Bool = true) {
        guard canEnqueuePrint else { return }
        do {
            let item = try PrintQueueItem(project: project, document: documentToken, drive: selectedDrive,
                                          speed: burnSpeed, eject: autoEjectAfterBurn,
                                          calibrationData: useCalibration ? savedDriveCalibration : nil)
            queue.append(item)
            prepareQueuedFiles()
        } catch { fail(error) }
    }

    private func prepareQueuedFiles() {
        guard filePreparation == nil, let pending = printQueue.first(where: { !$0.prepared }) else { return }
        filePreparation = Task { [weak self] in
            let worker = Task.detached(priority: .utility) { try pending.preparingFiles() }
            let result = await withTaskCancellationHandler {
                await worker.result
            } onCancel: { worker.cancel() }
            guard let self else { return }
            self.filePreparation = nil
            if self.printQueue.contains(where: { $0.id == pending.id }) {
                switch result {
                case .success(let item): self.queue.prepared(item)
                case .failure(let error):
                    self.autoPrint = false
                    self.removePrint(pending.id)
                    self.fail(error)
                }
            }
            self.prepareQueuedFiles()
        }
    }

    func discardPrintQueue() {
        invalidatePrintCheck()
        filePreparation?.cancel()
        queue.active?.discardFilesAtTermination()
        for item in printQueue { item.discardFilesAtTermination() }
        queue = PrintQueue()
    }

    func removePrint(_ id: UUID) {
        if printQueue.first?.id == id { invalidatePrintCheck() }
        if printQueue.first(where: { !$0.prepared })?.id == id { filePreparation?.cancel() }
        queue.remove(id)
    }

    func cancelPrintCountdown() {
        queue.cancel()
        invalidatePrintCheck()
    }

    private func invalidatePrintCheck() {
        printCheck?.cancel()
        printCheck = nil
        queue.resetCountdown()
        isCheckingPrint = false
    }

    private var canObservePrint: Bool {
        printQueueVisible && !showBurnSheet && !isBurnActive && !isEjecting && !isCheckingPrint
            && monitoringConnectedDrive && printQueue.first?.matches(selectedDrive) == true
    }

    private func pollQueue() {
        // Even manual jobs need a fresh ready state after a tray change.
        guard canObservePrint, !isProbingDrive else { return }
        probeSelectedDrive(keepReadout: true)
    }

    private func observePrint(_ probe: DiscProbe) {
        let allowCountdown = autoPrint && canObservePrint
        let previous = queue.countdownID
        let profiles = allowCountdown ? savedDriveCalibration : nil
        queue.observe(selectedDrive, probe: probe, allowCountdown: allowCountdown, currentCalibration: profiles)
        guard allowCountdown, let head = printQueue.first else { return }
        guard let countdownID = queue.countdownID else { invalidatePrintCheck(); return }
        if previous == countdownID, printCheck != nil { return }
        printCheck?.cancel()
        printCheck = Task { [weak self] in
            while !Task.isCancelled {
                let start = ContinuousClock.now
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                guard self.canObservePrint, self.autoPrint, self.printQueue.first?.id == head.id else {
                    self.invalidatePrintCheck()
                    return
                }
                if self.queue.tick(countdownID, elapsed: start.duration(to: .now)) {
                    self.checkNextPrint(auto: true)
                    return
                }
                if self.printCountdown == nil { self.invalidatePrintCheck(); return }
            }
        }
    }

    func startNextPrint() {
        guard canStartNextPrint else { return }
        checkNextPrint(auto: false)
    }

    private func checkNextPrint(auto: Bool) {
        guard let head = printQueue.first, !isCheckingPrint else { return }
        let selected = selectedDrive
        let target = head.drive.isVirtual ? head.drive : selected
        let expected = driveProbe?.selection
        let burner = burner
        probeTask?.cancel()
        isProbingDrive = false
        isCheckingPrint = true
        printCheck = Task { [weak self] in
            let start = ContinuousClock.now
            let result: Result<DiscProbe, Error>
            do { result = .success(try await burner.probe(target)) }
            catch { result = .failure(error) }
            let attached = await Task.detached(priority: .utility) {
                target.isVirtual || Self.discoverDrives().contains(target)
            }.value
            guard let self, !Task.isCancelled else { return }
            defer { self.invalidatePrintCheck() }
            guard attached, selected == self.selectedDrive, !self.isBurnActive, !self.isEjecting,
                  !self.isProbingDrive, !auto || (self.printQueueVisible && !self.showBurnSheet
                    && start.duration(to: .now) < .seconds(2)) else { return }
            switch result {
            case .failure(let error):
                if auto { self.queue.cancel() }
                self.recordProbeFailure(error, drive: target)
            case .success(let probe):
                if !target.isVirtual {
                    self.driveProbe = probe
                    self.driveProbeError = nil
                    guard auto || probe.selection == expected else { return }
                }
                let profiles = auto ? self.savedDriveCalibration : nil
                guard let job = self.queue.reserve(head.id, drive: target, probe: probe, auto: auto,
                                                   currentCalibration: profiles) else { return }
                self.startBurn(overrideProject: job.project(for: probe), expectedDrive: selected, queued: job,
                               automaticProbe: auto ? probe : nil)
                if !self.isBurnActive { self.queue.finish(completed: false) }
            }
        }
    }

    // MARK: Optical drives (shared by toolbar, Disc menu and Burn sheet)

    var drives: [OpticalDrive] = [.virtualDryRun]
    var selectedDrive: OpticalDrive = .virtualDryRun
    @ObservationIgnored private var hasDriveSelection = false
    @ObservationIgnored private var driveScan = 0
    var driveProbe: DiscProbe?
    private(set) var burnedCalibration: DriveCalibration?
    private(set) var burnedDriveTest: DriveTestImage?
    var driveProbeError: String?
    var isProbingDrive = false
    var isEjecting = false
    var isBurning = false

    // MARK: Persistent Burn Session (survives closing BurnSheetView for background queue)

    var burnSpeed: BurnSpeed = .x2
    /// Write speed the user last picked in the Burn sheet. `burnSpeed` follows it, or `.max` while the probed drive max hides it.
    var requestedBurnSpeed: BurnSpeed = .x2
    var autoEjectAfterBurn: Bool = true {
        didSet {
            defaults?.set(autoEjectAfterBurn, forKey: Self.autoEjectAfterBurnKey)
        }
    }
    private static let autoEjectAfterBurnKey = "HoloDisc.autoEjectAfterBurn.v1"
    private(set) var burnProgress: BurnProgress?
    private(set) var burnProgressReceivedAt = Date()
    private(set) var burnCancelling = false
    private(set) var burnPreparing = false
    private(set) var burnedDrive: OpticalDrive?
    private(set) var burnedSpeed: BurnSpeed?
    private(set) var burnedMap: DiscRadialMap?
    private(set) var burnedViewingInstruction: String?
    private(set) var burnProjectTitle: String = ""
    /// Disc format of the project being burned (snapshot at burn start) for the chamber laser color, readout and VoiceOver.
    private(set) var burnedDiscFormat: DiscFormat?
    private(set) var burnedRenderStyle: HologramRenderStyle?
    private(set) var burnField: HologramField?
    private(set) var burnFieldVersion = 0
    @ObservationIgnored private nonisolated(unsafe) var burnTask: Task<Void, Never>?
    @ObservationIgnored private var burnCancellation: OpticalBurner.Cancellation?
    private var burnedTileDocument: Int?

    var isBurnActive: Bool { isBurning || burnTask != nil }
    var isBurnCompleted: Bool { burnProgress?.stage == .completed }
    var hasBurnSession: Bool { isBurnActive || burnProgress != nil }
    var canCancelBurn: Bool {
        guard isBurnActive, !burnCancelling else { return false }
        guard let p = burnProgress else { return true }
        switch p.stage {
        case .probing, .calibrating, .settingSpeed: return true
        case .writing: return p.clustersWritten < p.totalClusters
        default: return false
        }
    }
    var displayedBurnDrive: OpticalDrive { hasBurnSession ? burnedDrive ?? selectedDrive : selectedDrive }
    var canAdvanceBurnedTile: Bool { isBurnCompleted && burnedTileDocument == documentToken }

    // MARK: - Multi-Disc Hologram Wall (up to 12×12 = 144 discs)

    var wallViewMode: WallViewMode = .wall

    var isTileWallActive: Bool { project.tileGrid?.isActive == true }

    var wallTiles: [TileWallTileInfo] {
        guard let grid = project.tileGrid?.normalized, grid.isActive else { return [] }
        return TileWall.analyzeCoverage(placed: MultiviewProjector.placedMeshes(project), grid: grid)
    }

    func updateTileGrid(_ mutate: (inout TileGridConfig) -> Void) {
        mutateProject { proj in
            var next = (proj.tileGrid ?? TileGridConfig()).normalized
            mutate(&next)
            proj.tileGrid = next.normalized
        }
    }

    func selectWallTile(col: Int, row: Int, inspect: Bool = false) {
        updateTileGrid { g in
            g.activeCol = col
            g.activeRow = row
        }
        if inspect { wallViewMode = .tile }
    }

    func toggleTileBurnStatus(label: String) {
        updateTileGrid { g in
            if g.tileStatus[label] == .burned {
                g.tileStatus.removeValue(forKey: label)
            } else {
                g.tileStatus[label] = .burned
            }
        }
    }

    func exportTileWallAssemblyMap() {
        if let url = TileWallAssemblyMapExporter.exportPNG(project: project, tiles: wallTiles) {
            status = "Exported assembly map to \(url.lastPathComponent)"
        }
    }
    /// The physical drive the toolbar and Disc menu show and act on: the
    /// selected drive when it is a real one that is still attached, else the
    /// first attached drive. Nil when only the virtual burner exists.
    var connectedDrive: OpticalDrive? {
        let physical = drives.filter { !$0.isVirtual }
        if !selectedDrive.isVirtual, let selected = physical.first(where: { $0.id == selectedDrive.id }) { return selected }
        return physical.first
    }

    var monitoringConnectedDrive: Bool {
        !selectedDrive.isVirtual && connectedDrive == selectedDrive
    }

    var connectedProbe: DiscProbe? {
        monitoringConnectedDrive ? driveProbe : nil
    }
    let burner = OpticalBurner()
    @ObservationIgnored private nonisolated(unsafe) var driveMonitor: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var probeTask: Task<Void, Never>?
    /// Largest cleanly separated frame count per light (computed once in the background).
    private(set) var cleanFrames: [Illuminant: Int] = [:]
    var status: String? {
        didSet { scheduleStatusAutoClear() }
    }
    var errorMessage: String?
    // Share the sheet so queue checks stay suspended and a trial can pass directly to Burn Disc.
    var showingDriveCalibration = false
    var showBurnSheet = false {
        didSet {
            if showBurnSheet { invalidatePrintCheck() }
            else { showingDriveCalibration = false; guideFirstDisc = false }
        }
    }

    var canOpenDriveCalibration: Bool {
        !showHome && project.discFormat == .bdr25 && !hasBurnSession && !showBurnSheet
    }

    func openDriveCalibration() {
        guard canOpenDriveCalibration else { return }
        showingDriveCalibration = true
        showBurnSheet = true
    }

    var showMeshySheet = false
    var showDepthSheet = false
    var showZoetropeSheet = false
    var showFirstDiscSheet = false
    var guideFirstDisc = false
    var showOnboardingSheet = false
    var showFeedbackSheet = false
    var splatPrepSession: SplatPrepSession? {
        didSet {
            if splatPrepSession == nil, !pendingSplatPrepSessions.isEmpty {
                let next = pendingSplatPrepSessions.removeFirst()
                Task { @MainActor in
                    if self.splatPrepSession == nil {
                        self.splatPrepSession = next
                    }
                }
            }
        }
    }
    @ObservationIgnored private var pendingSplatPrepSessions: [SplatPrepSession] = []
    @ObservationIgnored private var sessionOwnsAutosave = true
    #if HOLODISC_MONOREPO_FEEDBACK
    let feedbackConfiguration = FeedbackConfiguration(appId: .holodisc)
    #endif

    func openFeedback() {
        #if HOLODISC_MONOREPO_FEEDBACK
        showFeedbackSheet = true
        #else
        NSWorkspace.shared.open(HoloDiscLinks.issues)
        #endif
    }

    private func enqueueSplatPrepSession(_ prep: SplatPrepSession) {
        if splatPrepSession == nil {
            splatPrepSession = prep
        } else {
            pendingSplatPrepSessions.append(prep)
        }
    }
    var showInspector = true
    var cameraAxisLock: CameraAxisLock = .free
    var columnVisibility: NavigationSplitViewVisibility = .all
    var exportProgress: Double?
    var inspectorTab: InspectorPanelTab = .inspector
    var showReviewCouncilPopover = false
    var settingsCategory: SettingsCategory = .agents
    var focusAgentInputToken = 0
    var focusCurvedTextToken = 0
    @ObservationIgnored private nonisolated(unsafe) var statusClearTask: Task<Void, Never>?

    let meshy = MeshyStudio()
    let depth = DepthStudio()
    let account = ChatGPTAccount()
    let mixtape = MixtapeStudio()
    let designAgent = DesignAgentStudio()
    let subscriptions = AgentSubscriptionsStudio()
    let review = MultiAgentReviewStudio()

    private(set) var history = StudioHistory<DiscProject>()
    private var applyingHistory = false
    private var lastChange = Date.distantPast
    @ObservationIgnored private nonisolated(unsafe) var previewPumpTask: Task<Void, Never>?
    @ObservationIgnored private var pendingPreviewSnapshot: DiscProject?
    private(set) var previewDocument: UInt64 = 0
    @ObservationIgnored private nonisolated(unsafe) var draftFieldPumpTask: Task<Void, Never>?
    @ObservationIgnored private var pendingDraftInput: (generation: UInt64, snapshot: DiscProject, placed: [TriangleMesh])?
    @ObservationIgnored private nonisolated(unsafe) var refineFieldTask: Task<Void, Never>?
    @ObservationIgnored private var recomputeGeneration: UInt64 = 0
    @ObservationIgnored private var latestFullFieldGeneration: UInt64 = 0
    @ObservationIgnored private nonisolated(unsafe) var exportTask: Task<Void, Never>?
    @ObservationIgnored private var deferringAutosave = false

    deinit {
        driveMonitor?.cancel()
        printCheck?.cancel()
        filePreparation?.cancel()
        autosaveTask?.cancel()
        previewPumpTask?.cancel()
        draftFieldPumpTask?.cancel()
        refineFieldTask?.cancel()
        probeTask?.cancel()
        burnTask?.cancel()
        exportTask?.cancel()
        statusClearTask?.cancel()
    }

    /// `store` and `defaults` are injectable so a harness can run against a
    /// scratch folder; `restoresSession: false` starts from the starter disc.
    init(store: ProjectStore = .standard,
         defaults: UserDefaults? = HoloDiscPaths.isOverridden ? nil : .standard,
         restoresSession: Bool = true) {
        session = ProjectSession(store: store)
        self.defaults = defaults
        self.burnHistory = BurnHistory(data: defaults?.data(forKey: Self.burnHistoryKey))
        if let defaults, defaults.object(forKey: Self.autoEjectAfterBurnKey) != nil {
            autoEjectAfterBurn = defaults.bool(forKey: Self.autoEjectAfterBurnKey)
        }
        if restoresSession { restoreSession() }
        applyLaunchArgumentsIfPresent()
        recentProjects = store.recentProjects()
        savedProjects = store.savedProjects()
        // If launched directly with a file or explicit demo/calibration CLI flag, skip Home.
        let launchArgs = CommandLine.arguments
        if launchArgs.contains("--demo") || launchArgs.contains("--calibration") {
            showHome = false
        }
        render.cameraPitchDeg = 64
        render.cameraDistanceMm = 248
        selection = project.layers.last?.id
        render.lightAzimuthDeg = project.lightAzimuthDeg
        render.lightElevationDeg = project.lightElevationDeg
        scheduleRecompute(debounce: false)
        startDriveMonitor()
        subscriptions.refreshAll()
        Task.detached(priority: .utility) { [weak self] in
            var table: [Illuminant: Int] = [:]
            for light in Illuminant.allCases { table[light] = TiltAnimationSolver(illuminant: light).maxCleanFrames() }
            let result = table
            await MainActor.run { self?.cleanFrames = result }
        }
    }

    // MARK: History

    var canUndo: Bool { history.canUndo }
    var canRedo: Bool { history.canRedo }

    /// Continuous edits (slider drags, on-disc drags) coalesce into one step.
    private func recordHistory(_ before: DiscProject) {
        guard !applyingHistory else { return }
        let now = Date()
        if now.timeIntervalSince(lastChange) > 0.6 { history.record(before) }
        lastChange = now
    }

    @ObservationIgnored private var lastSpacingGroup: UUID?

    /// Start a fresh undo step for the next change (discrete actions).
    func checkpoint() {
        lastChange = .distantPast
        lastSpacingGroup = nil
    }

    func undo() {
        guard let previous = history.undo(current: project) else { return }
        applyHistory(previous)
    }

    func redo() {
        guard let next = history.redo(current: project) else { return }
        applyHistory(next)
    }

    private func applyHistory(_ state: DiscProject) {
        applyingHistory = true
        project = state
        applyingHistory = false
        render.lightElevationDeg = project.lightElevationDeg
        render.lightAzimuthDeg = project.lightAzimuthDeg
        checkpoint()
        layerSelection.reconcile(validOrderedIDs: project.layers.map(\.id), fallbackToLast: true)
    }

    // MARK: Document

    /// File name of the open document, or the disc title while it is unnamed.
    var documentName: String {
        currentDocumentURL?.deletingPathExtension().lastPathComponent ?? project.title
    }

    /// Short save state for the title bar and the HUD: "Saved", "Edited"…
    /// Nil for a new project that was never changed.
    var saveStateLabel: String? {
        switch saveState {
        case .saving: "Saving…"
        case .failed: "Not Saved"
        case .saved: hasUnsavedChanges ? "Edited" : "Saved"
        case .idle: hasUnsavedChanges ? "Edited" : nil
        }
    }

    /// `Midnight Mixtape — Saved`.
    var windowTitle: String {
        saveStateLabel.map { "\(documentName) — \($0)" } ?? documentName
    }

    /// Why the last save failed, while it is still unsaved.
    var saveFailure: String? {
        if case .failed(let message) = saveState { return message }
        return nil
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    /// Mirror the session into the observed properties.
    private func syncDocumentState(recents: Bool = false) {
        currentDocumentURL = session.documentURL
        lastSavedAt = session.lastSavedAt
        hasUnsavedChanges = session.hasUnsavedChanges
        if recents { recentProjects = session.store.recentProjects() }
    }

    /// Everything is on disk: say so.
    private func noteSaved(recents: Bool = false) {
        syncDocumentState(recents: recents)
        saveState = lastSavedAt.map(SaveState.saved) ?? .idle
    }

    private func rememberDocument() {
        if let currentDocumentURL {
            defaults?.set(currentDocumentURL.path, forKey: Self.lastDocumentKey)
        } else {
            defaults?.removeObject(forKey: Self.lastDocumentKey)
        }
    }

    /// Launch: reopen the last document, else the autosave, else keep the
    /// starter disc (see `ProjectSession.restore`).
    private func restoreSession() {
        let restored = session.restore(lastDocumentPath: defaults?.string(forKey: Self.lastDocumentKey))
        if let document = restored.document {
            // Keep the remembered path when the last named document was merely unreachable
            // (e.g. an external volume not yet mounted) and we fell back to the autosave.
            show(document.project, remember: session.documentURL != nil || restored.problems.isEmpty)
        } else {
            noteSaved()
            if restored.problems.isEmpty { rememberDocument() }
        }
        if !restored.problems.isEmpty {
            errorMessage = restored.problems.joined(separator: "\n\n")
        } else if !restored.archived.isEmpty {
            status = "Unsaved work from an earlier session is in File › Open Recent"
        }
    }

    /// Put `next` on screen as the open document, after the session adopted
    /// it. Undo does not cross documents, and a freshly opened document has
    /// nothing to save.
    private func show(_ next: DiscProject, remember: Bool = true) {
        autosaveTask?.cancel()
        documentToken &+= 1
        // Retire the previous document's preview immediately. Its pending
        // projection can finish after the new project's layers have loaded.
        previewDocument &+= 1
        dragGrab = nil
        activeSnap = nil
        playbackOffsetDeg = 0
        recomputeGeneration &+= 1
        pendingPreviewSnapshot = nil
        pendingDraftInput = nil
        refineFieldTask?.cancel()
        placedPreviewLayers = []
        framePreviews = []
        field = .blank()
        isFieldDraft = true
        fullFieldSnapshot = nil
        cachedActiveOuterRadiusMm = nil
        meshVersion &+= 1
        fieldVersion &+= 1
        adoptingDocument = true
        suppressNextRecompute = true
        project = next
        suppressNextRecompute = false
        adoptingDocument = false
        scheduleRecompute(debounce: false)
        history.clear()
        checkpoint()
        selection = next.layers.last?.id
        render.lightAzimuthDeg = next.lightAzimuthDeg
        render.lightElevationDeg = next.lightElevationDeg
        noteSaved(recents: true)
        if remember { rememberDocument() }
    }

    /// Every project change lands here: mark it unsaved and auto-save once
    /// the edits pause for `autosaveDelay`.
    private func projectDidChange() {
        // Record each revision immediately. New, Open, Save and Quit can all
        // happen before mouse-up. Only the background write waits for it.
        session.noteChange()
        if !hasUnsavedChanges { hasUnsavedChanges = true }
        if deferringAutosave {
            autosaveTask?.cancel()
            autosaveTask = nil
            return
        }
        scheduleAutosave()
    }

    private func scheduleAutosave() {
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.autosaveDelay)
            guard !Task.isCancelled else { return }
            await self?.autosave()
        }
    }

    /// Write the current snapshot on the session's save queue, off the main thread.
    private func autosave() async {
        guard session.hasUnsavedChanges else { return }
        // Only a slow save (a large project) is worth announcing.
        let token = documentToken
        let notice = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, self.documentToken == token else { return }
            self.saveState = .saving
        }
        let outcome = await session.autosave(project)
        notice.cancel()
        switch outcome {
        case .saved(let date):
            syncDocumentState()
            saveState = .saved(date)
        case .failed(let message):
            saveState = .failed(message)
        case .nothingToSave, .superseded:
            // Superseded: another document is open now and has its own state.
            break
        }
    }

    /// Flush unsaved changes right now and wait for them to be on disk
    /// (quit, app switch). Returns false when the write failed.
    @discardableResult
    func saveNowSync() -> Bool {
        guard session.hasUnsavedChanges else { return true }
        autosaveTask?.cancel()
        do {
            try session.saveNow(project)
            noteSaved()
            return true
        } catch {
            saveState = .failed(Self.describe(error))
            return false
        }
    }

    /// What happened to the project that was open before a New or Open.
    private struct Departure {
        /// Where unnamed work went (`Projects/Archive`), if there was any.
        var archived: URL?

        var note: String { archived == nil ? "" : " · the previous project is in File › Open Recent" }
    }

    /// Put the open project safely away before another one takes its place:
    /// a named document is saved in place, unnamed work moves into
    /// `Projects/Archive` and Open Recent (see `ProjectSession.leave`).
    /// Returns nil — and the project stays open — when that failed.
    private func leaveCurrentDocument() -> Departure? {
        autosaveTask?.cancel()
        do {
            let departure = Departure(archived: try session.leave(project))
            syncDocumentState(recents: true)
            return departure
        } catch {
            let reason = Self.describe(error)
            syncDocumentState()
            if hasUnsavedChanges {
                saveState = .failed(reason)
                scheduleAutosave()
            }
            errorMessage = "Couldn’t put \(documentName) away safely, so it stays open.\n\n\(reason)"
                + "\n\nUse File › Save As… to keep it somewhere else first."
            return nil
        }
    }

    /// Refresh the Home menu's saved project list off the main thread.
    func refreshSavedProjects() {
        let store = session.store
        Task.detached(priority: .userInitiated) { [weak self] in
            let list = store.savedProjects()
            await MainActor.run {
                self?.savedProjects = list
            }
        }
    }

    /// Flush current edits and return to the starting Home menu.
    func returnToHome() {
        guard documentActionsAllowed() else { return }
        _ = saveNowSync()
        savedProjects = session.store.savedProjects()
        if let activeURL = currentDocumentURL ?? (FileManager.default.fileExists(atPath: session.store.autosaveURL.path) ? session.store.autosaveURL : nil),
           let savedEntry = savedProjects.first(where: { $0.url.standardizedFileURL == activeURL.standardizedFileURL }),
           !isComputing, !isFieldDraft, !field.brightness.isEmpty {
            ProjectThumbnailStore.shared.storeLiveThumbnail(
                field: field,
                preview: preview,
                project: project,
                url: savedEntry.url,
                savedAt: savedEntry.savedAt
            )
        }
        showHome = true
    }

    /// Open a saved project entry from the Home menu (resumes instantly if already loaded).
    func openSavedProject(_ entry: SavedProjectSummary) {
        if entry.isAutosave && currentDocumentURL == nil && sessionOwnsAutosave {
            showHome = false
            return
        }
        if session.isOpen(entry.url) {
            showHome = false
            return
        }
        openProject(at: entry.url)
    }

    /// Remove a saved project entry from the Home menu (moves managed app-support copies to Trash;
    /// removes external files from Open Recent without deleting the user's file).
    func removeSavedProjectFromHome(_ entry: SavedProjectSummary) {
        guard documentActionsAllowed() else { return }
        let store = session.store
        if session.isOpen(entry.url) || (entry.isAutosave && currentDocumentURL == nil && sessionOwnsAutosave) {
            autosaveTask?.cancel()
            let fresh = Self.makeFreshProject()
            session.adoptNew()
            // Do not claim an on-disk Autosave.holodisc belongs to this fresh blank session until saved.
            sessionOwnsAutosave = entry.isAutosave
            show(fresh)
        }
        recentProjects = store.removeRecent(entry.url)
        let managedPrefix = store.projectsDirectory.standardizedFileURL.path
        let targetPath = entry.url.standardizedFileURL.path
        if targetPath.hasPrefix(managedPrefix + "/") {
            do {
                try FileManager.default.trashItem(at: entry.url, resultingItemURL: nil)
            } catch {
                try? FileManager.default.removeItem(at: entry.url)
            }
        }
        savedProjects = store.savedProjects()
    }

    /// File › New Project: archive unnamed work, then start from the starter disc.
    func newProject() {
        guard documentActionsAllowed(), let departure = leaveCurrentDocument() else { return }
        openRequestID &+= 1
        let fresh = Self.makeFreshProject()
        session.adoptNew()
        show(fresh)
        mode = .design
        showHome = false
        status = "New project" + departure.note
    }

    func openTemplate(_ template: StarterTemplate) {
        guard documentActionsAllowed(), let departure = leaveCurrentDocument() else { return }
        openRequestID &+= 1
        var next = template.project()
        let defaults = Self.makeFreshProject()
        next.mediaPreset = defaults.mediaPreset
        next.spiralShearTrimDeg = defaults.spiralShearTrimDeg
        session.adoptNew()
        show(next)
        selection = project.layers.first(where: { $0.kind == .model3D })?.id ?? project.layers.last?.id
        stereoEyePreview = .center
        mode = next.animation.mode == .tiltFlipbook ? .animate : .design
        showHome = false
        status = "Opened \(template.label)" + departure.note
    }

    /// File › Open…
    func openProject() {
        guard documentActionsAllowed() else { return }
        let panel = NSOpenPanel()
        panel.title = "Open HoloDisc Project"
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [Self.projectType]
        // Until Launch Services knows the package type (an unbundled debug
        // run), `.holodisc` packages show up as plain folders: allow those.
        panel.canChooseDirectories = UTType(ProjectStore.contentTypeIdentifier) == nil
        panel.directoryURL = currentDocumentURL?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openProject(at: url)
    }

    /// Open the `.holodisc` package at `url` (Open…, Open Recent, Finder,
    /// drag and drop). The current project is only put away once the new
    /// one has loaded, so a damaged file changes nothing.
    func openProject(at url: URL, afterOpen: (@MainActor () -> Void)? = nil) {
        guard documentActionsAllowed() else { return }
        guard ProjectStore.isProjectPackage(url) else {
            errorMessage = "\(url.lastPathComponent) is not a HoloDisc project (.holodisc)."
            return
        }
        guard !session.isOpen(url) else {
            showHome = false
            status = "\(documentName) is already open"
            afterOpen?()
            return
        }
        openRequestID &+= 1
        let request = openRequestID
        status = "Opening \(url.lastPathComponent)…"
        Task {
            do {
                let document = try await Task.detached(priority: .userInitiated) {
                    try ProjectStore.load(from: url)
                }.value
                // The user chose another Open or New Project while this file loaded.
                guard request == openRequestID, documentActionsAllowed(), !session.isOpen(url) else { return }
                guard let departure = leaveCurrentDocument() else {
                    status = nil
                    return
                }
                session.adopt(document, from: url)
                show(document.project)
                mode = .design
                showHome = false
                savedProjects = session.store.savedProjects()
                status = "Opened \(documentName)" + departure.note
                afterOpen?()
            } catch {
                guard request == openRequestID else { return }
                if !FileManager.default.fileExists(atPath: url.path) {
                    recentProjects = session.store.removeRecent(url)
                }
                fail(error)
            }
        }
    }

    /// File › Save: write the document now; an unnamed project asks where.
    func saveProject() {
        do {
            guard try session.saveDocument(project) else { return saveProjectAs() }
            autosaveTask?.cancel()
            noteSaved(recents: true)
            status = "Saved \(documentName)"
        } catch {
            let reason = Self.describe(error)
            saveState = .failed(reason)
            errorMessage = "Couldn’t save \(documentName).\n\n\(reason)"
        }
    }

    /// File › Save As…: choose a `.holodisc` package and continue in it.
    func saveProjectAs() {
        let panel = NSSavePanel()
        panel.title = "Save HoloDisc Project"
        panel.allowedContentTypes = [Self.projectType]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = Self.suggestedFileName(documentName)
        panel.directoryURL = currentDocumentURL?.deletingLastPathComponent()
        guard panel.runModal() == .OK, var url = panel.url else { return }
        if !ProjectStore.isProjectPackage(url) { url.appendPathExtension(ProjectStore.fileExtension) }
        do {
            try session.saveAs(project, to: url)
            autosaveTask?.cancel()
            documentToken &+= 1
            noteSaved(recents: true)
            rememberDocument()
            status = "Saved \(documentName)"
        } catch {
            errorMessage = "Couldn’t save \(url.lastPathComponent).\n\n\(Self.describe(error))"
        }
    }

    func clearRecentProjects() {
        session.store.clearRecentProjects()
        recentProjects = []
    }

    /// New / Open wait for a running burn: its sheet shows that project.
    private func documentActionsAllowed() -> Bool {
        guard !isBurning else {
            status = "Finish or cancel the burn before switching projects"
            return false
        }
        return true
    }

    /// The `.holodisc` package type (declared by the app bundle's Info.plist).
    static let projectType = UTType(ProjectStore.contentTypeIdentifier)
        ?? UTType(filenameExtension: ProjectStore.fileExtension, conformingTo: .package) ?? .package

    /// A disc title as a file name: no path separators, never empty.
    static func suggestedFileName(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/:")).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleaned.isEmpty ? "Untitled" : cleaned) + "." + ProjectStore.fileExtension
    }

    // MARK: Recompute

    /// Three-tier non-starving refresh so moving and rearranging objects stays at 60 fps:
    /// 1. the 3-D overlay updates synchronously (<0.05 ms) on 100% cache hits (layer reorder / visibility),
    ///    or via a non-starving coalesced pump that never cancels an in-flight moved layer,
    /// 2. the coarse interactive hologram field runs on its own non-starving coalesced pump reusing
    ///    the placed meshes directly,
    /// 3. the full-resolution field + animation frames refine after edits settle (~120 ms).
    func scheduleRecompute(debounce: Bool = true) {
        let snapshot = project
        if snapshot.renderStyle == .stereoParallax3D && snapshot.animation.mode == .static3D {
            stereoEyeAngles = snapshot.stereoEyePreviewTiltDeg()
        }
        isComputing = true

        // Fast path: 100% cache hit (e.g. rearranging layers, toggling visibility) updates
        // the 3-D overlay immediately on the current frame with zero Task hop.
        if let cached = MultiviewProjector.cachedPlacedLayerMeshes(snapshot), previewPumpTask == nil {
            placedPreviewLayers = cached
            meshVersion &+= 1
            let placed = cached.map(\.mesh)
            enqueueFieldUpdates(snapshot: snapshot, placed: placed, debounce: debounce)
            return
        }

        // Non-starving coalesced 3-D preview pump: never cancel an in-flight mesh build during
        // continuous drags or slider scrubs — always finish and immediately pick up the latest snapshot.
        pendingPreviewSnapshot = snapshot
        if previewPumpTask == nil {
            previewPumpTask = Task { [weak self] in
                guard let self else { return }
                while let snap = self.pendingPreviewSnapshot {
                    self.pendingPreviewSnapshot = nil
                    let document = self.previewDocument
                    let placedLayers = await Task.detached(priority: .high) {
                        MultiviewProjector.placedLayerMeshes(snap)
                    }.value
                    guard document == self.previewDocument else { continue }
                    self.placedPreviewLayers = placedLayers
                    self.meshVersion &+= 1
                    self.enqueueFieldUpdates(snapshot: snap, placed: placedLayers.map(\.mesh), debounce: debounce)
                }
                self.previewPumpTask = nil
            }
        }
    }

    private func enqueueFieldUpdates(snapshot: DiscProject, placed: [TriangleMesh], debounce: Bool) {
        recomputeGeneration &+= 1
        let generation = recomputeGeneration
        pendingDraftInput = (generation, snapshot, placed)
        if draftFieldPumpTask == nil {
            draftFieldPumpTask = Task { [weak self] in
                guard let self else { return }
                while let input = self.pendingDraftInput {
                    self.pendingDraftInput = nil
                    let (draft, draftOuter) = await Task.detached(priority: .userInitiated) {
                        let d = AnimationComposer.compose(input.snapshot, placed: input.placed, options: .interactive)
                        return (d, d.activeOuterRadiusMm())
                    }.value
                    guard !Task.isCancelled else { break }
                    // Never overwrite a newer full-res field with an older in-flight draft.
                    guard input.generation >= self.latestFullFieldGeneration,
                          input.generation == self.recomputeGeneration else { continue }
                    self.field = draft
                    self.cachedActiveOuterRadiusMm = draftOuter
                    self.isFieldDraft = true
                    self.fieldVersion &+= 1
                }
                self.draftFieldPumpTask = nil
            }
        }

        refineFieldTask?.cancel()
        refineFieldTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(debounce ? 140 : 90))
            guard !Task.isCancelled, let self else { return }
            let result = await Task.detached(priority: .userInitiated) { () -> (HologramField, [TriangleMesh], Double?) in
                let field = AnimationComposer.compose(snapshot, placed: placed, options: MultiviewProjector.Options())
                let frames = snapshot.animation.mode == .static3D ? []
                    : AnimationComposer.frameProjects(snapshot).map { MultiviewProjector.previewGeometry($0) }
                return (field, frames, field.activeOuterRadiusMm())
            }.value
            guard !Task.isCancelled, generation == self.recomputeGeneration else { return }
            self.latestFullFieldGeneration = generation
            self.field = result.0
            self.framePreviews = result.1
            self.cachedActiveOuterRadiusMm = result.2
            self.isFieldDraft = false
            self.fullFieldSnapshot = snapshot
            self.fieldVersion &+= 1
            self.isComputing = false
        }
    }

    /// Full-resolution field for the current project (computes it now when
    /// only a draft is on hand). With `burnMaster`, renders the 320 × 1536
    /// master field used for export and burn.
    @discardableResult
    func ensureFullResField(burnMaster: Bool = false) async -> HologramField {
        let snapshot = project
        if burnMaster {
            return await Task.detached(priority: .userInitiated) {
                let placed = MultiviewProjector.placedMeshes(snapshot)
                return AnimationComposer.compose(snapshot, placed: placed, options: .burnMaster)
            }.value
        }
        if !isFieldDraft, fullFieldSnapshot == snapshot, !field.brightness.isEmpty { return field }
        let (full, outer) = await Task.detached(priority: .userInitiated) {
            let f = AnimationComposer.compose(snapshot, options: MultiviewProjector.Options())
            return (f, f.activeOuterRadiusMm())
        }.value
        if project == snapshot {
            field = full
            cachedActiveOuterRadiusMm = outer
            isFieldDraft = false
            fullFieldSnapshot = snapshot
            fieldVersion &+= 1
        }
        return full
    }

    /// Frame shown at the current tilt (Animate mode overlay).
    var currentFrameIndex: Int {
        let k = project.animation.resolvedFrameCount
        let range = TiltResponseModel.tiltRangeDeg
        let x = (render.tiltDeg - range.lowerBound) / (range.upperBound - range.lowerBound)
        return min(k - 1, max(0, Int(x * Double(k))))
    }

    var separation: TiltSeparationReport? { field.animation?.separation }

    /// `project.animation` (a `$model.project.animation` binding collides with `Binding.animation(_:)`).
    var discAnimation: DiscAnimation {
        get { project.animation }
        set { project.animation = newValue }
    }

    // MARK: Layers

    var selectedLayerIDs: Set<UUID> { layerSelection.ids }
    var selectedLayers: [DiscLayer] { project.layers.filter { layerSelection.contains($0.id) } }
    var hasSelection: Bool { !layerSelection.isEmpty }
    /// Front-to-back display order used in the Sidebar (`Layers`).
    var displayLayers: [DiscLayer] { Array(project.layers.reversed()) }

    func isLayerSelected(_ id: UUID) -> Bool {
        layerSelection.contains(id)
    }

    func selectLayer(_ id: UUID, modifiers: SelectionModifiers = []) {
        layerSelection.click(id, orderedIDs: displayLayers.map(\.id), modifiers: modifiers)
    }

    var canGroupSelection: Bool {
        selectedLayerIDs.count > 1 && selectedLayers.allSatisfy(\.canGroup)
    }

    var selectedGroup: LayerGroup? {
        let members = selectedLayers
        guard let group = members.first?.group,
              members.allSatisfy({ $0.group?.id == group.id }) else { return nil }
        return group
    }

    func selectGroup(_ id: UUID) {
        let members = project.layers.filter { $0.group?.id == id }
        layerSelection.set(Set(members.map(\.id)), orderedIDs: displayLayers.map(\.id))
        mode = .design
    }

    func groupSelection() {
        guard canGroupSelection else { return }
        let ids = selectedLayerIDs
        checkpoint()
        mutateProject { $0.groupLayers(ids) }
    }

    func ungroup(_ id: UUID) {
        checkpoint()
        mutateProject { $0.ungroup(id) }
    }

    func editGroup(_ id: UUID, count: Int? = nil, spacing: Double? = nil) {
        guard let group = project.layers.first(where: { $0.group?.id == id })?.group else { return }
        let copies = count ?? group.repeatCount
        let interval = spacing ?? group.spacing
        guard copies != group.repeatCount || interval != group.spacing else { return }
        if count != nil || lastSpacingGroup != id { checkpoint() }
        lastSpacingGroup = spacing == nil ? nil : id
        mutateProject(debounce: spacing != nil) {
            $0.updateGroup(id, repeatCount: copies, spacing: interval)
            if count != nil, copies >= 3, $0.stereoProjectionMode == .uprightTopArc {
                $0.stereoProjectionMode = .tangential
            }
        }
    }

    func selectAllLayers() {
        layerSelection.selectAll(displayLayers.map(\.id))
    }

    func clearSelection() {
        layerSelection.selectOnly(nil)
    }

    var selectedLayer: DiscLayer? { project.layers.first { $0.id == selection } }

    /// Fast O(1) comparison for layer edits so Inspector sliders never compare megabytes of vertices.
    private static func layerQuickEquals(_ a: DiscLayer, _ b: DiscLayer) -> Bool {
        a.id == b.id
            && a.name == b.name
            && a.isVisible == b.isVisible
            && a.carrierPeriodUm.bitPattern == b.carrierPeriodUm.bitPattern
            && a.spectralTint == b.spectralTint
            && a.stereoViewMask == b.stereoViewMask
            && MultiviewProjector.PlacedMeshIdentity(a) == MultiviewProjector.PlacedMeshIdentity(b)
    }

    func binding(for id: UUID) -> Binding<DiscLayer>? {
        guard project.layers.contains(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { [weak self] in self?.project.layers.first { $0.id == id } ?? DiscLayer(name: "", content: .model3D(.empty)) },
            set: { [weak self] new in
                guard let self, let i = self.project.layers.firstIndex(where: { $0.id == id }) else { return }
                guard !Self.layerQuickEquals(self.project.layers[i], new) else { return }
                self.mutateProject(debounce: true) { $0.layers[i] = new }
            }
        )
    }

    func add(_ layer: DiscLayer) {
        checkpoint()
        let fitted = project.fittingParallax(layer)
        project.layers.append(fitted)
        selection = layer.id
        mode = .design
    }

    private var nextAngle: Double { Double((project.layers.count * 67 + 270) % 360) }

    func addCurvedText() {
        let used = Set(project.layers.compactMap { $0.textSpec == nil ? nil : Int($0.angleDeg) })
        let bottom = used.contains(90)
        add(DiscLayer(name: bottom ? "SIDE A" : project.title,
                      content: .curvedText3D(CurvedTextSpec(text: bottom ? "SIDE A" : project.title,
                                                            fontSizeMm: 5, flipForBottomArc: bottom)),
                      radiusMm: bottom ? 48 : 50, angleDeg: bottom ? 270 : 90, scale: 1, curveAroundDisc: true))
        if !showInspector { showInspector = true }
        inspectorTab = .inspector
        focusCurvedTextToken &+= 1
    }

    func addShape(_ shape: ParametricShape) {
        add(DiscLayer(name: shape.label, content: .model3D(shape.mesh), radiusMm: 41, angleDeg: nextAngle, scale: 9,
                      depthScale: 0.6))
    }

    func applyTemplate(_ template: StarterTemplate) {
        checkpoint()
        var next = template.project(title: project.title)
        next.mediaFiles = project.mediaFiles
        next.discSpan = project.discSpan
        next.mediaPreset = project.mediaPreset
        next.spiralShearTrimDeg = project.spiralShearTrimDeg
        next.trimUnusedOuterMargin = project.trimUnusedOuterMargin
        project = next
        selection = project.layers.last?.id
        stereoEyePreview = .center
        mode = next.animation.mode == .tiltFlipbook ? .animate : .design
        status = "Applied \(template.label)"
    }

    /// Switch hologram render style cleanly, defaulting `.stereoParallax3D` to
    /// straight-on `.ultraBrightPair` + `.uprightTopArc` and static 3D without
    /// clobbering the user's saved flipbook `frameCount` or `illuminant`.
    func setRenderStyle(_ style: HologramRenderStyle) {
        guard project.renderStyle != style else { return }
        checkpoint()
        var next = project
        next.renderStyle = style
        var note: String?
        if style == .stereoParallax3D {
            if next.stereoViewPreset == nil {
                next.stereoViewPreset = .continuousFullBand8
            }
            if next.animation.mode != .static3D {
                next.animation.mode = .static3D
                note = "Turned Motion off for binocular 3D stereo"
            }
        }
        stereoEyePreview = .center
        project = next
        if let note { status = note }
    }

    func setStereoViewPreset(_ preset: StereoViewPreset) {
        guard project.stereoViewPreset != preset else { return }
        checkpoint()
        var next = project
        next.stereoViewPreset = preset
        stereoEyePreview = .center
        project = next
    }

    func setStereoProjectionMode(_ mode: StereoProjectionMode) {
        guard project.stereoProjectionMode != mode else { return }
        checkpoint()
        project.stereoProjectionMode = mode
    }

    func setMediaPosition(_ position: MediaPosition) {
        guard project.mediaPosition != position else { return }
        checkpoint()
        project.mediaPosition = position
    }

    /// Switch BD-R media stock and recall its saved per-spindle straightness trim.
    /// Update burn coverage instantly without re-merging 3D meshes or re-composing the hologram field
    /// when no playable disc media band is affected.
    func setDiscSpan(_ span: DiscSpan) {
        guard project.discSpan != span else { return }
        let skipRecompute = project.mediaFiles.isEmpty
        suppressNextEqualityCheck = true
        suppressNextRecompute = skipRecompute
        project.discSpan = span
        suppressNextEqualityCheck = false
        suppressNextRecompute = false
        if skipRecompute { fullFieldSnapshot?.discSpan = span }
    }

    func setTrimUnusedOuterMargin(_ enabled: Bool) {
        guard project.trimUnusedOuterMargin != enabled else { return }
        suppressNextEqualityCheck = true
        suppressNextRecompute = true
        project.trimUnusedOuterMargin = enabled
        suppressNextEqualityCheck = false
        suppressNextRecompute = false
        fullFieldSnapshot?.trimUnusedOuterMargin = enabled
    }

    func setMediaPreset(_ preset: BluRayMediaPreset) {
        guard project.mediaPreset != preset else { return }
        checkpoint()
        let trim = SpiralCalibrationStore.shearTrimDeg(for: preset)
        if preset == .cdR700 || project.mediaPreset == .cdR700 {
            var next = project
            next.mediaPreset = preset
            next.spiralShearTrimDeg = trim
            project = next
            return
        }
        suppressNextEqualityCheck = true
        suppressNextRecompute = true
        var next = project
        next.mediaPreset = preset
        next.spiralShearTrimDeg = trim
        project = next
        suppressNextEqualityCheck = false
        suppressNextRecompute = false
        fullFieldSnapshot?.mediaPreset = preset
        fullFieldSnapshot?.spiralShearTrimDeg = trim
    }

    /// Update and persist per-spindle spiral straightness calibration for the active media preset.
    func setSpiralShearTrimDeg(_ deg: Double) {
        let clamped = deg.isFinite ? min(45.0, max(-45.0, deg.rounded())) : 0.0
        SpiralCalibrationStore.setShearTrimDeg(clamped, for: project.mediaPreset)
        if abs(project.spiralShearTrimDeg - clamped) > 1e-9 {
            suppressNextEqualityCheck = true
            suppressNextRecompute = true
            project.spiralShearTrimDeg = clamped
            suppressNextEqualityCheck = false
            suppressNextRecompute = false
            fullFieldSnapshot?.spiralShearTrimDeg = clamped
        }
    }

    /// Like opening a template, give the editable preview its own autosave target.
    /// An untouched preview should not replace the last named document on next launch.
    private func openPreview(_ preview: DiscProject, mode: StudioMode = .design) {
        guard documentActionsAllowed(), let departure = leaveCurrentDocument() else { return }
        openRequestID &+= 1
        session.adoptNew()
        show(preview, remember: false)
        stereoEyePreview = .center
        self.mode = mode
        showHome = false
        status = "Opened \(preview.title)" + departure.note
    }

    func previewCalibrationSpokes() {
        // A saved correction belongs to the selected drive at burn time.
        openPreview(project.calibrationProject())
    }

    func previewRotating3DShowcase(preset: BluRayMediaPreset? = nil, shearTrimDeg: Double? = nil) {
        openPreview(.rotating3DShowcase(preset: preset ?? .cmcmagBA5, shearTrimDeg: shearTrimDeg ?? -3),
                    mode: .animate)
    }

    func previewTrueStereoShowcase(preset: BluRayMediaPreset? = nil,
                                   shearTrimDeg: Double? = nil,
                                   viewPreset: StereoViewPreset = .ultraBrightPair) {
        openPreview(.trueStereoShowcase(preset: preset ?? .cmcmagBA5,
                                        shearTrimDeg: shearTrimDeg ?? -3, viewPreset: viewPreset))
    }

    func previewCalibrationDiagnostic(preset: BluRayMediaPreset? = nil, shearTrimDeg: Double? = nil) {
        let resolvedPreset = preset ?? project.mediaPreset
        let resolvedShear = shearTrimDeg ?? SpiralCalibrationStore.shearTrimDeg(for: resolvedPreset)
        openPreview(.calibrationDiagnostic(preset: resolvedPreset, shearTrimDeg: resolvedShear))
    }

    /// Optional CLI launch flags for automated/manual calibration workflows:
    /// `--calibration-diagnostic [--preset cmcmagBA5] [--shear 0]`.
    private func applyLaunchArgumentsIfPresent() {
        let args = CommandLine.arguments
        guard args.contains("--calibration-diagnostic") else { return }
        var preset: BluRayMediaPreset = .cmcmagBA5
        if let idx = args.firstIndex(of: "--preset"), idx + 1 < args.count,
           let parsed = BluRayMediaPreset(rawValue: args[idx + 1]) {
            preset = parsed
        }
        var shear = 0.0
        if let idx = args.firstIndex(of: "--shear"), idx + 1 < args.count,
           let parsed = Double(args[idx + 1]), parsed.isFinite {
            shear = parsed
        }
        previewCalibrationDiagnostic(preset: preset, shearTrimDeg: shear)
    }

    func duplicateSelection() {
        let ids = selectedLayerIDs
        guard !ids.isEmpty else { return }
        var nextLayers: [DiscLayer] = []
        nextLayers.reserveCapacity(project.layers.count + ids.count)
        var createdIDs: [UUID] = []
        // A duplicated whole group must have independent controls.
        let partial = Set(project.layers.filter { !ids.contains($0.id) }.compactMap { $0.group?.id })
        var copiedGroups: [UUID: LayerGroup] = [:]
        for layer in project.layers {
            nextLayers.append(layer)
            if ids.contains(layer.id) {
                var copy = layer
                copy.id = UUID()
                copy.name += " Copy"
                if let group = copy.group, !partial.contains(group.id) {
                    let clone = copiedGroups[group.id] ?? LayerGroup(repeatCount: group.repeatCount, spacing: group.spacing)
                    copiedGroups[group.id] = clone
                    copy.group = clone
                } else {
                    copy.group = nil
                }
                copy.angleDeg = DiscLayer.normalizedAngle(copy.angleDeg + 30)
                nextLayers.append(copy)
                createdIDs.append(copy.id)
            }
        }
        guard !createdIDs.isEmpty else { return }
        checkpoint()
        mutateProject(debounce: false) { $0.layers = nextLayers }
        layerSelection.set(Set(createdIDs), orderedIDs: displayLayers.map(\.id))
    }

    func duplicateLayer(_ id: UUID) {
        guard let i = project.layers.firstIndex(where: { $0.id == id }) else { return }
        checkpoint()
        var copy = project.layers[i]
        copy.group = nil
        copy.id = UUID()
        copy.name += " Copy"
        copy.angleDeg = DiscLayer.normalizedAngle(copy.angleDeg + 30)
        mutateProject(debounce: false) { $0.layers.insert(copy, at: i + 1) }
        selection = copy.id
    }

    func mirrorSelection() {
        let ids = selectedLayerIDs
        guard !ids.isEmpty else { return }
        var next = project.layers
        var changed = false
        for i in next.indices where ids.contains(next[i].id) {
            let isCover = next[i].kind != .curvedText3D && next[i].fillMode == .cover
            guard !isCover else { continue }
            next[i] = next[i].mirrored()
            changed = true
        }
        guard changed else { return }
        checkpoint()
        mutateProject(debounce: false) { $0.layers = next }
    }

    func mirrorLayer(_ id: UUID) {
        guard let i = project.layers.firstIndex(where: { $0.id == id }) else { return }
        checkpoint()
        mutateProject(debounce: false) { $0.layers[i] = $0.layers[i].mirrored() }
    }

    func snapSelectionToRing() {
        let ids = selectedLayerIDs
        guard !ids.isEmpty else { return }
        var next = project.layers
        var changed = false
        for i in next.indices where ids.contains(next[i].id) {
            let isCover = next[i].kind != .curvedText3D && next[i].fillMode == .cover
            guard !isCover else { continue }
            next[i].radiusMm = PolarSnap.nearestRing(next[i].radiusMm)
            next[i].angleDeg = PolarSnap.snap(radiusMm: next[i].radiusMm,
                                              angleDeg: next[i].angleDeg, enabled: true).angleDeg
            changed = true
        }
        guard changed else { return }
        checkpoint()
        mutateProject(debounce: false) { $0.layers = next }
    }

    func snapLayerToRing(_ id: UUID) {
        guard let i = project.layers.firstIndex(where: { $0.id == id }) else { return }
        checkpoint()
        mutateProject(debounce: false) {
            $0.layers[i].radiusMm = PolarSnap.nearestRing($0.layers[i].radiusMm)
            $0.layers[i].angleDeg = PolarSnap.snap(radiusMm: $0.layers[i].radiusMm,
                                                   angleDeg: $0.layers[i].angleDeg, enabled: true).angleDeg
        }
    }

    func toggleSelectionVisibility() {
        let ids = selectedLayerIDs
        guard !ids.isEmpty else { return }
        let selected = project.layers.filter { ids.contains($0.id) }
        guard !selected.isEmpty else { return }
        let targetVisible = !selected.contains(where: \.isVisible)
        var next = project.layers
        for i in next.indices where ids.contains(next[i].id) {
            next[i].isVisible = targetVisible
        }
        checkpoint()
        mutateProject(debounce: false) { $0.layers = next }
    }

    func canMoveSelection(by delta: Int) -> Bool {
        canMoveLayers(selectedLayerIDs, in: project.layers, by: delta)
    }

    func moveSelection(by delta: Int) {
        var next = project.layers
        guard HoloDiscCore.moveLayers(selectedLayerIDs, in: &next, by: delta) else { return }
        checkpoint()
        mutateProject(debounce: false) { $0.layers = next }
    }

    func setSpectralTintForSelection(_ tint: LayerSpectralTint) {
        let ids = selectedLayerIDs
        guard !ids.isEmpty else { return }
        var next = project.layers
        var changed = false
        for i in next.indices where ids.contains(next[i].id) {
            if next[i].spectralTint != tint {
                next[i].spectralTint = tint
                changed = true
            }
        }
        guard changed else { return }
        checkpoint()
        project.layers = next
    }

    func renameLayer(_ id: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = project.layers.firstIndex(where: { $0.id == id }) else { return }
        guard project.layers[i].name != trimmed else { return }
        checkpoint()
        project.layers[i].name = trimmed
    }

    /// Reorder layers from front-to-back display order (as shown in the Sidebar) back into `project.layers`.
    func moveLayers(fromDisplayOffsets offsets: IndexSet, toDisplayOffset destination: Int) {
        var displayOrder = displayLayers
        let effectiveOffsets = expandedDisplayMoveOffsets(
            offsets,
            selectedIDs: selectedLayerIDs,
            displayLayers: displayOrder
        )
        displayOrder.move(fromOffsets: effectiveOffsets, toOffset: destination)
        let reordered = Array(displayOrder.reversed())
        guard reordered.map(\.id) != project.layers.map(\.id) else { return }
        checkpoint()
        mutateProject(debounce: false) { $0.layers = reordered }
    }

    private static let onboardingCompletedKey = "HoloDisc.completedAgentOnboarding.v1"

    func maybeShowOnboardingOnFirstLaunch() {
        let env = ProcessInfo.processInfo.environment
        if HoloDiscPaths.isOverridden || env["HOLODISC_SNAPSHOT_QA"] != nil { return }
        guard let defaults else { return }
        guard !defaults.bool(forKey: Self.onboardingCompletedKey), showHome,
              currentDocumentURL == nil, !hasBurnSession, !showBurnSheet,
              project.discFormat == .bdr25, burnHistory.entries.isEmpty else { return }
        showFirstDiscSheet = true
    }

    func finishFirstDiscSetup(checkDrive: Bool) {
        defaults?.set(true, forKey: Self.onboardingCompletedKey)
        guideFirstDisc = checkDrive
        showFirstDiscSheet = false
        // Resume the current document. Never replace a project or start a write.
        showHome = false
    }

    func completeAgentOnboarding() {
        defaults?.set(true, forKey: Self.onboardingCompletedKey)
        showOnboardingSheet = false
    }

    private static func runMotion(_ animation: Animation, _ updates: () -> Void) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            updates()
        } else {
            withAnimation(animation, updates)
        }
    }

    func toggleSidebar() {
        Self.runMotion(.easeOut(duration: 0.18)) {
            columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly
        }
    }

    func toggleInspector() {
        Self.runMotion(.easeOut(duration: 0.18)) {
            showInspector.toggle()
        }
    }

    func togglePlayback() {
        if mode == .animate {
            rocking.toggle()
        } else {
            spinning.toggle()
        }
    }

    private func scheduleStatusAutoClear() {
        statusClearTask?.cancel()
        guard let current = status, exportProgress == nil, !isBurning, !isEjecting else { return }
        statusClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.6))
            guard !Task.isCancelled, let self else { return }
            if self.status == current, self.exportProgress == nil, !self.isBurning, !self.isEjecting {
                withAnimation(.easeOut(duration: 0.25)) { self.status = nil }
            }
        }
    }

    func move(_ id: UUID, by delta: Int) {
        guard let i = project.layers.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard project.layers.indices.contains(j) else { return }
        checkpoint()
        mutateProject(debounce: false) { $0.layers.swapAt(i, j) }
    }

    func delete(_ id: UUID) {
        let wasSelected = layerSelection.contains(id)
        checkpoint()
        mutateProject(debounce: false) {
            $0.layers.removeAll { $0.id == id }
            if $0.animation.flipbook?.layerID == id { $0.animation.flipbook = nil }
        }
        layerSelection.reconcile(validOrderedIDs: project.layers.map(\.id), fallbackToLast: wasSelected)
    }

    func deleteSelection() {
        let ids = selectedLayerIDs
        guard !ids.isEmpty else { return }
        checkpoint()
        mutateProject(debounce: false) {
            $0.layers.removeAll { ids.contains($0.id) }
            if let flipID = $0.animation.flipbook?.layerID, ids.contains(flipID) {
                $0.animation.flipbook = nil
            }
        }
        layerSelection.reconcile(validOrderedIDs: project.layers.map(\.id), fallbackToLast: true)
    }

    /// Mutates `project` without running deep mesh equality on the main thread
    /// or firing a duplicate `didSet` recompute.
    private func mutateProject(debounce: Bool = false, deferAutosave: Bool = false, _ edit: (inout DiscProject) -> Void) {
        var next = project
        edit(&next)
        if next.layers.count < project.layers.count { next.normalizeGroups() }
        suppressNextEqualityCheck = true
        suppressNextRecompute = true
        deferringAutosave = deferAutosave
        project = next
        deferringAutosave = false
        suppressNextEqualityCheck = false
        suppressNextRecompute = false
        scheduleRecompute(debounce: debounce)
    }

    func setTextArc(_ id: UUID, _ arc: TextArcPlacement) {
        guard let i = project.layers.firstIndex(where: { $0.id == id }),
              project.layers[i].textArc != arc else { return }
        checkpoint()
        mutateProject(debounce: false) { $0.layers[i].setTextArc(arc) }
    }

    func setSymmetryMode(_ id: UUID, _ mode: SymmetryMode) {
        guard let i = project.layers.firstIndex(where: { $0.id == id }),
              project.layers[i].symmetryMode != mode else { return }
        checkpoint()
        mutateProject(debounce: false) {
            $0.layers[i].setSymmetryMode(mode, nudgeOffAxis: true)
            // Radial / kaleidoscope arrays rotate each copy around the hub; switch from global
            // Top-Arc projection to 360° Radial so side copies tilt left↔right instead of nodding.
            if $0.stereoProjectionMode == .uprightTopArc,
               $0.layers[i].fillMode == .ring,
               (mode == .radial || mode == .kaleidoscope),
               $0.layers[i].repeatCount >= 3 {
                $0.stereoProjectionMode = .tangential
            }
        }
    }

    func setSymmetryCount(_ id: UUID, _ count: Int) {
        guard let i = project.layers.firstIndex(where: { $0.id == id }) else { return }
        let range = project.layers[i].symmetryMode.countRange
        let clamped = min(range.upperBound, max(range.lowerBound, count))
        guard clamped != project.layers[i].repeatCount else { return }
        checkpoint()
        mutateProject(debounce: false) {
            $0.layers[i].repeatCount = clamped
            if $0.stereoProjectionMode == .uprightTopArc,
               $0.layers[i].fillMode == .ring,
               ($0.layers[i].symmetryMode == .radial || $0.layers[i].symmetryMode == .kaleidoscope),
               clamped >= 3 {
                $0.stereoProjectionMode = .tangential
            }
        }
    }

    func setFillMode(_ id: UUID, _ mode: LayerFillMode) {
        guard let i = project.layers.firstIndex(where: { $0.id == id }),
              project.layers[i].kind != .curvedText3D,
              project.layers[i].group == nil,
              project.layers[i].fillMode != mode else { return }
        checkpoint()
        mutateProject(debounce: false) { $0.layers[i].fillMode = mode }
    }

    func toggleVisibility(_ id: UUID) {
        guard let i = project.layers.firstIndex(where: { $0.id == id }) else { return }
        checkpoint()
        mutateProject(debounce: false) { $0.layers[i].isVisible.toggle() }
    }

    // MARK: On-disc manipulation

    private var dragGrab: (layer: UUID, dRadius: Double, dAngle: Double, pickHeight: Double, mirroredGrab: Bool)?

    /// Pick at a normalised view point; returns true when a layer drag begins.
    func beginDiscPress(view v: SIMD2<Double>, aspect: Float) -> Bool {
        guard mode == .design else { return false }
        var found: (point: SIMD2<Double>, layer: DiscLayer, instance: LayerSymmetryInstance, height: Double)?
        // First test each visible layer at its actual 3D overlay height (including zOffsetMm)
        // so both floating (+z) and recessed (-z) 3D models pick right where they appear on screen.
        if render.showOverlay {
            for layer in project.layers.reversed() where layer.isVisible {
                let height = layer.zOffsetMm + render.overlayLiftMm + 0.7
                if let p = render.discPoint(view: v, height: height, aspect: aspect),
                   let inst = DiscHitTester.matchedInstance(of: layer, at: p) {
                    found = (p, layer, inst, height)
                    break
                }
            }
        }
        // Fallback: pick directly on the etched disc surface (z = 0).
        if found == nil,
           let p = render.discPoint(view: v, height: 0, aspect: aspect),
           let hit = DiscHitTester.hit(at: p, in: project.layers) {
            found = (p, hit.layer, hit.instance, 0)
        }
        guard let found else { return false }
        let layer = found.layer
        let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        let modifiers = SelectionModifiers(eventFlags: flags)
        selectLayer(layer.id, modifiers: modifiers)
        if !modifiers.isEmpty {
            dragGrab = nil
            return true
        }
        let polar = DiscHitTester.polar(found.point)
        if layer.fillMode == .cover && layer.kind != .curvedText3D {
            // Direct canvas drag pans full-disc layers in disc XY mm (same feel as dragging spot layers).
            dragGrab = (layer.id, layer.coverOffsetXMm - found.point.x, layer.coverOffsetYMm - found.point.y, found.height, false)
        } else if found.instance.mirrorLocalX {
            // Relative grab: dragging any copy moves the whole symmetry group. A mirrored
            // copy moves opposite in angle so the copy under the cursor tracks it.
            dragGrab = (layer.id, layer.radiusMm - polar.radiusMm, layer.angleDeg + polar.angleDeg, found.height, true)
        } else {
            dragGrab = (layer.id, layer.radiusMm - polar.radiusMm, layer.angleDeg - polar.angleDeg, found.height, false)
        }
        checkpoint()
        return true
    }

    func dragDisc(view v: SIMD2<Double>, aspect: Float) {
        guard let grab = dragGrab, let p = render.discPoint(view: v, height: grab.pickHeight, aspect: aspect),
              let i = project.layers.firstIndex(where: { $0.id == grab.layer }) else { return }
        let polar = DiscHitTester.polar(p)
        if project.layers[i].fillMode == .cover && project.layers[i].kind != .curvedText3D {
            var ox = DiscLayer.clampCoverOffset(p.x + grab.dRadius)
            var oy = DiscLayer.clampCoverOffset(p.y + grab.dAngle)
            let prevXZero = abs(project.layers[i].coverOffsetXMm) < 1e-6
            let prevYZero = abs(project.layers[i].coverOffsetYMm) < 1e-6
            if snapEnabled {
                let snapThreshold = 1.8
                if abs(ox) <= snapThreshold { ox = 0 }
                if abs(oy) <= snapThreshold { oy = 0 }
                let hitNewCenterAxis = (ox == 0 && !prevXZero) || (oy == 0 && !prevYZero)
                if hitNewCenterAxis {
                    HapticManager.shared.alignment(throttled: true)
                }
            }
            activeSnap = nil
            guard project.layers[i].coverOffsetXMm.bitPattern != ox.bitPattern
                    || project.layers[i].coverOffsetYMm.bitPattern != oy.bitPattern else { return }
            mutateProject(debounce: true, deferAutosave: true) {
                $0.layers[i].coverOffsetXMm = ox
                $0.layers[i].coverOffsetYMm = oy
            }
            return
        }
        let isText = project.layers[i].kind == .curvedText3D
        let rawAngle = grab.mirroredGrab ? (grab.dAngle - polar.angleDeg) : (polar.angleDeg + grab.dAngle)
        let prevRing = activeSnap?.ring
        let prevAxis = activeSnap?.axis
        let snapped = PolarSnap.snap(radiusMm: polar.radiusMm + grab.dRadius,
                                     angleDeg: rawAngle, enabled: snapEnabled,
                                     radiusRange: isText ? 26...56 : 20...58)
        activeSnap = snapEnabled ? snapped : nil
        if snapEnabled {
            let hitNewRing = snapped.ring != nil && snapped.ring != prevRing
            let hitNewAxis = snapped.axis != nil && snapped.axis != prevAxis
            if hitNewRing || hitNewAxis {
                HapticManager.shared.alignment(throttled: true)
            }
        }
        guard project.layers[i].radiusMm.bitPattern != snapped.radiusMm.bitPattern
                || project.layers[i].angleDeg.bitPattern != snapped.angleDeg.bitPattern else { return }
        mutateProject(debounce: true, deferAutosave: true) {
            $0.layers[i].radiusMm = snapped.radiusMm
            $0.layers[i].angleDeg = snapped.angleDeg
        }
    }

    func endDiscDrag() {
        guard dragGrab != nil else { return }
        dragGrab = nil
        activeSnap = nil
        if session.hasUnsavedChanges { scheduleAutosave() }
    }

    func clickEmptyDisc() {
        guard mode == .design else { return }
        let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        guard SelectionModifiers(eventFlags: flags).isEmpty else { return }
        clearSelection()
    }

    // MARK: Import

    static let modelTypes: [UTType] = ModelImporter.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
    static let designTypes: [UTType] = DesignReliefImporter.supportedExtensions.compactMap { UTType(filenameExtension: $0) }

    func applyViewingPreset(_ preset: ViewingConfigurationPreset) {
        viewingPreset = preset
        preset.apply(to: &render)
        showBowtieGuide = preset.showsBowtieGuide
        if preset == .bdTurntable360 {
            spinning = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        } else if preset == .bdWideStereo || preset == .dvdStereo {
            spinning = false
        }
        status = "\(preset.label) · \(preset.viewingGuide)"
    }

    func importModel(_ url: URL, includeOnDisc: Bool = false, name: String? = nil, centerpiece: Bool = false) {
        let name = name ?? url.deletingPathExtension().lastPathComponent
        let token = documentToken
        let ext = url.pathExtension.lowercased()
        let needsPrep = (ext == "ply" || ext == "splat")
        status = needsPrep ? "Loading \(url.lastPathComponent) for prep…" : "Importing \(url.lastPathComponent)…"
        Task {
            do {
                if needsPrep {
                    let prepSource: SplatPrepSession.Source = try await Task.detached(priority: .userInitiated) {
                        if GaussianSplatImporter.isGaussianSplatFile(url) {
                            let raw = try GaussianSplatImporter.loadSplats(url, minOpacity: 0.05)
                            return .splats(
                                url: url,
                                name: name,
                                rawSplats: raw,
                                includeOnDisc: includeOnDisc,
                                centerpiece: centerpiece
                            )
                        } else {
                            let loaded = try ModelImporter.load(url)
                            return .mesh(
                                name: name,
                                mesh: loaded,
                                existingLayerID: nil,
                                sourceURL: url,
                                includeOnDisc: includeOnDisc,
                                centerpiece: centerpiece
                            )
                        }
                    }.value
                    guard documentToken == token else { return }
                    showHome = false
                    status = nil
                    enqueueSplatPrepSession(SplatPrepSession(source: prepSource))
                    return
                }

                let loaded = try await Task.detached(priority: .userInitiated) {
                    try ModelImporter.load(url)
                }.value
                guard documentToken == token else { return }
                finishPreparedModelImport(
                    mesh: loaded,
                    name: name,
                    sourceURL: url,
                    includeOnDisc: includeOnDisc,
                    centerpiece: centerpiece,
                    isSplat: false
                )
            } catch {
                guard documentToken == token else { return }
                fail(error)
            }
        }
    }

    func finishPreparedModelImport(
        mesh: TriangleMesh,
        name: String,
        sourceURL: URL?,
        includeOnDisc: Bool,
        centerpiece: Bool,
        isSplat: Bool
    ) {
        add(DiscLayer(
            name: name,
            content: .model3D(mesh),
            radiusMm: 41,
            angleDeg: centerpiece ? 270 : nextAngle,
            scale: centerpiece ? 13 : 10,
            depthScale: 0.7
        ))
        if includeOnDisc, let sourceURL { addMedia([sourceURL], crate: .threeD) }
        let fileLabel = sourceURL?.lastPathComponent ?? name
        status = isSplat
            ? "Imported Gaussian splat · \(fileLabel) · \(mesh.triangleCount) triangles"
            : "Imported \(fileLabel) · \(mesh.triangleCount) triangles"
    }

    func openMeshPrep(for layerID: UUID) {
        guard let layer = project.layers.first(where: { $0.id == layerID }),
              case .model3D(let mesh) = layer.content else { return }
        // Bake any existing inspector Euler angles into the starting mesh so the prep preview matches the canvas.
        let starting = mesh.cropped(
            yawDeg: layer.yaw3DDeg,
            pitchDeg: layer.pitch3DDeg,
            rollDeg: layer.roll3DDeg,
            crop: SplatCropBox()
        )
        enqueueSplatPrepSession(SplatPrepSession(source: .mesh(
            name: layer.name,
            mesh: starting.isEmpty ? mesh : starting,
            existingLayerID: layer.id,
            sourceURL: nil,
            includeOnDisc: false,
            centerpiece: false
        )))
    }

    func setCoverOffset(layerID: UUID, x: Double, y: Double, debounce: Bool) {
        guard let idx = project.layers.firstIndex(where: { $0.id == layerID }) else { return }
        let cx = DiscLayer.clampCoverOffset(x)
        let cy = DiscLayer.clampCoverOffset(y)
        mutateProject(debounce: debounce, deferAutosave: debounce) {
            $0.layers[idx].coverOffsetXMm = cx
            $0.layers[idx].coverOffsetYMm = cy
        }
    }

    func commitCoverPan() {
        if session.hasUnsavedChanges { scheduleAutosave() }
        scheduleRecompute(debounce: false)
    }

    func resetCoverOffset(layerID: UUID) {
        guard let idx = project.layers.firstIndex(where: { $0.id == layerID }) else { return }
        guard abs(project.layers[idx].coverOffsetXMm) > 1e-6 || abs(project.layers[idx].coverOffsetYMm) > 1e-6 else { return }
        checkpoint()
        mutateProject {
            $0.layers[idx].coverOffsetXMm = 0
            $0.layers[idx].coverOffsetYMm = 0
        }
    }

    func applyPreparedMeshTrim(_ trimmed: TriangleMesh, to layerID: UUID) {
        guard let idx = project.layers.firstIndex(where: { $0.id == layerID }) else { return }
        let layerName = project.layers[idx].name
        checkpoint()
        mutateProject {
            $0.layers[idx].content = .model3D(trimmed)
            $0.layers[idx].yaw3DDeg = 0
            $0.layers[idx].pitch3DDeg = 0
            $0.layers[idx].roll3DDeg = 0
        }
        status = "Trimmed \(layerName) · \(trimmed.triangleCount) triangles"
    }

    func importDesign(_ url: URL) {
        let name = url.deletingPathExtension().lastPathComponent
        let token = documentToken
        status = "Cutting out & extruding \(url.lastPathComponent)…"
        Task {
            do {
                let (cutout, extrudedMesh): (SubjectCutoutResult, TriangleMesh?) = try await Task.detached {
                    let c = try SubjectCutoutEngine.cutOut(url: url, maxDimension: 768)
                    let m: TriangleMesh? = (c.recommendedMode == .extrude3D)
                        ? try SubjectCutoutEngine.extrudeSilhouetteMesh(c, thickness: 0.30, bevel: 0, resolution: 128)
                        : nil
                    return (c, m)
                }.value
                guard documentToken == token else { return }
                if let extrudedMesh {
                    var layer = DiscLayer(
                        name: name,
                        content: .model3D(extrudedMesh),
                        radiusMm: 41,
                        angleDeg: 90,
                        scale: 14,
                        yaw3DDeg: -18,
                        pitch3DDeg: 12,
                        depthScale: 1.0,
                        zOffsetMm: 0.0
                    )
                    layer.fillMode = .cover
                    layer.coverZoom = 0.72
                    add(layer)
                    status = "Cut out (\(cutout.backend.rawValue)) & extruded \(url.lastPathComponent) · \(extrudedMesh.triangleCount) tris"
                } else {
                    add(DiscLayer(name: name, content: .design2D(cutout.designBitmap, ReliefSettings()), radiusMm: 41,
                                  angleDeg: nextAngle, scale: 12, depthScale: 1))
                    status = "Cut out (\(cutout.backend.rawValue)) & embossed \(url.lastPathComponent) · \(cutout.width)×\(cutout.height) px"
                }
            } catch {
                guard documentToken == token else { return }
                fail(error)
            }
        }
    }

    /// Animated GIF / APNG or a multi-file PNG/JPEG sequence → tilt flipbook.
    func importFlipbook(_ urls: [URL]) {
        let name = urls.count == 1 ? urls[0].deletingPathExtension().lastPathComponent : "Flipbook"
        let token = documentToken
        status = "Decoding frames…"
        Task {
            do {
                let frames = try await Task.detached {
                    urls.count == 1 ? try FlipbookImporter.frames(url: urls[0]) : try FlipbookImporter.frames(sequence: urls)
                }.value
                guard documentToken == token else { return }
                checkpoint()
                var layer = DiscLayer(name: name, content: .design2D(frames[0], ReliefSettings()), radiusMm: 41,
                                      angleDeg: 270, scale: 13, depthScale: 1)
                layer.carrierPeriodUm = 1.0
                mutateProject {
                    if let old = $0.animation.flipbook?.layerID { $0.layers.removeAll { $0.id == old } }
                    $0.layers.append(layer)
                    $0.animation.flipbook = Flipbook(name: name, frames: frames, layerID: layer.id)
                    $0.animation.mode = .tiltFlipbook
                }
                selection = layer.id
                mode = .animate
                status = "Flipbook \(name) · \(frames.count) frames on the tilt timeline"
            } catch {
                guard documentToken == token else { return }
                fail(error)
            }
        }
    }

    func clearFlipbook() {
        checkpoint()
        project.animation.flipbook = nil
    }

    nonisolated static func inferredCrate(for url: URL) -> MixtapeCrate {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "mp3", "wav", "flac", "m4a", "aac", "aiff", "aif", "ogg", "opus", "alac":
            return .audio
        case "mp4", "mov", "m4v", "mkv", "webm", "avi":
            return .video
        case "png", "jpg", "jpeg", "heic", "tiff", "tif", "webp", "gif", "svg", "pdf":
            return .images
        case "usdz", "usd", "usda", "usdc", "obj", "stl", "ply", "splat", "dae", "abc", "glb", "gltf":
            return .threeD
        default:
            return .extras
        }
    }

    func addMedia(_ urls: [URL], crate: MixtapeCrate? = nil) {
        let token = documentToken
        Task {
            do {
                let files = try await Task.detached {
                    try urls.flatMap { url in
                        var isDir: ObjCBool = false
                        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                        let folder: String
                        if let crate {
                            folder = crate.folder
                        } else if exists && isDir.boolValue {
                            folder = ""
                        } else {
                            folder = Self.inferredCrate(for: url).folder
                        }
                        return try MediaFile.collect(url, under: folder)
                    }
                }.value
                guard documentToken == token else { return }
                checkpoint()
                let incoming = Set(files.map(\.discPath))
                mutateProject { next in
                    next.mediaFiles.removeAll { incoming.contains($0.discPath) }
                    next.mediaFiles += files
                    if let fixed = next.discSpan.fixedClusters, fixed < next.minimumClusters {
                        next.discSpan = .autoFit
                    }
                }
                let target = crate.map { " to /\($0.folder)/" } ?? ""
                status = "Added \(files.count) file\(files.count == 1 ? "" : "s")\(target) · \(formatBytes(project.mediaBytes)) total"
            } catch {
                guard documentToken == token else { return }
                fail(error)
            }
        }
    }

    func removeMedia(_ id: UUID) {
        checkpoint()
        project.mediaFiles.removeAll { $0.id == id }
    }

    func mediaFiles(in crate: MixtapeCrate) -> [MediaFile] {
        project.mediaFiles.filter { $0.discPath.hasPrefix(crate.folder + "/") }
    }

    /// Route dropped / opened files: a `.holodisc` project opens (it is a
    /// folder on disk, so it must be caught before it becomes disc media),
    /// models → 3-D layer, animations → flipbook, artwork → relief, anything
    /// else (incl. folders) → disc media.
    private struct ClassifiedImport: Sendable {
        var packages: [URL] = []
        var nonPackages: [URL] = []
        var flipbookSequence: [URL] = []
        var models: [URL] = []
        var animatedFlipbooks: [URL] = []
        var designs: [URL] = []
        var media: [URL] = []
    }

    func importFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let currentMode = mode
        let token = documentToken
        Task {
            // Classify off the main thread so disk header probes (project packages, animated GIF/APNG,
            // Gaussian splats) never stall drag-and-drop on the UI thread.
            let classified = await Task.detached(priority: .userInitiated) { () -> ClassifiedImport in
                var out = ClassifiedImport()
                for url in urls {
                    if ProjectStore.isProjectPackage(url) {
                        out.packages.append(url)
                    } else {
                        out.nonPackages.append(url)
                    }
                }
                guard out.packages.isEmpty else { return out }
                if currentMode == .mixtape {
                    out.media = out.nonPackages
                    return out
                }
                let stills = out.nonPackages.filter { FlipbookImporter.stillExtensions.contains($0.pathExtension.lowercased()) }
                if currentMode == .animate, stills.count >= 2, stills.count == out.nonPackages.count {
                    out.flipbookSequence = stills
                    return out
                }
                for url in out.nonPackages {
                    let ext = url.pathExtension.lowercased()
                    if ModelImporter.canImport(url) {
                        out.models.append(url)
                    } else if ["gif", "png", "apng", "webp"].contains(ext), FlipbookImporter.isAnimated(url) {
                        out.animatedFlipbooks.append(url)
                    } else if DesignReliefImporter.canImport(url) {
                        out.designs.append(url)
                    } else {
                        out.media.append(url)
                    }
                }
                return out
            }.value
            guard documentToken == token else { return }

            if let package = classified.packages.first {
                let others = classified.nonPackages
                let extraProjects = classified.packages.count - 1
                openProject(at: package) { [weak self = self] in
                    guard let self else { return }
                    if !others.isEmpty { self.importFiles(others) }
                    if extraProjects > 0 {
                        let plural = extraProjects == 1 ? "project was" : "projects were"
                        let note = "\(extraProjects) other \(plural) not opened (one project at a time)"
                        self.status = self.status.map { "\($0) · \(note)" } ?? note
                    }
                }
                return
            }
            if !classified.flipbookSequence.isEmpty {
                importFlipbook(classified.flipbookSequence)
                return
            }
            for url in classified.models { importModel(url) }
            for url in classified.animatedFlipbooks { importFlipbook([url]) }
            for url in classified.designs { importDesign(url) }
            if !classified.media.isEmpty { addMedia(classified.media) }
        }
    }

    func handleDrop(_ providers: [NSItemProvider], crate: MixtapeCrate? = nil) -> Bool {
        let usable = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !usable.isEmpty else { return false }
        Task {
            let urls = await Self.urls(from: usable)
            guard !urls.isEmpty else { return }
            if let crate { addMedia(urls, crate: crate) } else { importFiles(urls) }
        }
        return true
    }

    static func urls(from providers: [NSItemProvider]) async -> [URL] {
        var out: [URL] = []
        for provider in providers {
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
            }
            if let url { out.append(url) }
        }
        return out
    }

    // MARK: Panels

    func openPanel(types: [UTType]?, directories: Bool = false, multiple: Bool = true) -> [URL] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = multiple
        panel.canChooseDirectories = directories
        panel.canChooseFiles = true
        if let types { panel.allowedContentTypes = types }
        return panel.runModal() == .OK ? panel.urls : []
    }

    func chooseImport() {
        let urls = openPanel(types: nil, directories: true)
        if !urls.isEmpty { importFiles(urls) }
    }

    func chooseFlipbook() {
        let urls = openPanel(types: [.gif, .png, .jpeg, .heic, .tiff, .webP])
        if !urls.isEmpty { importFlipbook(urls) }
    }

    func chooseMedia(for crate: MixtapeCrate?) {
        let urls = openPanel(types: nil, directories: true)
        if !urls.isEmpty { addMedia(urls, crate: crate) }
    }

    // MARK: Mixtape

    func applyBlueprint(_ bp: MixtapeBlueprint) {
        checkpoint()
        var next = project
        next.title = bp.volumeName
        func setArc(_ text: String, bottom: Bool) {
            guard !text.isEmpty else { return }
            if let i = next.layers.firstIndex(where: { $0.textSpec?.flipForBottomArc == bottom }),
               var spec = next.layers[i].textSpec {
                spec.text = text
                next.layers[i].content = .curvedText3D(spec)
                next.layers[i].name = text
            } else {
                next.layers.append(DiscLayer(
                    name: text, content: .curvedText3D(CurvedTextSpec(text: text, fontSizeMm: bottom ? 4.4 : 5.6,
                                                                      trackingEm: 0.12, flipForBottomArc: bottom)),
                    radiusMm: bottom ? 48 : 50, angleDeg: bottom ? 270 : 90, scale: 1, curveAroundDisc: true,
                    carrierPeriodUm: bottom ? 1.19 : 1.02))
            }
        }
        setArc(bp.topArcText, bottom: false)
        setArc(bp.bottomArcText, bottom: true)
        if !next.layers.contains(where: { $0.kind == .model3D }) {
            next.layers.insert(DiscLayer(name: bp.centerShape.label, content: .model3D(bp.centerShape.mesh), radiusMm: 41,
                                         angleDeg: 270, scale: 11, depthScale: 0.6), at: 0)
        }
        next.animation.mode = .tiltFlipbook
        next.animation.flipbook = nil
        next.animation.preset = bp.recommendedAnimation.motion
        next.animation.frameCount = bp.recommendedAnimation.frames
        do {
            let dir = Self.mixtapeDirectory.appending(path: bp.volumeName, directoryHint: .isDirectory)
            let docs = try MixtapeCurator.writeDocuments(bp, into: dir)
            let fresh = try docs.flatMap { try MediaFile.collect($0) }
            let paths = Set(fresh.map(\.discPath))
            next.mediaFiles.removeAll { paths.contains($0.discPath) }
            next.mediaFiles += fresh
            if next.discSpan.fixedClusters.map({ $0 < next.minimumClusters }) ?? false { next.discSpan = .autoFit }
        } catch {
            fail(error)
        }
        project = next
        layerSelection.reconcile(validOrderedIDs: project.layers.map(\.id), fallbackToLast: true)
        status = "Applied \(bp.volumeName) · title, arcs, \(bp.recommendedAnimation.motion.label) animation, liner notes"
    }

    /// Public read-only token so async sheet/agent completions can verify the same document is still open.
    var currentDocumentToken: Int { documentToken }

    func generateCenterpiece(prompt: String) {
        let token = documentToken
        meshy.prompt = prompt
        meshy.includeOnDisc = true
        meshy.mode = .text
        showMeshySheet = true
        meshy.generate { [weak self] url in
            guard let self, self.documentToken == token else { return }
            self.importModel(url, includeOnDisc: true, name: "Centerpiece", centerpiece: true)
        }
    }

    static var mixtapeDirectory: URL { HoloDiscPaths.mixtapes }

    // MARK: Generate

    /// A generation is running in one of the two sheets. Opening the other sheet would close
    /// this one and cancel the run — for Meshy, a job that is already paid for — so the
    /// commands below leave a working sheet alone.
    var isGenerating: Bool { meshy.isWorking || depth.isWorking }

    /// Prompt or photo → Depth Pro 2 → hologram relief (⇧⌘D).
    func openDepthStudio() {
        guard !meshy.isWorking else { return NSSound.beep() }
        if depth.source == .saved { depth.source = .prompt }
        showMeshySheet = false
        showDepthSheet = true
    }

    /// Meshy text / image → 3-D model (⇧⌘G).
    func openMeshyStudio() {
        guard !depth.isWorking else { return NSSound.beep() }
        if meshy.mode == .saved { meshy.mode = .text }
        showDepthSheet = false
        showMeshySheet = true
    }

    /// Everything generated before: Meshy models and depth holograms on disk.
    func openSavedAssets() {
        guard !isGenerating else { return NSSound.beep() }
        meshy.mode = .saved
        showDepthSheet = false
        showMeshySheet = true
    }

    /// A second click while the relief is still being built must not add it twice.
    @ObservationIgnored private var addingHologram = false

    /// A relief sits like imported artwork: centred in the data zone, full depth
    /// (or full-disc CSS `cover` when built as a hole-aware mandala).
    private func addHologramRelief(_ mesh: TriangleMesh, name: String, fillMode: LayerFillMode = .ring) {
        add(DiscLayer(name: name, content: .model3D(mesh), radiusMm: 41, angleDeg: nextAngle, scale: 12,
                      depthScale: 1, fillMode: fillMode))
        status = "Added \(name) · \(mesh.triangleCount) triangles"
    }

    /// “Add 3D Hologram to Disc”: the relief on screen in the depth sheet
    /// becomes a layer (selected, auto-saved with the project) and the sheet
    /// closes. A relief that cannot be built stays in the sheet, which says why.
    func addDepthHologram() {
        let studio = depth
        guard studio.hasDepth, !studio.isWorking, !addingHologram else { return }
        let name = studio.layerName
        let isMandala = studio.framing == .discMandala || studio.settings.annularMask
        if isMandala && !studio.settings.annularMask {
            studio.settings.annularMask = true
        }
        let token = documentToken
        addingHologram = true
        Task {
            defer { addingHologram = false }
            guard let mesh = try? await studio.currentMesh(), documentToken == token else { return }
            addHologramRelief(mesh, name: name, fillMode: isMandala ? .cover : .ring)
            studio.rememberSettings()
            showDepthSheet = false
        }
    }

    /// Tune a saved depth hologram again in the depth sheet (not while it is generating:
    /// loading would replace that run).
    func adjustSavedDepth(_ asset: SavedDepthAsset) {
        guard !isGenerating else { return NSSound.beep() }
        depth.load(asset)
        showMeshySheet = false
        showDepthSheet = true
    }

    /// Put a saved depth hologram back on the disc with the settings it was
    /// last tuned with. Returns what went wrong (shown in the list), if anything.
    func addSavedDepth(_ asset: SavedDepthAsset) async -> String? {
        let token = documentToken
        do {
            let mesh = try await Task.detached(priority: .userInitiated) {
                let cache = DepthCacheStore()
                return try DepthReliefBuilder.buildMesh(
                    cache.loadDepth(asset),
                    normalMap: cache.loadNormalMap(asset),
                    settings: asset.settings.clamped
                )
            }.value
            guard documentToken == token else { return nil }
            addHologramRelief(mesh, name: DepthStudio.layerName(for: asset),
                              fillMode: asset.settings.annularMask ? .cover : .ring)
            return nil
        } catch {
            return Self.describe(error)
        }
    }

    /// Put a model from the Meshy cache back on the disc. Returns what went
    /// wrong (shown in the list), if anything.
    func addSavedMesh(_ asset: SavedMeshAsset) async -> String? {
        let token = documentToken
        do {
            let url = asset.url
            let mesh = try await Task.detached(priority: .userInitiated) { try ModelImporter.load(url) }.value
            guard documentToken == token else { return nil }
            add(DiscLayer(name: asset.name, content: .model3D(mesh), radiusMm: 41, angleDeg: nextAngle, scale: 10,
                          depthScale: 0.7))
            status = "Added \(asset.name) · \(mesh.triangleCount) triangles"
            return nil
        } catch {
            return Self.describe(error)
        }
    }

    // MARK: AI Disc Designer

    func openDesignAgent() {
        if !showInspector {
            Self.runMotion(.easeOut(duration: 0.18)) { showInspector = true }
        }
        inspectorTab = .agent
        focusAgentInputToken &+= 1
    }

    func openReviewPanel() {
        if !showInspector {
            Self.runMotion(.easeOut(duration: 0.18)) { showInspector = true }
        }
        inspectorTab = .agent
        showReviewCouncilPopover = true
    }

    @discardableResult
    func applyDesignPlan(_ plan: DiscDesignPlan) -> DiscDesignApplyReport {
        var next = project
        let report = DiscDesignEngine.apply(plan, to: &next)
        if report.didChange {
            checkpoint()
            project = next
            render.lightElevationDeg = project.lightElevationDeg
            render.lightAzimuthDeg = project.lightAzimuthDeg
            if let lastAdded = report.addedLayerIDs.last {
                selection = lastAdded
            } else {
                layerSelection.reconcile(validOrderedIDs: project.layers.map(\.id), fallbackToLast: true)
            }
            status = report.badges.isEmpty ? report.summary : "AI Agent · \(report.badges.joined(separator: ", "))"
        }
        if let vp = report.viewingPreset {
            applyViewingPreset(vp)
        }
        return report
    }

    func fulfillPrismLayers(_ request: DeferredAssetRequest.PrismLayers, layers: [DiscLayer]) {
        guard !layers.isEmpty else { return }
        checkpoint()
        var next = project
        if let placeholderID = request.placeholderLayerID,
           let index = next.layers.firstIndex(where: { $0.id == placeholderID }) {
            next.layers.remove(at: index)
            next.layers.insert(contentsOf: layers, at: index)
        } else {
            next.layers.append(contentsOf: layers)
        }
        selection = layers.first?.id
        project = next
        status = "Placed \(layers.count) prism layers for \(request.name)"
    }

    func fulfillDeferredAsset(_ request: DeferredAssetRequest, content: LayerContent) {
        checkpoint()
        var next = project
        if let placeholderID = request.placeholderLayerID,
           let index = next.layers.firstIndex(where: { $0.id == placeholderID }) {
            next.layers[index].content = content
            if request.placement.fitDepth {
                let fitted = next.fittingParallax(next.layers[index])
                next.layers[index] = fitted
            }
            selection = placeholderID
        } else {
            let layer = request.placement.layer(name: request.name, content: content)
            let fitted = request.placement.fitDepth ? next.fittingParallax(layer) : layer
            next.layers.append(fitted)
            selection = layer.id
        }
        project = next
        status = "Placed \(request.name)"
    }

    // MARK: Export

    func makeWriter(field: HologramField? = nil) throws -> HybridISOWriter {
        try HybridISOWriter(project: project, field: field ?? self.field)
    }

    func exportISO() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "iso") ?? .data]
        panel.nameFieldStringValue = "\(project.title.lowercased())-\(project.discClusters)c.iso"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportISO(to: url)
    }

    func exportISO(to url: URL) {
        guard exportTask == nil else { return }
        exportProgress = 0
        status = "Writing \(url.lastPathComponent)…"
        exportTask = Task { [weak self] in
            guard let self else { return }
            defer { self.exportTask = nil }
            self.status = "Building master hologram field…"
            let snapshot = self.project
            let masterField = await self.ensureFullResField(burnMaster: true)
            guard !Task.isCancelled else { self.exportProgress = nil; return }
            self.status = "Writing \(url.lastPathComponent)…"
            let writer: HybridISOWriter
            do { writer = try HybridISOWriter(project: snapshot, field: masterField) } catch {
                self.exportProgress = nil
                return self.fail(error)
            }
            let progress = ProgressRelay()
            let name = url.lastPathComponent
            let total = writer.plan.totalClusters
            let poll = Task { @MainActor [weak self] in
                var eta = BurnETATracker(startTime: ProcessInfo.processInfo.systemUptime)
                while !Task.isCancelled, let self {
                    let fraction = progress.fraction
                    let live = eta.update(at: ProcessInfo.processInfo.systemUptime,
                                          clustersWritten: Int(fraction * Double(total)), totalClusters: total)
                    self.exportProgress = fraction
                    self.status = Self.exportStatus(name, fraction: fraction,
                                                    remainingSeconds: live.estimatedRemainingSeconds)
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            defer { poll.cancel() }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try writer.write(to: url) { done, total in progress.fraction = Double(done) / Double(total) }
                }.value
                poll.cancel()
                self.exportProgress = nil
                self.status = "Exported \(url.lastPathComponent) · \(formatBytes(writer.plan.totalBytes))"
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                poll.cancel()
                self.exportProgress = nil
                self.fail(error)
            }
        }
    }

    /// HUD line while an image is written: `Writing disc.iso · 42% · ~38 s left`.
    static func exportStatus(_ name: String, fraction: Double, remainingSeconds: Double?) -> String {
        let percent = Int((min(1, max(0, fraction)) * 100).rounded(.down))
        var line = "Writing \(name) · \(percent)%"
        if fraction < 1, let remainingSeconds { line += " · " + BurnETATracker.formatRemaining(remainingSeconds) }
        return line
    }

    // MARK: Optical drives

    // The UI test modes exercise real app code with virtual devices only.
    // Do not probe a connected USB burner when running a download check.
    private nonisolated static func discoverDrives() -> [OpticalDrive] {
        let env = ProcessInfo.processInfo.environment
        if env["HOLODISC_E2E_FLOW"] == "1" || env["HOLODISC_VERIFY_LIVE_ACTIVITY"] == "1" {
            return [.virtualCDDryRun, .virtualDVDDryRun, .virtualDryRun]
        }
        return OpticalBurner.availableDrives()
    }

    /// Poll attached drives every 3 s (cheap IORegistry walk, never during a
    /// burn or eject). Also poll media while a pending queue is visible.
    private func startDriveMonitor() {
        driveMonitor?.cancel()
        driveMonitor = Task { [weak self] in
            while !Task.isCancelled {
                if let self, !self.isBurnActive, !self.isEjecting {
                    let scan = self.driveScan
                    let found = await Task.detached(priority: .utility) { Self.discoverDrives() }.value
                    if scan == self.driveScan { self.applyDrives(found, forceProbe: false) }
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private static func signature(_ drives: [OpticalDrive]) -> [String] {
        drives.filter { !$0.isVirtual }.map { "\($0.id)|\($0.bsdName ?? "-")" }
    }

    private func applyDrives(_ found: [OpticalDrive], forceProbe: Bool) {
        guard !isBurnActive, !isEjecting else { return }
        let changed = Self.signature(found) != Self.signature(drives)
        drives = found
        let previous = selectedDrive
        selectedDrive = .selection(in: found, previous: hasDriveSelection ? previous : nil, format: project.discFormat)
        hasDriveSelection = true
        if autoPrint, !canAutoPrint { autoPrint = false }
        if forceProbe || selectedDrive != previous || (changed && !selectedDrive.isVirtual) {
            invalidatePrintCheck()
            probeSelectedDrive()
        } else {
            pollQueue()
        }
    }

    func refreshDrives(probe: Bool = false) {
        guard !isBurnActive, !isEjecting else { return }
        invalidatePrintCheck()
        driveScan += 1
        let scan = driveScan
        if probe {
            probeTask?.cancel()
            driveProbe = nil
            driveProbeError = nil
            isProbingDrive = true
        }
        Task {
            let found = await Task.detached(priority: .userInitiated) { Self.discoverDrives() }.value
            guard scan == driveScan else { return }
            applyDrives(found, forceProbe: probe)
        }
    }

    func selectDrive(_ drive: OpticalDrive) {
        guard !isBurnActive, !isEjecting else { return }
        invalidatePrintCheck()
        driveScan += 1
        hasDriveSelection = true
        selectedDrive = drive.isVirtual ? .virtualDrive(for: project.discFormat) : drive
        if autoPrint, !canAutoPrint { autoPrint = false }
        probeSelectedDrive()
    }

    // MARK: Background-Capable Burn Orchestration

    func startBurn(overrideProject: DiscProject? = nil, expectedDrive: OpticalDrive? = nil,
                   calibrationRing: Bool = false, queued: PrintQueueItem? = nil, photoTrial: DriveCalibration? = nil,
                   automaticProbe: DiscProbe? = nil) {
        guard !isBurnActive, !isEjecting, expectedDrive == nil || expectedDrive == selectedDrive else { return }
        let speed = queued?.speed ?? burnSpeed
        let document = queued?.document ?? documentToken
        let original = queued?.original ?? project
        let snapshot = overrideProject ?? project
        let drive = selectedDrive.isVirtual ? OpticalDrive.virtualDrive(for: snapshot.discFormat) : selectedDrive
        if !drive.isVirtual {
            guard let probe = driveProbe, !isProbingDrive else {
                fail(BurnError.notReady("Check the drive and insert a matching blank disc."))
                return
            }
            if let issue = BurnPreflight.issue(snapshot, drive: drive, probe: probe) {
                fail(BurnError.notReady(issue))
                return
            }
        }
        invalidatePrintCheck()
        queue.used(drive, probe: driveProbe)
        burnedSpeed = speed
        let selectedDisc = drive.isVirtual ? nil : driveProbe?.selection
        let key = DriveCalibrationKey(probe: driveProbe, isVirtual: drive.isVirtual, speed: speed)
        if let photoTrial {
            guard queued == nil, key == photoTrial.key, photoTrial.trim == snapshot.spiralShearTrimDeg,
                  photoTrial.preset == snapshot.mediaPreset else {
                fail(BurnError.notReady("The drive or disc changed. Refresh the drive before burning."))
                return
            }
        }
        burnedCalibration = photoTrial ?? key.flatMap { DriveCalibration(key: $0, project: snapshot) }
        burnedDriveTest = nil
        burnedTileDocument = nil
        activeHistoryID = nil
        burnProgress = nil
        burnProgressReceivedAt = Date()
        burnCancelling = false
        burnPreparing = true
        burnedDrive = drive
        burnedViewingInstruction = snapshot.viewingInstruction
        burnProjectTitle = snapshot.title.isEmpty ? "Untitled Disc" : snapshot.title
        burnedDiscFormat = snapshot.discFormat
        burnedRenderStyle = snapshot.renderStyle
        burnField = calibrationRing || queued != nil ? .blank() : field
        burnFieldVersion &+= 1
        let plannedMap = snapshot.radialMap(
            activeOuterRadiusMm: overrideProject == nil && snapshot.trimUnusedOuterMargin
                ? cachedActiveOuterRadiusMm ?? field.activeOuterRadiusMm()
                : nil
        )
        burnedMap = plannedMap
        let speedText = speed.label
        let initialETA = plannedMap.estimatedBurnSeconds(speed: speed, probe: driveProbe)
        BurnLiveActivityController.shared.beginBurn(
            projectTitle: burnProjectTitle,
            driveName: drive.displayName,
            isVirtual: drive.isVirtual,
            speedLabel: speedText,
            initialEstimatedSeconds: initialETA
        )
        let cancellation = OpticalBurner.Cancellation()
        burnCancellation = cancellation
        isBurning = true
        burnTask = Task { [weak self] in
            guard let self else { return }
            defer { self.finishBurnJob() }
            guard !cancellation.isCancelled else { return }
            // Studio allows edits in the background. Render exactly the
            // document the user approved, even before the first task hop.
            let masterField = await Task.detached(priority: .userInitiated) {
                AnimationComposer.compose(snapshot, options: .burnMaster)
            }.value
            guard !cancellation.isCancelled else { return }
            self.burnField = masterField
            self.burnFieldVersion &+= 1

            var writer: HybridISOWriter
            do {
                writer = try HybridISOWriter(project: snapshot, field: masterField)
                // Recheck the approved hardware and fixed speed even when a
                // six-bar trim is outside the manual project's save range.
                writer.calibrationKey = key
                writer.selectedDisc = selectedDisc
            } catch {
                self.fail(error)
                return
            }
            self.burnedMap = writer.plan.radialMap
            self.burnPreparing = false

            let targetKBs = speed.resolvedKilobytesPerSecond(probe: self.driveProbe)
            let simulated: Double?
            if drive.isVirtual && ProcessInfo.processInfo.environment["HOLODISC_VERIFY_LIVE_ACTIVITY"] == "1" {
                simulated = 12.0
            } else {
                simulated = drive.isVirtual && writer.plan.totalClusters <= 4096
                    ? Double(targetKBs) / 1000 * 4 : nil
            }
            if let queued, let automaticProbe,
               let issue = queued.automaticPauseReason(automaticProbe, currentCalibration: self.savedDriveCalibration) {
                self.fail(BurnError.notReady(issue))
                return
            }
            await self.runBurn(.writer(writer), drive: drive, speed: speed, simulated: simulated, cancellation: cancellation, eject: queued?.eject)
            if self.isBurnCompleted, !calibrationRing, document == self.documentToken,
               snapshot.tileGrid == original.tileGrid,
               let label = TileWall.completedLabel(original: original, current: self.project, drive: drive) {
                self.updateTileGrid { $0.tileStatus[label] = .burned }
                self.burnedTileDocument = document
            }
        }
    }

    func startDriveTest(_ image: DriveTestImage, prepared: PreparedDriveTest? = nil) {
        guard !isBurnActive, !isEjecting, !isProbingDrive, image.driveID == selectedDrive.id,
              image.key == DriveCalibrationKey(probe: driveProbe, isVirtual: selectedDrive.isVirtual, speed: burnSpeed)
        else {
            fail(BurnError.notReady("Drive or media changed. Check the calibration before burning."))
            return
        }
        do { try image.validate() } catch { fail(error); return }
        let drive = selectedDrive
        let speed = burnSpeed
        invalidatePrintCheck()
        queue.used(drive, probe: driveProbe)
        burnedSpeed = speed
        burnedDriveTest = image
        burnedCalibration = nil
        burnedTileDocument = nil
        activeHistoryID = nil
        burnProgress = nil
        burnProgressReceivedAt = Date()
        burnCancelling = false
        burnPreparing = false
        burnedDrive = drive
        burnedDiscFormat = .bdr25
        burnedRenderStyle = nil
        burnProjectTitle = image.url.lastPathComponent
        burnedViewingInstruction = image.kind == .calibration
            ? "Tilt and rotate the disc under one small white LED. Look for five groups of spokes. If you see only circles, stop before adjusting trim or burning another disc."
            : "Tilt the disc under one small white light to check the result."
        #if HOLODISC_NIGHTLY
        if let tip = image.kind.viewingInstruction { burnedViewingInstruction = tip }
        #endif
        burnField = nil
        burnedMap = image.map
        BurnLiveActivityController.shared.beginBurn(
            projectTitle: burnProjectTitle, driveName: drive.displayName, isVirtual: false,
            speedLabel: speed.label, initialEstimatedSeconds: image.map.estimatedBurnSeconds(speed: speed, probe: driveProbe))
        let cancellation = OpticalBurner.Cancellation()
        burnCancellation = cancellation
        isBurning = true
        burnTask = Task { [weak self, prepared] in
            guard let self else { return }
            defer {
                self.finishBurnJob()
                withExtendedLifetime(prepared) {}
            }
            await self.runBurn(.driveTest(image), drive: drive, speed: speed, simulated: nil, cancellation: cancellation)
        }
    }

    private func finishBurnJob() {
        // Preparation can return before the writer emits its first event.
        // Only a completed terminal event consumes the reserved copy.
        queue.finish(completed: isBurnCompleted)
        isBurning = false
        burnTask = nil
        burnCancellation = nil
        burnPreparing = false
        burnCancelling = false
        if !isBurnCompleted { autoPrint = false }
        if burnProgress == nil { clearBurnSession() }
    }

    private func runBurn(_ source: BurnSource, drive: OpticalDrive, speed: BurnSpeed,
                         simulated: Double?, cancellation: OpticalBurner.Cancellation, eject: Bool? = nil) async {
        let speedText = speed.label
        let stream = await self.burner.burn(source, drive: drive, speed: speed, simulatedMBs: simulated,
                                           cancellation: cancellation)
        for await p in stream {
            self.burnProgress = p
            self.burnProgressReceivedAt = Date()
            BurnLiveActivityController.shared.updateBurn(
                progress: p,
                projectTitle: self.burnProjectTitle,
                driveName: drive.displayName,
                isVirtual: drive.isVirtual,
                speedLabel: speedText,
                isBurnSheetVisible: self.showBurnSheet
            )
        }
        if !drive.isVirtual, let progress = burnProgress {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
            activeHistoryID = burnHistory.record(progress, source: source, drive: drive, speed: speed, version: version)
            defaults?.set(burnHistory.data, forKey: Self.burnHistoryKey)
        }
        var didAutoEject = false
        if self.burnProgress?.stage == .completed {
            HapticManager.shared.confirmation()
            if !drive.isVirtual {
                if eject ?? self.autoEjectAfterBurn {
                    do {
                        try await self.burner.eject(drive)
                        didAutoEject = true
                        self.queue.ejected(drive)
                        self.driveProbe = nil
                        self.driveProbeError = "Tray open · insert a blank disc"
                        self.status = "Burn completed and disc ejected from \(drive.displayName)"
                    } catch {
                        self.status = "Burn completed on \(drive.displayName)"
                    }
                } else {
                    self.status = "Burn completed on \(drive.displayName)"
                }
            }
        }
        if !drive.isVirtual {
            self.isBurning = false
            if !didAutoEject {
                self.probeSelectedDrive()
            }
        }
    }

    func cancelBurn() {
        guard canCancelBurn else { return }
        burnCancelling = true
        // Keep consuming progress until the writer has flushed and closed.
        // Cancelling the consumer would make the studio look idle too soon.
        burnCancellation?.cancel()
    }

    func waitForBurnToFinish() async {
        await burnTask?.value
    }

    func clearBurnSession() {
        guard !isBurnActive else { return }
        activeHistoryID = nil
        burnProgress = nil
        burnPreparing = false
        burnCancelling = false
        burnedDrive = nil
        burnedSpeed = nil
        burnedTileDocument = nil
        burnedCalibration = nil
        burnedDriveTest = nil
        burnedMap = nil
        burnedViewingInstruction = nil
        burnProjectTitle = ""
        burnedDiscFormat = nil
        burnedRenderStyle = nil
        burnField = nil
        BurnLiveActivityController.shared.clearSession()
    }

    // MARK: Reference Photo Guide (non-burning visual tracing overlay)

    func chooseReferenceGuidePhoto() {
        let panel = NSOpenPanel()
        panel.title = "Import Reference Photo Guide"
        panel.prompt = "Use as Guide"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image, .png, .jpeg, .heic, .tiff, .webP, .svg]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadReferenceGuidePhoto(from: url)
    }

    func loadReferenceGuidePhoto(from url: URL) {
        guard let image = NSImage(contentsOf: url) else {
            errorMessage = "Could not open “\(url.lastPathComponent)” as a reference photo."
            return
        }
        referenceGuideImage = image
        referenceGuideName = url.lastPathComponent
        showReferenceGuide = true
        HapticManager.shared.detent()
        status = "Reference guide loaded: \(url.lastPathComponent)"
    }

    func clearReferenceGuidePhoto() {
        referenceGuideImage = nil
        referenceGuideName = nil
        referenceGuideRotationDeg = 0
        HapticManager.shared.alignment()
    }

    func probeSelectedDrive(retryAttempt: Int = 0, keepReadout: Bool = false) {
        guard !isBurning, !isCheckingPrint else { return }
        probeTask?.cancel()
        isProbingDrive = true
        if !keepReadout { driveProbe = nil }
        driveProbeError = nil
        let drive = selectedDrive
        let burner = burner
        probeTask = Task { [weak self] in
            if retryAttempt > 0 {
                try? await Task.sleep(for: .milliseconds(250 * retryAttempt))
                guard !Task.isCancelled else { return }
            }
            let result: Result<DiscProbe, Error>
            do { result = .success(try await burner.probe(drive)) } catch { result = .failure(error) }
            guard let self, !Task.isCancelled,
                  self.selectedDrive.id == drive.id,
                  self.selectedDrive.isVirtual == drive.isVirtual else { return }
            self.isProbingDrive = false
            switch result {
            case .success(let probe):
                self.driveProbe = probe
                self.observePrint(probe)
            case .failure(let error):
                if error is CancellationError {
                    // The burner dropped this probe to hand the bus to a burn
                    // or to an eject of another drive; retry with bounded backoff.
                    if !self.isBurning, retryAttempt < 3 {
                        self.probeSelectedDrive(retryAttempt: retryAttempt + 1)
                    }
                } else {
                    self.recordProbeFailure(error, drive: drive)
                }
            }
        }
    }

    private func recordProbeFailure(_ error: Error, drive: OpticalDrive) {
        invalidatePrintCheck()
        driveProbe = nil
        if error as? BurnError == .noMedium { queue.ejected(drive) }
        driveProbeError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    /// Eject exactly one drive: `drive` when a view names it, otherwise
    /// (toolbar, Disc menu) the `connectedDrive` those controls display.
    /// The virtual burner has no tray, and its selection never redirects an
    /// eject to some physical drive the caller did not name.
    func ejectDisc(drive: OpticalDrive? = nil) {
        guard !isEjecting, !isBurning else { return }
        guard let target = drive ?? connectedDrive else {
            status = "No optical drive connected"
            return
        }
        if target.isVirtual {
            status = "Virtual Dry-Run has no disc to eject"
            return
        }
        let targetIsSelected = !selectedDrive.isVirtual && selectedDrive.id == target.id
        if targetIsSelected {
            // The burner cancels its probe of this drive; drop ours with it.
            probeTask?.cancel()
            isProbingDrive = false
        }
        invalidatePrintCheck()
        isEjecting = true
        status = "Ejecting \(target.displayName)…"
        let burner = burner
        Task {
            defer { isEjecting = false }
            var ejected = false
            do {
                try await burner.eject(target)
                ejected = true
                queue.ejected(target)
                if !selectedDrive.isVirtual, selectedDrive.id == target.id {
                    driveProbe = nil
                    driveProbeError = "Tray open · insert a blank disc"
                }
                status = "Ejected disc from \(target.displayName)"
            } catch {
                fail(error)
            }
            let found = await Task.detached(priority: .utility) { Self.discoverDrives() }.value
            drives = found
            if !selectedDrive.isVirtual, selectedDrive.id == target.id,
               let refreshed = found.first(where: { $0.id == target.id }) {
                selectedDrive = refreshed
            }
            // A failed eject leaves the disc in place; show its state again.
            if !ejected, !selectedDrive.isVirtual, selectedDrive.id == target.id { probeSelectedDrive() }
        }
    }

    func fail(_ error: Error) {
        errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        status = nil
    }

    // MARK: Camera

    func orbitCamera(dx: Double, dy: Double) {
        if cameraAxisLock == .free || cameraAxisLock == .horizontalOnly {
            render.cameraYawDeg -= dx * 0.4
        }
        if cameraAxisLock == .free || cameraAxisLock == .verticalOnly {
            render.cameraPitchDeg = min(89, max(8, render.cameraPitchDeg + dy * 0.3))
        }
    }

    func resetView() {
        spinning = false
        let lamp = (project.lightAzimuthDeg, project.lightElevationDeg)
        let flags = (render.twinOrders, render.dvdGlare, render.showOverlay)
        render = DiscRenderSettings()
        render.cameraPitchDeg = 64
        render.cameraDistanceMm = 248
        render.lightAzimuthDeg = lamp.0
        render.lightElevationDeg = lamp.1
        (render.twinOrders, render.dvdGlare, render.showOverlay) = flags
        stereoEyePreview = .center
    }

    func commitLamp() {
        let az = render.lightAzimuthDeg
        let el = render.lightElevationDeg
        mutateProject {
            $0.lightAzimuthDeg = az
            $0.lightElevationDeg = el
        }
    }
}

/// Lock-free-enough progress relay from the writer thread to the UI poller.
final class ProgressRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0.0
    var fraction: Double {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

extension SelectionModifiers {
    init(eventFlags flags: NSEvent.ModifierFlags) {
        var result: SelectionModifiers = []
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.command) { result.insert(.command) }
        self = result
    }
}
