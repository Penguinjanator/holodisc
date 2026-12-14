import Foundation
import Testing
@testable import HoloDiscCore

@Suite("MMC-5 CDBs")
struct MMCCDBTests {
    @Test func packetLayouts() {
        #expect(MMCCDB.testUnitReady() == [0, 0, 0, 0, 0, 0])
        #expect(MMCCDB.inquiry() == [0x12, 0, 0, 0, 96, 0])
        #expect(MMCCDB.getConfiguration(requestType: 2, startingFeature: 0x0041, allocation: 8)
            == [0x46, 0x02, 0x00, 0x41, 0, 0, 0, 0x00, 0x08, 0])
        #expect(MMCCDB.readDiscInformation() == [0x51, 0, 0, 0, 0, 0, 0, 0x00, 0x22, 0])
        #expect(MMCCDB.readTrackInformation(track: 1, allocation: 48) == [0x52, 0x01, 0, 0, 0, 1, 0, 0x00, 0x30, 0])
        #expect(MMCCDB.readFormatCapacities() == [0x23, 0, 0, 0, 0, 0, 0, 0x00, 0xFC, 0])
        #expect(MMCCDB.setStreaming() == [0xB6, 0, 0, 0, 0, 0, 0, 0, 0x00, 0x00, 0x1C, 0])
        #expect(MMCCDB.sendOpcInformation() == [0x54, 0x01, 0, 0, 0, 0, 0, 0, 0, 0])
        #expect(MMCCDB.write12(lba: 0x0001_0020, blocks: 32) == [0xAA, 0, 0x00, 0x01, 0x00, 0x20, 0, 0, 0, 0x20, 0x80, 0])
        #expect(MMCCDB.write12(lba: 5, blocks: 32, streaming: false)[10] == 0)
        #expect(MMCCDB.write10(lba: 0x1234_5678, blocks: 32) == [0x2A, 0, 0x12, 0x34, 0x56, 0x78, 0, 0x00, 0x20, 0])
        #expect(MMCCDB.synchronizeCache() == [0x35, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        #expect(MMCCDB.synchronizeCache(immediate: true)[1] == 0x02)
        #expect(MMCCDB.closeTrackSession(.closeTrack, track: 1) == [0x5B, 0, 0x01, 0, 0x00, 0x01, 0, 0, 0, 0])
        #expect(MMCCDB.closeTrackSession(.finalize, track: 0) == [0x5B, 0, 0x06, 0, 0, 0, 0, 0, 0, 0])
        let perf = MMCCDB.performanceDescriptor(startLBA: 0, endLBA: 2047, readKBs: 8990, writeKBs: 8990)
        #expect(perf.count == 28)
        #expect(perf[0] == 0x00, "Exact = 0: the drive may pick the nearest supported speed")
        #expect(MMCCDB.performanceDescriptor(startLBA: 0, endLBA: 2047, readKBs: 8990, writeKBs: 8990,
                                             restoreDefaults: true)[0] == 0x04)
        #expect(Array(perf[8..<12]) == [0, 0, 0x07, 0xFF])
        #expect(Array(perf[20..<24]) == [0, 0, 0x23, 0x1E])
    }

    @Test func parsersAndSense() {
        var config = [UInt8](repeating: 0, count: 8)
        config[7] = 0x41
        #expect(MMCCDB.currentProfile(config) == 0x41)
        #expect(MMCCDB.profileName(0x41) == "BD-R SRM")
        #expect(MMCCDB.profileName(0x43) == "BD-RE")
        var disc = [UInt8](repeating: 0, count: 34)
        disc[2] = 0x0E
        #expect(MMCCDB.parseDiscInformation(disc).discStatus == 2)
        var fc = [UInt8](repeating: 0, count: 12)
        fc[3] = 8; fc[4] = 0x00; fc[5] = 0xBA; fc[6] = 0x74; fc[7] = 0x00; fc[8] = 0x02
        let cap = MMCCDB.parseFormatCapacities(fc)
        #expect(cap?.blocks == 12_219_392 && cap?.isUnformatted == false)
        let sense = SenseCode(key: 0x5, asc: 0x21, ascq: 0x02)
        #expect(sense.description == "ILLEGAL REQUEST: Invalid address for write")
        #expect(SenseCode(key: 0x2, asc: 0x04, ascq: 0x08).isBecomingReady)
        #expect(SenseCode(key: 0x3, asc: 0x73, ascq: 0x03).message == "Power calibration area error")
        #expect(BurnSpeed.x4.kilobytesPerSecond == 17_980)
    }

    @Test func linuxFallbackCommands() {
        let c = OpticalBurner.linuxFallbackCommands(isoPath: "/tmp/my disc.iso")
        #expect(c.xorriso == "xorriso -as cdrecord -v dev=/dev/sr0 -dao '/tmp/my disc.iso'")
        #expect(c.cdrskin.contains("stream_recording=on"))
    }

    @Test func enumerationIncludesVirtualBurner() {
        let drives = OpticalBurner.availableDrives()
        #expect(drives.last == .virtualDryRun)
        #expect(drives.allSatisfy { $0.isVirtual || $0.id != 0 })
    }
}

