import AppKit
#if HOLODISC_MONOREPO_FEEDBACK
import CosmoFeedbackCore
import CosmoFeedbackUI
#endif
import HoloDiscCore
import SwiftUI

#if HOLODISC_NIGHTLY
struct NightlyBadge: View {
    var body: some View {
        Label("Nightly", systemImage: "moon.stars.fill")
            .labelStyle(.titleAndIcon)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.indigo)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.indigo.opacity(0.14), in: Capsule())
            .fixedSize()
            .help("Nightly — Experimental build")
            .accessibilityLabel("Nightly — Experimental build")
    }
}
#endif

public struct HoloDiscApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = StudioModel.shared
    @State private var appearance = AppearanceManager.shared
    @State private var installer = AppInstallCoordinator.shared

    public init() {}

    public var body: some Scene {
        // One studio, one window. A unique `Window` (not a `WindowGroup`): opening a project
        // from Finder must not put a second window onto the same model.
        Window("HoloDisc", id: "studio") {
            ContentView(model: model)
                .modifier(UpdateMonitor(model: model))
                .frame(minWidth: 960, minHeight: 620)
                .onAppear { appearance.applyCurrentAppearance() }
        }
        .defaultSize(width: 1460, height: 900)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appInfo) {
                if AppUpdater.shared.enabled {
                    Button("Check for Updates…") { AppUpdater.shared.check(model: model, menu: true) }
                        .disabled(model.updatesPaused || AppUpdater.shared.working)
                }
                if installer.isOutsideApplications {
                    Divider()
                    Button("Install to Applications…") {
                        installer.showInstallSheet = true
                    }
                    .disabled(model.isBurnActive || model.exportProgress != nil || installer.isInstalling)
                }
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.undo() }.keyboardShortcut("z").disabled(model.showHome || !model.canUndo)
                Button("Redo") { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(model.showHome || !model.canRedo)
            }
            // File: project documents first (⌘N replaces "New Window" — one
            // studio window), then creation actions, save, import / export.
            CommandGroup(replacing: .newItem) {
                Button("Home") { model.returnToHome() }.keyboardShortcut("h", modifiers: [.command, .shift])
                Divider()
                Button("New Project") { model.newProject() }.keyboardShortcut("n")
                Button("Open…") { model.openProject() }.keyboardShortcut("o")
                Menu("Open Recent") {
                    ForEach(model.recentProjects, id: \.self) { url in
                        Button(url.deletingPathExtension().lastPathComponent) { model.openProject(at: url) }
                    }
                    if !model.recentProjects.isEmpty { Divider() }
                    Button("Clear Menu") { model.clearRecentProjects() }.disabled(model.recentProjects.isEmpty)
                }
                Divider()
                Button("Add Curved Text") { model.addCurvedText() }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                    .disabled(model.showHome)
                Menu("Add Shape") {
                    ForEach(ParametricShape.standardShapes) { shape in
                        Button(shape.label) { model.addShape(shape) }
                    }
                    Divider()
                    Section("Platonic Solids") {
                        ForEach(ParametricShape.platonicSolids) { shape in
                            Button(shape.label) { model.addShape(shape) }
                        }
                    }
                }
                .disabled(model.showHome)
                Button("Photo → 3D Hologram…") { model.openDepthStudio() }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                    .disabled(model.showHome || model.meshy.isWorking)
                Button("AI 3D Model (Meshy)…") { model.openMeshyStudio() }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                    .disabled(model.showHome || model.depth.isWorking)
                Button("Saved 3D Assets…") { model.openSavedAssets() }
                    .disabled(model.showHome || model.isGenerating)
                Divider()
                Button("Connect Agents…") { model.showOnboardingSheet = true }
            }
            CommandGroup(after: .saveItem) {
                Button("Save") { model.saveProject() }.keyboardShortcut("s").disabled(model.showHome)
                Button("Save As…") { model.saveProjectAs() }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(model.showHome)
            }
            CommandGroup(replacing: .importExport) {
                Button("Import…") { model.chooseImport() }.keyboardShortcut("i").disabled(model.showHome)
                Button("Import Reference Photo Guide…") { model.chooseReferenceGuidePhoto() }.disabled(model.showHome)
                Button("Export .iso…") { model.exportISO() }.keyboardShortcut("e").disabled(model.showHome)
                Button("Zoetrope Decal…") { model.showZoetropeSheet = true }.keyboardShortcut("p", modifiers: [.command, .shift]).disabled(model.showHome)
                Divider()
                Button("Drive Calibration…") { model.openDriveCalibration() }
                    .disabled(!model.canOpenDriveCalibration)
                Button("Burn Disc…") { model.showBurnSheet = true }.keyboardShortcut("b").disabled(model.showHome)
            }
            CommandMenu("Layer") {
                Button("Select All Layers") { model.selectAllLayers() }
                    .disabled(model.showHome || model.project.layers.isEmpty)
                Divider()
                Button("Group") { model.groupSelection() }
                    .keyboardShortcut("g")
                    .disabled(model.showHome || !model.canGroupSelection)
                Button("Ungroup") {
                    if let group = model.selectedGroup { model.ungroup(group.id) }
                }
                .keyboardShortcut("g", modifiers: [.command, .option])
                .disabled(model.showHome || model.selectedGroup == nil)
                Divider()
                Button("Duplicate") { model.duplicateSelection() }.keyboardShortcut("d").disabled(model.showHome || !model.hasSelection)
                Button("Mirror") { model.mirrorSelection() }.keyboardShortcut("m", modifiers: [.command, .option])
                    .disabled(model.showHome || !model.hasSelection)
                Button("Snap to Ring") { model.snapSelectionToRing() }.keyboardShortcut("r", modifiers: [.command, .option])
                    .disabled(model.showHome || !model.hasSelection)
                Divider()
                Button("Delete") { model.deleteSelection() }.keyboardShortcut(.delete, modifiers: [.command])
                    .disabled(model.showHome || !model.hasSelection)
                Divider()
                Menu("Templates") {
                    ForEach(StarterTemplate.galleryCases) { t in Button(t.label) { model.applyTemplate(t) } }
                }
                .disabled(model.showHome)
            }
            CommandMenu("Disc") {
                Button("Eject Disc") { model.ejectDisc() }.keyboardShortcut("j")
                    .disabled(model.connectedDrive == nil || model.isBurning || model.isEjecting)
                Button("Refresh Optical Drives") { model.refreshDrives(probe: true) }
                Divider()
                Button("Load Calibration Diagnostic") {
                    model.previewCalibrationDiagnostic(preset: .cmcmagBA5, shearTrimDeg: 0)
                }
                .disabled(model.showHome)
                Button("Preview Spokes") { model.previewCalibrationSpokes() }
                    .disabled(model.showHome)
            }
            CommandGroup(after: .toolbar) {
                Button("Toggle Sidebar") { model.toggleSidebar() }
                    .keyboardShortcut("s", modifiers: [.control, .command])
                    .disabled(model.showHome)
                Button("Toggle Inspector") { model.toggleInspector() }
                    .keyboardShortcut("i", modifiers: [.option, .command])
                    .disabled(model.showHome)
                Divider()
                ForEach(Array(StudioMode.allCases.enumerated()), id: \.element) { i, mode in
                    Button { model.mode = mode } label: {
                        Label(mode.label, systemImage: mode.symbol)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
                    .disabled(model.showHome)
                }
                Divider()
                Button("AI Disc Designer") { model.openDesignAgent() }.keyboardShortcut("k").disabled(model.showHome)
                Button("Multi-Agent Review") { model.openReviewPanel() }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(model.showHome)
                Button("Reset Camera") { model.resetView() }.keyboardShortcut("0").disabled(model.showHome)
                Divider()
            }
            CommandGroup(replacing: .help) {
                Button("Send Feedback…") { model.openFeedback() }
                Divider()
                Button("Hardware Guide") {
                    NSWorkspace.shared.open(HoloDiscLinks.hardwareGuide)
                }
            }
        }
        Settings {
            ConnectionsSettingsView(model: model)
                .onAppear { appearance.applyCurrentAppearance() }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        AppearanceManager.shared.applyCurrentAppearance()
        AppIconManager.shared.applyCurrentIcon()
        GoogleFontLibrary.shared.registerCachedFonts()
        BurnNotificationManager.shared.configureIfBundled()
        #if HOLODISC_MONOREPO_FEEDBACK
        let feedbackConfig = StudioModel.shared.feedbackConfiguration
        Task.detached(priority: .utility) {
            _ = await FeedbackClient(configuration: feedbackConfig).flushOutbox()
        }
        #endif
        NSApp.activate(ignoringOtherApps: true)
        StudioSnapshotQA.runIfRequested()
        StudioE2EHarness.runIfRequested()
    }

    /// Finder double-click / "Open With" / Dock drop: `.holodisc` projects
    /// open, `holodisc://` URLs route to in-app panels, and files import into the open project.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            var fileURLs: [URL] = []
            for url in urls {
                if url.scheme?.lowercased() == "holodisc" {
                    handleDeepLink(url)
                } else {
                    fileURLs.append(url)
                }
            }
            if !fileURLs.isEmpty {
                StudioModel.shared.importFiles(fileURLs)
            }
        }
    }

    @MainActor
    private func handleDeepLink(_ url: URL) {
        NSApp.activate(ignoringOtherApps: true)
        let host = (url.host() ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let path = url.path().trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let target = host.isEmpty ? path : host
        if target.isEmpty || target == "burn-monitor" {
            if !StudioModel.shared.showHome || StudioModel.shared.hasBurnSession {
                StudioModel.shared.showBurnSheet = true
            }
        }
    }

    func application(_ application: NSApplication, continue userActivity: NSUserActivity, restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        if userActivity.activityType == "NSUserActivityTypeLiveActivity" || userActivity.activityType.localizedCaseInsensitiveContains("LiveActivity") {
            MainActor.assumeIsolated {
                if let url = URL(string: "holodisc://burn-monitor") {
                    handleDeepLink(url)
                }
            }
            return true
        }
        return false
    }

    /// Set when the user explicitly chooses "Quit Without Saving" after a failed flush.
    private var allowUnsavedTermination = false

    /// Unsaved edits are written before the app goes to the background and
    /// before it quits; the debounced auto-save covers everything between.
    func applicationWillResignActive(_ notification: Notification) {
        MainActor.assumeIsolated { _ = StudioModel.shared.saveNowSync() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let model = StudioModel.shared
            if let approved = AppUpdater.shared.approveRestart(model: model) {
                return approved ? .terminateNow : .terminateCancel
            }
            if model.isBurnActive, model.burnedDrive?.isVirtual == false {
                let burnAlert = NSAlert()
                burnAlert.alertStyle = .critical
                burnAlert.messageText = "HoloDisc is burning a disc."
                guard model.canCancelBurn else {
                    burnAlert.informativeText = "The drive is finishing the disc. Wait for it to finish before quitting."
                    burnAlert.runModal()
                    return .terminateCancel
                }
                burnAlert.informativeText = "If you cancel now, the disc may be unusable. HoloDisc waits for the drive to finish before it quits."
                burnAlert.addButton(withTitle: "Keep Burning")
                burnAlert.addButton(withTitle: "Cancel Burn & Quit")
                guard burnAlert.runModal() == .alertSecondButtonReturn else {
                    return .terminateCancel
                }
                guard model.saveNowSync() else { return .terminateCancel }
                model.cancelBurn()
                Task { @MainActor in
                    // The drive can still be flushing or finalizing after a cancel.
                    await model.waitForBurnToFinish()
                    NSApp.reply(toApplicationShouldTerminate: !model.isBurnActive && model.saveNowSync())
                }
                return .terminateLater
            }
            guard !model.saveNowSync() else { return .terminateNow }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Couldn’t save “\(model.documentName)” before quitting."
            alert.informativeText = (model.saveFailure ?? "The project couldn’t be written to disk.")
                + "\n\nUse Save As… to keep your changes somewhere else, or quit without saving them."
            alert.addButton(withTitle: "Save As…")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit Without Saving")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                model.saveProjectAs()
                return model.hasUnsavedChanges ? .terminateCancel : .terminateNow
            case .alertThirdButtonReturn:
                allowUnsavedTermination = true
                return .terminateNow
            default:
                return .terminateCancel
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            StudioModel.shared.discardPrintQueue()
            BurnLiveActivityController.shared.clearSession()
            if !allowUnsavedTermination { _ = StudioModel.shared.saveNowSync() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// Hides the window title from the toolbar next to Undo/Redo since the disc name lives in the sidebar.
private struct HiddenToolbarTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content
                .navigationTitle("")
                .toolbar(removing: .title)
        } else {
            content.navigationTitle("")
        }
    }
}

/// Removes the opaque titlebar strip so full-bleed stage and inspector chrome meet seamlessly.
private struct HiddenWindowToolbarBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        } else {
            content.toolbarBackground(.hidden, for: .windowToolbar)
        }
    }
}

