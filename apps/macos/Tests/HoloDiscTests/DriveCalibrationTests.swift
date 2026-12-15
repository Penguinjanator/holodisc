import Foundation
import Testing
@testable import HoloDiscCore

extension ParallaxTests {
    @Test func manualBatchAndMeasuredEndpointsRoundTripWithoutMediaIDGuessing() throws {
        let batch = BluRayMediaPreset.verbatIMeBX6A031
        #expect(BluRayMediaPreset.matching(mediaID: "VERBAT IMe") == nil)
        #expect(BluRayMediaPreset.batchHint(mediaID: "VERBAT-IMe-000")?.contains("MK-BX6A031 S-0824") == true)
        #expect(BluRayMediaPreset.batchHint(mediaID: "VERBAT IMf") == nil)
        #expect(batch.innerRadiusMm == 23.985465 && batch.outerRadiusMm == 57.972866)
        let pair = "23.985465,57.972866"
        let custom = try #require(BluRayMediaPreset(rawValue: pair))
        #expect(custom.isCustom && custom.discFormat == .bdr25)
        #expect(DiscDesignEngine.mediaPreset(named: pair) == custom)
        let namedGeometry = BluRaySpiralGeometry(preset: batch)
        let customGeometry = BluRaySpiralGeometry(preset: custom)
        #expect(namedGeometry.r0 == customGeometry.r0 && namedGeometry.r1 == customGeometry.r1)
        for preset in BluRayMediaPreset.allCases + [custom] {
            let encoded = try JSONEncoder().encode(preset)
            #expect(try JSONDecoder().decode(String.self, from: encoded) == preset.rawValue)
            #expect(try JSONDecoder().decode(BluRayMediaPreset.self, from: encoded) == preset)
        }
        for invalid in ["NaN,58", "2.4e1,58", "24, 58", "23.899,58", "24,58.101", "24,58,",
                        "24.0000000000,58", "24.,58", "24.01,57.89", "24,+58"] {
            #expect(BluRayMediaPreset(rawValue: invalid) == nil)
        }
    }

