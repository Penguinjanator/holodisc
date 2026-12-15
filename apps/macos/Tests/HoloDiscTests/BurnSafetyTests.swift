import Foundation
import Testing
@testable import HoloDiscCore

/// The virtual BD-R drive with per-CDB overrides, for faults a real drive
/// can produce and the simulator never does.
final class ScriptedTransport: MMCTransport {
    let inner: VirtualBurnerTransport
    /// Answer a CDB instead of the virtual drive (which then never sees it).
    var intercept: (([UInt8], UnsafeMutableRawBufferPointer?) -> SCSIResult?)?
    /// Edit the virtual drive's answer; its data is already in the buffer.
    var rewrite: (([UInt8], UnsafeMutableRawBufferPointer?, SCSIResult) -> SCSIResult)?
    /// Every CDB the session sent, in order.
    private(set) var log: [[UInt8]] = []

    init(_ inner: VirtualBurnerTransport = VirtualBurnerTransport()) { self.inner = inner }

    func execute(_ cdb: [UInt8], direction: TransferDirection, buffer: UnsafeMutableRawBufferPointer?,
                 timeoutMs: UInt32) -> SCSIResult {
        log.append(cdb)
        if let r = intercept?(cdb, buffer) { return r }
        let r = inner.execute(cdb, direction: direction, buffer: buffer, timeoutMs: timeoutMs)
        return rewrite?(cdb, buffer, r) ?? r
    }

    func close() {}

    func count(_ opcode: UInt8) -> Int { log.filter { $0[0] == opcode }.count }
    var writes: [[UInt8]] { log.filter { $0[0] == 0xAA || $0[0] == 0x2A } }
    /// Close functions of every CLOSE TRACK SESSION sent.
    var closes: [UInt8] { log.filter { $0[0] == 0x5B }.map { $0[2] } }
}

struct BurnOutcome: Sendable {
    var events: [BurnProgress]
    var error: BurnError?
    var last: BurnProgress? { events.last }
    var isFailure: Bool {
        if case .failed = last?.stage { return true }
        return false
    }
}

func runBurn(_ transport: MMCTransport, _ source: BurnSource, speed: BurnSpeed = .x2) -> BurnOutcome {
    var session = BurnSession(transport: transport)
    session.pollInterval = 0.001
    var events: [BurnProgress] = []
    do {
        try session.run(source: source, speed: speed) { events.append($0) }
        return BurnOutcome(events: events, error: nil)
    } catch let error as BurnError {
        return BurnOutcome(events: events, error: error)
    } catch {
        Issue.record("unexpected error \(error)")
        return BurnOutcome(events: events, error: nil)
    }
}

func labWriter(span: DiscSpan = .lab) throws -> HybridISOWriter {
    var project = DiscProject.starter()
    project.discSpan = span
    let field = MultiviewProjector.project(project, options: .init(radialBins: 32, angularBins: 128, rasterSize: 128))
    return try HybridISOWriter(project: project, field: field, createdAt: Date(timeIntervalSince1970: 0))
}

private let clusterBytes = BD.payloadBytesPerCluster
private let clusterSectors = UInt32(BD.sectorsPerCluster)

@Suite("Burn safety: source validation")
struct BurnSourceValidationTests {
    @Test func lthDiscSwapBlocksWritesEvenWhenTheMediaIDMatches() throws {
        let transport = ScriptedTransport(VirtualBurnerTransport(mediaID: "CMCMAG BA5"))
        let session = BurnSession(transport: transport)
        let missing = try session.probe()
        #expect(missing.bdPolarity == nil)
        var flag: UInt8 = 0
        transport.rewrite = { cdb, buffer, result in
            if cdb[0] == 0xAD, let buffer {
                buffer[16] = 0x12
                buffer[19] = flag
            }
            return result
        }
        let approved = try session.probe()
        #expect(approved.ready && approved.bdPolarity == .htl)
        var writer = try labWriter()
        writer.selectedDisc = approved.selection
        flag = 1
        let changed = try session.probe()
        #expect(changed.bdPolarity == .lth && !changed.ready)
        #expect(changed.notReadyReason?.contains("LTH") == true)
        #expect(approved.selection != changed.selection)
        let outcome = runBurn(transport, .writer(writer))
        #expect(outcome.isFailure && outcome.last?.failedDuring == .probing)
        #expect(transport.writes.isEmpty && transport.closes.isEmpty && transport.count(0xB6) == 0)
    }

    @Test func invalidOrConflictingDiscInformationCannotConfirmPolarity() {
        var b = [UInt8](repeating: 0, count: 116)
        b[1] = 114
        b[4] = 68; b[5] = 73
        b[12] = 66; b[13] = 68; b[14] = 82; b[16] = 0x12
        b[18] = 1 // push-pull polarity is unrelated
        #expect(MMCCDB.parseBDPolarity(b) == .htl)
        #expect(MMCCDB.parseBDPolarity(Array(b.dropLast())) == nil)
        var conflict = b + Array(b.dropFirst(4))
        conflict[1] = 226
        conflict[131] = 1
        #expect(MMCCDB.parseBDPolarity(conflict) == nil)
        b[19] = 2
        #expect(MMCCDB.parseBDPolarity(b) == nil)
        b[19] = 1
        b[1] = 113
        #expect(MMCCDB.parseBDPolarity(b) == nil)
    }

