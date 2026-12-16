import Foundation
import Testing
@testable import HoloDiscCore

struct PrintQueueTests {
    private let drive = OpticalDrive(id: 42, vendor: "Drive", product: "Writer", revision: "1",
                                     bsdName: nil, interconnect: "USB", kind: .bd, isVirtual: false)
    private let blank = DiscProbe(revision: "1", vendor: "Drive", product: "Writer", profile: 0x41,
                                  profileName: "BD-R", isBDRSRM: true, isBlank: true, zeroSpareAreas: true,
                                  trackStartLBA: 0, nwaValid: true, nextWritableAddress: 0, freeBlocks: 12_219_392,
                                  supportsStreamingWrite: true, mediaID: "CMCMAG BA5", bdPolarity: .htl)

    private func job(_ project: DiscProject? = nil, target: OpticalDrive? = nil) throws -> PrintQueueItem {
        var matching = project ?? .starter()
        if project == nil { matching.mediaPreset = .cmcmagBA5 }
        return try PrintQueueItem(project: matching, document: 7, drive: target ?? drive, speed: .x2,
                           eject: false, calibrationData: nil)
    }

    @Test func automaticRequiresMatchingStockAndPolarityButManualRemainsAvailable() throws {
        let first = try job()
        var unknown = blank, noID = blank, unlisted = blank, mismatch = blank
        unknown.bdPolarity = nil
        noID.mediaID = nil
        unlisted.mediaID = "VERBAT IMe"
        mismatch.mediaID = "VERBAT IMf"
        for probe in [unknown, noID, unlisted, mismatch] {
            var queue = PrintQueue()
            queue.append(first)
            queue.setAutomatic(true)
            queue.observe(drive, probe: blank)
            let countdown = try #require(queue.countdownID)
            for _ in 0..<10 { _ = queue.tick(countdown, elapsed: .seconds(1)) }
            #expect(queue.reserve(first.id, drive: drive, probe: probe, auto: true) == nil)
            queue.observe(drive, probe: probe)
            #expect(queue.seconds == nil && first.automaticPauseReason(probe) != nil)
            #expect(queue.reserve(first.id, drive: drive, probe: probe, auto: false)?.id == first.id)
        }

        let key = try #require(DriveCalibrationKey(probe: blank, isVirtual: false, speed: .x2))
        let wrong = try #require(DriveCalibration(key: key, stock: .verbatimHTL, bars: 2))
        let item = try PrintQueueItem(project: first.original, document: 1, drive: drive, speed: .x2,
                                      eject: true, calibrationData: wrong.updating(Data(), confirmedVisible: true))
        #expect(item.accepts(blank) && item.automaticPauseReason(blank) != nil)
        var queue = PrintQueue()
        queue.append(item)
        queue.setAutomatic(true)
        queue.observe(drive, probe: blank)
        #expect(queue.seconds == nil)
    }

    @Test func autoRechecksTheCapturedProfileAndIgnoresUnrelatedChanges() throws {
        let project = try job().original
        let key = try #require(DriveCalibrationKey(probe: blank, isVirtual: false, speed: .x2))
        let captured = try #require(DriveCalibration(key: key, stock: .cmcmagBA5, bars: 1))
        let saved = captured.updating(Data(), confirmedVisible: true)
        let item = try PrintQueueItem(project: project, document: 1, drive: drive, speed: .x2,
                                      eject: true, calibrationData: saved)
        let revised = try #require(DriveCalibration(key: key, stock: .cmcmagBA5, bars: 2))
        let changed = revised.updating(saved, confirmedVisible: true)
        var another = blank
        another.revision = "2"
        let otherKey = try #require(DriveCalibrationKey(probe: another, isVirtual: false, speed: .x2))
        let other = try #require(DriveCalibration(key: otherKey, stock: .cmcmagBA5, bars: 3))
        let unrelated = other.updating(saved, confirmedVisible: true)
        #expect(item.automaticPauseReason(blank, currentCalibration: unrelated) == nil)
        #expect(item.automaticPauseReason(blank, currentCalibration: Data()) != nil)
        #expect(item.automaticPauseReason(blank, currentCalibration: changed) != nil)
        var queue = PrintQueue()
        queue.append(item)
        queue.setAutomatic(true)
        queue.observe(drive, probe: blank, currentCalibration: unrelated)
        let id = try #require(queue.countdownID)
        for _ in 0..<10 { _ = queue.tick(id, elapsed: .seconds(1)) }
        #expect(queue.reserve(item.id, drive: drive, probe: blank, auto: true, currentCalibration: changed) == nil)
        queue.observe(drive, probe: blank, currentCalibration: changed)
        #expect(queue.seconds == nil)
        let reservation = queue.reserve(item.id, drive: drive, probe: blank, auto: false)
        let manual = try #require(reservation)
        #expect(manual.project(for: blank).spiralShearTrimDeg == captured.trim)
    }