private extension ToolbarContent {
    @ToolbarContentBuilder
    func hideSharedToolbarBackground() -> some ToolbarContent {
        if #available(macOS 26.0, *) {
            self.sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}

struct ContentView: View {
    @Bindable var model: StudioModel
    @State private var installer = AppInstallCoordinator.shared
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var showQueue: Bool {
        (model.hasBurnSession || !model.printQueue.isEmpty) && !model.showBurnSheet
    }

    var body: some View {
        Group {
            if model.showHome {
                HomeView(model: model)
                    .modifier(HiddenWindowToolbarBackground())
                    .modifier(HiddenToolbarTitle())
            } else {
                GeometryReader { available in
                    studio(compact: available.size.width < 1264)
                }
                .background { StudioKeyMonitor(model: model) }
            }
        }
        .tint(Theme.accent)
        .overlay(alignment: .topTrailing) {
            if showQueue {
                BurnQueueDrawer(model: model)
                    .padding(.trailing, (!model.showHome && model.showInspector) ? 326 : 18)
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.24, extraBounce: 0.04), value: showQueue)
        .sheet(isPresented: $model.showBurnSheet) { BurnSheetView(model: model) }
        .sheet(isPresented: $model.showMeshySheet) { MeshySheet(model: model) }
        .sheet(isPresented: $model.showDepthSheet) { DepthHologramSheet(model: model) }
        .sheet(isPresented: $model.showZoetropeSheet) { ZoetropeDecalSheetView(model: model) }
        .sheet(isPresented: $model.showFirstDiscSheet, onDismiss: {
            guard model.guideFirstDisc else { return }
            if model.canOpenDriveCalibration { model.openDriveCalibration() }
            else { model.guideFirstDisc = false }
        }) {
            FirstDiscSheet { model.finishFirstDiscSetup(checkDrive: $0) }
        }
        .sheet(isPresented: $model.showOnboardingSheet) { AgentOnboardingSheet(model: model) }
        .modifier(FeedbackSheetPresenter(model: model))
        .sheet(item: $model.splatPrepSession) { session in
            SplatImportPrepSheet(model: model, session: session)
        }
        .sheet(isPresented: $installer.showInstallSheet) { InstallHoloDiscSheet(installer: installer) }
        .task {
            installer.checkOnLaunch()
            if !installer.showInstallSheet {
                model.maybeShowOnboardingOnFirstLaunch()
            }
        }
        .alert("HoloDisc", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    // At 1024 pt the split toolbar and native inspector together request a
    // 1263 pt window. Share the detail toolbar on narrow screens so both
    // panels stay on screen. Keep the same model, selection and shortcuts.
    private func studio(compact: Bool) -> some View {
        NavigationSplitView(columnVisibility: $model.columnVisibility) {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 224, ideal: compact ? 224 : 248, max: compact ? 236 : 276)
        } detail: {
            HStack(spacing: 0) {
                DiscCanvas(model: model)
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                if compact && model.showInspector {
                    Divider()
                    InspectorView(model: model)
                        .frame(width: 310)
                }
            }
            .modifier(HiddenWindowToolbarBackground())
            .toolbar { toolbar }
            .modifier(HiddenToolbarTitle())
        }
        .navigationSplitViewStyle(.balanced)
        .inspector(isPresented: compact ? .constant(false) : $model.showInspector) {
            InspectorView(model: model)
                .inspectorColumnWidth(310)
                .modifier(HiddenWindowToolbarBackground())
                .toolbar {
                    if #available(macOS 26.0, *), !compact {
                        ToolbarSpacer(.flexible, placement: .primaryAction)
                    }
                    ToolbarItem(placement: .primaryAction) { inspectorToggleButton }
                }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { model.returnToHome() } label: {
                Label("Home", systemImage: "house")
            }
            .help("Home (⇧⌘H)")
        }

        ToolbarItemGroup(placement: .navigation) {
            Button { model.undo() } label: {
                Label("Undo", systemImage: "arrow.uturn.backward")
            }
            .disabled(!model.canUndo)

            Button { model.redo() } label: {
                Label("Redo", systemImage: "arrow.uturn.forward")
            }
            .disabled(!model.canRedo)
        }

        ToolbarItem(placement: .navigation) {
            Menu {
                Button { model.showOnboardingSheet = true } label: {
                    Label("Connect Agents", systemImage: "sparkles")
                }
                Button { model.showZoetropeSheet = true } label: {
                    Label("Zoetrope Decal", systemImage: "record.circle")
                }
                Button { model.openDriveCalibration() } label: {
                    Label("Drive Calibration…", systemImage: "scope")
                }
                .disabled(!model.canOpenDriveCalibration)
                Button { model.exportISO() } label: {
                    Label("Export .iso", systemImage: "square.and.arrow.down")
                }
                .disabled(model.isBurning)

                Button { model.openSavedAssets() } label: {
                    Label("Saved 3D Assets", systemImage: "tray")
                }
                .disabled(model.isGenerating)
            } label: {
                Label("More Tools", systemImage: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
        }

        ToolbarItem(placement: .principal) {
            HStack(spacing: 8) {
                StudioModePicker(
                    selection: $model.mode,
                    hasActiveMotion: model.project.animation.mode != .static3D
                )
                #if HOLODISC_NIGHTLY
                NightlyBadge()
                #endif
            }
        }
        .hideSharedToolbarBackground()

        if #available(macOS 26.0, *) {
            ToolbarSpacer(.flexible)
        }

        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: 8) {
                if model.connectedDrive != nil {
                    DriveStatusMenu(model: model)
                }

                BurnDiscToolbarButton {
                    model.showBurnSheet = true
                }
            }
            // The split toolbar leaves 3 pt at the divider and 9 pt at the leading edge.
            .padding(.trailing, model.showInspector ? 6 : 0)
        }
        .hideSharedToolbarBackground()
    }