@Suite("Optical burner dry run")
struct OpticalBurnerTests {
    func writer(span: DiscSpan = .lab) throws -> HybridISOWriter {
        var project = DiscProject.starter()
        project.discSpan = span
        let field = MultiviewProjector.project(project, options: .init(radialBins: 32, angularBins: 128, rasterSize: 128))
        return try HybridISOWriter(project: project, field: field, createdAt: Date(timeIntervalSince1970: 0))
    }

    @Test func virtualDryRunCompletesFullStream() async throws {
        let burner = OpticalBurner()
        let probe = try await burner.probe(.virtualDryRun)
        #expect(probe.ready && probe.profileName == "BD-R SRM" && probe.zeroSpareAreas)
        var stages: [BurnStage] = []
        var last: BurnProgress?
        for await p in await burner.burn(.writer(try writer()), drive: .virtualDryRun, speed: .x4) {
            if stages.last != p.stage { stages.append(p.stage) }
            last = p
        }
        #expect(stages == [.probing, .settingSpeed, .calibrating, .writing, .synchronizing, .closingTrack, .finalizing, .completed])
        #expect(last?.clustersWritten == 64 && last?.totalClusters == 64)
        #expect((last?.radiusMm ?? 0) > 24.009 && (last?.radiusMm ?? 0) < 24.011)
        let log = await burner.lastDryRunLog
        let opcodes = log.map { $0[0] }
        #expect(opcodes.filter { $0 == 0xAA }.count == 16)
        #expect(log.filter { $0[0] == 0xAA }.allSatisfy { $0[10] == 0x80 && MMCCDB.be32($0, 6) == 128 })
        #expect(opcodes.contains(0xB6) && opcodes.contains(0x54) && opcodes.contains(0x35))
        let closes = log.filter { $0[0] == 0x5B }.map { $0[2] }
        #expect(closes == [0x01, 0x06])
        #expect(opcodes.filter { $0 == 0x35 }.count == 1 && opcodes.filter { $0 == 0x54 }.count == 1)
        // The finalized disc status is read back after FINALIZE.
        #expect(Array(opcodes.suffix(4)) == [0x51, 0x28, 0x28, 0x28])
        #expect(last?.verifiedSectorCount == 3)
        #expect(await burner.lastDryRunBytes == 64 * 65536)
    }

    @Test func write10FallbackAndSession() throws {
        let transport = VirtualBurnerTransport(supportsWrite12Streaming: false)
        var progress: [BurnProgress] = []
        try BurnSession(transport: transport).run(source: .writer(try writer()), speed: .x2) { progress.append($0) }
        #expect(progress.last?.stage == .completed)
        #expect(progress.last?.usedWrite10Fallback == true)
        #expect(transport.log.filter { $0[0] == 0x2A }.count == 16)
        #expect(transport.log.filter { $0[0] == 0x2A }.allSatisfy { MMCCDB.be16($0, 7) == 128 })
        #expect(transport.finalized)
    }

