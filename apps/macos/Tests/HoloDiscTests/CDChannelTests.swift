import Foundation
import Testing
@testable import HoloDiscCore

@Suite("ECMA-130 Mode 1 CD-R and CD-RW")
struct CDChannelTests {
    @Test func annexBKnownAnswer() {
        let expected: [UInt8] = [0x01, 0x80, 0x00, 0x60, 0x00, 0x28, 0x00, 0x1E,
                                 0x80, 0x08, 0x60, 0x06, 0xA8, 0x02, 0xFE, 0x81]
        #expect(Array(CD.scrambleMask.prefix(expected.count)) == expected)
    }

    @Test(arguments: Array(0...5))
    func forwardScrambleSwapAndCIRCRecoversTargetSlotsAcrossSectors(phase: Int) {
        // Independent forward placement from Annex C Fig. C.4 in F₂ output order.
        let f1 = [0, 1, 8, 9, 16, 17, 2, 3, 10, 11, 18, 19, 4, 5, 12, 13, 20, 21, 6, 7, 14, 15, 22, 23]
        let delays = [3, 6, 11, 14, 19, 22, 27, 30, 35, 38, 43, 46, 65, 68, 73, 76, 81, 84, 89, 92, 97, 100, 105, 108]
        func target(frame: Int, slot: Int) -> UInt8 {
            CD.contrast(frame: frame, level: UInt8((frame * 23 + slot * 11) % 256))
        }

        // Forward Annex B from the polynomial's output-bit recurrence.
        var sequence = [UInt8](repeating: 0, count: 2340 * 8)
        sequence[0] = 1
        for i in 15..<sequence.count { sequence[i] = sequence[i - 15] ^ sequence[i - 14] }
        let scramble: [UInt8] = (0..<2340).map { byte in
            var value: UInt8 = 0
            for bit in 0..<8 { value |= sequence[byte * 8 + bit] << bit }
            return value
        }

        var recovered: [Int: UInt8] = [:]
        for lba in 31..<35 {
            var payload = [UInt8](repeating: 0, count: BD.bytesPerSector)
            payload.withUnsafeMutableBufferPointer {
                CD.writePayload(lba: lba, recorderPhase: phase, into: $0, target: target)
            }
            var raw = [UInt8?](repeating: nil, count: 2352 + 24)
            for i in payload.indices { raw[4 * phase + i + 16] = payload[i] ^ scramble[i + 4] }
            for frame in 0..<(raw.count / 24) {
                let base = frame * 24
                for even in stride(from: 0, to: 24, by: 2) {
                    raw.swapAt(base + even, base + even + 1)
                }
                for i in f1.indices {
                    guard let byte = raw[base + f1[i]] else { continue }
                    let channelFrame = lba * 98 + frame + delays[i]
                    let slot = i < 12 ? i : i + 4
                    #expect(byte == target(frame: channelFrame, slot: slot))
                    #expect(recovered.updateValue(byte, forKey: channelFrame * 32 + slot) == nil)
                }
            }
        }
        #expect(recovered.count == 4 * BD.bytesPerSector)
        #expect(recovered.keys.contains { $0 / 32 >= 35 * 98 })
        #expect(Set(recovered.values) == [0x47, 0x39])
    }

    @Test func efmContrastWordsKeepShortAndLongRuns() {
        func runs(_ word: UInt16) -> [Int] {
            let transitions = (0..<14).filter { word & (1 << $0) != 0 }
            return zip(transitions.dropFirst(), transitions).map { $0.0 - $0.1 }
        }
        #expect(CD.highTransition == 0x47)
        #expect(CD.lowTransition == 0x39)
        #expect(runs(0b00100100100100) == [3, 3, 3])
        #expect(runs(0b10000000001000) == [10])
    }