    @Test func streamingChecksWriterArtworkAndOnlyTheSpaceNeededForQueuedFiles() throws {
        var dvdOnly = drive
        dvdOnly.kind = .dvd
        let project = DiscProject.starter()
        #expect(BurnPreflight.issue(project, drive: drive, probe: blank) == nil)
        #expect(BurnPreflight.issue(project, drive: dvdOnly, probe: blank) != nil)
        #expect(throws: BurnError.self) { _ = try job(project, target: dvdOnly) }
        #expect(throws: BurnError.self) { _ = try job(DiscProject()) }
        var tooSmall = blank
        tooSmall.freeBlocks = 1
        #expect(BurnPreflight.issue(project, drive: drive, probe: tooSmall) != nil)
        try BurnPreflight.checkStorage(sizes: [], available: 0)
        try BurnPreflight.checkStorage(sizes: [10, 4], available: 14)
        #expect(throws: BurnError.self) { try BurnPreflight.checkStorage(sizes: [10, 4], available: 13) }
        let source = BurnSource.writer(try HybridISOWriter(project: project, field: .blank()))
        #expect(throws: BurnError.self) { try source.checkPhysicalArtwork() }
        try BurnSource.writer(labWriter()).checkPhysicalArtwork()
    }

    @Test func burnHistoryIsPrivateBoundedAndFeedbackStaysWithTheOriginalDisc() throws {
        var history = BurnHistory()
        let writer = try labWriter()
        let source = BurnSource.writer(writer)
        var progress = BurnProgress(stage: .completed, clustersWritten: 64, totalClusters: 64,
                                    throughputMBs: 8.3, radiusMm: 25)
        progress.writingProbe = blank
        #expect(history.record(progress, source: source, drive: .virtualDryRun, speed: .x2, version: "test") == nil)
        for _ in 0...BurnHistory.limit {
            history.record(progress, source: source, drive: drive, speed: .x2, version: "test")
        }
        let first = try #require(history.entries.first?.id)
        history.rate(first, .curved)
        progress.stage = .failed("secret /Users/private/family.iso")
        progress.failedDuring = .finalizing
        history.record(progress, source: .isoFile(URL(fileURLWithPath: "/Users/private/family.iso")),
                       drive: drive, speed: .x4, version: "test")
        let restored = BurnHistory(data: history.data)
        #expect(restored.entries.count == BurnHistory.limit)
        #expect(restored.entries[0].feedback == nil)
        #expect(!restored.entries[0].report.contains("private") && !restored.entries[0].report.contains("secret"))
        #expect(restored.entries[1].id == first && restored.entries[1].feedback == .curved)
        #expect(restored.entries[1].report.contains("CMCMAG BA5") && restored.entries[1].report.contains("Curved"))
        #expect(restored.entries[1].report.contains("Stock:") && restored.entries[1].report.contains("Trim:"))
        let failed = BurnReportDraft(entry: restored.entries[0])
        let earlier = BurnReportDraft(entry: restored.entries[1], fallback: restored.entries[0].details)
        #expect(failed.url(includingDetails: false).query == "result=failed")
        #expect(failed.details.contains("Failed during: Finalize disc") && !failed.details.contains("family.iso"))
        #expect(earlier.url(includingDetails: false).query == "result=distorted")
        #expect(earlier.details.contains("Connection: USB") && earlier.details.contains("CMCMAG BA5"))
        #expect(earlier.details.contains("Trim:") && !earlier.details.contains("Failed during:"))
        #expect(BurnHistory.Feedback.curved.guidance(for: .bdr25).contains("Drive Calibration"))
        #expect(BurnHistory(data: Data([1, 2])).entries.isEmpty)
    }

    @Test func lthBlocksManualAndAutomaticQueueStarts() throws {
        var queue = PrintQueue()
        let first = try job()
        queue.append(first)
        queue.setAutomatic(true)
        queue.observe(drive, probe: blank)
        #expect(queue.seconds == 10)
        var lth = blank
        lth.bdPolarity = .lth
        queue.observe(drive, probe: lth)
        #expect(queue.seconds == nil)
        #expect(queue.reserve(first.id, drive: drive, probe: lth, auto: false) == nil)
        #expect(queue.reserve(first.id, drive: drive, probe: lth, auto: true) == nil)
        #expect(queue.items.first?.id == first.id)
    }