    @Test func dvdFailureReportsTheActualCommandAndOmitsPrivatePaths() throws {
        let dir = try scratchDir("private-customer")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("private-name.iso")
        try Data(repeating: 0, count: 4 * clusterBytes).write(to: url)
        for profile: UInt16 in [0x11, 0x1B] {
            let transport = ScriptedTransport(VirtualBurnerTransport(profile: profile))
            transport.intercept = { cdb, _ in
                cdb[0] == 0x5B && cdb[2] == 2 ? .check(3, 0x72, 3) : nil
            }
            let outcome = runBurn(transport, .isoFile(url))
            #expect(transport.closes == [1, 2])
            let last = try #require(outcome.last)
            #expect(last.failedDuring == .finalizing)
            let report = last.compatibilityReport(version: "2.2.3", speed: .x2)
            #expect(report.contains("2.2.3") && report.contains("Virtual DVD-R") && report.contains("1.0"))
            #expect(report.contains("CLOSE SESSION") && report.contains("incomplete track"))
            #expect(report.contains("2×") && !report.contains("private-name"))
        }
        let failed = runBurn(ScriptedTransport(), .isoFile(dir.appendingPathComponent("private-missing.iso")))
        let report = try #require(failed.last).compatibilityReport(version: "test", speed: .x2)
        #expect(!report.contains("private-missing") && !report.contains(dir.path))
    }

    @Test func emptyISOFileFailsBeforeTheDriveIsTouched() async throws {
        let dir = try scratchDir("empty")
        defer { try? FileManager.default.removeItem(at: dir) }
        let empty = dir.appendingPathComponent("empty.iso")
        try Data().write(to: empty)
        #expect(BurnSource.isoFile(empty).totalClusters == 0)

        let transport = ScriptedTransport()
        let outcome = runBurn(transport, .isoFile(empty))
        #expect(outcome.error == .emptySource)
        #expect(outcome.isFailure && outcome.events.count == 1, "one terminal event, no probing stage")
        #expect(transport.log.isEmpty, "no command reaches the drive")

        // Through the burner the drive is not even opened.
        let burner = OpticalBurner()
        var stages: [BurnStage] = []
        for await p in await burner.burn(.isoFile(empty), drive: .virtualDryRun) { stages.append(p.stage) }
        #expect(stages == [.failed(BurnError.emptySource.localizedDescription)])
        #expect(await burner.lastDryRunLog.isEmpty)

        // A physical drive whose registry entry matches nothing: opening it
        // would report openFailed, so emptySource proves it was never opened.
        let ghost = OpticalDrive(id: .max, vendor: "Test", product: "Ghost", revision: "", bsdName: nil,
                                 interconnect: "USB", kind: .bd, isVirtual: false)
        var ghostStages: [BurnStage] = []
        for await p in await burner.burn(.isoFile(empty), drive: ghost) { ghostStages.append(p.stage) }
        #expect(ghostStages == [.failed(BurnError.emptySource.localizedDescription)])
    }

    @Test func unreadableAndOversizedSourcesAreRejected() throws {
        let dir = try scratchDir("source")
        defer { try? FileManager.default.removeItem(at: dir) }
        let missing = BurnSource.isoFile(dir.appendingPathComponent("missing.iso"))
        #expect(throws: BurnError.self) { try missing.validatedClusterCount() }
        let transport = ScriptedTransport()
        if case .sourceUnreadable = runBurn(transport, missing).error {} else { Issue.record("missing file must be unreadable") }
        #expect(transport.log.isEmpty)
        #expect(throws: BurnError.self) { try BurnSource.isoFile(dir).validatedClusterCount() }

        // Sparse files: exactly one 25 GB layer is fine, one byte more is not.
        let layerBytes = UInt64(BD.clustersPerLayer) * UInt64(clusterBytes)
        let full = dir.appendingPathComponent("full.iso"), over = dir.appendingPathComponent("over.iso")
        for (url, size) in [(full, layerBytes), (over, layerBytes + 1)] {
            #expect(FileManager.default.createFile(atPath: url.path, contents: nil))
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: size)
            try handle.close()
        }
        #expect(try BurnSource.isoFile(full).validatedClusterCount() == BD.clustersPerLayer)
        #expect(throws: BurnError.sourceTooLarge(clusters: BD.clustersPerLayer + 1, limit: BD.clustersPerLayer)) {
            try BurnSource.isoFile(over).validatedClusterCount()
        }
        let overTransport = ScriptedTransport()
        #expect(runBurn(overTransport, .isoFile(over)).error
            == .sourceTooLarge(clusters: BD.clustersPerLayer + 1, limit: BD.clustersPerLayer))
        #expect(overTransport.log.isEmpty)
    }

    @Test func writerWithMissingMediaIsRejectedBeforeTheDrive() throws {
        var project = DiscProject.starter()
        project.discSpan = .lab
        project.mediaFiles = [MediaFile(url: URL(fileURLWithPath: "/nonexistent/holodisc-gone.bin"), discPath: "gone.bin",
                                        sizeBytes: 4096)]
        let writer = try HybridISOWriter(project: project, field: .blank(), createdAt: Date(timeIntervalSince1970: 0))
        let transport = ScriptedTransport()
        if case .sourceUnreadable = runBurn(transport, .writer(writer)).error {} else { Issue.record("missing media") }
        #expect(transport.log.isEmpty)
    }

    @Test func isoFileWithPartialFinalClusterIsZeroPadded() throws {
        let dir = try scratchDir("partial")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("partial.iso")
        try Data(repeating: 0x5A, count: 3 * clusterBytes + 2048).write(to: url)
        let transport = ScriptedTransport()
        var lastCluster: [UInt8] = []
        transport.rewrite = { cdb, buffer, r in
            if cdb[0] == 0xAA, let buffer { lastCluster = Array(buffer) }
            return r
        }
        let outcome = runBurn(transport, .isoFile(url))
        #expect(outcome.error == nil && outcome.last?.stage == .completed)
        #expect(outcome.last?.clustersWritten == 4 && outcome.last?.totalClusters == 4)
        #expect(transport.inner.bytesWritten == Int64(4 * clusterBytes))
        #expect(lastCluster.count == 4 * clusterBytes)
        let finalSlice = Array(lastCluster.suffix(clusterBytes))
        #expect(finalSlice[..<2048].allSatisfy { $0 == 0x5A } && finalSlice[2048...].allSatisfy { $0 == 0 })
    }

    @Test func sourceThatEndsEarlyIsNeverFinalized() throws {
        let dir = try scratchDir("shrink")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("shrinks.iso")
        try Data(repeating: 0x11, count: 8 * clusterBytes).write(to: url)
        let transport = ScriptedTransport()
        transport.rewrite = { cdb, _, r in
            // The file is cut off while its first 4-cluster batch is being written.
            if cdb[0] == 0xAA, MMCCDB.be32(cdb, 2) == 0 {
                let handle = try? FileHandle(forWritingTo: url)
                try? handle?.truncate(atOffset: 0)
                try? handle?.close()
            }
            return r
        }
        let outcome = runBurn(transport, .isoFile(url))
        #expect(outcome.error == .command("WRITE", "source ended early (4/8 clusters)"))
        #expect(outcome.isFailure && outcome.last?.clustersWritten == 4 && outcome.last?.totalClusters == 8)
        #expect(transport.count(0x35) == 0 && transport.closes.isEmpty, "no sync, close or finalize")
        #expect(!transport.inner.finalized)
    }
}