    private var inspectorToggleButton: some View {
        Button { model.toggleInspector() } label: {
            Label("Inspector", systemImage: "sidebar.trailing")
        }
        .accessibilityLabel(model.showInspector ? "Hide Inspector" : "Show Inspector")
    }
}

/// Toolbar segmented mode switcher showing both SF Symbol icons and titles
/// rendered with native macOS 26 Liquid Glass (and translucent material fallback on macOS 14–15).
private struct StudioModePicker: View {
    @Binding var selection: StudioMode
    var hasActiveMotion: Bool = false
    @State private var hovered: StudioMode?
    @Namespace private var glassNamespace
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let buttons = HStack(spacing: 2) {
            ForEach(StudioMode.allCases) { mode in
                let active = selection == mode
                let isHovered = hovered == mode
                Button {
                    if selection != mode {
                        HapticManager.shared.detent()
                    }
                    if reduceMotion {
                        selection = mode
                    } else {
                        withAnimation(.snappy(duration: 0.22, extraBounce: 0.04)) {
                            selection = mode
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: mode.symbol)
                            .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? Theme.accent : (isHovered ? .primary : .secondary))
                        Text(mode.label)
                            .font(.system(size: 12, weight: active ? .semibold : .medium))
                            .foregroundStyle(active || isHovered ? .primary : .secondary)
                        if mode == .animate && hasActiveMotion {
                            Circle()
                                .fill(Theme.accent)
                                .frame(width: 5, height: 5)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 24)
                    .background {
                        if active {
                            if #available(macOS 26.0, *), !reduceTransparency {
                                Capsule()
                                    .fill(Theme.surfaceElevated)
                                    .glassEffect(.regular.tint(Theme.surfaceHover).interactive(), in: .capsule)
                                    .glassEffectID("studio-mode-active", in: glassNamespace)
                            } else {
                                Capsule()
                                    .fill(Theme.surfaceHover)
                                    .overlay(Capsule().strokeBorder(Theme.lineStrong, lineWidth: 0.75))
                                    .matchedGeometryEffect(id: "studio-mode-active", in: glassNamespace)
                            }
                        } else if isHovered {
                            Capsule()
                                .fill(Theme.surfaceSubtle)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(mode.label))
                .accessibilityIdentifier("studio-mode-\(mode.rawValue)")
                .accessibilityAddTraits(active ? .isSelected : [])
                .onHover { on in
                    if on {
                        hovered = mode
                    } else if hovered == mode {
                        hovered = nil
                    }
                }
            }
        }
        .padding(2)
        .accessibilityElement(children: .contain)

        if reduceTransparency {
            buttons
                .background(Theme.panel, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.lineStrong, lineWidth: 0.75))
        } else if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 2) {
                buttons
                    .glassEffect(.regular, in: .capsule)
                    .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.75))
            }
        } else {
            buttons
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.75))
        }
    }
}