    @Test func cancellationStopsCleanly() async throws {
        let burner = OpticalBurner()
        // 1024 clusters at 0.5 MB/s would take ~134 s, so the cancel always
        // lands mid-burn even under full-suite parallel CPU saturation.
        let stream = await burner.burn(.writer(try writer(span: .band)), drive: .virtualDryRun, simulatedMBs: 0.5)
        var sawWriting = false
        var final: BurnProgress?
        for await p in stream {
            if p.stage == .writing && p.clustersWritten > 4 && !sawWriting {
                sawWriting = true
                await burner.cancel()
            }
            final = p
        }
        #expect(sawWriting)
        #expect(final?.stage == .cancelled)
        // The terminal event keeps the position the burn reached.
        #expect((final?.clustersWritten ?? 0) > 4 && (final?.clustersWritten ?? 0) < 1024)
        #expect((final?.radiusMm ?? 0) > BD.innerRadiusMm)
        #expect(await burner.lastDryRunLog.contains { $0[0] == 0x35 }, "the cache is flushed on cancel")
        #expect(await !burner.lastDryRunLog.contains { $0[0] == 0x5B }, "a cancelled disc is not closed")
    }

    @Test func rejectsWrongMedia() throws {
        final class FormattedDisc: MMCTransport {
            let inner = VirtualBurnerTransport()
            func execute(_ cdb: [UInt8], direction: TransferDirection, buffer: UnsafeMutableRawBufferPointer?,
                         timeoutMs: UInt32) -> SCSIResult {
                let r = inner.execute(cdb, direction: direction, buffer: buffer, timeoutMs: timeoutMs)
                if cdb[0] == 0x23, let buffer { buffer[8] = 0x02 }
                return r
            }
            func close() {}
        }
        #expect(throws: BurnError.spareAreasFormatted) {
            try BurnSession(transport: FormattedDisc()).run(source: .writer(try writer()), speed: .x2) { _ in }
        }
    }
}

@Suite("Eject + burn coverage")
struct EjectAndCoverageTests {
    @Test func ejectCDBLayouts() {
        #expect(MMCCDB.startStopUnit() == [0x1B, 0, 0, 0, 0x02, 0])
        #expect(MMCCDB.startStopUnit(eject: true, immediate: true) == [0x1B, 0x01, 0, 0, 0x02, 0])
        #expect(MMCCDB.startStopUnit(eject: false, load: true) == [0x1B, 0, 0, 0, 0x03, 0])
        #expect(MMCCDB.startStopUnit(eject: false, load: false) == [0x1B, 0, 0, 0, 0x00, 0])
        #expect(MMCCDB.preventAllowMediumRemoval() == [0x1E, 0, 0, 0, 0, 0])
        #expect(MMCCDB.preventAllowMediumRemoval(prevent: true) == [0x1E, 0, 0, 0, 1, 0])
        #expect(MMCCDB.Opcode.startStopUnit.rawValue == 0x1B && MMCCDB.Opcode.preventAllowMediumRemoval.rawValue == 0x1E)
    }

    @Test func virtualTransportRecordsEject() {
        let v = VirtualBurnerTransport()
        #expect(!v.ejected)
        #expect(v.execute(MMCCDB.preventAllowMediumRemoval(prevent: false), direction: .none, buffer: nil, timeoutMs: 1).ok)
        #expect(v.execute(MMCCDB.startStopUnit(eject: false, load: true), direction: .none, buffer: nil, timeoutMs: 1).ok)
        #expect(!v.ejected)
        #expect(v.execute(MMCCDB.startStopUnit(eject: true), direction: .none, buffer: nil, timeoutMs: 1).ok)
        #expect(v.ejected)
    }

    @Test func ejectVirtualDryRunSendsUnlockThenEject() async throws {
        let burner = OpticalBurner()
        try await burner.eject(.virtualDryRun)
        let log = await burner.lastDryRunLog
        #expect(log == [[0x1E, 0, 0, 0, 0, 0], [0x1B, 0, 0, 0, 0x02, 0]])
        #expect(await burner.lastDryRunBytes == 0)
    }

