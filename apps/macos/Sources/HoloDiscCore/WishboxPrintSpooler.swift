import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

/// HTTP transport abstraction for the Wishbox physical disc spooler.
public protocol WishboxSpoolHTTPClient: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionWishboxHTTPClient: WishboxSpoolHTTPClient {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw NSError(domain: "WishboxPrintSpooler", code: 1, userInfo: [NSLocalizedDescriptionKey: "Expected HTTP response"])
        }
        return (data, http)
    }
}

/// Drive probing & burn execution abstraction so `WishboxPrintSpooler` works seamlessly
/// against real IOKit MMC-5 optical drives and virtual test harnesses alike.
public protocol WishboxOpticalDriveProvider: Sendable {
    func currentReadiness() async -> WishboxPrintSpooler.DriveReadiness
    func physicalDriveForBurn() async -> OpticalDrive?
    func burn(
        writer: HybridISOWriter,
        drive: OpticalDrive,
        speed: BurnSpeed,
        simulatedMBs: Double?,
        onProgress: @escaping @Sendable (BurnProgress) async -> Void
    ) async -> BurnProgress?
    func eject(drive: OpticalDrive) async
}

public struct DefaultWishboxDriveProvider: WishboxOpticalDriveProvider {
    private let burner = OpticalBurner()

    public init() {}

    public func currentReadiness() async -> WishboxPrintSpooler.DriveReadiness {
        let drives = OpticalBurner.availableDrives(includeVirtual: false)
        guard let drive = OpticalDrive.physicalWriter(in: drives) else {
            return WishboxPrintSpooler.DriveReadiness(
                driveAttached: !drives.isEmpty,
                driveName: nil,
                mediaReady: false,
                mediaKind: "none",
                mediaProfile: nil,
                mediaId: nil,
                freeBlocks: nil,
                notReadyReason: drives.isEmpty ? "no optical drive attached" : "Connect one optical drive for automatic printing."
            )
        }
        do {
            let probe = try await burner.probe(drive)
            let kind: String
            switch probe.detectedDiscFormat {
            case .bdr25: kind = "bdr25"
            case .dvdr47: kind = "dvdr47"
            case .cdr700: kind = "cdr700"
            case nil: kind = "none"
            }
            return WishboxPrintSpooler.DriveReadiness(
                driveAttached: true,
                driveID: drive.id,
                selectedDisc: probe.selection,
                driveName: drive.displayName,
                mediaReady: probe.ready && !probe.isCD,
                mediaKind: kind,
                mediaProfile: probe.profileName,
                mediaId: probe.mediaID,
                freeBlocks: Int(probe.freeBlocks),
                notReadyReason: probe.isCD ? "Wishbox printing requires BD-R or DVD-R" : probe.notReadyReason
            )
        } catch {
            return WishboxPrintSpooler.DriveReadiness(
                driveAttached: true,
                driveName: drive.displayName,
                mediaReady: false,
                mediaKind: "none",
                mediaProfile: nil,
                mediaId: nil,
                freeBlocks: nil,
                notReadyReason: "tray empty or drive busy"
            )
        }
    }

    public func physicalDriveForBurn() async -> OpticalDrive? {
        OpticalDrive.physicalWriter(in: OpticalBurner.availableDrives(includeVirtual: false))
    }

    public func burn(
        writer: HybridISOWriter,
        drive: OpticalDrive,
        speed: BurnSpeed,
        simulatedMBs: Double?,
        onProgress: @escaping @Sendable (BurnProgress) async -> Void
    ) async -> BurnProgress? {
        let stream = await burner.burn(.writer(writer), drive: drive, speed: speed, simulatedMBs: simulatedMBs)
        var last: BurnProgress?
        for await progress in stream {
            last = progress
            await onProgress(progress)
        }
        return last
    }

    public func eject(drive: OpticalDrive) async {
        try? await burner.eject(drive)
    }
}