// MARK: - Window-Level Keyboard Monitor (Space / Delete outside text fields)

/// Handles `Space` (toggle spin/rock) and `Delete`/`⌫` (delete selected layer)
/// cleanly without ever intercepting keystrokes while typing in text inputs or sheets.
private struct StudioKeyMonitor: NSViewRepresentable {
    let model: StudioModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.install(for: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.model = model
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.remove()
    }

    @MainActor final class Coordinator {
        var model: StudioModel
        private var monitor: Any?
        private weak var hostView: NSView?

        init(model: StudioModel) { self.model = model }

        func install(for view: NSView) {
            hostView = view
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
        }

        func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let window = hostView?.window, window.isKeyWindow, window.attachedSheet == nil else {
                return event
            }
            if let responder = window.firstResponder,
               responder is NSTextView || responder is NSTextField {
                return event
            }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if mods == .command, event.keyCode == 0 { // ⌘A
                if model.mode == .design, !model.project.layers.isEmpty {
                    model.selectAllLayers()
                    return nil
                }
                return event
            }
            guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
                return event
            }
            switch event.keyCode {
            case 49: // Space
                model.togglePlayback()
                return nil
            case 51, 117: // Delete / Forward Delete
                if model.mode == .design, model.hasSelection {
                    model.deleteSelection()
                    return nil
                }
                return event
            case 53: // Escape
                if model.mode == .design, model.hasSelection {
                    model.clearSelection()
                    return nil
                }
                return event
            default:
                return event
            }
        }
    }
}