    @Test func burnReadoutsTrackTheMedium() {
        #expect(DiscFormat.cdr700.fullCoverageLabel == "Full 33 mm")
        #expect(DiscFormat.dvdr47.fullCoverageLabel == "Full 34 mm")
        #expect(DiscFormat.bdr25.fullCoverageLabel == "Full 34 mm")
        #expect(DiscFormat.cdr700.laserWavelengthNm == 780)
        #expect(DiscFormat.dvdr47.laserWavelengthNm == 650)
        #expect(DiscFormat.bdr25.laserWavelengthNm == 405)
    }

    @Test func previewFitsTheEntireDesignToTheWritersBand() throws {
        let field = HologramField.blank()
        var project = DiscProject.starter()
        project.trimUnusedOuterMargin = false
        for stock in [BluRayMediaPreset.standard, .dvdR47, .cdR700] {
            project.mediaPreset = stock
            for span in [DiscSpan.lab, .quickRing, .halfDisc, .full] {
                project.discSpan = span
                let plan = try HybridISOWriter(project: project, field: field).plan
                let bounds = plan.radialMap.previewFieldRadii(field)
                #expect(!plan.usesDirectPhysicalRadius)
                #expect(bounds == plan.radialMap.coveredRadiusMm)
                // Project the outer artwork into the burn window and invert the writer's mapping.
                let fraction = (50.0 - field.rMinMm) / (field.rMaxMm - field.rMinMm)
                let radius = bounds.lowerBound + fraction * (bounds.upperBound - bounds.lowerBound)
                let design = DiscProject.designRadius(physical: radius, covered: plan.radialMap.coveredRadiusMm)
                #expect(abs(design - 50) < 1e-8)
                if span == .quickRing {
                    #expect(radius < 33)
                }
            }
        }
        project.mediaPreset = .standard
        project.discSpan = .full
        project.trimUnusedOuterMargin = true
        let trimmed = project.radialMap(activeOuterRadiusMm: 39)
        #expect(trimmed.isTrimmed1to1)
        #expect(trimmed.previewFieldRadii(field) == (field.rMinMm...field.rMaxMm))
        #expect(project.radialMap().usesDirectPhysicalRadius)
    }

    @Test func calibrationUsesDisplayedSettingsWithoutProjectFilesOrTileState() throws {
        var original = DiscProject.starter()
        original.title = "Work in progress"
        original.mediaFiles = [MediaFile(url: URL(fileURLWithPath: "/private/track.wav"),
                                         discPath: "TRACK.WAV", sizeBytes: 12345)]
        original.tileGrid = TileGridConfig(enabled: true, activeCol: 0, activeRow: 0)
        original.trimUnusedOuterMargin = true
        for stock in [BluRayMediaPreset.cmcmagBA5, .dvdR47, .cdR700] {
            var displayed = original
            displayed.mediaPreset = stock
            displayed.spiralShearTrimDeg = -10
            let test = displayed.calibrationProject()
            #expect(test.mediaPreset == stock)
            #expect(test.renderStyle == .crispHologram)
            #expect(test.views == 1)
            #expect(test.spiralShearTrimDeg == -10)
            #expect(test.mediaFiles.isEmpty)
            #expect(test.tileGrid?.enabled != true)
            #expect(test.discSpan == (stock == .cdR700 ? .halfDisc : .quickRing))
            #expect(test.layers.count == (stock == .cdR700 ? 1 : 4))
            let plan = try HybridISOWriter(project: test, field: .blank()).plan
            #expect(plan.radialMap.mediaRange.isEmpty)
            #expect(plan.usesDirectPhysicalRadius == (stock == .cdR700))
        }
        #expect(original.mediaFiles.count == 1)
        #expect(original.tileGrid?.enabled == true)
        #expect(original.title == "Work in progress")
    }