    @Test func savedBatchRequiresExplicitSelectionOnTheProject() throws {
        let session = BurnSession(transport: VirtualBurnerTransport(mediaID: "VERBAT IMe"))
        let probe = try session.probe()
        let key = try #require(DriveCalibrationKey(probe: probe, isVirtual: false, speed: .x2))
        let custom = try #require(BluRayMediaPreset(rawValue: "23.985465,57.972866"))
        for preset in [custom, .verbatIMeBX6A031, .standard] {
            let profile = try #require(DriveCalibration(key: key, stock: preset, bars: 3))
            let data = profile.updating(Data(), confirmedVisible: true)
            for stock in [custom, .verbatIMeBX6A031, .standard] {
                var project = DiscProject.starter()
                project.mediaPreset = stock
                let saved = DriveCalibration.lookup(key, in: data, for: stock)
                #expect((saved != nil) == (preset == stock))
                if preset != stock { #expect(profile.applying(to: project) == project) }
            }
        }
    }

    @Test func driveProfileRequiresAnExactPhysicalMatch() throws {
        let session = BurnSession(transport: VirtualBurnerTransport(mediaID: "VERBAT IMe"))
        var probe = try session.probe()
        #expect(probe.revision == "1.0")
        probe.vendor = "  Buffalo "
        probe.product = "Optical Drive"
        let key = try #require(DriveCalibrationKey(probe: probe, isVirtual: false, speed: .x2))
        let profile = try #require(DriveCalibration(key: key, stock: .standard, bars: 3))
        #expect(profile.trim == -3)
        #expect(DriveCalibration(key: key, stock: .standard, bars: 0) == nil)
        #expect(DriveCalibration(key: key, stock: .dvdR47, bars: 1) == nil)
        #expect(DriveCalibration.lookup(key, in: Data()) == nil)
        let data = profile.updating(Data(), confirmedVisible: true)
        probe.vendor = "BUFFALO"
        probe.mediaID = " verbat ime "
        func lookup(_ p: DiscProbe, virtual: Bool = false, speed: BurnSpeed = .x2) -> DriveCalibration? {
            DriveCalibration.lookup(DriveCalibrationKey(probe: p, isVirtual: virtual, speed: speed), in: data)
        }
        #expect(lookup(probe) == profile)
        #expect(lookup(probe, virtual: true) == nil)
        #expect(lookup(probe, speed: .x4) == nil)
        #expect(lookup(probe, speed: .max) == nil)
        for path in [\DiscProbe.vendor, \.product, \.revision] {
            var changed = probe
            changed[keyPath: path] += "2"
            #expect(lookup(changed) == nil)
        }
        var changed = probe
        changed.mediaID = "VERBAT IMf"
        #expect(lookup(changed) == nil)
        changed = probe
        changed.isBlank = false
        #expect(lookup(changed) == nil)
        changed = probe
        changed.revision = ""
        #expect(lookup(changed) == nil)
        let removed = profile.updating(data, confirmedVisible: false)
        #expect(DriveCalibration.lookup(key, in: removed) == nil)
        var original = DiscProject.starter()
        original.mediaPreset = .cmcmagBA5
        original.spiralShearTrimDeg = 6
        let result = profile.applying(to: original)
        #expect(result.mediaPreset == .standard && result.spiralShearTrimDeg == -3)
        #expect(original.mediaPreset == .cmcmagBA5 && original.spiralShearTrimDeg == 6)
        original.mediaPreset = .dvdR47
        #expect(profile.applying(to: original) == original)
    }

    @Test func guidedDriveTestRequiresKnownStockAndSpareSpace() throws {
        func key(_ mediaID: String) throws -> DriveCalibrationKey {
            let session = BurnSession(transport: VirtualBurnerTransport(mediaID: mediaID))
            let probe = try session.probe()
            return try #require(DriveCalibrationKey(probe: probe, isVirtual: false, speed: .x2))
        }
        let known = try key("CMCMAG BA5")
        let unverified = try key("VERBAT IMe")
        let required: Int64 = 9 << 30
        #expect(try PreparedDriveTest.checkedStock(key: known, availableBytes: required) == .cmcmagBA5)
        #expect(throws: BurnError.self) {
            _ = try PreparedDriveTest.checkedStock(key: known, availableBytes: required - 1)
        }
        #expect(throws: BurnError.self) {
            _ = try PreparedDriveTest.checkedStock(key: unverified, availableBytes: required)
        }
    }

    @Test func guidedDriveTestBatchesHaveAValidCalibrationHeader() throws {
        let session = BurnSession(transport: VirtualBurnerTransport(mediaID: "CMCMAG BA5"))
        let probe = try session.probe()
        let key = try #require(DriveCalibrationKey(probe: probe, isVirtual: false, speed: .x2))
        let generator = try DriveTestGenerator(stock: .cmcmagBA5)
        let first = try generator.batch(at: 0)
        #expect(first.count == 1_048_576)
        let last = try generator.batch(at: 131_056)
        #expect(last.count == first.count && last != first)
        #expect(throws: BurnError.self) { _ = try generator.batch(at: 1) }
        #expect(throws: BurnError.self) { _ = try generator.batch(at: 131_072) }

        // Sparse middle. Validate the real bundled encoder through the manual ISO reader.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".iso")
        defer { try? FileManager.default.removeItem(at: url) }
        try first.write(to: url)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.seek(toOffset: 8_589_934_592 - UInt64(last.count))
        try file.write(contentsOf: last)
        let image = try DriveTestImage(url: url, key: key, driveID: 8)
        #expect(image.kind == .calibration && image.stock == .cmcmagBA5)
        #expect(image.verificationTrim == nil)
        try image.validate()
    }

    @Test func guidedDriveTestCancellationBeforePreparation() async throws {
        let session = BurnSession(transport: VirtualBurnerTransport(mediaID: "CMCMAG BA5"))
        let probe = try session.probe()
        let key = try #require(DriveCalibrationKey(probe: probe, isVirtual: false, speed: .x2))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try PreparedDriveTest.prepare(key: key, driveID: 8, progress: Progress(totalUnitCount: 0))
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func driveTestChecksHeaderLengthAndFreshProbeBeforeWriting() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".iso")
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = VirtualBurnerTransport(mediaID: "CMCMAG BA5")
        let session = BurnSession(transport: transport)
        let probe = try session.probe()
        let key = try #require(DriveCalibrationKey(probe: probe, isVirtual: false, speed: .x2))
        var bytes = Data(repeating: 0x20, count: 2048)
        bytes.replaceSubrange(0..<7, with: [1, 67, 68, 48, 48, 49, 1])
        bytes.replaceSubrange(80..<88, with: [0, 0, 64, 0, 0, 64, 0, 0])
        bytes.replaceSubrange(128..<132, with: [0, 8, 8, 0])
        let stock = "HD_STOCK_CMCMAGBA5"
        bytes.replaceSubrange(8..<(8 + stock.utf8.count), with: stock.utf8)
        try Data().write(to: url)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        // Sparse fixture. No calibration payload or physical burner is needed.
        try file.truncate(atOffset: 8_589_934_592)
        try file.seek(toOffset: 32768)
        try file.write(contentsOf: bytes)
        #expect(throws: BurnError.self) { _ = try DriveTestImage(url: url, key: key, driveID: 8) }
        try file.seek(toOffset: 32768 + 40)
        try file.write(contentsOf: Data("HD_DRIVE_TEST".utf8))
        func writeSystemID(_ value: String) throws {
            try file.seek(toOffset: 32768 + 8)
            try file.write(contentsOf: Data(value.padding(toLength: 32, withPad: " ", startingAt: 0).utf8))
        }
        let pair = "23.985465000,57.972866000"
        try writeSystemID("HD_STK_" + pair)
        let custom = try DriveTestImage(url: url, key: key, driveID: 8)
        #expect(custom.stock.rawValue == pair)
        try writeSystemID("HD_STOCK_VERBATIMEBX6A031")
        #expect(throws: BurnError.self) { try custom.validate() }
        let batch = try DriveTestImage(url: url, key: key, driveID: 8)
        #expect(batch.stock == .verbatIMeBX6A031)
        try writeSystemID("HD_STK_standard")
        #expect(throws: BurnError.self) { _ = try DriveTestImage(url: url, key: key, driveID: 8) }
        try writeSystemID(stock)
        let image = try DriveTestImage(url: url, key: key, driveID: 8)
        #expect(image.stock == .cmcmagBA5)
        #expect(try BurnSource.driveTest(image).validatedClusterCount() == 131_072)
        #expect(image.result(after: .cancelled, bars: 2) == nil)
        #expect(image.result(after: .failed("cancelled"), bars: 2) == nil)
        #expect(image.result(after: .completed, bars: 0) == nil)
        #expect(image.result(after: .completed, bars: 6) == nil)
        // The extra check must belong to this completed image, even after ejection.
        func marker(_ bytes: [UInt8]) throws {
            try file.seek(toOffset: 32768 + 883)
            try file.write(contentsOf: Data(bytes))
        }
        try marker([72, 68, 54, 1, 4, 251])
        #expect(throws: BurnError.self) { try image.validate() }
        let check = try DriveTestImage(url: url, key: key, driveID: 8)
        #expect(check.verificationTrim == -56)
        #expect(check.result(after: .cancelled, bars: 6) == nil)
        #expect(check.result(after: .failed("cancelled"), bars: 6) == nil)
        let profile = try #require(check.result(after: .completed, bars: 6))
        #expect(profile.trim == -56)
        #expect(check.result(after: .completed, bars: 2)?.trim == -6)
        #expect(DriveCalibration.lookup(key, in: profile.updating(Data(), confirmedVisible: false)) == nil)
        let saved = profile.updating(Data(), confirmedVisible: true)
        #expect(DriveCalibration.lookup(key, in: saved) == profile)
        #expect(DriveCalibration.lookup(DriveCalibrationKey(probe: probe, isVirtual: false, speed: .x4), in: saved) == nil)
        try verifySixBarProfile(profile)
        for invalid: [UInt8] in [[72, 68, 54, 1, 4, 250], [72, 68, 54, 1, 121, 134]] {
            try marker(invalid)
            #expect(throws: BurnError.self) { _ = try DriveTestImage(url: url, key: key, driveID: 8) }
        }
        try marker([0, 0, 0, 0, 0, 0])
        try image.validate()
        transport.mediaID = "VERBAT IMe"
        let oldResult = try #require(image.result(after: .completed, bars: 2))
        #expect(oldResult.key.mediaID == "CMCMAG BA5" && oldResult.trim == -6)
        #expect(throws: BurnError.self) {
            try session.run(source: .driveTest(image), speed: .x2) { _ in }
        }
        #expect(transport.writeCommandCount == 0)
        try file.seek(toOffset: 32768 + 8)
        try file.write(contentsOf: Data("HD_STOCK_STANDARD".padding(toLength: 32, withPad: " ", startingAt: 0).utf8))
        let standard = try DriveTestImage(url: url, key: key, driveID: 8)
        #expect(standard.stock == .standard)
        #expect(throws: BurnError.self) { try image.validate() }
        try file.truncate(atOffset: 8_589_934_591)
        #expect(throws: BurnError.self) { try image.validate() }
    }

    private func verifySixBarProfile(_ profile: DriveCalibration) throws {
        var project = DiscProject.starter()
        project.mediaPreset = .cmcmagBA5
        let preview = project.calibrationProject()
        #expect(profile.applying(to: preview).spiralShearTrimDeg == -56)
        #expect(preview.spiralShearTrimDeg == project.spiralShearTrimDeg)
        // The writer must recheck the selected drive even though the
        // profile cannot be recreated from ordinary project settings.
        project = profile.applying(to: project)
        #expect(DriveCalibration(key: profile.key, project: project) == nil)
        let changed = ScriptedTransport(VirtualBurnerTransport(maxWriteSpeedKBs: 17_980, mediaID: "CMCMAG BA5"))
        let approved = try BurnSession(transport: changed).probe()
        let captured = try #require(DriveCalibrationKey(probe: approved, isVirtual: false, speed: .x2))
        #expect(captured == profile.key)
        project.discSpan = .lab
        let field = MultiviewProjector.project(project, options: .init(radialBins: 32, angularBins: 128, rasterSize: 128))
        var writer = try HybridISOWriter(project: project, field: field)
        writer.calibrationKey = captured
        writer.selectedDisc = approved.selection
        changed.rewrite = { cdb, buffer, result in
            if cdb[0] == 0xAC, cdb[10] == 3, let buffer {
                buffer[3] = 20 // Only the first descriptor (4×) is now advertised.
            }
            return result
        }
        let outcome = runBurn(changed, .writer(writer), speed: .x2)
        #expect(outcome.error == .notReady("Drive or media changed. Check the calibration before burning."))
        #expect(changed.writes.isEmpty)
        for corrupt in [false, true] {
            let device = ScriptedTransport(VirtualBurnerTransport(maxWriteSpeedKBs: 17_980, mediaID: "CMCMAG BA5"))
            device.rewrite = { cdb, buffer, result in
                if corrupt, cdb[0] == 0x28, MMCCDB.be32(cdb, 2) == 1024, let buffer { buffer[0] ^= 1 }
                return result
            }
            let check = runBurn(device, .writer(writer), speed: .x2)
            #expect(check.isFailure == corrupt)
            #expect(check.last?.verifiedSectorCount == (corrupt ? 1 : 3))
            if !corrupt {
                let readbacks = device.log.filter { $0[0] == 0x28 }.map { MMCCDB.be32($0, 2) }
                #expect(readbacks == [0, 1024, 2047])
            }
        }
    }
}