    @Test func boundedFIFOAndManualDryRun() throws {
        var queue = PrintQueue()
        let first = try job(target: .virtualDryRun)
        queue.append(first)
        for _ in 0..<PrintQueue.limit { queue.append(try job()) }
        #expect(queue.items.count == PrintQueue.limit)
        #expect(Set(queue.items.map(\.id)).count == PrintQueue.limit)
        #expect(!queue.automatic)
        queue.setAutomatic(true)
        queue.observe(.virtualDryRun, probe: blank)
        #expect(!queue.automatic && queue.seconds == nil)
        let second = queue.items[1].id
        #expect(queue.reserve(second, drive: drive, probe: blank, auto: false) == nil)
        #expect(queue.reserve(first.id, drive: drive, probe: blank, auto: false) == nil)
        #expect(queue.reserve(first.id, drive: .virtualDryRun, probe: blank, auto: false)?.id == first.id)
        #expect(queue.items.first?.id == second)
        #expect(!queue.canAppend)
        queue.finish(completed: true)
        #expect(queue.canAppend)
    }

    @Test func requireTenVisibleSecondsAndSameFreshBlank() throws {
        var queue = PrintQueue()
        let first = try job(), next = try job()
        queue.append(first)
        queue.append(next)
        queue.setAutomatic(true)
        var inserted = drive
        inserted.bsdName = "disk6"
        queue.observe(inserted, probe: blank)
        #expect(queue.seconds == 10)
        let beforeSleep = try #require(queue.countdownID)
        let slept = queue.tick(beforeSleep, elapsed: .seconds(11))
        #expect(!slept)
        #expect(queue.seconds == nil)
        queue.observe(inserted, probe: blank)
        let resumed = try #require(queue.countdownID)
        for n in 1...9 {
            let early = queue.tick(resumed, elapsed: .seconds(1))
            #expect(!early)
            queue.observe(inserted, probe: blank)
            #expect(queue.seconds == 10 - n)
        }
        #expect(queue.reserve(first.id, drive: inserted, probe: blank, auto: true) == nil)
        #expect(queue.reserve(first.id, drive: inserted, probe: blank, auto: false) == nil)
        let elapsed = queue.tick(resumed, elapsed: .seconds(1))
        #expect(elapsed)
        var changed = blank
        changed.mediaID = "CMC MAG/BA5/0"
        #expect(queue.reserve(first.id, drive: inserted, probe: changed, auto: true) == nil)
        queue.observe(inserted, probe: changed)
        #expect(queue.seconds == 10)
        let countdown = try #require(queue.countdownID)
        for _ in 0..<10 { _ = queue.tick(countdown, elapsed: .seconds(1)) }
        #expect(queue.reserve(first.id, drive: inserted, probe: changed, auto: true)?.id == first.id)
        #expect(queue.reserve(first.id, drive: inserted, probe: changed, auto: true) == nil)
        queue.observe(inserted, probe: changed)
        #expect(queue.seconds == nil)
        queue.finish(completed: true)
        queue.ejected(inserted)
        queue.observe(inserted, probe: changed)
        #expect(queue.seconds == 10)
        queue.remove(next.id)
        #expect(!queue.automatic && queue.seconds == nil && queue.items.isEmpty)
    }

    @Test func discChangedBeforeFirstTickGetsTenFullSeconds() throws {
        var queue = PrintQueue()
        let first = try job()
        queue.append(first)
        queue.setAutomatic(true)
        queue.observe(drive, probe: blank)
        let old = try #require(queue.countdownID)
        // At +0.9s the displayed value is still 10. The pending tick
        // belongs to the old selection and must not spend the new disc's time.
        var replacement = blank
        replacement.mediaID = "CMC MAG/BA5/0"
        queue.observe(drive, probe: replacement)
        let fresh = try #require(queue.countdownID)
        #expect(fresh != old)
        let stale = queue.tick(old, elapsed: .seconds(1))
        #expect(!stale && queue.seconds == 10)
        for _ in 0..<9 { _ = queue.tick(fresh, elapsed: .seconds(1)) }
        #expect(queue.reserve(first.id, drive: drive, probe: replacement, auto: true) == nil)
        let elapsed = queue.tick(fresh, elapsed: .seconds(1))
        #expect(elapsed)
        #expect(queue.reserve(first.id, drive: drive, probe: replacement, auto: true)?.id == first.id)
    }