    @Test func calibratedPitchHasNoRelativeTurnDriftAcrossTheBand() {
        let measurements: [(Double, Double?)] = [(1.6, nil), (1.52, 17.8), (1.68, 16.4)]
        for (pitchUm, sectorLength) in measurements {
            let calibration = sectorLength.map {
                CD.Calibration(trackPitchUm: pitchUm, sectorTrackLengthMm: $0)
            } ?? CD.nominalCalibration
            let pitchMm = pitchUm / 1000
            let length = sectorLength ?? (Double.pi * (58 * 58 - 25 * 25)
                / (Double(CD.sectorsPerLayer) * pitchMm))
            let offsets = [35.0, 40.0, 45.0].map { radiusMm in
                let arc = Double.pi * (radiusMm * radiusMm - 25 * 25) / pitchMm
                let frame = Int(arc * Double(CD.framesPerSector) / length)
                let sampledArc = (Double(frame) + 0.5) * length / Double(CD.framesPerSector)
                let expectedRadius = sqrt(25 * 25 + pitchMm * sampledArc / Double.pi)
                let actual = calibration.position(frame: frame, shear: 0)
                #expect(abs(actual.radius - expectedRadius) < 1e-12)
                return actual.theta / (2 * Double.pi) + (expectedRadius - 25) / pitchMm
            }
            #expect(offsets.allSatisfy { abs($0) < 1e-10 })
            #expect(abs(offsets[2] - offsets[0]) < 1e-10)
        }
    }

    @Test func calibrationSpokeEncodesExactPhysicalBand() throws {
        var project = DiscProject.cdRWCalibrationSpoke()
        var field = HologramField.blank(radialBins: 1, angularBins: 1)
        // Use sharp edges to check byte placement at both boundaries without raster rounding.
        let band = 35.0..<45.0
        field.rMinMm = band.lowerBound
        field.rMaxMm = band.upperBound
        field.brightness[0] = 1
        let writer = try HybridISOWriter(project: project, field: field)
        #expect(project.discSpan == .halfDisc)
        #expect(writer.plan.usesDirectPhysicalRadius)
        #expect(writer.plan.radialMap.previewFieldRadii(field) == (35.0...45.0))
        #expect(writer.plan.totalClusters == CD.clusters(toRadius: band.upperBound))

        let etching = CDEtchingPlan(writer: writer)
        for cluster in [CD.clusters(toRadius: 35) - 2, CD.clusters(toRadius: 35) - 1,
                        CD.clusters(toRadius: 40) - 1, writer.plan.totalClusters - 1] {
            var actual = [UInt8](repeating: 0, count: BD.payloadBytesPerCluster)
            actual.withUnsafeMutableBufferPointer {
                etching.render(cluster: cluster, mask: UInt32.max, into: $0.baseAddress!)
            }
            var expected = [UInt8](repeating: 0, count: BD.payloadBytesPerCluster)
            expected.withUnsafeMutableBufferPointer { output in
                for sector in 0..<BD.sectorsPerCluster {
                    let start = sector * BD.bytesPerSector
                    let payload = UnsafeMutableBufferPointer(start: output.baseAddress! + start, count: BD.bytesPerSector)
                    CD.writePayload(lba: cluster * BD.sectorsPerCluster + sector, into: payload) { frame, _ in
                        let point = CD.nominalCalibration.position(frame: frame, shear: 0)
                        return band.contains(point.radius) ? CD.highTransition : CD.lowTransition
                    }
                }
            }
            #expect(actual == expected)
        }

        project.layers[0].isVisible = false
        let hidden = try HybridISOWriter(project: project, field: field)
        #expect(!hidden.plan.usesDirectPhysicalRadius)
        #expect(hidden.plan.radialMap.previewFieldRadii(field) == hidden.plan.radialMap.coveredRadiusMm)
    }