extension ParallaxTests {
    @Test func fastBurnRequiresAnAdvertisedAndNegotiatedStrategy() throws {
        let writer = try labWriter()
        let noList = ScriptedTransport(VirtualBurnerTransport(maxWriteSpeedKBs: nil))
        #expect(runBurn(noList, .writer(writer), speed: .x4).isFailure)
        #expect(noList.writes.isEmpty)
        let missing = ScriptedTransport()
        missing.rewrite = { cdb, buffer, result in
            if cdb[0] == 0xAC, cdb[10] == 3, let buffer {
                // Keep 12× and 2×, remove 4× and 6×.
                for i in 24..<56 { buffer[i] = 0 }
            }
            return result
        }
        let probe = try BurnSession(transport: missing).probe()
        #expect(probe.maxWriteSpeedX == 12 && !probe.offersFixedSpeed(.x4) && !probe.offersFixedSpeed(.x6))
        #expect(probe.offersFixedSpeed(.x2))
        #expect(runBurn(missing, .writer(writer), speed: .x6).isFailure)
        #expect(missing.writes.isEmpty)

        let slower = ScriptedTransport()
        slower.rewrite = { cdb, buffer, result in
            if cdb == MMCCDB.nominalWritePerformance, let buffer {
                buffer[22] = 0x23
                buffer[23] = 0x20
            }
            return result
        }
        #expect(runBurn(slower, .writer(writer), speed: .x4).isFailure)
        #expect(slower.writes.isEmpty)
    }