    @Test func hardwareSpanWidthsAndBurnTime() {
        func map(_ span: DiscSpan) -> DiscRadialMap {
            var project = DiscProject.starter()
            project.discSpan = span
            return project.radialMap()
        }
        let quick = map(.quickRing), half = map(.halfDisc), full = map(.full), band = map(.band)
        #expect(DiscSpan.quickRing.fixedClusters == 56_000 && DiscSpan.halfDisc.fixedClusters == 190_928)
        #expect(abs(quick.coveredRadiusMm.lowerBound - 24.0) < 1e-9)
        #expect(abs(quick.coveredWidthMm - 7.4) < 0.25, "quick \(quick.coveredWidthMm)")
        #expect(abs(half.coveredWidthMm - 20.4) < 0.3, "half \(half.coveredWidthMm)")
        #expect(abs(full.coveredWidthMm - 34.0) < 0.3, "full \(full.coveredWidthMm)")
        #expect(band.coveredWidthMm > 0.1 && band.coveredWidthMm < 0.2, "band \(band.coveredWidthMm)")
        #expect(DiscSpan.full.label == "Full 34 mm (25 GB)" && DiscSpan.quickRing.label == "Quick 7 mm"
            && DiscSpan.halfDisc.label == "Half 20 mm")
        #expect(DiscSpan.hardwarePresets == [.quickRing, .halfDisc, .full, .band])
        // 56 000 × 64 KiB at 2× (8990 kB/s) ≈ 408 s.
        let expected = 56_000.0 * 65_536 / (8990 * 1000)
        #expect(abs(quick.estimatedBurnSeconds(speed: .x2) - expected) < 1e-6)
        #expect(abs(quick.estimatedBurnSeconds(speed: .x4) * 2 - expected) < 1e-6)
        #expect(full.estimatedBurnSeconds(speed: .x2) > half.estimatedBurnSeconds(speed: .x2))
        #expect(DiscProject().discSpan == .band)
    }

    @Test func bdMediaIDDetectionAndPresetMatching() throws {
        let cdb = MMCCDB.readBDDiscInformation()
        #expect(cdb.count == 12)
        #expect(cdb[0] == 0xAD && cdb[1] == 0x01 && cdb[7] == 0x00)
        #expect(BluRayMediaPreset.matching(mediaID: "CMCMAG BA5") == .cmcmagBA5)
        #expect(BluRayMediaPreset.matching(mediaID: "VERBAT IMf") == .verbatimHTL)
        #expect(BluRayMediaPreset.matching(mediaID: "MKM 003") == .verbatimMKM)
        #expect(BluRayMediaPreset.matching(mediaID: "RITEK BR3") == .ritekHTL)
        #expect(BluRayMediaPreset.matching(mediaID: "UNKNOWN XYZ") == nil)

        let cmcDrive = VirtualBurnerTransport(mediaID: "CMCMAG BA5")
        let probe = try BurnSession(transport: cmcDrive).probe()
        #expect(probe.mediaID == "CMCMAG BA5")
        #expect(probe.detectedMediaPreset == .cmcmagBA5)

        #expect(BluRayMediaPreset.matching(mediaID: "CMC MAG/BA5/0") == .cmcmagBA5)
        #expect(BluRayMediaPreset.matching(mediaID: "CMCMAG BA3") == nil)
        #expect(probe.opticalWarning == nil)
        var pioneer = probe
        pioneer.product = "BD-RW BDR-UD03"
        #expect(pioneer.opticalWarning != nil)
        let buffalo = try BurnSession(transport: VirtualBurnerTransport(mediaID: "VERBAT IMe")).probe()
        #expect(buffalo.detectedMediaPreset == nil)
        #expect(buffalo.opticalWarning != nil)

        let plainDrive = VirtualBurnerTransport(mediaID: nil)
        let plainProbe = try BurnSession(transport: plainDrive).probe()
        #expect(plainProbe.mediaID == nil)
        #expect(plainProbe.detectedMediaPreset == nil)
    }
}