/// Outbound-only hardware spooler (Policy in Wishbox Convex, Mechanism in macOS HoloDisc):
/// probes local optical drives, reports blank-disc readiness to Wishbox, leases at most one
/// eligible immediate or scheduled morning job with a fencing `leaseToken`, burns safely,
/// and emits snapshots for live MCP resource notifications.
public actor WishboxPrintSpooler {
    public struct DriveReadiness: Sendable, Equatable, Codable {
        public var driveAttached: Bool
        /// Local IORegistry identity. The heartbeat sends only the display name.
        public var driveID: UInt64?
        public var selectedDisc: DiscProbe.Selection?
        public var driveName: String?
        public var mediaReady: Bool
        public var mediaKind: String
        public var mediaProfile: String?
        public var mediaId: String?
        public var freeBlocks: Int?
        public var notReadyReason: String?

        public init(
            driveAttached: Bool,
            driveID: UInt64? = nil,
            selectedDisc: DiscProbe.Selection? = nil,
            driveName: String? = nil,
            mediaReady: Bool,
            mediaKind: String,
            mediaProfile: String? = nil,
            mediaId: String? = nil,
            freeBlocks: Int? = nil,
            notReadyReason: String? = nil
        ) {
            self.driveAttached = driveAttached
            self.driveID = driveID
            self.selectedDisc = selectedDisc
            self.driveName = driveName
            self.mediaReady = mediaReady
            self.mediaKind = mediaKind
            self.mediaProfile = mediaProfile
            self.mediaId = mediaId
            self.freeBlocks = freeBlocks
            self.notReadyReason = notReadyReason
        }
    }

    public struct SpoolSnapshot: Sendable, Equatable, Codable {
        public var online: Bool
        public var printerName: String
        public var driveAttached: Bool
        public var driveName: String?
        public var mediaReady: Bool
        public var mediaKind: String
        public var mediaProfile: String?
        public var freeBlocks: Int?
        public var busy: Bool
        public var scheduleEnabled: Bool
        public var scheduleMinuteUTC: Int?
        public var pendingJobs: Int
        public var hasMore: Bool? = nil
        public var activeJobId: String?
        public var activeJobTitle: String?
        public var activeStage: String?
        public var activeProgress: Double?
        public var lastError: String?
        public var updatedAt: Date
    }

    public struct Configuration: Sendable {
        public var siteURL: URL
        public var agentToken: String
        public var printerName: String
        public var allowPhysicalBurn: Bool
        public var pollIntervalSeconds: TimeInterval
        public var simulatedDryRunMBs: Double?
        public var httpClient: any WishboxSpoolHTTPClient
        public var driveProvider: any WishboxOpticalDriveProvider
        var leaseRenewalInterval: Duration = .seconds(60)
        var terminalReceiptDirectory: URL?
        public var onStateChange: (@Sendable (SpoolSnapshot) async -> Void)?

        public init(
            siteURL: URL,
            agentToken: String,
            printerName: String = Host.current().localizedName ?? "Mac HoloDisc Burner",
            allowPhysicalBurn: Bool = false,
            pollIntervalSeconds: TimeInterval = 20,
            simulatedDryRunMBs: Double? = 8000.0,
            httpClient: any WishboxSpoolHTTPClient = URLSessionWishboxHTTPClient(),
            driveProvider: any WishboxOpticalDriveProvider = DefaultWishboxDriveProvider(),
            onStateChange: (@Sendable (SpoolSnapshot) async -> Void)? = nil
        ) {
            self.siteURL = siteURL
            self.agentToken = agentToken
            self.printerName = printerName
            self.allowPhysicalBurn = allowPhysicalBurn
            self.pollIntervalSeconds = max(1, pollIntervalSeconds)
            self.simulatedDryRunMBs = simulatedDryRunMBs
            self.httpClient = httpClient
            self.driveProvider = driveProvider
            self.onStateChange = onStateChange
            self.terminalReceiptDirectory = URL.applicationSupportDirectory
                .appendingPathComponent("HoloDisc/WishboxSpooler", isDirectory: true)
        }
    }

    private struct HeartbeatResponse: Decodable {
        struct Schedule: Decodable {
            let enabled: Bool
            let scheduleMinuteUTC: Int
            let autoPrintDailyGift: Bool
            let ejectWhenDone: Bool
            let burnSpeed: String
        }
        let connectionId: String
        let online: Bool
        let mediaReady: Bool
        let busy: Bool
        let pendingJobs: Int
        let hasMore: Bool?
        let shouldClaimNow: Bool
        let schedule: Schedule
    }

    private struct ClaimEnvelope: Decodable {
        struct ClaimedJob: Decodable {
            let jobId: String
            let leaseToken: Int
            let title: String
            let authorName: String
            let note: String?
            let mediaUrl: String?
            let inlineImageDataUrl: String?
            let mode: String
            let dryRun: Bool
            let ejectWhenDone: Bool
            let burnSpeed: String
        }
        let job: ClaimedJob?
        let reason: String?
    }

    private struct ProgressReport: Codable {
        let jobId: String
        let leaseToken: Int
        let status: String
        let progress: Double
        let stage: String?
        let error: String?
    }

    private struct ProgressAcknowledgement: Decodable {
        let id: String
        let leaseToken: Int
        let status: String
    }

    private struct LeaseRejected: LocalizedError {
        var errorDescription: String? { "Wishbox no longer accepts this print lease." }
    }

    private let config: Configuration
    public private(set) var latestSnapshot: SpoolSnapshot
    private var tickInProgress = false
    private var pendingReceipt: ProgressReport?
    private var terminalReceiptDirectory: URL?

    public init(configuration: Configuration) {
        self.config = configuration
        self.latestSnapshot = SpoolSnapshot(
            online: false,
            printerName: configuration.printerName,
            driveAttached: false,
            driveName: nil,
            mediaReady: false,
            mediaKind: "none",
            mediaProfile: nil,
            freeBlocks: nil,
            busy: false,
            scheduleEnabled: false,
            scheduleMinuteUTC: nil,
            pendingJobs: 0,
            activeJobId: nil,
            activeJobTitle: nil,
            activeStage: nil,
            activeProgress: nil,
            lastError: nil,
            updatedAt: Date()
        )
    }

    /// Runs a single poll cycle: probes optical hardware, posts heartbeat to Wishbox,
    /// claims at most one ready job with its fencing `leaseToken`, burns it, and updates state.
    @discardableResult
    public func tick() async -> SpoolSnapshot {
        guard !tickInProgress else { return latestSnapshot }
        tickInProgress = true
        defer { tickInProgress = false }

        do {
            if pendingReceipt != nil {
                try await flushTerminalReceipt()
                return latestSnapshot
            }
        } catch {
            var snapshot = latestSnapshot
            snapshot.lastError = error.localizedDescription
            await publish(snapshot)
            return latestSnapshot
        }

        let readiness = await config.driveProvider.currentReadiness()
        var snapshot = SpoolSnapshot(
            online: latestSnapshot.online,
            printerName: config.printerName,
            driveAttached: readiness.driveAttached,
            driveName: readiness.driveName,
            mediaReady: readiness.mediaReady,
            mediaKind: readiness.mediaKind,
            mediaProfile: readiness.mediaProfile,
            freeBlocks: readiness.freeBlocks,
            busy: false,
            scheduleEnabled: latestSnapshot.scheduleEnabled,
            scheduleMinuteUTC: latestSnapshot.scheduleMinuteUTC,
            pendingJobs: latestSnapshot.pendingJobs,
            hasMore: latestSnapshot.hasMore,
            activeJobId: latestSnapshot.activeJobId,
            activeJobTitle: latestSnapshot.activeJobTitle,
            activeStage: latestSnapshot.activeStage,
            activeProgress: latestSnapshot.activeProgress,
            lastError: nil,
            updatedAt: Date()
        )

        var heartbeatPayload: [String: Any] = [
            "printerName": config.printerName,
            "mediaReady": readiness.mediaReady,
            "mediaKind": readiness.mediaKind,
            "busy": false,
        ]
        if let driveName = readiness.driveName { heartbeatPayload["driveName"] = driveName }
        if let mediaProfile = readiness.mediaProfile { heartbeatPayload["mediaProfile"] = mediaProfile }
        if let mediaId = readiness.mediaId { heartbeatPayload["mediaId"] = mediaId }
        if let freeBlocks = readiness.freeBlocks { heartbeatPayload["freeBlocks"] = freeBlocks }

        do {
            let hbData = try await postJSON(path: "/v1/printer/heartbeat", body: heartbeatPayload)
            let hb = try JSONDecoder().decode(HeartbeatResponse.self, from: hbData)
            let scope = SHA256.hash(data: Data("\(config.siteURL.absoluteString)\n\(hb.connectionId)".utf8))
                .map { String(format: "%02x", $0) }.joined()
            terminalReceiptDirectory = config.terminalReceiptDirectory?.appendingPathComponent(scope, isDirectory: true)
            snapshot.online = hb.online
            snapshot.scheduleEnabled = hb.schedule.enabled
            snapshot.scheduleMinuteUTC = hb.schedule.scheduleMinuteUTC
            snapshot.pendingJobs = hb.pendingJobs
            snapshot.hasMore = hb.hasMore
            snapshot.busy = hb.busy
            await publish(snapshot)

            try loadTerminalReceipt()
            if pendingReceipt != nil {
                try await flushTerminalReceipt()
                return latestSnapshot
            }

            guard hb.shouldClaimNow else {
                return latestSnapshot
            }

            let claimData = try await postJSON(path: "/v1/printer/claim", body: [:])
            let claim = try JSONDecoder().decode(ClaimEnvelope.self, from: claimData)
            guard let job = claim.job else {
                return latestSnapshot
            }

            await executeClaimedJob(job, readiness: readiness)
        } catch {
            snapshot.online = false
            snapshot.lastError = error.localizedDescription
            await publish(snapshot)
        }

        return latestSnapshot
    }

    public func runLoop() async {
        while !Task.isCancelled {
            _ = await tick()
            let ns = UInt64(config.pollIntervalSeconds * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
        }
    }

    // MARK: - Job Execution & Lease Progress

    private func executeClaimedJob(_ job: ClaimEnvelope.ClaimedJob, readiness: DriveReadiness) async {
        var active = latestSnapshot
        active.busy = true
        active.activeJobId = job.jobId
        active.activeJobTitle = job.title
        active.activeStage = "Preparing hologram project"
        active.activeProgress = 0
        await publish(active)

        let terminal: ProgressReport
        let ejectDrive: OpticalDrive?
        do {
            (terminal, ejectDrive) = try await burnClaimedJob(job, readiness: readiness)
        } catch {
            ejectDrive = nil
            terminal = ProgressReport(
                jobId: job.jobId, leaseToken: job.leaseToken, status: "failed",
                progress: latestSnapshot.activeProgress ?? 0, stage: nil, error: error.localizedDescription
            )
        }

        pendingReceipt = terminal
        var persistenceError: Error?
        do {
            try saveTerminalReceipt(terminal)
        } catch {
            persistenceError = error
        }
        if let ejectDrive, persistenceError == nil {
            await config.driveProvider.eject(drive: ejectDrive)
        }

        active = latestSnapshot
        active.busy = false
        active.activeJobId = nil
        active.activeJobTitle = nil
        active.activeStage = nil
        active.lastError = terminal.error
        if terminal.status == "completed" && !job.dryRun { active.mediaReady = false }
        await publish(active)

        do {
            try await flushTerminalReceipt()
        } catch {
            var snapshot = latestSnapshot
            snapshot.lastError = if let persistenceError {
                "Wishbox delivery failed: \(error.localizedDescription) Receipt storage failed: \(persistenceError.localizedDescription)"
            } else {
                error.localizedDescription
            }
            await publish(snapshot)
        }
    }

    private func burnClaimedJob(_ job: ClaimEnvelope.ClaimedJob, readiness: DriveReadiness) async throws
        -> (ProgressReport, OpticalDrive?) {
        guard job.dryRun || config.allowPhysicalBurn else {
            throw spoolError("Physical burns are disabled. Restart with --allow-physical-burn.")
        }

        let imageData = try await loadArtworkData(mediaUrl: job.mediaUrl, inlineDataUrl: job.inlineImageDataUrl)
        let project = try Self.makeDiscProject(
            title: job.title,
            authorName: job.authorName,
            mediaData: imageData,
            mediaKind: readiness.mediaKind
        )
        let isDryRun = job.dryRun
        var writer = try await Task.detached(priority: .userInitiated) { () -> HybridISOWriter in
            let field = AnimationComposer.compose(project, options: isDryRun ? .interactive : .burnMaster)
            return try HybridISOWriter(project: project, field: field)
        }.value

        let targetDrive: OpticalDrive
        if isDryRun {
            targetDrive = .virtualDrive(for: project.discFormat)
        } else {
            // Artwork download and composition can outlive the original drive or blank.
            let fresh = await config.driveProvider.currentReadiness()
            guard fresh.driveAttached, fresh.mediaReady, fresh == readiness, let selected = fresh.selectedDisc,
                  fresh.mediaKind == project.discFormat.rawValue, let id = fresh.driveID,
                  let drive = await config.driveProvider.physicalDriveForBurn(),
                  !drive.isVirtual, drive.id == id else {
                var snapshot = latestSnapshot
                snapshot.mediaReady = false
                await publish(snapshot)
                throw spoolError("The drive or disc changed. Check both before burning.")
            }
            targetDrive = drive
            writer.selectedDisc = selected
        }

        let start = ProgressReport(
            jobId: job.jobId, leaseToken: job.leaseToken, status: "burning",
            progress: 0.02, stage: "Starting optical burn", error: nil
        )
        try await reportProgress(start)
        try Task.checkCancellation()

        let interval = config.leaseRenewalInterval
        let keepalive = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                    guard let self else { return }
                    try await self.renewLease(start)
                } catch is CancellationError {
                    return
                } catch is LeaseRejected {
                    return
                } catch {
                    // A later interval can renew after a transient network failure.
                }
            }
        }
        defer { keepalive.cancel() }

        let speed: BurnSpeed = switch job.burnSpeed {
        case "x4": .x4
        case "x6": .x6
        case "max": .max
        default: .x2
        }
        let progressGate = ProgressThrottle()
        let final = await config.driveProvider.burn(
            writer: writer,
            drive: targetDrive,
            speed: speed,
            simulatedMBs: isDryRun ? config.simulatedDryRunMBs : nil
        ) { [weak self] update in
            let fraction = min(0.99, max(0.02, update.fraction))
            if await progressGate.shouldReport(fraction: fraction, stage: update.stage.label) {
                await self?.updateActiveProgress(frac: fraction, stage: update.stage.label)
            }
        }

        if final?.stage == .completed {
            let ejectDrive = !isDryRun && job.ejectWhenDone && !targetDrive.isVirtual ? targetDrive : nil
            return (ProgressReport(
                jobId: job.jobId, leaseToken: job.leaseToken, status: "completed",
                progress: 1, stage: "Completed", error: nil
            ), ejectDrive)
        }
        return (ProgressReport(
            jobId: job.jobId, leaseToken: job.leaseToken, status: "failed",
            progress: latestSnapshot.activeProgress ?? 0, stage: nil,
            error: final?.stage.label ?? "Burn interrupted before completion."
        ), nil)
    }

    private func renewLease(_ start: ProgressReport) async throws {
        try await reportProgress(ProgressReport(
            jobId: start.jobId, leaseToken: start.leaseToken, status: start.status,
            progress: max(start.progress, latestSnapshot.activeProgress ?? 0),
            stage: latestSnapshot.activeStage, error: nil
        ))
    }

    private func loadTerminalReceipt() throws {
        guard pendingReceipt == nil, let directory = terminalReceiptDirectory,
              FileManager.default.fileExists(atPath: directory.path),
              let url = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
              ).first(where: { $0.pathExtension == "json" }) else { return }
        let receipt: ProgressReport
        do {
            receipt = try JSONDecoder().decode(ProgressReport.self, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            // A second daemon may have delivered the receipt while we opened it.
            return
        }
        guard receipt.status == "completed" || receipt.status == "failed" else {
            throw spoolError("Invalid Wishbox terminal receipt.")
        }
        pendingReceipt = receipt
    }

    private func terminalReceiptURL(_ receipt: ProgressReport) -> URL? {
        let digest = SHA256.hash(data: Data("\(receipt.jobId):\(receipt.leaseToken)".utf8))
            .map { String(format: "%02x", $0) }.joined()
        return terminalReceiptDirectory?.appendingPathComponent("\(digest).json")
    }

    private func saveTerminalReceipt(_ receipt: ProgressReport) throws {
        guard let url = terminalReceiptURL(receipt) else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(receipt).write(to: url, options: .atomic)
    }

    private func clearTerminalReceipt(_ receipt: ProgressReport) throws {
        if let url = terminalReceiptURL(receipt) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch CocoaError.fileNoSuchFile {
                // This receipt was delivered or could not be stored.
            }
        }
        pendingReceipt = nil
    }

    private func flushTerminalReceipt() async throws {
        guard let receipt = pendingReceipt else { return }
        do {
            try await reportProgress(receipt)
        } catch is LeaseRejected {
            try clearTerminalReceipt(receipt)
            throw LeaseRejected()
        }
        try clearTerminalReceipt(receipt)
        var snapshot = latestSnapshot
        snapshot.activeProgress = receipt.progress
        snapshot.activeStage = receipt.stage
        snapshot.lastError = receipt.error
        await publish(snapshot)
    }

    private func updateActiveProgress(frac: Double, stage: String) async {
        var next = latestSnapshot
        next.activeProgress = frac
        next.activeStage = stage
        await publish(next)
    }

    private func publish(_ snapshot: SpoolSnapshot) async {
        latestSnapshot = snapshot
        await config.onStateChange?(snapshot)
    }

    private func loadArtworkData(mediaUrl: String?, inlineDataUrl: String?) async throws -> Data? {
        if let mediaUrl, let url = URL(string: mediaUrl), url.scheme?.lowercased() == "https" {
            var request = URLRequest(url: url)
            request.timeoutInterval = 30
            let (data, http) = try await config.httpClient.send(request)
            if (200..<300).contains(http.statusCode), !data.isEmpty {
                return data
            }
        }
        if let inlineDataUrl, let comma = inlineDataUrl.firstIndex(of: ",") {
            let prefix = inlineDataUrl[..<comma].lowercased()
            if prefix.hasPrefix("data:image/"), prefix.contains(";base64") {
                let base64 = String(inlineDataUrl[inlineDataUrl.index(after: comma)...])
                return Data(base64Encoded: base64)
            }
        }
        return nil
    }

    static func makeDiscProject(
        title: String,
        authorName: String,
        mediaData: Data?,
        mediaKind: String
    ) throws -> DiscProject {
        var project = DiscProject()
        let cleanedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        project.title = cleanedTitle.isEmpty ? "Wishbox HoloDisc Gift" : cleanedTitle
        project.mediaPreset = mediaKind == "dvdr47" ? .dvdR47 : .cmcmagBA5
        project.renderStyle = .stereoParallax3D
        project.views = 8

        var layers: [DiscLayer] = []
        if let mediaData, let bitmap = try? DesignReliefImporter.loadBitmap(data: mediaData, maxDimension: 512) {
            layers.append(
                DiscLayer(
                    name: "Wishbox Artwork",
                    content: .design2D(
                        bitmap,
                        ReliefSettings(threshold: 0.35, invert: true, reliefHeight: 0.22, baseThickness: 0.03, resolution: 96, softness: 0.12)
                    ),
                    radiusMm: 41,
                    angleDeg: 90,
                    scale: 12,
                    fillMode: .cover
                )
            )
        } else {
            let emblem = DiscProject.starter().layers.first(where: { if case .model3D = $0.content { return true }; return false })
            if let emblem {
                layers.append(emblem)
            }
        }

        let topTitle = String(project.title.prefix(36))
        layers.append(
            DiscLayer(
                name: "Gift Title",
                content: .curvedText3D(CurvedTextSpec(text: topTitle, fontSizeMm: 4.8, flipForBottomArc: false)),
                radiusMm: 49,
                angleDeg: 90,
                scale: 1,
                curveAroundDisc: true,
                curveStrength: 1
            )
        )

        let authorClean = authorName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !authorClean.isEmpty {
            let fromText = "FROM " + String(authorClean.uppercased().prefix(27))
            layers.append(
                DiscLayer(
                    name: "Gift From",
                    content: .curvedText3D(CurvedTextSpec(text: fromText, fontSizeMm: 3.6, extrusionDepthMm: 1.4, bevelMm: 0.10, flipForBottomArc: true)),
                    radiusMm: 49,
                    angleDeg: 270,
                    scale: 1,
                    curveAroundDisc: true,
                    curveStrength: 1
                )
            )
        }

        project.layers = layers
        return project
    }

    private func spoolError(_ message: String) -> NSError {
        NSError(domain: "WishboxPrintSpooler", code: 3, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func reportProgress(_ report: ProgressReport) async throws {
        var payload: [String: Any] = [
            "jobId": report.jobId,
            "leaseToken": report.leaseToken,
            "status": report.status,
            "progress": report.progress,
        ]
        if let stage = report.stage { payload["stage"] = stage }
        if let error = report.error { payload["error"] = error }
        let data = try await postJSON(path: "/v1/printer/progress", body: payload)
        let acknowledgement = try JSONDecoder().decode(ProgressAcknowledgement.self, from: data)
        guard acknowledgement.id == report.jobId, acknowledgement.leaseToken == report.leaseToken,
              acknowledgement.status == report.status else {
            throw spoolError("Wishbox returned an invalid progress acknowledgement.")
        }
    }

    private func postJSON(path: String, body: [String: Any]) async throws -> Data {
        let base = config.siteURL.absoluteString.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        guard let url = URL(string: base + path) else {
            throw NSError(domain: "WishboxPrintSpooler", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid Wishbox site URL"])
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("Bearer \(config.agentToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, http) = try await config.httpClient.send(request)
        guard (200..<300).contains(http.statusCode) else {
            if path == "/v1/printer/progress",
               let body = try? JSONDecoder().decode([String: String].self, from: data),
               (http.statusCode == 404 && body["error"] == "REQUEST_NOT_FOUND" ||
                http.statusCode == 409 && body["error"] == "REQUEST_CONFLICT") {
                throw LeaseRejected()
            }
            let detail = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw NSError(domain: "WishboxPrintSpooler", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: "Wishbox HTTP \(http.statusCode): \(detail)",
            ])
        }
        return data
    }

    /// Generates an unsigned launchd agent plist template for running the unattended
    /// Wishbox -> HoloDisc spooler at login (keeping secrets in env/Keychain, never committed).
    public nonisolated static func launchAgentPlist(
        executablePath: String,
        siteURL: String,
        allowPhysicalBurn: Bool = false
    ) -> String {
        var args = [executablePath, "--spool-daemon"]
        if allowPhysicalBurn { args.append("--allow-physical-burn") }
        let argXML = args.map { "        <string>\($0)</string>" }.joined(separator: "\n")
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>org.holodisc.wishbox-spooler</string>
            <key>ProgramArguments</key>
            <array>
        \(argXML)
            </array>
            <key>EnvironmentVariables</key>
            <dict>
                <key>WISHBOX_CONVEX_SITE_URL</key>
                <string>\(siteURL)</string>
                <key>WISHBOX_AGENT_TOKEN</key>
                <string>REPLACE_WITH_WISHBOX_AGENT_TOKEN</string>
            </dict>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <true/>
            <key>StandardErrorPath</key>
            <string>/tmp/holodisc-wishbox-spooler.log</string>
        </dict>
        </plist>
        """
    }
}

private actor ProgressThrottle {
    private var lastFraction: Double = -1
    private var lastStage = ""

    func shouldReport(fraction: Double, stage: String) -> Bool {
        if stage != lastStage || (fraction - lastFraction) >= 0.1 {
            lastStage = stage
            lastFraction = fraction
            return true
        }
        return false
    }
}
