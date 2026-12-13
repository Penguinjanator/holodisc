import Foundation
import Testing
@testable import HoloDiscCore

@Suite("Wishbox Physical Disc Spooler")
struct WishboxPrintSpoolerTests {
    private enum StartFailure: CaseIterable {
        case rejected, timeout, wrongAcknowledgement
    }

    private final class MockHTTPClient: WishboxSpoolHTTPClient, @unchecked Sendable {
        private let lock = NSLock()
        var shouldClaimNext = false
        var pendingJob: [String: Any]?
        var startFailure: StartFailure?
        var dropCompletion = false
        var rejectCompletion = false
        var connectionID = "connection-1"
        var heartbeatMediaReady: [Bool] = []
        var progressUpdates: [(status: String, leaseToken: Int, progress: Double, error: String?)] = []
        var completionAuthorization: [String?] = []

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = try #require(request.url)
            let path = url.path
            let bodyObj = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]

            let (jsonResponse, code): ([String: Any], Int) = try lock.withLock {
                if path.hasSuffix("/v1/printer/heartbeat") {
                    let ready = (bodyObj["mediaReady"] as? Bool) ?? false
                    heartbeatMediaReady.append(ready)
                    return ([
                        "printerId": "printer-1",
                        "connectionId": connectionID,
                        "online": true,
                        "mediaReady": ready,
                        "busy": false,
                        "pendingJobs": shouldClaimNext ? 1 : 0,
                        "shouldClaimNow": ready && shouldClaimNext,
                        "schedule": [
                            "enabled": true,
                            "scheduleMinuteUTC": 420,
                            "autoPrintDailyGift": true,
                            "ejectWhenDone": false,
                            "burnSpeed": "x2",
                        ],
                    ], 200)
                }
                if path.hasSuffix("/v1/printer/claim") {
                    if let job = pendingJob {
                        pendingJob = nil
                        shouldClaimNext = false
                        return (["job": job], 200)
                    }
                    return (["job": NSNull(), "reason": "no_eligible_job"], 200)
                }
                if path.hasSuffix("/v1/printer/progress") {
                    let status = (bodyObj["status"] as? String) ?? ""
                    let token = (bodyObj["leaseToken"] as? Int) ?? -1
                    let progress = (bodyObj["progress"] as? Double) ?? 0
                    let err = bodyObj["error"] as? String
                    progressUpdates.append((status, token, progress, err))
                    var id = bodyObj["jobId"] as? String ?? ""
                    if status == "burning" {
                        switch startFailure {
                        case .rejected: return (["error": "REQUEST_CONFLICT"], 409)
                        case .timeout: throw URLError(.timedOut)
                        case .wrongAcknowledgement: id = "unrelated-job"
                        case nil: break
                        }
                    }
                    if status == "completed" {
                        completionAuthorization.append(request.value(forHTTPHeaderField: "Authorization"))
                        if rejectCompletion { return (["error": "REQUEST_CONFLICT"], 409) }
                        if dropCompletion {
                            dropCompletion = false
                            throw URLError(.networkConnectionLost)
                        }
                    }
                    return (["id": id, "leaseToken": token, "status": status], 200)
                }
                return ([:], 200)
            }