@Suite("Project media, drive selection and write time")
struct DiscFormatSafetyTests {
    @Test func headlessBurnRequiresOneUnambiguousPhysicalWriter() {
        var a = OpticalDrive.virtualDryRun
        a.isVirtual = false
        a.id = 42
        var b = a
        b.id = UInt64.max - 1
        let drives: [OpticalDrive] = [.virtualDryRun, a, b]
        #expect(OpticalDrive.physicalWriter(in: drives) == nil)
        #expect(OpticalDrive.physicalWriter(in: drives, requestedID: "0") == nil)
        #expect(OpticalDrive.physicalWriter(in: [a], requestedID: "9") == nil)
        #expect(OpticalDrive.physicalWriter(in: [a], requestedID: "") == nil)
        #expect(OpticalDrive.physicalWriter(in: [.virtualDryRun, a]) == a)
        #expect(OpticalDrive.physicalWriter(in: drives, requestedID: String(b.id)) == b)
    }

    @Test func sameFormatSwapsAreRejectedBeforeAnyWriteSetupEvenAtMax() throws {
        let fullField = try labWriter().field
        let formats: [(BluRayMediaPreset, UInt16)] = [(.cmcmagBA5, 0x41), (.dvdR47, 0x11), (.cdR700, 0x0A)]
        for (stock, profile) in formats {
            var project = DiscProject.starter()
            project.mediaPreset = stock
            project.discSpan = .lab
            var writer = try HybridISOWriter(project: project, field: fullField)
            let original = try BurnSession(transport: VirtualBurnerTransport(mediaID: "CMCMAG BA5", profile: profile)).probe()
            let changes: [(inout DiscProbe) -> Void] = [
                { $0.vendor += "B" }, { $0.product += "B" }, { $0.revision += "B" },
                { $0.profile = profile == 0x11 ? 0x1B : 0x09 }, { $0.mediaID = "OTHER" }, { $0.freeBlocks -= 1 }
            ]
            for change in changes {
                var previous = original
                change(&previous)
                writer.selectedDisc = previous.selection
                let transport = VirtualBurnerTransport(mediaID: "CMCMAG BA5", profile: profile)
                let result = runBurn(transport, .writer(writer), speed: .max)
                #expect(result.isFailure)
                #expect(result.last?.clustersWritten == 0)
                #expect(transport.writeCommandCount == 0 && !transport.finalized)
                #expect(!transport.log.contains { [0x55, 0x54, 0xBB, 0xB6].contains($0.first ?? 0) })
            }
            var ratesChanged = original
            ratesChanged.writeSpeedsKBs = []
            ratesChanged.maxWriteSpeedKBs = nil
            #expect(original.selection == ratesChanged.selection)
        }
    }

    @Test func quickAndHalfUseTheSameCountsInTheSheetAndWriter() throws {
        let field = try labWriter().field
        let spans: [(BluRayMediaPreset, DiscSpan, Int)] = [
            (.cmcmagBA5, .quickRing, 56_000), (.cmcmagBA5, .halfDisc, 190_928),
            (.dvdR47, .quickRing, 9_000), (.dvdR47, .halfDisc, 34_000),
            (.dvdR47, .full, 71_722)
        ]
        for (stock, span, expected) in spans {
            var project = DiscProject.starter()
            project.mediaPreset = stock
            project.discSpan = span
            project.trimUnusedOuterMargin = false
            let plan = try HybridISOWriter(project: project, field: field).plan
            #expect(plan.totalClusters == expected)
            #expect(project.radialMap().totalClusters == expected)
            let rate = stock.discFormat.oneXKilobytesPerSecond * 2_000
            let seconds = Double(expected * BD.payloadBytesPerCluster) / rate
            #expect(abs(plan.radialMap.estimatedBurnSeconds(speed: .x2) - seconds) < 1e-6)
        }
    }