@Suite("Burn safety: transfers and write mode")
struct BurnTransferTests {
    @Test(arguments: [true, false])
    func shortWriteAbortsWithoutAdvancing(streaming: Bool) throws {
        let transport = ScriptedTransport(VirtualBurnerTransport(supportsWrite12Streaming: streaming))
        let opcode: UInt8 = streaming ? 0xAA : 0x2A
        transport.rewrite = { cdb, _, r in
            guard cdb[0] == opcode, MMCCDB.be32(cdb, 2) == 4 * clusterSectors else { return r }
            // GOOD status, but the drive only took part of the 4-cluster batch.
            var short = r
            short.transferred = 32_768
            return short
        }
        let outcome = runBurn(transport, .writer(try labWriter()))
        #expect(outcome.error == .command(streaming ? "WRITE(12)" : "WRITE(10)", "short transfer 32768 / 262144 bytes"))
        #expect(outcome.isFailure)
        #expect(outcome.last?.clustersWritten == 4 && outcome.last?.totalClusters == 64)
        #expect(outcome.last?.radiusMm == BD.geometry.radiusAfterClusters(4))
        #expect(transport.writes.count == 2, "nothing is written after the short transfer")
        #expect(transport.writes.map { MMCCDB.be32($0, 2) } == [0, 128], "the LBA never moved past it")
        #expect(transport.count(0x35) == 0 && transport.closes.isEmpty, "a torn disc is not finalized")
    }