    @Test func cancellationBlocksSameDiscAndNeverDropsHead() throws {
        var queue = PrintQueue()
        let first = try job()
        queue.append(first)
        queue.setAutomatic(true)
        queue.observe(drive, probe: blank)
        queue.cancel()
        #expect(!queue.automatic && queue.seconds == nil && queue.items.first?.id == first.id)
        queue.setAutomatic(true)
        queue.observe(drive, probe: blank)
        #expect(queue.seconds == nil)
        var missingID = blank
        missingID.mediaID = nil
        queue.observe(drive, probe: missingID)
        #expect(queue.seconds == nil)
        queue.ejected(drive)
        queue.observe(drive, probe: blank)
        #expect(queue.seconds == 10)
        queue.used(drive, probe: blank)
        queue.observe(drive, probe: blank)
        #expect(queue.seconds == nil)
    }

    @Test func writtenDiscThenIdenticalBlankRestartsAutoWithoutEmptyTrayPoll() throws {
        var queue = PrintQueue()
        let first = try job(), next = try job()
        queue.append(first)
        queue.append(next)
        queue.setAutomatic(true)
        #expect(queue.reserve(first.id, drive: drive, probe: blank, auto: false)?.id == first.id)
        queue.finish(completed: true)
        var written = blank
        written.isBlank = false
        written.nwaValid = false
        written.freeBlocks = 0
        var unrelated = written
        unrelated.product = "Other"
        queue.observe(drive, probe: unrelated)
        queue.observe(drive, probe: blank)
        #expect(queue.seconds == nil)
        // The post-burn read can arrive while the queue is hidden.
        queue.observe(drive, probe: written, allowCountdown: false)
        queue.observe(drive, probe: blank)
        #expect(queue.seconds == 10)
        #expect(queue.reserve(next.id, drive: drive, probe: blank, auto: true) == nil)
    }

    @Test func missedTraySwapRequiresManualPrintAndFreshBlank() throws {
        var queue = PrintQueue()
        let next = try job()
        queue.append(next)
        queue.used(drive, probe: blank)
        queue.setAutomatic(true)
        queue.observe(drive, probe: blank)
        #expect(queue.seconds == nil)
        var invalid = blank
        invalid.nwaValid = false
        #expect(queue.reserve(next.id, drive: drive, probe: invalid, auto: false) == nil)
        #expect(queue.reserve(next.id, drive: drive, probe: blank, auto: false)?.id == next.id)
    }

    @Test func invalidMediaAndWrongDriveDisarmCountdown() throws {
        var queue = PrintQueue()
        queue.append(try job())
        queue.setAutomatic(true)
        var wrong = drive
        wrong.id += 1
        queue.observe(wrong, probe: blank)
        #expect(queue.seconds == nil)
        var written = blank, unsupported = blank, wrongFormat = blank, slow = blank
        written.isBlank = false
        unsupported.nwaValid = false
        wrongFormat.isBDRSRM = false
        wrongFormat.profile = 0x11
        wrongFormat.freeBlocks = 2_000_000
        slow.writeSpeedsKBs = [17_980]
        var swapped = blank, tooSmall = blank
        swapped.product = "Unapproved"
        tooSmall.freeBlocks = 1
        for probe in [written, unsupported, wrongFormat, slow, swapped, tooSmall] {
            queue.observe(drive, probe: blank)
            #expect(queue.seconds == 10)
            queue.observe(drive, probe: probe)
            #expect(queue.seconds == nil)
        }
    }

    @Test func nonblankCDRWNeverStarts() throws {
        var project = DiscProject.starter()
        project.mediaPreset = .cdR700
        var probe = blank
        probe.profile = 0x0A
        probe.isBDRSRM = false
        probe.freeBlocks = 359_000
        probe.isBlank = false
        let item = try job(project)
        var queue = PrintQueue()
        queue.append(item)
        queue.setAutomatic(true)
        queue.observe(drive, probe: probe)
        #expect(queue.seconds == nil)
        #expect(queue.reserve(item.id, drive: drive, probe: probe, auto: false) == nil)
        probe.isBlank = true
        queue.observe(drive, probe: probe)
        #expect(queue.seconds == 10)
    }

    @Test func calibrationUsesCapturedSettingsAndFreshMedia() throws {
        let project = DiscProject.starter()
        let key = try #require(DriveCalibrationKey(probe: blank, isVirtual: false, speed: .x2))
        let profile = try #require(DriveCalibration(key: key, stock: .cmcmagBA5, bars: 5))
        let item = try PrintQueueItem(project: project, document: 1, drive: drive, speed: .x2,
                                      eject: true, calibrationData: profile.updating(Data(), confirmedVisible: true))
        #expect(item.project(for: blank).spiralShearTrimDeg == profile.trim)
        #expect(try job(project).project(for: blank).spiralShearTrimDeg == project.spiralShearTrimDeg)
        var changed = blank
        changed.mediaID = "OTHER"
        #expect(item.project(for: changed).spiralShearTrimDeg == project.spiralShearTrimDeg)
    }