    @Test func dryRunsAndChangedDesignsDoNotMarkTiles() {
        var original = DiscProject.starter()
        original.tileGrid = TileGridConfig(enabled: true, activeCol: 0, activeRow: 0)
        var hardware = OpticalDrive.virtualDryRun
        hardware.isVirtual = false
        var current = original
        #expect(TileWall.completedLabel(original: original, current: current, drive: .virtualDryRun) == nil)
        #expect(TileWall.completedLabel(original: original, current: current, drive: hardware) == "A1")
        current.tileGrid?.activeCol = 1
        #expect(TileWall.completedLabel(original: original, current: current, drive: hardware) == "A1")
        current.tileGrid?.tileStatus["A1"] = .skipped
        #expect(TileWall.completedLabel(original: original, current: current, drive: hardware) == nil)
        current = original
        current.title = "Another wall"
        #expect(TileWall.completedLabel(original: original, current: current, drive: hardware) == nil)
        current = original
        current.layers.removeAll()
        #expect(TileWall.completedLabel(original: original, current: current, drive: hardware) == nil)
    }

    @Test func cancellingOneJobKeepsItsTerminalEventAndTheNextJob() async throws {
        let burner = OpticalBurner()
        let writer = try labWriter()
        let cancellation = OpticalBurner.Cancellation()
        cancellation.cancel()
        let first = await burner.burn(.writer(writer), drive: .virtualDryRun, cancellation: cancellation)
        let second = await burner.burn(.writer(writer), drive: .virtualDryRun)
        var result: [BurnProgress] = []
        for await p in first { result.append(p) }
        #expect(result.last?.stage == .cancelled)
        #expect(result.last?.clustersWritten == 0)
        var final: BurnProgress?
        for await p in second { final = p }
        #expect(final?.stage == .completed)
        #expect(final?.clustersWritten == writer.plan.totalClusters)
    }