    @Test func truncatedResponsesAreErrors() throws {
        func truncating(_ opcode: UInt8, to bytes: UInt64) -> ScriptedTransport {
            let transport = ScriptedTransport()
            transport.rewrite = { cdb, _, r in
                guard cdb[0] == opcode else { return r }
                var short = r
                short.transferred = bytes
                return short
            }
            return transport
        }
        let expected: [(UInt8, UInt64, BurnError)] = [
            (0x12, 10, .command("INQUIRY", "truncated response (10/36 bytes)")),
            (0x51, 20, .command("READ DISC INFORMATION", "truncated response (20/34 bytes)")),
            (0x52, 20, .command("READ TRACK INFORMATION", "truncated response (20/36 bytes)")),
        ]
        for (opcode, bytes, error) in expected {
            let transport = truncating(opcode, to: bytes)
            #expect(throws: error) { try BurnSession(transport: transport).probe() }
            #expect(runBurn(transport, .writer(try labWriter())).error == error)
            #expect(transport.writes.isEmpty)
        }
        // A 4-byte profile header is not a profile.
        let transport = ScriptedTransport()
        transport.rewrite = { cdb, _, r in
            guard cdb[0] == 0x46, MMCCDB.be16(cdb, 2) == 0 else { return r }
            var short = r
            short.transferred = 4
            return short
        }
        #expect(throws: BurnError.command("GET CONFIGURATION", "truncated response (4/8 bytes)")) {
            try BurnSession(transport: transport).probe()
        }
        // Minimum lengths: short-but-complete replies still parse.
        let session = BurnSession(transport: VirtualBurnerTransport())
        #expect(try session.read("INQUIRY", MMCCDB.inquiry(), length: 96, minimumLength: 36).count == 36)
        #expect(throws: BurnError.command("INQUIRY", "truncated response (36/96 bytes)")) {
            try session.read("INQUIRY", MMCCDB.inquiry(), length: 96)
        }
    }

    @Test func driveWithoutStreamingFeatureUsesWrite10Directly() throws {
        let transport = ScriptedTransport(VirtualBurnerTransport(supportsWrite12Streaming: false))
        #expect(try BurnSession(transport: transport).probe().supportsStreamingWrite == false)
        let outcome = runBurn(transport, .writer(try labWriter()))
        #expect(outcome.last?.stage == .completed)
        #expect(transport.count(0xAA) == 0, "WRITE(12) is never tried")
        #expect(transport.count(0x2A) == 16)
        let writing = outcome.events.filter { $0.stage == .writing }
        #expect(!writing.isEmpty && writing.allSatisfy(\.usedWrite10Fallback), "reported from the first write event")
        #expect(transport.inner.finalized)
    }

    @Test func headerOnlyFeatureReplyMeansNoStreaming() throws {
        // RT = 02h for a feature the drive lacks returns the 8-byte header.
        let transport = ScriptedTransport()
        transport.rewrite = { cdb, _, r in
            guard cdb[0] == 0x46, MMCCDB.be16(cdb, 2) == 0x0107 else { return r }
            var header = r
            header.transferred = 8
            return header
        }
        let probe = try BurnSession(transport: transport).probe()
        #expect(probe.ready && !probe.supportsStreamingWrite)
        #expect(transport.log.contains(MMCCDB.getConfiguration(requestType: 0x02, startingFeature: 0x0107, allocation: 16)))
        let outcome = runBurn(transport, .writer(try labWriter()))
        #expect(outcome.last?.stage == .completed && transport.count(0xAA) == 0 && transport.count(0x2A) == 16)

        // A query the drive rejects outright reads the same way.
        let rejecting = ScriptedTransport()
        rejecting.intercept = { cdb, _ in
            cdb[0] == 0x46 && MMCCDB.be16(cdb, 2) == 0x0107 ? .check(0x5, 0x24, 0x00) : nil
        }
        #expect(try BurnSession(transport: rejecting).probe().supportsStreamingWrite == false)
        #expect(try BurnSession(transport: VirtualBurnerTransport()).probe().supportsStreamingWrite)
    }

    @Test func write12RejectedAtLBAZeroFallsBackOnlyOnAnUntouchedDisc() throws {
        // The drive advertises streaming, then refuses WRITE(12): batch downgrades
        // to single-cluster after confirming NWA == 0, then falls back to WRITE(10).
        let transport = ScriptedTransport()
        transport.intercept = { cdb, _ in cdb[0] == 0xAA ? .check(0x5, 0x24, 0x00) : nil }
        let outcome = runBurn(transport, .writer(try labWriter()))
        #expect(outcome.last?.stage == .completed && outcome.last?.usedWrite10Fallback == true)
        #expect(transport.count(0xAA) == 2 && transport.count(0x2A) == 64)
        #expect(transport.count(0x52) == 3, "track 1 is verified untouched before each fallback")
        #expect(transport.inner.bytesWritten == Int64(64 * clusterBytes))

        // Same refusal, but the fresh look says the disc is no longer blank.
        let touched = ScriptedTransport()
        touched.intercept = { cdb, _ in cdb[0] == 0xAA ? .check(0x5, 0x24, 0x00) : nil }
        var trackReads = 0
        touched.rewrite = { cdb, buffer, r in
            guard cdb[0] == 0x52, let buffer else { return r }
            trackReads += 1
            if trackReads == 2 { buffer[15] = 32 }
            return r
        }
        let refused = runBurn(touched, .writer(try labWriter()))
        #expect(refused.isFailure && refused.last?.clustersWritten == 0)
        #expect(touched.count(0x2A) == 0, "never retried with WRITE(10)")
        #expect(touched.count(0x35) == 0 && touched.closes.isEmpty)
    }

    @Test func write12FailuresThatAreNotACleanRefusalAreFatal() throws {
        // Mid-disc ILLEGAL REQUEST: part of the hologram is already written.
        let midDisc = ScriptedTransport()
        midDisc.intercept = { cdb, _ in
            cdb[0] == 0xAA && MMCCDB.be32(cdb, 2) == 4 * clusterSectors ? .check(0x5, 0x24, 0x00) : nil
        }
        let a = runBurn(midDisc, .writer(try labWriter()))
        #expect(a.error == .command("WRITE(12)", "ILLEGAL REQUEST: Invalid field in CDB"))
        #expect(a.last?.clustersWritten == 4 && midDisc.count(0x2A) == 0 && midDisc.closes.isEmpty)

        // A medium error at LBA 0 is not "command unsupported".
        let mediumError = ScriptedTransport()
        mediumError.intercept = { cdb, _ in cdb[0] == 0xAA ? .check(0x3, 0x0C, 0x00) : nil }
        let b = runBurn(mediumError, .writer(try labWriter()))
        #expect(b.error == .command("WRITE(12)", "MEDIUM ERROR: Write error"))
        #expect(mediumError.count(0xAA) == 1 && mediumError.count(0x2A) == 0)
    }

    @Test func longWriteInProgressRetriesTheSameCluster() throws {
        let transport = ScriptedTransport()
        var busy = 3
        transport.intercept = { cdb, _ in
            guard cdb[0] == 0xAA, MMCCDB.be32(cdb, 2) == 4 * clusterSectors, busy > 0 else { return nil }
            busy -= 1
            return .check(0x2, 0x04, 0x08)
        }
        let outcome = runBurn(transport, .writer(try labWriter()))
        #expect(outcome.last?.stage == .completed && outcome.last?.clustersWritten == 64)
        #expect(transport.writes.filter { MMCCDB.be32($0, 2) == 4 * clusterSectors }.count == 4)
        #expect(transport.inner.bytesWritten == Int64(64 * clusterBytes))
    }
}

@Suite("Burn safety: medium qualification and calibration")
struct BurnQualificationTests {
    /// A blank BD-R whose READ TRACK INFORMATION reply is edited.
    func disc(_ edit: @escaping (UnsafeMutableRawBufferPointer) -> Void) -> ScriptedTransport {
        let transport = ScriptedTransport()
        transport.rewrite = { cdb, buffer, r in
            if cdb[0] == 0x52, let buffer { edit(buffer) }
            return r
        }
        return transport
    }