    @Test func queuedMediaIsIndependentAndReleased() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: source) }
        let bytes = Data([1, 2, 3])
        try bytes.write(to: source)
        var editor = DiscProject.starter()
        editor.title = "Original"
        editor.mediaFiles = [MediaFile(url: source, discPath: "Files/sample", sizeBytes: 3)]
        let pending = try job(editor)
        #expect(!pending.accepts(blank))
        let stagedURL: URL
        do {
            let item = try pending.preparingFiles()
            editor.title = "Changed"
            editor.mediaFiles = []
            try Data([4, 5, 6]).write(to: source, options: .atomic)
            let snapshot = item.project(for: blank)
            #expect(snapshot.title == "Original" && item.document == 7 && !item.eject)
            stagedURL = try #require(snapshot.mediaFiles.first?.url)
            #expect(stagedURL != source)
            #expect(try Data(contentsOf: stagedURL) == bytes)
            withExtendedLifetime(item) {}
        }
        #expect(!FileManager.default.fileExists(atPath: stagedURL.path))
        #expect(throws: HybridISOError.self) { try pending.preparingFiles() }
    }

    @Test func cancelDuringMasteringRestoresFirstCopyAndStopsAuto() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: source) }
        let bytes = Data([1, 2, 3])
        try bytes.write(to: source)
        var editor = DiscProject.starter()
        editor.mediaPreset = .cmcmagBA5
        editor.mediaFiles = [MediaFile(url: source, discPath: "A", sizeBytes: 3)]
        var queue = PrintQueue()
        queue.append(try job(editor).preparingFiles())
        queue.append(try job())
        let ids = queue.items.map(\.id)
        queue.setAutomatic(true)
        queue.observe(drive, probe: blank)
        let countdown = try #require(queue.countdownID)
        for _ in 0..<10 { _ = queue.tick(countdown, elapsed: .seconds(1)) }
        #expect(queue.reserve(ids[0], drive: drive, probe: blank, auto: true)?.id == ids[0])
        #expect(queue.items.map(\.id) == [ids[1]])
        #expect(queue.reserve(ids[1], drive: drive, probe: blank, auto: false) == nil)
        try FileManager.default.removeItem(at: source)
        // No progress has been emitted. This covers cancellation during
        // composition and an error constructing the ISO writer.
        queue.finish(completed: false)
        #expect(queue.items.map(\.id) == ids)
        #expect(queue.active == nil && !queue.automatic)
        let staged = try #require(queue.items.first?.project(for: blank).mediaFiles.first?.url)
        #expect(try Data(contentsOf: staged) == bytes)
        queue.setAutomatic(true)
        queue.observe(drive, probe: blank)
        #expect(queue.seconds == nil)
        #expect(queue.reserve(ids[0], drive: drive, probe: blank, auto: false)?.id == ids[0])
        queue.finish(completed: true)
        #expect(queue.items.map(\.id) == [ids[1]])
    }

    @Test func replacingLaterAttachmentDuringFirstCopyRejectsWholeJob() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("A"), b = root.appendingPathComponent("B")
        for file in [a, b] { try Data([1, 2, 3]).write(to: file) }
        var editor = DiscProject.starter()
        editor.mediaFiles = [a, b].map { MediaFile(url: $0, discPath: $0.lastPathComponent, sizeBytes: 3) }
        let pending = try job(editor)
        var copied = [String]()
        #expect(throws: HybridISOError.invalidMediaFile("B")) {
            try pending.preparingFiles { source, target in
                copied.append(source.lastPathComponent)
                try FileManager.default.copyItem(at: source, to: target)
                if source.lastPathComponent == "A" {
                    try Data([4, 5, 6]).write(to: b, options: .atomic)
                }
            }
        }
        #expect(copied == ["A"])
    }

    @Test func emptyTrayHasDistinctProbeFailure() {
        let bus = ScriptedTransport()
        bus.intercept = { cdb, _ in cdb == MMCCDB.testUnitReady() ? .check(0x02, 0x3A, 0) : nil }
        #expect(throws: BurnError.noMedium) { try BurnSession(transport: bus).probe() }
        #expect(bus.writes.isEmpty)
    }
}