            let data = try JSONSerialization.data(withJSONObject: jsonResponse)
            let resp = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
            return (data, resp)
        }

        func waitForRenewal() async {
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(2)
            while clock.now < deadline {
                if lock.withLock({ progressUpdates.filter { $0.status == "burning" }.count > 1 }) { return }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    private final class MockDriveProvider: WishboxOpticalDriveProvider, @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        var mediaReady = false
        let duringBurn: (@Sendable () async -> Void)?
        let duringEject: (@Sendable () async -> Void)?

        init(duringEject: (@Sendable () async -> Void)? = nil, duringBurn: (@Sendable () async -> Void)? = nil) {
            self.duringBurn = duringBurn
            self.duringEject = duringEject
        }

        var burnCount: Int { lock.withLock { calls } }

        func setReady(_ value: Bool) {
            lock.withLock { mediaReady = value }
        }

        func currentReadiness() async -> WishboxPrintSpooler.DriveReadiness {
            let ready = lock.withLock { mediaReady }
            return WishboxPrintSpooler.DriveReadiness(
                driveAttached: true,
                driveName: "Mock BD-R Drive",
                mediaReady: ready,
                mediaKind: ready ? "bdr25" : "none",
                mediaProfile: ready ? "BD-R SRM" : nil,
                mediaId: ready ? "CMCMAG BA5" : nil,
                freeBlocks: ready ? 12_219_392 : nil,
                notReadyReason: ready ? nil : "tray empty"
            )
        }

        func physicalDriveForBurn() async -> OpticalDrive? {
            var drive = OpticalDrive.virtualDryRun
            drive.isVirtual = false
            return drive
        }

        func burn(
            writer: HybridISOWriter,
            drive: OpticalDrive,
            speed: BurnSpeed,
            simulatedMBs: Double?,
            onProgress: @escaping @Sendable (BurnProgress) async -> Void
        ) async -> BurnProgress? {
            lock.withLock { calls += 1 }
            await duringBurn?()
            let progress = BurnProgress(
                stage: .completed,
                clustersWritten: writer.plan.totalClusters,
                totalClusters: writer.plan.totalClusters,
                throughputMBs: 16.0,
                radiusMm: 36.0
            )
            await onProgress(progress)
            return progress
        }

        func eject(drive: OpticalDrive) async { await duringEject?() }
    }

    @Test("Spooler waits for blank disc, enforces --allow-physical-burn gate, and burns dry-run jobs with leaseToken")
    func spoolerLifecycleAndSafetyGates() async throws {
        let http = MockHTTPClient()
        let drives = MockDriveProvider()
        var config = WishboxPrintSpooler.Configuration(
            siteURL: URL(string: "https://wishbox.example.convex.site")!,
            agentToken: "wbx_agent_test",
            printerName: "Studio Mac mini",
            allowPhysicalBurn: false,
            httpClient: http,
            driveProvider: drives
        )
        config.terminalReceiptDirectory = nil
        let spooler = WishboxPrintSpooler(configuration: config)

        // 1. Tray empty -> does not claim even if job exists.
        http.shouldClaimNext = true
        http.pendingJob = [
            "jobId": "job-1",
            "leaseToken": 1,
            "title": "Physical Safety Check",
            "authorName": "Cosmo",
            "mode": "immediate",
            "dryRun": false,
            "ejectWhenDone": false,
            "burnSpeed": "x2",
        ]
        let s1 = await spooler.tick()
        #expect(!s1.mediaReady)
        #expect(http.heartbeatMediaReady.last == false)
        #expect(http.pendingJob != nil)

        // 2. Load blank BD-R, allowPhysicalBurn == false -> claims and safely fails physical job without burning.
        drives.setReady(true)
        let s2 = await spooler.tick()
        #expect(s2.mediaReady)
        #expect(s2.lastError?.contains("--allow-physical-burn") == true)
        #expect(http.progressUpdates.last?.status == "failed")
        #expect(http.progressUpdates.last?.leaseToken == 1)

        // 3. Dry-run job burns cleanly end-to-end and reports burning -> completed.
        http.shouldClaimNext = true
        http.pendingJob = [
            "jobId": "job-2",
            "leaseToken": 4,
            "title": "Morning Star",
            "authorName": "Aurora",
            "mode": "scheduled",
            "dryRun": true,
            "ejectWhenDone": false,
            "burnSpeed": "x2",
        ]
        let s3 = await spooler.tick()
        #expect(s3.activeStage == "Completed")
        #expect(http.progressUpdates.last?.status == "completed")
        #expect(http.progressUpdates.last?.leaseToken == 4)
        #expect(http.progressUpdates.last?.progress == 1.0)
    }

    @Test("A rejected or ambiguous burn start leaves the drive idle")
    func uncertainStartNeverBurns() async {
        for failure in StartFailure.allCases {
            let http = MockHTTPClient()
            http.startFailure = failure
            http.shouldClaimNext = true
            http.pendingJob = dryRunJob()
            let drives = MockDriveProvider()
            drives.setReady(true)
            var config = configuration(http, drives)
            config.terminalReceiptDirectory = nil

            let snapshot = await WishboxPrintSpooler(configuration: config).tick()

            #expect(drives.burnCount == 0)
            #expect(http.progressUpdates.map(\.status) == ["burning", "failed"])
            #expect(snapshot.lastError != nil)
        }
    }

    @Test("A silent burn renews its lease and a restarted daemon retries its receipt after token rotation")
    func silentBurnAndLostCompletion() async throws {
        let http = MockHTTPClient()
        http.shouldClaimNext = true
        http.pendingJob = dryRunJob()
        http.dropCompletion = true
        let drives = MockDriveProvider(duringBurn: { await http.waitForRenewal() })
        drives.setReady(true)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var config = configuration(http, drives)
        config.leaseRenewalInterval = .milliseconds(10)
        config.terminalReceiptDirectory = directory

        let first = await WishboxPrintSpooler(configuration: config).tick()
        #expect(drives.burnCount == 1)
        #expect(http.progressUpdates.filter { $0.status == "burning" }.count >= 2)
        #expect(first.activeStage != "Completed")
        #expect(try Self.storedReceipts(in: directory).count == 1)

        var rotated = configuration(http, drives)
        rotated.agentToken = "wbx_agent_rotated"
        rotated.terminalReceiptDirectory = directory
        let recovered = await WishboxPrintSpooler(configuration: rotated).tick()
        #expect(recovered.activeStage == "Completed")
        #expect(http.progressUpdates.filter { $0.status == "completed" }.map(\.leaseToken) == [4, 4])
        #expect(http.completionAuthorization == ["Bearer wbx_agent_test", "Bearer wbx_agent_rotated"])
        #expect(drives.burnCount == 1)
        #expect(try Self.storedReceipts(in: directory).isEmpty)
    }

    @Test("A replacement connection leaves the previous connection's receipt on disk")
    func replacementConnectionDoesNotReplayReceipt() async throws {
        let http = MockHTTPClient()
        http.shouldClaimNext = true
        http.pendingJob = dryRunJob()
        http.dropCompletion = true
        let drives = MockDriveProvider()
        drives.setReady(true)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var config = configuration(http, drives)
        config.terminalReceiptDirectory = directory

        await WishboxPrintSpooler(configuration: config).tick()
        let receipt = try #require(try Self.storedReceipts(in: directory).first)

        http.connectionID = "connection-2"
        http.rejectCompletion = true
        config.agentToken = "wbx_agent_replacement"
        let snapshot = await WishboxPrintSpooler(configuration: config).tick()

        #expect(snapshot.online)
        #expect(http.completionAuthorization == ["Bearer wbx_agent_test"])
        #expect(try Self.storedReceipts(in: directory) == [receipt])
        #expect(drives.burnCount == 1)
    }

    @Test("The completion receipt is on disk when optical eject starts")
    func savesReceiptBeforeEject() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let http = MockHTTPClient()
        http.shouldClaimNext = true
        var job = dryRunJob()
        job["dryRun"] = false
        job["ejectWhenDone"] = true
        http.pendingJob = job
        let ejections = AsyncStream.makeStream(of: Bool.self)
        let drives = MockDriveProvider(duringEject: {
            let receiptOnDisk: Bool
            do {
                let file = try #require(try Self.storedReceipts(in: directory).first)
                let receipt = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
                receiptOnDisk = receipt?["status"] as? String == "completed" && receipt?["jobId"] as? String == "job-fenced"
            } catch {
                receiptOnDisk = false
            }
            ejections.continuation.yield(receiptOnDisk)
        })
        drives.setReady(true)
        var config = configuration(http, drives)
        config.allowPhysicalBurn = true
        config.terminalReceiptDirectory = directory

        let snapshot = await WishboxPrintSpooler(configuration: config).tick()
        ejections.continuation.finish()
        var events = ejections.stream.makeAsyncIterator()
        #expect(await events.next() == true)
        #expect(snapshot.activeStage == "Completed")
        #expect(drives.burnCount == 1)
    }

    private static func storedReceipts(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).flatMap {
            try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)
        }
    }

    private func dryRunJob() -> [String: Any] {
        [
            "jobId": "job-fenced",
            "leaseToken": 4,
            "title": "Lease test",
            "authorName": "Fixture",
            "mode": "immediate",
            "dryRun": true,
            "ejectWhenDone": false,
            "burnSpeed": "x2",
        ]
    }

    private func configuration(_ http: MockHTTPClient, _ drives: MockDriveProvider) -> WishboxPrintSpooler.Configuration {
        .init(
            siteURL: URL(string: "https://wishbox.example.convex.site")!,
            agentToken: "wbx_agent_test",
            httpClient: http,
            driveProvider: drives
        )
    }
}