    @Test func streamedISOHasValidMetadataAndCalibratedEtching() throws {
        var project = DiscProject.cdRWCalibrationSpoke()
        project.discSpan = .lab
        let field = AnimationComposer.compose(project, options: .init(radialBins: 16, angularBins: 64, rasterSize: 64))
        let writer = try HybridISOWriter(project: project, field: field, createdAt: Date(timeIntervalSince1970: 1_796_000_000))
        var bytes = [UInt8]()
        let stream = writer.makeClusterStream()
        while let cluster = try stream.next() { bytes += cluster.bytes }

        #expect(writer.plan.discFormat == .cdr700)
        #expect(writer.plan.totalBytes == Int64(bytes.count))
        let reader = ISOReader { lba in Array(bytes[(lba * 2048)..<((lba + 1) * 2048)]) }
        let pvd = reader.descriptor(16)
        #expect(Array(pvd[0..<7]) == [1, 67, 68, 48, 48, 49, 1])
        #expect(ISOReader.le32(pvd, 80) == writer.plan.totalSectors)
        #expect(ISOReader.be32(pvd, 80) == writer.plan.totalSectors)
        #expect(Array(pvd[128..<132]) == [0, 8, 8, 0])
        #expect(reader.descriptor(17)[0] == 2)
        #expect(reader.descriptor(18)[0] == 255)
        let entry = try #require(reader.files(descriptorLBA: 16, joliet: false)["HOLO0000.BIN"])
        #expect(entry.size == (writer.plan.totalSectors - writer.plan.dataStartLBA) * 2048)
        #expect(entry.extents.first?.lba == writer.plan.dataStartLBA)
        let cluster = writer.plan.dataStartLBA / BD.sectorsPerCluster
        let expected = try ClusterStream.scalarReferenceCluster(writer: writer, clusterIndex: cluster)
        let start = cluster * BD.payloadBytesPerCluster
        #expect(Array(bytes[start..<(start + expected.count)]) == expected)

        let untrimmed = CD.nominalCalibration.position(frame: 20_000_000, shear: 0)
        let shear = tan(20 * Double.pi / 180)
        let trimmed = CD.nominalCalibration.position(frame: 20_000_000, shear: shear)
        #expect(untrimmed.radius == trimmed.radius)
        #expect(abs(trimmed.theta - untrimmed.theta + (trimmed.radius - 40) / 40 * shear) < 1e-10)
    }

    @Test func cdProfilesConfigureMode1BeforeWrite10AndCloseSingleSession() throws {
        var project = DiscProject.cdRWCalibrationSpoke()
        project.discSpan = .lab
        let field = AnimationComposer.compose(project, options: .init(radialBins: 16, angularBins: 64, rasterSize: 64))
        let writer = try HybridISOWriter(project: project, field: field)

        #expect(MMCCDB.readATIP() == [0x43, 0x02, 4, 0, 0, 0, 0, 0, 32, 0])
        for profile in [MMCCDB.cdRProfile, MMCCDB.cdRWProfile] {
            var atip = [UInt8](repeating: 0, count: 32)
            atip[1] = 30
            atip[6] = profile == MMCCDB.cdRWProfile ? 0xC0 : 0x80
            atip.replaceSubrange(12..<15, with: [79, 59, 74])
            #expect(MMCCDB.parseATIP(atip)?.profile == profile)
            #expect(MMCCDB.parseATIP(atip)?.sectors == 359_849)
            #expect(MMCCDB.parseATIP(Array(atip.prefix(14)))?.profile == nil)

            let transport = VirtualBurnerTransport(maxWriteSpeedKBs: 4_234, profile: profile)
            let session = BurnSession(transport: transport, pollInterval: 0.001)
            let probe = try session.probe()
            #expect(probe.ready)
            #expect(probe.detectedDiscFormat == .cdr700)
            #expect(probe.detectedMediaPreset == .cdR700)
            #expect(!probe.supportsStreamingWrite)
            try session.run(source: .writer(writer), speed: .x4) { _ in }
            let ops = transport.log.compactMap(\.first)
            #expect(!ops.contains(0xAA))
            let mode = try #require(ops.firstIndex(of: 0x55))
            let write = try #require(ops.firstIndex(of: 0x2A))
            #expect(mode < write)
            #expect(transport.log.filter { $0.first == 0x5B }.map { $0[2] } == [1, 2])
            #expect(transport.finalized)
            #expect(transport.bytesWritten == writer.plan.totalBytes)
        }
    }