    func expectRefused(_ transport: ScriptedTransport, _ error: BurnError) throws {
        #expect(try BurnSession(transport: transport).probe().ready == false)
        let outcome = runBurn(transport, .writer(try labWriter()))
        #expect(outcome.error == error)
        #expect(outcome.isFailure && outcome.last?.clustersWritten == 0)
        #expect(transport.writes.isEmpty && transport.count(0x54) == 0 && transport.count(0xB6) == 0,
                "refused before speed, calibration or data")
    }

    @Test func blankDiscQualifies() throws {
        let probe = try BurnSession(transport: VirtualBurnerTransport()).probe()
        #expect(probe.ready && probe.notReadyReason == nil)
        #expect(probe.nwaValid && probe.nextWritableAddress == 0 && probe.trackStartLBA == 0)
        #expect(probe.freeBlocks == 12_219_392 && probe.isSingleLayerCapacity && probe.supportsStreamingWrite)
    }

    @Test func rejectsTrackWithoutValidNWA() throws {
        let transport = disc { $0[7] = 0x00 }
        let probe = try BurnSession(transport: transport).probe()
        #expect(!probe.nwaValid && probe.notReadyReason == "disc is not writable from LBA 0")
        try expectRefused(transport, .notWritableFromStart(nwaValid: false, nextWritableAddress: 0))
    }

    @Test func rejectsNonZeroNextWritableAddress() throws {
        let transport = disc { $0[15] = 32 }
        #expect(try BurnSession(transport: transport).probe().nextWritableAddress == 32)
        try expectRefused(transport, .notWritableFromStart(nwaValid: true, nextWritableAddress: 32))
    }

    @Test func rejectsDualLayerAndEmptyCapacity() throws {
        // 50 GB BD-R DL: 24 438 784 free sectors.
        let dual = disc { buffer in
            for (i, byte) in [UInt8(0x01), 0x74, 0xE8, 0x00].enumerated() { buffer[16 + i] = byte }
        }
        let probe = try BurnSession(transport: dual).probe()
        #expect(probe.freeBlocks == 24_438_784 && !probe.isSingleLayerCapacity)
        #expect(probe.notReadyReason == "not a 25 GB single-layer BD-R")
        try expectRefused(dual, .notSingleLayer(freeBlocks: 24_438_784))

        let none = disc { buffer in for i in 16..<20 { buffer[i] = 0 } }
        try expectRefused(none, .notSingleLayer(freeBlocks: 0))
    }

    @Test func rejectsImageLargerThanFreeSpace() throws {
        let transport = disc { buffer in
            for (i, byte) in [UInt8(0), 0, 0x04, 0x00].enumerated() { buffer[16 + i] = byte }
        }
        let outcome = runBurn(transport, .writer(try labWriter()))
        #expect(outcome.error == .insufficientSpace(needed: 2048, free: 1024))
        #expect(transport.writes.isEmpty && transport.count(0x54) == 0)
    }

    @Test func opcHardwareErrorStopsBeforeTheDiscIsWritten() throws {
        let transport = ScriptedTransport()
        transport.intercept = { cdb, _ in cdb[0] == 0x54 ? .check(0x3, 0x73, 0x03) : nil }
        let outcome = runBurn(transport, .writer(try labWriter()))
        #expect(outcome.error == .command("SEND OPC INFORMATION", "MEDIUM ERROR: Power calibration area error"))
        #expect(outcome.isFailure && outcome.last?.clustersWritten == 0)
        #expect(transport.count(0x54) == 1, "calibration is not repeated")
        #expect(transport.writes.isEmpty && transport.count(0x35) == 0 && transport.closes.isEmpty)

        // A transport failure with no sense data is just as fatal.
        let dead = ScriptedTransport()
        dead.intercept = { cdb, _ in
            cdb[0] == 0x54 ? SCSIResult(ioReturn: -536_870_186, status: 0xFF, sense: nil, transferred: 0) : nil
        }
        let failed = runBurn(dead, .writer(try labWriter()))
        #expect(failed.isFailure && dead.writes.isEmpty)
        if case .command("SEND OPC INFORMATION", _) = failed.error {} else { Issue.record("\(String(describing: failed.error))") }
    }

    @Test(arguments: [UInt8(0x20), 0x24])
    func unsupportedOptionalCommandsAreSkipped(asc: UInt8) throws {
        let transport = ScriptedTransport()
        transport.intercept = { cdb, _ in cdb[0] == 0x54 || cdb[0] == 0xB6 ? .check(0x5, asc, 0x00) : nil }
        let outcome = runBurn(transport, .writer(try labWriter()))
        #expect(outcome.error == nil && outcome.last?.stage == .completed)
        #expect(transport.count(0x54) == 1 && transport.count(0xB6) == 1)
        #expect(transport.inner.bytesWritten == Int64(64 * clusterBytes) && transport.inner.finalized)
    }

    @Test func setStreamingRejectionOtherThanUnsupportedIsFatal() throws {
        let transport = ScriptedTransport()
        transport.intercept = { cdb, _ in cdb[0] == 0xB6 ? .check(0x5, 0x26, 0x00) : nil }
        let outcome = runBurn(transport, .writer(try labWriter()))
        #expect(outcome.error == .command("SET STREAMING", "ILLEGAL REQUEST: Invalid field in parameter list"))
        #expect(transport.count(0x54) == 0 && transport.writes.isEmpty)
    }
}

@Suite("Burn safety: finalization")
struct BurnFinalizationTests {
    /// A drive that accepts SYNCHRONIZE CACHE / CLOSE TRACK / FINALIZE,
    /// answers "long write in progress", and stays busy for `polls` TURs.
    func busyDrive(polls: Int) -> ScriptedTransport {
        let transport = ScriptedTransport()
        var busy = 0
        transport.intercept = { cdb, _ in
            guard cdb[0] == 0x00, busy > 0 else { return nil }
            busy -= 1
            return .check(0x2, 0x04, 0x08)
        }
        transport.rewrite = { cdb, _, r in
            guard cdb[0] == 0x35 || cdb[0] == 0x5B else { return r }
            busy = polls
            return .check(0x2, 0x04, 0x08)
        }
        return transport
    }