// MARK: - Primary Burn Disc Liquid Glass Control

private struct BurnDiscToolbarButton: View {
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text("Burn Disc")
                    .font(.system(size: 12.5, weight: .semibold))
                Image(systemName: "arrow.up")
                    .font(.system(size: 10.5, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 13)
            .frame(height: 28)
            .modifier(BurnCapsuleGlassModifier(hovered: hovered, reduceTransparency: reduceTransparency))
            .contentShape(Capsule())
        }
        .buttonStyle(TactilePressButtonStyle())
        .onHover { hovered = $0 }
        .accessibilityLabel("Burn Disc")
    }
}

private struct BurnCapsuleGlassModifier: ViewModifier {
    let hovered: Bool
    let reduceTransparency: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        let baseTint = Theme.accent.opacity(hovered ? 0.96 : 0.86)
        if reduceTransparency {
            content
                .background(baseTint, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75))
        } else if #available(macOS 26.0, *) {
            GlassEffectContainer {
                content
                    .glassEffect(.regular.tint(Theme.accent.opacity(hovered ? 0.82 : 0.68)).interactive(), in: .capsule)
            }
        } else {
            content
                .background(baseTint, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(hovered ? 0.30 : 0.20), lineWidth: 0.75))
        }
    }
}

// MARK: - Drive Status Toolbar Menu