    @Test func cdBurnStopsBeforeWritingAfterShortModeSelect() throws {
        let directory = try scratchDir("cd-short-mode-select")
        defer { try? FileManager.default.removeItem(at: directory) }
        let iso = directory.appendingPathComponent("cd.iso")
        try Data(count: BD.payloadBytesPerCluster).write(to: iso)

        let transport = ScriptedTransport(VirtualBurnerTransport(profile: MMCCDB.cdRProfile))
        transport.rewrite = { cdb, _, result in
            guard cdb[0] == 0x55 else { return result }
            var short = result
            short.transferred = 0
            return short
        }

        let outcome = runBurn(transport, .isoFile(iso))
        let select = try #require(transport.log.first { $0[0] == 0x55 })
        let parameterCount = MMCCDB.be16(select, 7)
        #expect(parameterCount > 0)
        #expect(outcome.error == .command("MODE SELECT(10)", "short write transfer (0/\(parameterCount) bytes)"))
        #expect(outcome.isFailure)
        #expect(outcome.last?.clustersWritten == 0)
        #expect(transport.count(0xBB) == 0)
        #expect(transport.writes.isEmpty)
    }

    @Test func cdProbeAcceptsLegacyTrackOneAfterMalformedInvisibleTrack() throws {
        let transport = ScriptedTransport(VirtualBurnerTransport(profile: MMCCDB.cdRProfile))
        transport.rewrite = { cdb, buffer, result in
            guard cdb[0] == 0x52, let buffer else { return result }
            buffer[1] = cdb[5] == 0xFF ? 34 : 26
            var short = result
            short.transferred = 28
            return short
        }

        let probe = try BurnSession(transport: transport).probe()
        #expect(probe.ready)
        #expect(probe.nwaValid && probe.nextWritableAddress == 0)
        #expect(transport.log.filter { $0[0] == 0x52 }.map { $0[5] } == [0xFF, 1])
    }

    @Test func cdProbeRejectsIncompleteLegacyTrackOne() throws {
        for (declared, transferred) in [(UInt8(26), UInt64(27)), (34, 28), (25, 28)] {
            let transport = ScriptedTransport(VirtualBurnerTransport(profile: MMCCDB.cdRProfile))
            transport.intercept = { cdb, _ in
                cdb[0] == 0x52 && cdb[5] == 0xFF ? .check(0x5, 0x24, 0) : nil
            }
            transport.rewrite = { cdb, buffer, result in
                guard cdb[0] == 0x52, let buffer else { return result }
                buffer[1] = declared
                var short = result
                short.transferred = transferred
                return short
            }

            #expect(throws: BurnError.self) { try BurnSession(transport: transport).probe() }
            #expect(transport.log.filter { $0[0] == 0x52 }.map { $0[5] } == [0xFF, 1])
        }
    }

    @Test func cdWriteRetryRequiresACompleteLegacyTrackReply() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let iso = directory.appendingPathComponent("cd-retry.iso")
        try Data(count: 4 * BD.payloadBytesPerCluster).write(to: iso)

        for (declared, transferred) in [(UInt8(26), UInt64(28)), (26, 27), (34, 28), (25, 28)] {
            let transport = ScriptedTransport(VirtualBurnerTransport(profile: MMCCDB.cdRProfile))
            transport.intercept = { cdb, _ in
                if cdb[0] == 0x52 && cdb[5] == 0xFF { return .check(0x5, 0x24, 0) }
                if cdb[0] == 0x2A && MMCCDB.be16(cdb, 7) > BD.sectorsPerCluster {
                    return .check(0x5, 0x24, 0)
                }
                return nil
            }
            var trackOneReads = 0
            transport.rewrite = { cdb, buffer, result in
                guard cdb[0] == 0x52, let buffer else { return result }
                trackOneReads += 1
                buffer[1] = trackOneReads == 1 ? 26 : declared
                var short = result
                short.transferred = trackOneReads == 1 ? 28 : transferred
                return short
            }

            let outcome = runBurn(transport, .isoFile(iso))
            #expect(transport.log.filter { $0[0] == 0x52 }.map { $0[5] } == [0xFF, 1, 1])
            if declared == 26 && transferred == 28 {
                #expect(outcome.error == nil)
                #expect(outcome.last?.stage == .completed)
                #expect(transport.writes.count == 5)
            } else {
                #expect(outcome.isFailure)
                #expect(outcome.last?.clustersWritten == 0)
                #expect(transport.writes.count == 1)
                #expect(transport.closes.isEmpty)
            }
        }
    }
}