    @Test func closeAndFinalizeAreSentOnceWhileTheDriveIsBusy() throws {
        let transport = busyDrive(polls: 6)
        let outcome = runBurn(transport, .writer(try labWriter()))
        #expect(outcome.error == nil && outcome.last?.stage == .completed)
        #expect(transport.count(0x35) == 1, "SYNCHRONIZE CACHE is not re-sent")
        #expect(transport.closes == [0x01, 0x06], "CLOSE TRACK and FINALIZE once each")
        #expect(transport.count(0x00) >= 3 * 7, "the drive is polled instead")
        #expect(transport.inner.finalized)
        // The disc status is read back after the last close.
        let lastClose = try #require(transport.log.lastIndex { $0[0] == 0x5B })
        #expect(transport.log[lastClose...].contains { $0[0] == 0x51 })
        let stages = outcome.events.map(\.stage).reduce(into: [BurnStage]()) { if $0.last != $1 { $0.append($1) } }
        #expect(stages == [.probing, .settingSpeed, .calibrating, .writing, .synchronizing, .closingTrack, .finalizing, .completed])
    }

    @Test func discThatDidNotFinalizeFailsAndKeepsProgress() throws {
        let transport = busyDrive(polls: 2)
        let busyRewrite = transport.rewrite
        transport.rewrite = { cdb, buffer, r in
            // The drive claims success but the disc is still appendable.
            if cdb[0] == 0x51, transport.inner.finalized, let buffer { buffer[2] = 0x01 }
            return busyRewrite?(cdb, buffer, r) ?? r
        }
        let outcome = runBurn(transport, .writer(try labWriter()))
        #expect(outcome.error == .command("FINALIZE", "disc did not finalize (status 1)"))
        #expect(outcome.isFailure)
        #expect(outcome.last?.clustersWritten == 64 && outcome.last?.totalClusters == 64)
        #expect(outcome.last?.radiusMm == BD.geometry.radiusAfterClusters(64))
        #expect(transport.closes == [0x01, 0x06], "FINALIZE is not repeated")
    }

    @Test func unitAttentionGetsOneResendAndAlreadyClosedTrackIsSkipped() throws {
        let transport = ScriptedTransport()
        var attention = true
        transport.intercept = { cdb, _ in
            guard cdb[0] == 0x5B else { return nil }
            if cdb[2] == 0x01 { return .check(0x5, 0x2C, 0x00) }        // track already closed
            if attention {
                attention = false
                return .check(0x6, 0x28, 0x00)                           // reported instead of executing
            }
            return nil
        }
        let outcome = runBurn(transport, .writer(try labWriter()))
        #expect(outcome.error == nil && outcome.last?.stage == .completed)
        #expect(transport.closes == [0x01, 0x06, 0x06])
        #expect(transport.inner.finalized)
    }

    @Test func failedFinalizeIsReportedNotRetried() throws {
        let transport = ScriptedTransport()
        transport.intercept = { cdb, _ in cdb[0] == 0x5B && cdb[2] == 0x06 ? .check(0x3, 0x72, 0x03) : nil }
        let outcome = runBurn(transport, .writer(try labWriter()))
        #expect(outcome.error == .command("FINALIZE", "MEDIUM ERROR: Session fixation error — incomplete track in session"))
        #expect(transport.closes == [0x01, 0x06] && outcome.last?.clustersWritten == 64)
    }

    @Test func readyPollGivesUpAtItsDeadline() throws {
        let transport = ScriptedTransport()
        transport.intercept = { cdb, _ in cdb[0] == 0x00 ? .check(0x2, 0x04, 0x08) : nil }
        var session = BurnSession(transport: transport)
        session.pollInterval = 0.005
        let started = Date()
        #expect(throws: BurnError.self) {
            try session.runOnceAndPollReady("SYNCHRONIZE CACHE", MMCCDB.synchronizeCache(), timeout: 1000,
                                            pollDeadlineSeconds: 0.05)
        }
        #expect(transport.count(0x35) == 1 && transport.count(0x00) >= 2)
        #expect(Date().timeIntervalSince(started) < 5)

        // A hard failure while polling ends the wait at once.
        let broken = ScriptedTransport()
        broken.intercept = { cdb, _ in cdb[0] == 0x00 ? .check(0x4, 0x44, 0x00) : nil }
        #expect(throws: BurnError.self) {
            try BurnSession(transport: broken).runOnceAndPollReady("FINALIZE", MMCCDB.closeTrackSession(.finalize, track: 0),
                                                                    timeout: 1000)
        }
        #expect(broken.count(0x5B) == 1 && broken.count(0x00) == 1)
    }

    @Test func cancellationFlushesOnceAndKeepsProgress() async throws {
        let writer = try labWriter()
        let (outcome, log) = await Task.detached { () -> (BurnOutcome, [[UInt8]]) in
            let transport = ScriptedTransport()
            transport.rewrite = { cdb, _, r in
                // Cancel lands while the second 4-cluster batch is being written.
                if cdb[0] == 0xAA, MMCCDB.be32(cdb, 2) == 4 * clusterSectors { withUnsafeCurrentTask { $0?.cancel() } }
                return r
            }
            return (runBurn(transport, .writer(writer)), transport.log)
        }.value
        #expect(outcome.error == .cancelled && outcome.last?.stage == .cancelled)
        #expect(outcome.last?.clustersWritten == 8 && outcome.last?.totalClusters == 64)
        #expect(outcome.last?.radiusMm == BD.geometry.radiusAfterClusters(8))
        #expect(log.filter { $0[0] == 0xAA }.count == 2)
        #expect(log.filter { $0[0] == 0x35 }.count == 1, "the drive cache is flushed once")
        #expect(!log.contains { $0[0] == 0x5B }, "a cancelled disc is not closed")
    }
}

/// Waits, bounded, until a probe is registered with the burner.
private func probeQueued(on burner: OpticalBurner, within limit: Duration = .seconds(10)) async throws -> Bool {
    let deadline = ContinuousClock.now + limit
    while await burner.pendingProbeCount == 0 {
        if ContinuousClock.now >= deadline { return false }
        try await Task.sleep(for: .milliseconds(2))
    }
    return true
}

@Suite("Burn safety: one owner per drive")
struct BurnerOwnershipTests {
    static let ejectLog: [[UInt8]] = [[0x1E, 0, 0, 0, 0, 0], [0x1B, 0, 0, 0, 0x02, 0]]