/// Quiet optical-drive status in the toolbar: status dot + concise label,
/// with full drive details, probe summary, Refresh, and Eject in its menu.
struct DriveStatusMenu: View {
    @Bindable var model: StudioModel

    private var readyProbe: DiscProbe? {
        guard !model.isEjecting, !model.isBurning, !model.isProbingDrive,
              let probe = model.connectedProbe, probe.ready,
              probe.detectedDiscFormat == model.project.discFormat else { return nil }
        return probe
    }

    private var dotColor: NSColor {
        if readyProbe != nil { return .systemGreen }
        if model.monitoringConnectedDrive { return model.isProbingDrive ? .controlAccentColor : .systemOrange }
        return .tertiaryLabelColor
    }

    private var statusDotImage: NSImage {
        let size = NSSize(width: 7, height: 7)
        let color = dotColor
        let img = NSImage(size: size, flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        img.isTemplate = false
        return img
    }

    private var label: String {
        guard let drive = model.connectedDrive else { return "No Drive" }
        if model.isEjecting { return "Ejecting…" }
        guard model.monitoringConnectedDrive else { return "Check Disc" }
        if model.isBurning { return "Burning…" }
        if model.isProbingDrive { return "Checking…" }
        if let probe = readyProbe {
            return probe.isBDRSRM ? "BD-R Ready" : "\(probe.profileName) Ready"
        }
        return drive.bsdName == nil && model.connectedProbe == nil ? "Drive Empty" : "Check Disc"
    }

    private var probeSummary: String {
        if model.isEjecting { return "Ejecting…" }
        guard model.monitoringConnectedDrive else { return "Choose this drive in Burn Disc to check the disc." }
        if model.isBurning { return "Burning…" }
        if model.isProbingDrive { return "Checking disc…" }
        if let probe = model.connectedProbe {
            if let reason = probe.notReadyReason { return "\(probe.profileName) · \(reason)" }
            if probe.detectedDiscFormat != model.project.discFormat {
                return "This project needs \(model.project.discFormat.shortLabel). The drive contains \(probe.profileName)."
            }
            return "Blank \(probe.profileName) · ready to burn"
        }
        return model.driveProbeError ?? "Not probed yet"
    }

    private var helpText: String {
        guard let drive = model.connectedDrive else {
            return "No optical drive connected · burns run as a Virtual Dry-Run"
        }
        return "\(drive.displayName) · \(probeSummary)"
    }

    var body: some View {
        Menu {
            if let drive = model.connectedDrive {
                Text(drive.displayName)
                Text(drive.detail)
                Text(probeSummary)
            } else {
                Text("No optical drive connected")
                Text("Connect a USB BD-R burner (e.g. BU40N)")
            }
            Divider()
            Button("Refresh Drives") { model.refreshDrives(probe: true) }
            Button("Eject Disc") { model.ejectDisc() }
                .disabled(model.connectedDrive == nil || model.isBurning || model.isEjecting)
        } label: {
            HStack(spacing: 6) {
                Image(nsImage: statusDotImage)
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .modifier(DriveCapsuleGlassModifier())
            .contentShape(Capsule())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Optical drive status: \(label)")
        .accessibilityHint(helpText)
    }
}

private struct DriveCapsuleGlassModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Theme.panel, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.lineStrong, lineWidth: 0.75))
        } else if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular.interactive(), in: .capsule)
                .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.75))
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.75))
        }
    }
}

private struct FeedbackSheetPresenter: ViewModifier {
    @Bindable var model: StudioModel

    func body(content: Content) -> some View {
        #if HOLODISC_MONOREPO_FEEDBACK
        content.cosmoFeedbackSheet(
            isPresented: $model.showFeedbackSheet,
            configuration: model.feedbackConfiguration,
            screen: model.showHome ? "home" : model.mode.rawValue
        )
        #else
        content
        #endif
    }
}