    @Test func zonedBurnVerifiesSamplesAndRejectsBadReadback() throws {
        for corrupt in [false, true] {
            let transport = ScriptedTransport()
            transport.rewrite = { cdb, buffer, response in
                guard let buffer else { return response }
                if cdb == MMCCDB.nominalWritePerformance {
                    buffer[14] = 0x23
                    buffer[15] = 0x20
                }
                if corrupt, cdb[0] == 0x28, MMCCDB.be32(cdb, 2) == 1024 { buffer[0] ^= 1 }
                return response
            }
            let result = runBurn(transport, .writer(try labWriter()), speed: .x6)
            #expect(result.last?.nominalStartKBs == 8992)
            #expect(result.last?.nominalEndKBs == 26970)
            #expect(result.isFailure == corrupt)
            #expect(result.last?.verifiedSectorCount == (corrupt ? 1 : 3))
            if !corrupt {
                let readbacks = transport.log.filter { $0[0] == 0x28 }.map { MMCCDB.be32($0, 2) }
                #expect(readbacks == [0, 1024, 2047])
            }
        }
    }

    @Test func parallaxISOsRequireExactGeometryAndMediaAndNeverOfferATrim() throws {
        let session = BurnSession(transport: VirtualBurnerTransport(mediaID: "CMCMAG BA5"))
        var probe = try session.probe()
        let key = try #require(DriveCalibrationKey(probe: probe, isVirtual: false, speed: .x4))
        probe.mediaID = "VERBAT IMe"
        let wrong = try #require(DriveCalibrationKey(probe: probe, isVirtual: false, speed: .x4))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".iso")
        defer { try? FileManager.default.removeItem(at: file) }
        #if HOLODISC_NIGHTLY
        let kinds: [DriveTestImage.Kind] = [.registration, .parallax, .radial, .reference]
        #expect(DriveTestImage.Kind.radial.viewingInstruction?.contains("Center a 532 nm") == true)
        #expect(DriveTestImage.Kind.parallax.viewingInstruction?.contains("60 mm to the right") == true)
        #expect(DriveTestImage.Kind.registration.viewingInstruction == nil)
        #else
        #expect(DriveTestImage.Kind(rawValue: "HD_REF_LINES") == nil)
        #expect(DriveTestImage.Kind(rawValue: "HD_FP_RADIAL") == nil)
        let kinds: [DriveTestImage.Kind] = [.registration, .parallax]
        #endif
        for kind in kinds {
            var pvd = Data(repeating: 32, count: 2048)
            pvd.replaceSubrange(0..<7, with: [1, 67, 68, 48, 48, 49, 1])
            pvd.replaceSubrange(40..<(40 + kind.rawValue.utf8.count), with: kind.rawValue.utf8)
            let count = UInt32(kind.clusters * 32).littleEndian
            pvd.replaceSubrange(80..<84, with: withUnsafeBytes(of: count) { Array($0) })
            pvd.replaceSubrange(84..<88, with: withUnsafeBytes(of: count) { Array($0.reversed()) })
            pvd.replaceSubrange(128..<132, with: [0, 8, 8, 0])
            pvd.replaceSubrange(8..<13, with: "MACOS".utf8)
            try Data().write(to: file)
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            let size = UInt64(kind.clusters * BD.payloadBytesPerCluster)
            try handle.truncate(atOffset: size)
            try handle.seek(toOffset: 32768)
            try handle.write(contentsOf: pvd)
            #if HOLODISC_NIGHTLY
            if kind == .reference {
                #expect(throws: BurnError.self) { _ = try DriveTestImage(url: file, key: wrong, driveID: 8) }
                let marker = "HD_REF_BA5_V1".utf8
                pvd.replaceSubrange(8..<(8 + marker.count), with: marker)
                try handle.seek(toOffset: 32768)
                try handle.write(contentsOf: pvd)
                let reference = try DriveTestImage(url: file, key: wrong, driveID: 8)
                #expect(reference.kind == .reference)
                #expect(reference.result(after: .completed, bars: 3) == nil)
                #expect(throws: BurnError.self) { _ = try DriveTestImage(url: file, key: key, driveID: 8, fullParallax: true) }
                try handle.truncate(atOffset: size - 1)
                #expect(throws: BurnError.self) { try reference.validate() }
                continue
            }
            if kind == .radial {
                // A normal full-disc export named "HD FP Radial" has the same volume ID.
                #expect(throws: BurnError.self) {
                    _ = try DriveTestImage(url: file, key: key, driveID: 8, fullParallax: true)
                }
                let marker = "HD_BA5_532NM_R0_Z530".utf8
                pvd.replaceSubrange(8..<(8 + marker.count), with: marker)
                try handle.seek(toOffset: 32768)
                try handle.write(contentsOf: pvd)
            }
            #endif
            #expect(throws: BurnError.self) { _ = try DriveTestImage(url: file, key: key, driveID: 8) }
            #expect(throws: BurnError.self) {
                _ = try DriveTestImage(url: file, key: wrong, driveID: 8, fullParallax: true)
            }
            let image = try DriveTestImage(url: file, key: key, driveID: 8, fullParallax: true)
            #expect(image.kind == kind)
            #expect(try BurnSource.driveTest(image).validatedClusterCount() == kind.clusters)
            #expect(image.result(after: .completed, bars: 3) == nil)
            #if HOLODISC_NIGHTLY
            if kind == .radial {
                var other = Data(repeating: 32, count: 32)
                let offset = DriveTestImage.Kind.parallax.rawValue.utf8
                other.replaceSubrange(0..<offset.count, with: offset)
                try handle.seek(toOffset: 32768 + 40)
                try handle.write(contentsOf: other)
                #expect(throws: BurnError.self) { try image.validate() }
                try handle.seek(toOffset: 32768 + 40)
                try handle.write(contentsOf: pvd[40..<72])
            }
            #endif
            for offset in [8, 80, 84, 128, 130] {
                try handle.seek(toOffset: UInt64(32768 + offset))
                try handle.write(contentsOf: Data([pvd[offset] ^ 1]))
                #expect(throws: BurnError.self) { try image.validate() }
                try handle.seek(toOffset: UInt64(32768 + offset))
                try handle.write(contentsOf: Data([pvd[offset]]))
            }
            try handle.truncate(atOffset: size - 1)
            #expect(throws: BurnError.self) { try image.validate() }
        }
    }

    @Test func bundledCameraAnalyzerRejectsFlatImagesAndResolvesKnownTrim() throws {
        let size = 800
        let pixels = [UInt8](repeating: 40, count: size * size)
        #expect(throws: BurnError.self) { _ = try DrivePhoto.analyze(pixels, side: size) }
        let trims = DriveCalibration.groupTrims.map { tan(Double($0) * .pi / 180) }
        let turn = 2 * Double.pi
        func photographed(_ trim: Double) -> [UInt8] {
            var pixels = [UInt8](repeating: 40, count: size * size)
            for i in pixels.indices {
                let x = (Double(i % size) - 399.5) * 0.15
                let y = (Double(i / size) - 399.5) * 0.15
                let r = hypot(x, y)
                guard (30.4...39.14).contains(r) else { continue }
                let angle = atan2(y, x)
                for group in 0..<5 {
                    let drift = (0.132 + 0.153 * (r - 34.75) / 7.5) * (trims[group] - tan(trim * .pi / 180))
                    let relative = angle - Double(group) * turn / 5 - drift
                    let delta = relative - turn * (relative / turn).rounded()
                    for bar in 0...group {
                        let center = (Double(bar) - Double(group) / 2) * 0.075
                        if abs(delta - center) < 0.013875 { pixels[i] = 230 }
                    }
                }
            }
            return pixels
        }
        do {
            _ = try DrivePhoto.analyze(photographed(-56), side: size)
            Issue.record("Wide fit must not be a printed group")
        } catch let report as DrivePhoto.OutsideSweep {
            let trial = try #require(report.trial)
            // The fixture uses a linear approximation to the actual spiral.
            #expect(abs(trial.degrees + 56) <= 1)
            let session = BurnSession(transport: VirtualBurnerTransport(mediaID: "CMCMAG BA5"))
            let probe = try session.probe()
            let key = try #require(DriveCalibrationKey(probe: probe, isVirtual: false, speed: .x2))
            #expect(DriveCalibration(key: key, stock: .verbatimHTL, trial: trial) == nil)
            let fit = try #require(DriveCalibration(key: key, stock: .cmcmagBA5, trial: trial))
            let project = DiscProject.calibrationSpokes(preset: .cmcmagBA5)
            #expect(fit.applying(to: project).spiralShearTrimDeg == Double(trial.degrees))
            #expect(project.spiralShearTrimDeg == 0)
            #expect(DriveCalibration.lookup(key, in: fit.updating(Data(), confirmedVisible: false)) == nil)
            #expect(DriveCalibration.lookup(key, in: fit.updating(Data(), confirmedVisible: true)) == fit)
        }
        let result = try DrivePhoto.analyze(photographed(-3), side: size)
        #expect(result.bars == 3 && result.confidence > 0.8)
    }
}