    @Test func ejectWaitsForTheRunningBurn() async throws {
        let burner = OpticalBurner()
        let stream = await burner.burn(.writer(try labWriter(span: .band)), drive: .virtualDryRun, simulatedMBs: 0.5)
        async let ejected: Void = burner.eject(.virtualDryRun)
        var cancelSent = false
        var final: BurnProgress?
        for await p in stream {
            if p.stage == .writing, p.clustersWritten > 2, !cancelSent {
                cancelSent = true
                await burner.cancel()
            }
            final = p
        }
        try await ejected
        #expect(final?.stage == .cancelled)
        #expect((final?.clustersWritten ?? 0) > 2, "the cancelled burn reports how far it got")
        // The eject ran after the burn released the drive, so its log is the latest.
        #expect(await burner.lastDryRunLog == Self.ejectLog)
    }

    @Test func secondBurnQueuesInsteadOfInterruptingTheFirst() async throws {
        let burner = OpticalBurner()
        // The long burn goes first; run side by side it would finish last.
        let first = await burner.burn(.writer(try labWriter(span: .band)), drive: .virtualDryRun)
        let second = await burner.burn(.writer(try labWriter()), drive: .virtualDryRun)
        var a: BurnProgress?, b: BurnProgress?
        for await p in first { a = p }
        for await p in second { b = p }
        #expect(a?.stage == .completed && (a?.clustersWritten ?? 0) > 64)
        #expect(b?.stage == .completed && b?.clustersWritten == 64)
        // The drive's log is the one of whoever held it last: the short burn (16 × 4-cluster batches).
        #expect(await burner.lastDryRunLog.filter { $0[0] == 0xAA }.count == 16)
        #expect(await burner.lastDryRunBytes == Int64(64 * clusterBytes))
    }

    @Test func burnCancelsAQueuedProbeAndStillTakesItsTurn() async throws {
        let burner = OpticalBurner()
        let first = await burner.burn(.writer(try labWriter(span: .band)), drive: .virtualDryRun, simulatedMBs: 0.5)
        // The probe queues behind the burn that holds the drive.
        let probe = Task { try await burner.probe(.virtualDryRun) }
        try #require(try await probeQueued(on: burner), "the probe waits behind the burn")
        // Asking for the drive cancels the probe; the new burn waits its turn.
        let second = await burner.burn(.writer(try labWriter()), drive: .virtualDryRun)
        await burner.cancel()
        var a: BurnStage?, b: BurnStage?
        for await p in first { a = p.stage }
        for await p in second { b = p.stage }
        #expect(a == .cancelled && b == .cancelled)
        await #expect(throws: CancellationError.self) { try await probe.value }
        #expect(await burner.pendingProbeCount == 0)
        // The drive is free again afterwards.
        #expect(try await burner.probe(.virtualDryRun).ready)
        try await burner.eject(.virtualDryRun)
        #expect(await burner.lastDryRunLog == Self.ejectLog)
    }

    @Test func callerCancellationStopsAProbe() async throws {
        let burner = OpticalBurner()
        let stream = await burner.burn(.writer(try labWriter(span: .band)), drive: .virtualDryRun, simulatedMBs: 0.5)
        let probe = Task { try await burner.probe(.virtualDryRun) }
        try #require(try await probeQueued(on: burner), "the probe waits behind the burn")
        probe.cancel()
        await burner.cancel()
        for await _ in stream {}
        await #expect(throws: CancellationError.self) { try await probe.value }
    }

    @Test func untargetedTrayEjectOnlyWhenNoOtherDriveCanBeHit() {
        func drive(_ id: UInt64, _ product: String) -> OpticalDrive {
            OpticalDrive(id: id, vendor: "HL-DT-ST", product: product, revision: "1.03", bsdName: nil,
                         interconnect: "USB", kind: .bd, isVirtual: false)
        }
        let target = drive(41, "BD-RE BU40N"), other = drive(42, "DVDRAM GP65")
        #expect(OpticalBurner.allowsUntargetedEject(of: target, attached: [target]))
        #expect(OpticalBurner.allowsUntargetedEject(of: target, attached: [target, .virtualDryRun]))
        #expect(OpticalBurner.allowsUntargetedEject(of: target, attached: []))
        // Re-plugged: new registry entry, same drive model.
        #expect(OpticalBurner.allowsUntargetedEject(of: target, attached: [drive(77, "BD-RE BU40N")]))
        #expect(!OpticalBurner.allowsUntargetedEject(of: target, attached: [target, other]))
        #expect(!OpticalBurner.allowsUntargetedEject(of: target, attached: [other]), "only a different drive is attached")
        #expect(!OpticalBurner.allowsUntargetedEject(of: .virtualDryRun, attached: [target]))
    }
}