    @Test func cancelledBusyRetryFlushesBeforeTheTerminalEventAndUsesTheCorrectRadius() throws {
        for stock in [BluRayMediaPreset.dvdR47, .cdR700, .cmcmagBA5] {
            var project = stock == .cdR700 ? DiscProject.cdRWCalibrationSpoke() : DiscProject.starter()
            project.mediaPreset = stock
            project.discSpan = .lab
            let field = AnimationComposer.compose(project, options: .init(radialBins: 16, angularBins: 64, rasterSize: 64))
            let writer = try HybridISOWriter(project: project, field: field)
            let raw = try OpticalBurner.makeTransport(.virtualDrive(for: stock.discFormat), simulatedMBs: nil)
            let transport = ScriptedTransport(try #require(raw as? VirtualBurnerTransport))
            let stop = OpticalBurner.Cancellation()
            var flushed = false
            transport.intercept = { packet, _ in
                if packet[0] == 0x35 { flushed = true }
                if [0xAA, 0x2A].contains(packet[0]), MMCCDB.be32(packet, 2) != 0 {
                    stop.cancel()
                    return .check(0x02, 0x04, 0x01)
                }
                return nil
            }
            let session = BurnSession(transport: transport, isCancelled: { stop.isCancelled }, pollInterval: 0.001)
            var terminal: BurnProgress?
            do {
                try session.run(source: .writer(writer), speed: .x2) { event in
                    if event.stage.isTerminal {
                        #expect(flushed)
                        terminal = event
                    }
                }
                Issue.record("Expected cancellation during busy retry")
            } catch BurnError.cancelled {}
            let last = try #require(terminal)
            #expect(last.stage == .cancelled)
            #expect(transport.writes.count == 2)
            #expect(transport.count(0x35) == 1)
            #expect(transport.closes.isEmpty)
            #expect(last.clustersWritten == 4)
            let expected: Double = switch stock.discFormat {
            case .bdr25: BD.geometry.radiusAfterClusters(4)
            case .dvdr47: DVD.geometry.radiusAfterClusters(4)
            case .cdr700: CD.radius(afterClusters: 4)
            }
            #expect(last.radiusMm == expected)
        }
    }

    @Test func unpluggingOrReplacingADriveNeverSelectsAnotherWriter() {
        var a = OpticalDrive.virtualDryRun
        a.isVirtual = false
        a.id = 41
        a.product = "Writer A"
        var b = a
        b.id = 42
        b.product = "Writer B"
        let initial = OpticalDrive.selection(in: [a, b], previous: nil, format: .bdr25)
        #expect(initial == a)
        let disconnected = OpticalDrive.selection(in: [b], previous: initial, format: .bdr25)
        #expect(disconnected == .virtualDryRun)
        #expect(OpticalDrive.selection(in: [a, b], previous: disconnected, format: .bdr25) == .virtualDryRun)
        #expect(OpticalDrive.selection(in: [a, b], previous: disconnected, format: .dvdr47) == .virtualDVDDryRun)
        #expect(OpticalDrive.selection(in: [a, b], previous: disconnected, format: .cdr700) == .virtualCDDryRun)
        b.id = a.id
        #expect(OpticalDrive.selection(in: [b], previous: a, format: .bdr25) == .virtualDryRun)
        a.bsdName = "disk6"
        #expect(OpticalDrive.selection(in: [a], previous: initial, format: .bdr25) == a)
    }

    @Test func eachVirtualDriveWritesOnlyItsOwnProjectFormat() throws {
        let media: [BluRayMediaPreset] = [.cmcmagBA5, .dvdR47, .cdR700]
        for stock in media {
            var project = stock == .cdR700 ? DiscProject.cdRWCalibrationSpoke() : DiscProject.starter()
            project.mediaPreset = stock
            project.discSpan = .lab
            let field = AnimationComposer.compose(project, options: .init(radialBins: 16, angularBins: 64, rasterSize: 64))
            let writer = try HybridISOWriter(project: project, field: field)
            for format in DiscFormat.allCases {
                let drive = OpticalDrive.virtualDrive(for: format)
                let raw = try OpticalBurner.makeTransport(drive, simulatedMBs: nil)
                let transport = try #require(raw as? VirtualBurnerTransport)
                let session = BurnSession(transport: transport, pollInterval: 0.001)
                let probe = try session.probe()
                #expect(probe.ready)
                #expect(probe.detectedDiscFormat == format)
                if format == stock.discFormat {
                    try session.run(source: .writer(writer), speed: .x2) { _ in }
                    #expect(transport.finalized)
                    #expect(transport.bytesWritten == Int64(writer.plan.totalClusters * BD.payloadBytesPerCluster))
                } else {
                    do {
                        try session.run(source: .writer(writer), speed: .x2) { _ in }
                        Issue.record("Accepted \(stock) on \(format)")
                    } catch BurnError.notReady(let reason) {
                        #expect(reason.contains(stock.discFormat.shortLabel))
                    }
                    #expect(transport.writeCommandCount == 0)
                    #expect(!transport.finalized && !transport.ejected)
                    #expect(!transport.log.contains { [0x55, 0x54, 0xBB, 0xB6].contains($0.first ?? 0) })
                }
            }
        }
    }

    @Test func estimatesUseProjectPayloadEvenWithoutAMatchingProbe() throws {
        let bdr = try BurnSession(transport: VirtualBurnerTransport(maxWriteSpeedKBs: 8992)).probe()
        let rates: [(BluRayMediaPreset, Double, Double)] = [
            (.cmcmagBA5, 8_990_000, 53_940_000), (.dvdR47, 2_770_000, 11_080_000), (.cdR700, 307_200, 1_843_200)
        ]
        for (stock, twoX, fallback) in rates {
            var project = DiscProject.starter()
            project.mediaPreset = stock
            project.discSpan = .full
            let map = project.radialMap()
            let bytes = Double(map.totalClusters * BD.payloadBytesPerCluster)
            #expect(map.discFormat == stock.discFormat)
            #expect(abs(map.estimatedBurnSeconds(speed: .x2) - bytes / twoX) < 1e-6)
            #expect(abs(map.estimatedBurnSeconds(speed: .max) - bytes / fallback) < 1e-6)
            let probedRate = stock == .cmcmagBA5 ? 8_992_000 : fallback
            #expect(abs(map.estimatedBurnSeconds(speed: .max, probe: bdr) - bytes / probedRate) < 1e-6)
        }
    }
}