extension ParallaxTests {
    @Test func edgeCorrectionRequiresTheMeasuredDriveAndAnUnadjustedFullStereoProject() throws {
        let session = BurnSession(transport: VirtualBurnerTransport(mediaID: "CMCMAG BA5"))
        var probe = try session.probe()
        probe.vendor = "HL-DT-ST"
        probe.product = "BD-RE  BP71N"
        probe.revision = "1.03"
        var project = DiscProject.starter()
        project.discSpan = .full
        project.mediaPreset = .cmcmagBA5
        project.renderStyle = .stereoParallax3D
        project.spiralShearTrimDeg = 0
        let key = try #require(DriveCalibrationKey(probe: probe, isVirtual: false, speed: .x2))
        #expect(DriveCalibration.edgeCorrection(key, project: project)?.trim == -10)
        #expect(project.spiralShearTrimDeg == 0)
        probe.revision = "1.04"
        let other = try #require(DriveCalibrationKey(probe: probe, isVirtual: false, speed: .x2))
        #expect(DriveCalibration.edgeCorrection(other, project: project) == nil)
        project.spiralShearTrimDeg = -3
        #expect(DriveCalibration.edgeCorrection(key, project: project) == nil)
        project.spiralShearTrimDeg = 0
        project.discSpan = .quickRing
        #expect(DriveCalibration.edgeCorrection(key, project: project) == nil)
    }
}

extension ParallaxTests {
    @Test func calibrationGuideRoutesWithoutWriting() throws {
        let start = try #require(DrivePhoto.guide("start"))
        #expect(start.actions.contains { $0.id == "check" })
        let rings = try #require(DrivePhoto.guide("rings"))
        #expect(!rings.actions.contains { $0.id == "check" })
        let stop = try #require(DrivePhoto.guide("still"))
        #expect(stop.actions.isEmpty)
        let failed = try #require(DrivePhoto.guide("failed", report: "Error: SCSI sense 5/72/03"))
        #expect(failed.prompt.contains("closing"))
        #expect(failed.actions.isEmpty)
        let photo = try #require(DrivePhoto.guide("spokes"))
        #expect(photo.actions.map { $0.id } == ["photo"])
    }
}