@Suite("Burn safety: simulator and parsers")
struct BurnSimulatorTests {
    @Test func virtualTransportCapsLoggedWritesOnly() {
        let transport = VirtualBurnerTransport()
        var cluster = [UInt8](repeating: 0, count: clusterBytes)
        let total = VirtualBurnerTransport.loggedWriteLimit + 76
        cluster.withUnsafeMutableBytes { buffer in
            for i in 0..<total {
                #expect(transport.execute(MMCCDB.write12(lba: UInt32(i) * clusterSectors, blocks: clusterSectors),
                                          direction: .write, buffer: buffer, timeoutMs: 1).ok)
                if i % 100 == 0 {
                    #expect(transport.execute(MMCCDB.testUnitReady(), direction: .none, buffer: nil, timeoutMs: 1).ok)
                }
            }
        }
        #expect(transport.execute(MMCCDB.synchronizeCache(), direction: .none, buffer: nil, timeoutMs: 1).ok)
        #expect(transport.writeCommandCount == total && total == 1100)
        #expect(transport.log.filter { $0[0] == 0xAA }.count == 1024)
        #expect(transport.log.filter { $0[0] == 0x00 }.count == 11, "every non-write CDB is kept")
        #expect(transport.log.last == MMCCDB.synchronizeCache())
        #expect(transport.bytesWritten == Int64(total * clusterBytes))
    }

    @Test func virtualFeatureAndTrackReplies() {
        func reply(_ transport: VirtualBurnerTransport, _ cdb: [UInt8], _ length: Int) -> (bytes: [UInt8], transferred: UInt64) {
            var bytes = [UInt8](repeating: 0xEE, count: length)
            let r = bytes.withUnsafeMutableBytes { transport.execute(cdb, direction: .read, buffer: $0, timeoutMs: 1) }
            return (bytes, r.transferred)
        }
        let feature = MMCCDB.getConfiguration(requestType: 0x02, startingFeature: 0x0107, allocation: 16)
        let streaming = reply(VirtualBurnerTransport(), feature, 16)
        #expect(streaming.transferred == 16)
        #expect(streaming.bytes == [0, 0, 0, 12, 0, 0, 0x00, 0x41, 0x01, 0x07, 0x01, 4, 0x01, 0, 0, 0])
        #expect(MMCCDB.hasRealTimeStreamingFeature(streaming.bytes))
        let plain = reply(VirtualBurnerTransport(supportsWrite12Streaming: false), feature, 16)
        #expect(plain.bytes[8...9] == [0x01, 0x07] && plain.bytes[10] == 0 && plain.bytes[12] == 0)
        #expect(!MMCCDB.hasRealTimeStreamingFeature(plain.bytes))
        // The profile query is unchanged.
        let profile = reply(VirtualBurnerTransport(), MMCCDB.getConfiguration(), 8)
        #expect(profile.transferred == 8 && MMCCDB.currentProfile(profile.bytes) == 0x0041)

        let track = MMCCDB.parseTrackInformation(reply(VirtualBurnerTransport(), MMCCDB.readTrackInformation(), 48).bytes)
        #expect(track.nwaValid && track.nextWritableAddress == 0 && track.nextWritableLBA == 0)
        #expect(track.freeBlocks == UInt32(BD.sectorsPerLayer) && track.trackSize == 12_219_392 && track.isBlank)
    }

    @Test func parsersForQualification() {
        var feature = [UInt8](repeating: 0, count: 16)
        feature[3] = 12; feature[7] = 0x41; feature[8] = 0x01; feature[9] = 0x07; feature[10] = 0x01; feature[11] = 4
        feature[12] = 0x01
        #expect(MMCCDB.hasRealTimeStreamingFeature(feature))
        var notCurrent = feature
        notCurrent[10] = 0x04                       // persistent, version 1, not current
        #expect(!MMCCDB.hasRealTimeStreamingFeature(notCurrent))
        var readOnly = feature
        readOnly[12] = 0x02                         // write speed performance descriptor only, SW = 0
        #expect(!MMCCDB.hasRealTimeStreamingFeature(readOnly))
        var otherFeature = feature
        otherFeature[9] = 0x05
        #expect(!MMCCDB.hasRealTimeStreamingFeature(otherFeature))
        #expect(!MMCCDB.hasRealTimeStreamingFeature(Array(feature.prefix(15))))
        #expect(!MMCCDB.hasRealTimeStreamingFeature(Array(feature.prefix(8))))

        var track = [UInt8](repeating: 0, count: 36)
        track[2] = 1; track[6] = 0x40; track[7] = 0x01
        track[12] = 0x00; track[13] = 0x01; track[14] = 0x02; track[15] = 0x03
        track[16] = 0x00; track[17] = 0xBA; track[18] = 0x74; track[19] = 0x00
        let parsed = MMCCDB.parseTrackInformation(track)
        #expect(parsed.nwaValid && parsed.nextWritableAddress == 0x0001_0203 && parsed.nextWritableLBA == 0x0001_0203)
        #expect(parsed.freeBlocks == 12_219_392 && parsed.isBlank && parsed.trackNumber == 1 && parsed.trackStartLBA == 0)
        track[7] = 0x00
        #expect(!MMCCDB.parseTrackInformation(track).nwaValid && MMCCDB.parseTrackInformation(track).nextWritableLBA == nil)
        track[7] = 0x01
        // The flag does not count without the address bytes it vouches for.
        #expect(!MMCCDB.parseTrackInformation(Array(track.prefix(12))).nwaValid)

        #expect(SenseCode(key: 0x5, asc: 0x20, ascq: 0).isUnsupportedCommand)
        #expect(SenseCode(key: 0x5, asc: 0x24, ascq: 0).isUnsupportedCommand)
        #expect(!SenseCode(key: 0x5, asc: 0x26, ascq: 0).isUnsupportedCommand)
        #expect(!SenseCode(key: 0x3, asc: 0x73, ascq: 0x03).isUnsupportedCommand)
        #expect(!SenseCode(key: 0x2, asc: 0x20, ascq: 0).isUnsupportedCommand)
    }

    @Test func burnErrorsExplainThemselves() {
        let errors: [BurnError] = [
            .notWritableFromStart(nwaValid: false, nextWritableAddress: 0),
            .notWritableFromStart(nwaValid: true, nextWritableAddress: 32),
            .notSingleLayer(freeBlocks: 24_438_784), .notSingleLayer(freeBlocks: 0), .emptySource,
            .sourceTooLarge(clusters: 381_857, limit: 381_856), .sourceUnreadable("x.iso is not readable"),
        ]
        for error in errors { #expect((error.errorDescription ?? "").count > 20) }
        #expect(Set(errors.compactMap(\.errorDescription)).count == errors.count)
        #expect(BurnError.notWritableFromStart(nwaValid: true, nextWritableAddress: 32).errorDescription?.contains("LBA 32") == true)
    }
}
