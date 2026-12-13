import CHoloDiscFast
import Foundation
import simd
import Testing
@testable import HoloDiscCore

@Suite("P0/P1 RayInk 17PP Viterbi trellis, active DC lock & true binocular stereo")
struct ViterbiStereoP0P1Tests {

    // MARK: - 1. ISO/IEC 30190 ECC & BluRayPayloadLayout Parity

    @Test func dbPosAndLdcPosMatchBluRayPayloadLayoutBitForBit() {
        for s in 0..<BD.sectorsPerCluster {
            for b in 0..<BD.bytesPerSector {
                let expected = BluRayPayloadLayout.ldcPosition(sector: s, byte: b)
                var u: Int32 = -1
                var v: Int32 = -1
                bd_db_pos_c(Int32(s * BD.dataFrameBytes + b), &u, &v)
                #expect(Int(u) == expected.frame && Int(v) == expected.ldcCol,
                        "mismatch at sector \(s) byte \(b): got (\(u),\(v)) expected \(expected)")
            }
        }
    }

    @Test func gf2EdcBridgeAndTailPreparationRoundTripExactly() {
        var ldcWanted = [UInt8](repeating: 0, count: Int(BD_FRAMES * BD_LDC_COLS))
        for i in 0..<Int(BD_DESIGN_FRAMES * BD_LDC_COLS) {
            ldcWanted[i] = UInt8((i * 73 + 19) & 0xFF)
        }
        // Zero frame-0 bridge bytes for bridge delta parity check.
        for k in 0..<20 { ldcWanted[k] = 0 }

        for psn: UInt32 in [0x0010_0000, 0x0010_0020, 0x0012_3440] {
            var user = [UInt8](repeating: 0, count: Int(BD_CLUSTER_USER))
            bd_solve_user(ldcWanted, psn, &user)

            // Verify CRC-32 EDC and full drive-side ECC reproduce every designed byte in frames 0..430.
            var rows = [UInt8](repeating: 0, count: Int(BD_FRAMES * BD_FRAME_BYTES))
            bd_ecc_cluster(user, psn, 0, &rows)

            for f in 0..<Int(BD_DESIGN_FRAMES) {
                for v in 0..<Int(BD_LDC_COLS) {
                    let rowByte = rows[f * Int(BD_FRAME_BYTES) + Int(bd_ldc_byte_pos(Int32(v)))]
                    let wantByte = ldcWanted[f * Int(BD_LDC_COLS) + v]
                    #expect(rowByte == wantByte, "LDC mismatch at psn \(psn) frame \(f) col \(v)")
                }
            }

            // Verify every sector's CRC-32 EDC matches Swift computeBluRayEdc.
            for s in 0..<Int(BD_SECTORS) {
                let slice = Array(user[(s * Int(BD_SECTOR_USER))..<((s + 1) * Int(BD_SECTOR_USER))])
                let swiftEdc = computeBluRayEdc(slice)
                let cEdc = bd_edc(slice, slice.count)
                let cBytes: [UInt8] = [
                    UInt8((cEdc >> 24) & 0xFF), UInt8((cEdc >> 16) & 0xFF),
                    UInt8((cEdc >> 8) & 0xFF), UInt8(cEdc & 0xFF),
                ]
                #expect(cBytes == swiftEdc, "EDC mismatch on sector \(s)")
            }

            // Verify prepare_user_and_tail + apply_bridge_delta_b20 matches full solve_user + ecc_cluster.
            var bis = [UInt8](repeating: 0, count: Int(BD_FRAMES) * 3)
            bd_bis_cluster(psn, 0, &bis)
            var userFast = [UInt8](repeating: 0, count: Int(BD_CLUSTER_USER))
            var tailFast = [UInt8](repeating: 0, count: Int(BD_TAIL_FRAMES * BD_FRAME_BYTES))
            bd_prepare_user_and_tail(ldcWanted, bis, psn, &userFast, &tailFast)
            #expect(userFast == user)
            let tailRef = Array(rows[(Int(BD_DESIGN_FRAMES - 1) * Int(BD_FRAME_BYTES))..<rows.count])
            #expect(tailFast == tailRef)

            var b20 = [UInt8](repeating: 0, count: 20)
            var ldcNew = ldcWanted
            for k in 0..<20 {
                b20[k] = UInt8((k * 137 + Int(psn & 0xFF) + 5) & 0xFF)
                ldcNew[k] = b20[k]
            }
            bd_apply_bridge_delta_b20(b20, &userFast, &tailFast)
            var userNewRef = [UInt8](repeating: 0, count: Int(BD_CLUSTER_USER))
            var rowsNewRef = [UInt8](repeating: 0, count: Int(BD_FRAMES * BD_FRAME_BYTES))
            bd_solve_user(ldcNew, psn, &userNewRef)
            bd_ecc_cluster(userNewRef, psn, 0, &rowsNewRef)
            #expect(userFast == userNewRef)
            #expect(tailFast == Array(rowsNewRef[(Int(BD_DESIGN_FRAMES - 1) * Int(BD_FRAME_BYTES))..<rowsNewRef.count]))
        }
    }

    // MARK: - 2. End-to-End RayInk Channel Round-Trip (RLL, DC Lock Across 16 Variants, Fourier >= 88%)

    /// Measure RLL(1,7) validity on data portions (excluding 30-cb sync), 16-variant DC lock diffs,
    /// and coherent Fourier efficiency relative to the unconstrained binary square-wave optimum `2 / π`.
    private func analyzeSynthesizedCluster(user: [UInt8],
                                           psn: UInt32,
                                           targetPeriodT: Double) -> (
        rllValid: Bool,
        endPreDiffs: [UInt64],
        peakSumSqDiffs: [UInt64],
        fourierEffOf2OverPi: Double,
        totalCheckedBits: Int
    ) {
        var rows = [UInt8](repeating: 0, count: Int(BD_FRAMES * BD_FRAME_BYTES))
        bd_ecc_cluster(user, psn, 0, &rows)

        // Reference modulation with strategy 0 (End, ph=0, tie=0).
        let initSt = bd_initial_state()
        var stRef = initSt
        var cbsRef = [UInt8](repeating: 0, count: Int(BD_RUB_CBS))
        let nRef = bd_modulate_cluster(rows, &stRef, 0, &cbsRef, nil)
        #expect(nRef == Int(BD_RUB_CBS))

        // Check RLL(1,7) inside every frame's 1902 data channel bits (runs strictly in 2..8T).
        var rllValid = true
        for f in 0..<Int(BD_DESIGN_FRAMES) {
            let base = f * Int(BD_FRAME_CBS) + Int(BD_SYNC_CBS)
            var zeros = 0
            var seenOne = false
            for k in 0..<Int(BD_FRAME_CBS - BD_SYNC_CBS) {
                if cbsRef[base + k] != 0 {
                    if seenOne && zeros < 1 { rllValid = false }
                    seenOne = true
                    zeros = 0
                } else {
                    zeros += 1
                    if zeros > 7 { rllValid = false }
                }
            }
        }

        // Measure coherent Fourier amplitude on designed frames 1..=430 at targetPeriodT.
        let dphase = 1.0 / targetPeriodT
        var level = Int(initSt.level)
        var sumRe = 0.0
        var sumIm = 0.0
        var nSamples = 0
        for f in 0..<Int(BD_DESIGN_FRAMES) {
            let fBase = f * Int(BD_FRAME_CBS)
            let twoPi = 2.0 * Double.pi
            for k in 0..<Int(BD_FRAME_CBS) {
                if cbsRef[fBase + k] != 0 { level = -level }
                if f >= 1 {
                    let phi = twoPi * Double(fBase + k) * dphase
                    let y = Double(level)
                    sumRe += y * cos(phi)
                    sumIm -= y * sin(phi)
                    nSamples += 1
                }
            }
        }
        let amp = hypot(sumRe, sumIm) / Double(max(1, nSamples))
        let fourierEff = amp / (2.0 / Double.pi)

        // Compare NRZI levels across all 16 drive variants on controlled region (frames 1..=430 minus final 12 cbs).
        let designedCbs = Int(BD_DESIGN_FRAMES * BD_FRAME_CBS)
        let startCheck = Int(BD_FRAME_CBS)
        let endCheck = designedCbs - 12
        var endPreDiffs: [UInt64] = []
        var peakSumSqDiffs: [UInt64] = []
        var cbsVar = [UInt8](repeating: 0, count: Int(BD_RUB_CBS))

        for code: UInt32 in 0..<16 {
            var st2 = initSt
            _ = bd_modulate_cluster(rows, &st2, code, &cbsVar, nil)
            var l1 = Int(initSt.level)
            var l2 = Int(initSt.level)
            var diff: UInt64 = 0
            for n in 0..<endCheck {
                if cbsRef[n] != 0 { l1 = -l1 }
                if cbsVar[n] != 0 { l2 = -l2 }
                if n >= startCheck && l1 != l2 { diff += 1 }
            }
            if (code & 3) <= 1 {
                endPreDiffs.append(diff)
            } else {
                peakSumSqDiffs.append(diff)
            }
        }
        return (rllValid, endPreDiffs, peakSumSqDiffs, fourierEff, endCheck - startCheck)
    }

    @Test func trellisSynthesizesFractionalPeriodsWithDcLockAndHighFourierEfficiency() throws {
        var lp = bd_lock_params_default()
        let planner = try #require(bd_planner_create(&lp, 1))
        defer { bd_planner_destroy(planner) }

        let cosineWarpedT = 11.969 / cos(25.0 * Double.pi / 180.0) // ~13.2063T
        let testCases: [(label: String, periodT: Double)] = [
            ("13.400T (R-eye)", 13.400),
            ("10.100T (L-eye)", 10.100),
            ("6.000T (dark)", 6.000),
            ("11.969T/cos(25°)", cosineWarpedT),
        ]

        var user = [UInt8](repeating: 0, count: Int(BD_CLUSTER_USER))
        for (idx, tc) in testCases.enumerated() {
            let psn: UInt32 = 0x0010_0000 + UInt32(idx * 32)
            let periodUm = tc.periodT * BD.channelBitLengthNm / 1000.0
            let stats = bd_synthesize_uniform_cluster(planner, psn, 0, periodUm, 0, 4, &user)
            #expect(stats.ok == 1, "\(tc.label): trellis plan must succeed")

            let res = analyzeSynthesizedCluster(user: user, psn: psn, targetPeriodT: tc.periodT)
            let maxEndPre = res.endPreDiffs.max() ?? 999_999
            let maxPeakSq = res.peakSumSqDiffs.max() ?? 999_999
            let peakSqFrac = Double(maxPeakSq) / Double(res.totalCheckedBits)
            print(String(format: "[TrellisVerify] %-18s eff=%.2f%% of 2/pi | End/Pre maxDiff=%llu/%d | Peak/SumSq maxDiff=%llu (%.4f%%) | nonrobust=%u",
                         (tc.label as NSString).utf8String!, res.fourierEffOf2OverPi * 100.0,
                         maxEndPre, res.totalCheckedBits, maxPeakSq, peakSqFrac * 100.0, stats.nonrobust))

            #expect(res.rllValid, "\(tc.label): channel bits must satisfy RLL(1,7)")
            #expect(res.endPreDiffs.count == 8)
            #expect(res.endPreDiffs.allSatisfy { $0 == 0 },
                    "\(tc.label): all 8 End & Pre drive variants must have 0 bit differences (got \(res.endPreDiffs))")
            #expect(peakSqFrac < 0.005,
                    "\(tc.label): Peak & SumSq variants must stay near-zero flips (got \(maxPeakSq)/\(res.totalCheckedBits))")
            #expect(res.fourierEffOf2OverPi >= 0.88,
                    "\(tc.label): Fourier amplitude must be >= 88% of 2/pi (got \(res.fourierEffOf2OverPi * 100)%)")
        }
    }

    // MARK: - 3. Upright Global-x Stereo Geometry (Zero Vertical Diplopia, Zero Inversion)

    @Test func uprightTopArcHasZeroVerticalShiftAndConsistentHorizontalDisparity() throws {
        // Two vertically separated elevated blocks inside the 12-o'clock window (top half & bottom half of window).
        let topCube = DiscLayer(
            name: "Top", content: .model3D(ShapeLibrary.hologramCubeAndCrystal()),
            radiusMm: 47.0, angleDeg: 90.0, scale: 3.5, depthScale: 2.0, zOffsetMm: 4.0
        )
        let bottomCube = DiscLayer(
            name: "Bottom", content: .model3D(ShapeLibrary.hologramCubeAndCrystal()),
            radiusMm: 35.0, angleDeg: 90.0, scale: 3.5, depthScale: 2.0, zOffsetMm: 4.0
        )
        let project = DiscProject(
            title: "UPRIGHT_TEST",
            layers: [topCube, bottomCube],
            views: 1,
            discSpan: .lab,
            animation: DiscAnimation(mode: .static3D, preset: nil, frameCount: 2, illuminant: .whiteFlashlight),
            renderStyle: .stereoParallax3D,
            stereoViewPreset: .ultraBrightPair,
            stereoProjectionMode: .uprightTopArc
        )
        let field = MultiviewProjector.project(
            project,
            options: .init(radialBins: 120, angularBins: 720, rasterSize: 384)
        )
        let anim = try #require(field.animation)
        #expect(anim.frameCount == 2)
        #expect(anim.carriers.count == 2)
        #expect(anim.usesContinuousTrellis)

        let leftView = field.evaluated(atTiltDeg: -GratingCodebook.straightOnEyeHalfAngleDeg)
        let rightView = field.evaluated(atTiltDeg: +GratingCodebook.straightOnEyeHalfAngleDeg)

        func cartesianCentroid(_ f: HologramField, rRange: ClosedRange<Double>) -> SIMD2<Double> {
            var sx = 0.0, sy = 0.0, sw = 0.0
            for ri in 0..<f.radialBins {
                let r = f.rMinMm + (Double(ri) + 0.5) / Double(f.radialBins) * (f.rMaxMm - f.rMinMm)
                guard rRange.contains(r) else { continue }
                let rowBase = ri * f.angularBins
                for ai in 0..<f.angularBins {
                    let w = Double(f.brightness[rowBase + ai])
                    guard w > 0.08 else { continue }
                    let th = (Double(ai) + 0.5) / Double(f.angularBins) * 2.0 * .pi
                    sx += w * r * cos(th)
                    sy += w * r * sin(th)
                    sw += w
                }
            }
            return sw > 0 ? SIMD2(sx / sw, sy / sw) : .zero
        }

        let topL = cartesianCentroid(leftView, rRange: 42.0...55.0)
        let topR = cartesianCentroid(rightView, rRange: 42.0...55.0)
        let botL = cartesianCentroid(leftView, rRange: 28.0...40.5)
        let botR = cartesianCentroid(rightView, rRange: 28.0...40.5)

        let topDx = topR.x - topL.x
        let topDy = topR.y - topL.y
        let botDx = botR.x - botL.x
        let botDy = botR.y - botL.y

        #expect(topDx > 0.8, "top half shifts right (+x) from left to right eye (dx=\(topDx) mm)")
        #expect(botDx > 0.8, "bottom half shifts in the SAME horizontal direction (dx=\(botDx) mm)")
        #expect(abs(topDy) < 0.35, "top half has ~0 vertical diplopia (dy=\(topDy) mm)")
        #expect(abs(botDy) < 0.35, "bottom half has ~0 vertical diplopia (dy=\(botDy) mm)")
    }

    @Test func uprightTopArcCosineWarpIsSymmetricAt12And6OClock() throws {
        // Build a uniform single-carrier trellis cluster plan with uprightTopArc cosine pre-warp
        // (stereo_sector_count = 1, stereo_sector_center_rad = pi/2) and verify that 12 o'clock (90°)
        // and 6 o'clock (270°) both achieve fabs(cos(d)) == 1.0 with identical grating period.
        let targetPeriodT = 11.969
        let targetPeriodUm = targetPeriodT * BD.channelBitLengthNm / 1000.0
        let radialBins = 4
        let angularBins = 36
        let cellCount = radialBins * angularBins

        var frameBaseArcMm = [Double](repeating: 0, count: Int(HD_RECORDING_FRAMES))
        for f in 0..<Int(HD_RECORDING_FRAMES) {
            frameBaseArcMm[f] = Double(2760 + f * 1932 + 30) * HD_CHANNEL_BIT_LENGTH_MM
        }
        let cellKind = [UInt8](repeating: UInt8(HD_CELL_ANIM), count: cellCount)
        let rowUniform = [Int16](repeating: -1, count: radialBins)
        let animPatternIndex = [UInt16](repeating: 1, count: cellCount)
        // Pattern 0 = unused/dark, Pattern 1 = 100% weight on carrier 0 (targetPeriodUm).
        let animPatternWeights: [Float] = [0.0, 1.0]
        let animCarrierPeriodsUm: [Double] = [targetPeriodUm]

        let spiral = BluRaySpiralGeometry(r0: 24.0, r1: 58.0)
        let psn: UInt32 = 0x0010_0040
        let r0c = 45.0
        var scratch12 = [UInt8](repeating: 0, count: Int(BD_CLUSTER_USER))
        var user12 = [UInt8](repeating: 0, count: Int(BD_CLUSTER_USER))
        var scratch6 = [UInt8](repeating: 0, count: Int(BD_CLUSTER_USER))
        var user6 = [UInt8](repeating: 0, count: Int(BD_CLUSTER_USER))

        let (st12, st6): (bd_plan_stats_t, bd_plan_stats_t) = frameBaseArcMm.withUnsafeBufferPointer { fArc in
            cellKind.withUnsafeBufferPointer { cKind in
                rowUniform.withUnsafeBufferPointer { rUni in
                    animPatternIndex.withUnsafeBufferPointer { aIdx in
                        animPatternWeights.withUnsafeBufferPointer { aW in
                            animCarrierPeriodsUm.withUnsafeBufferPointer { aPer in
                                var plan = hd_cluster_plan_t(
                                    frame_start: nil,
                                    frame_base_arc_mm: fArc.baseAddress,
                                    frame_first_bit: nil,
                                    frame_last_bit: nil,
                                    payload_offsets: nil,
                                    bit_in_frame: nil,
                                    radial_bins: Int32(radialBins),
                                    angular_bins: Int32(angularBins),
                                    cell_kind: cKind.baseAddress,
                                    cell_byte: nil,
                                    cell_step: nil,
                                    cell_carrier_offset: nil,
                                    cell_carrier_len: nil,
                                    carrier_pool: nil,
                                    row_uniform_byte: rUni.baseAddress,
                                    has_animation: 1,
                                    anim_carrier_count: 1,
                                    anim_pattern_count: 2,
                                    anim_pattern_index: aIdx.baseAddress,
                                    anim_pattern_weights: aW.baseAddress,
                                    anim_carrier_offsets: nil,
                                    anim_carrier_lens: nil,
                                    anim_carrier_pool: nil,
                                    spiral_r0: spiral.r0,
                                    spiral_r1: spiral.r1,
                                    spiral_b: spiral.b,
                                    spiral_inner_primitive: spiral.innerPrimitive,
                                    covered_lo: 24.0,
                                    covered_hi: 58.0,
                                    r_min: 24.0,
                                    r_max: 58.0,
                                    r_design_scale: 1.0,
                                    r_design_offset: 0.0,
                                    filler: 0x00,
                                    use_viterbi_trellis: 1,
                                    anim_carrier_periods_um: aPer.baseAddress,
                                    stereo_cosine_warp: 1,
                                    stereo_sector_count: 1,
                                    stereo_sector_center_rad: Double.pi / 2.0,
                                    trellis_dark_period_um: 6.0 * BD.channelBitLengthNm / 1000.0,
                                    trellis_block_group: 4,
                                    stereo_max_base_period_um: targetPeriodUm
                                )
                                let s12 = hd_trellis_design_cluster(
                                    &plan, 100, psn, r0c, Double.pi / 2.0, 0xFFFF_FFFF, &scratch12, &user12
                                )
                                let s6 = hd_trellis_design_cluster(
                                    &plan, 100, psn, r0c, 3.0 * Double.pi / 2.0, 0xFFFF_FFFF, &scratch6, &user6
                                )
                                return (s12, s6)
                            }
                        }
                    }
                }
            }
        }

        #expect(st12.ok == 1, "12-o'clock trellis synthesis must succeed")
        #expect(st6.ok == 1, "6-o'clock trellis synthesis must succeed")
        #expect(user12 == user6,
                "uprightTopArc cosine warp must be bit-for-bit symmetric between 12 o'clock (90°) and 6 o'clock (270°)")

        // Measure per-block coherent Fourier efficiency on frames 1..=12 right next to 90° and 270°,
        // where |th - center| < 2.2° and fabs(cos(d)) ≈ 1.0 (unwarped targetPeriodT = 11.969T).
        func earlyFramesPeriodEff(user: [UInt8], periodT: Double) -> Double {
            var rows = [UInt8](repeating: 0, count: Int(BD_FRAMES * BD_FRAME_BYTES))
            bd_ecc_cluster(user, psn, 0, &rows)
            var st = bd_initial_state()
            var cbs = [UInt8](repeating: 0, count: Int(BD_RUB_CBS))
            _ = bd_modulate_cluster(rows, &st, 0, &cbs, nil)
            let dphase = 1.0 / periodT
            let twoPi = 2.0 * Double.pi
            var level = Int(bd_initial_state().level)
            var sumEff = 0.0
            var groupCount = 0
            for f in 0...12 {
                let fBase = f * Int(BD_FRAME_CBS)
                if f == 0 {
                    for k in 0..<Int(BD_FRAME_CBS) {
                        if cbs[fBase + k] != 0 { level = -level }
                    }
                    continue
                }
                // Tangential phase resets every 4 DC blocks (4 * 69 = 276 cbs); measure coherent amplitude per group.
                for g in 0..<7 {
                    let gStart = g * 4 * Int(BD_BLOCK_CBS)
                    let gLen = 4 * Int(BD_BLOCK_CBS)
                    var re = 0.0, im = 0.0
                    for k in 0..<gLen {
                        if cbs[fBase + gStart + k] != 0 { level = -level }
                        let phi = twoPi * Double(k) * dphase
                        let y = Double(level)
                        re += y * cos(phi)
                        im -= y * sin(phi)
                    }
                    let amp = hypot(re, im) / Double(gLen)
                    sumEff += amp / (2.0 / Double.pi)
                    groupCount += 1
                }
            }
            return sumEff / Double(max(1, groupCount))
        }

        let eff12Target = earlyFramesPeriodEff(user: user12, periodT: targetPeriodT)
        let eff6Target = earlyFramesPeriodEff(user: user6, periodT: targetPeriodT)
        let eff6Clamped = earlyFramesPeriodEff(user: user6, periodT: 16.0)
        #expect(abs(eff12Target - eff6Target) < 1e-12, "12-o'clock and 6-o'clock Fourier efficiencies must match")
        #expect(eff12Target >= 0.88, "12-o'clock must hit exact unwarped 11.969T grating (got \(eff12Target * 100)%)")
        #expect(eff6Target >= 0.88, "6-o'clock must hit exact unwarped 11.969T grating (got \(eff6Target * 100)%)")
        #expect(eff6Clamped < 0.20, "6-o'clock must NOT clamp to distorted 16.0T (got \(eff6Clamped * 100)%)")
    }

    @Test func sectorUprightHorizontalAxisMatchesCardinalExpectations() {
        // Verify hHat = (sin(angleC), -cos(angleC)) for 4 cardinal sectors.
        let expected: [(deg: Double, hx: Double, hy: Double)] = [
            (90.0,  1.0,  0.0), // 12 o'clock -> +x̂
            (0.0,   0.0, -1.0), // 3 o'clock  -> -ŷ (rotates to +x̂ when held at 12 o'clock)
            (270.0, -1.0, 0.0), // 6 o'clock  -> -x̂
            (180.0, 0.0,  1.0), // 9 o'clock  -> +ŷ
        ]
        for c in expected {
            let rad = c.deg * Double.pi / 180.0
            let h = SIMD2(sin(rad), -cos(rad))
            #expect(abs(h.x - c.hx) < 1e-12 && abs(h.y - c.hy) < 1e-12)
            #expect(abs(simd_length(h) - 1.0) < 1e-12)
            // Orthogonal to radial vector (cos, sin).
            #expect(abs(h.x * cos(rad) + h.y * sin(rad)) < 1e-12)
        }
    }

    @Test func tangentialRadialArrayShiftsPurelyLeftRightAtAllEightPositions() throws {
        // Place an 8-fold radial array of elevated 3D spheres at r = 41 mm, z = +5 mm.
        // Under `.tangential`, EVERY one of the 8 copies (12:00, 1:30, 3:00, 4:30, 6:00,
        // 7:30, 9:00, 10:30) must shift purely along its clockwise tangent `(+sin, -cos)`
        // (left↔right when rotated upright to 12:00) with near-zero radial (up/down nod) shift,
        // and the 12:00 copy must match `.uprightTopArc` in sign and magnitude.
        var layer = DiscLayer(
            name: "RadialOctet",
            content: .model3D(ShapeLibrary.hologramCubeAndCrystal()),
            radiusMm: 41.0,
            angleDeg: 45.0,
            scale: 4.5,
            depthScale: 1.5,
            zOffsetMm: 5.0
        )
        layer.setSymmetryMode(.radial, nudgeOffAxis: false)
        layer.repeatCount = 8

        let project = DiscProject(
            title: "RADIAL_TANGENTIAL_TEST",
            layers: [layer],
            views: 1,
            discSpan: .lab,
            animation: DiscAnimation(mode: .static3D, preset: nil, frameCount: 2, illuminant: .whiteFlashlight),
            renderStyle: .stereoParallax3D,
            stereoViewPreset: .ultraBrightPair,
            stereoProjectionMode: .tangential
        )

        let field = MultiviewProjector.projectStereoParallax(
            project,
            options: .init(radialBins: 120, angularBins: 480, rasterSize: 320)
        )
        let left = field.evaluated(atTiltDeg: -GratingCodebook.straightOnEyeHalfAngleDeg)
        let right = field.evaluated(atTiltDeg: +GratingCodebook.straightOnEyeHalfAngleDeg)

        func copyCentroid(in f: HologramField, centerDeg: Double) -> (rMm: Double, thetaDeg: Double) {
            let rSpan = f.rMaxMm - f.rMinMm
            var sumR = 0.0, sumA = 0.0, sumW = 0.0
            for ri in 0..<f.radialBins {
                let r = f.rMinMm + (Double(ri) + 0.5) / Double(f.radialBins) * rSpan
                let row = ri * f.angularBins
                for ai in 0..<f.angularBins {
                    let w = Double(f.brightness[row + ai])
                    guard w > 0.08 else { continue }
                    let deg = (Double(ai) + 0.5) / Double(f.angularBins) * 360.0
                    var diff = deg - centerDeg
                    while diff > 180 { diff -= 360 }
                    while diff < -180 { diff += 360 }
                    guard abs(diff) < 18.0 else { continue }
                    sumR += w * r
                    sumA += w * diff
                    sumW += w
                }
            }
            guard sumW > 0 else { return (0, 0) }
            return (sumR / sumW, sumA / sumW)
        }

        // Clockwise tangent (+sin, -cos) decreases polar angle θ as τ increases from L-eye to R-eye
        // (matching +x̂ at 12 o'clock where moving right decreases θ from 90° toward 0°).
        var cardinalTurns: [Double] = []
        for k in 0..<8 {
            let deg = Double((45 * k) % 360)
            let cL = copyCentroid(in: left, centerDeg: deg)
            let cR = copyCentroid(in: right, centerDeg: deg)
            let deltaR = abs(cR.rMm - cL.rMm)
            let deltaThetaCW = cL.thetaDeg - cR.thetaDeg // positive = clockwise (+hHat) shift
            #expect(cL.rMm > 38.0 && cR.rMm > 38.0, "copy at \(deg)° must be lit in both eyes")
            #expect(deltaR < 0.35, "copy at \(deg)° must not nod radially (Δr=\(deltaR) mm)")
            #expect(deltaThetaCW > 1.0, "copy at \(deg)° must shift clockwise left→right (Δθ_cw=\(deltaThetaCW)°)")
            if k % 2 == 0 { cardinalTurns.append(deltaThetaCW) }
        }
        // All 4 cardinal copies (0°, 90°, 180°, 270°) must match to sub-millidegree symmetry.
        let spread = (cardinalTurns.max() ?? 0) - (cardinalTurns.min() ?? 0)
        #expect(spread < 0.05, "all cardinal radial copies must turn identically (spread=\(spread)°)")
    }

    // MARK: - 4. HOLODISC_STEREO_V2 Showcase Staging, Window Safety, White-Light Separation & ISO

    @Test func trueStereoShowcaseV2StagesDepthCleanlyAndSeparatesOver85Percent() throws {
        let project = DiscProject.trueStereoShowcase(
            preset: .cmcmagBA5,
            shearTrimDeg: -3.0,
            viewPreset: .ultraBrightPair
        )
        #expect(project.title == "HOLODISC_STEREO_V2")
        #expect(project.renderStyle == .stereoParallax3D)
        #expect(project.stereoViewPreset == .ultraBrightPair)
        #expect(project.stereoProjectionMode == .uprightTopArc)
        #expect(project.animation.illuminant == .whiteFlashlight)

        // Inspect placed geometry: reticle at z = 0 anchor, cube straddling z = 0 with z > 0 inside r ∈ [31, 51] mm.
        let placed = MultiviewProjector.placedMeshes(project)
        #expect(placed.count == 2)
        let reticleMesh = placed[0]
        let cubeMesh = placed[1]

        let reticleMinZ = try #require(reticleMesh.positions.map(\.z).min())
        let reticleMaxZ = try #require(reticleMesh.positions.map(\.z).max())
        #expect(abs(reticleMaxZ) < 0.015 && abs(reticleMinZ) < 0.05,
                "z = 0 reticle anchor sits flush on disc surface (z ∈ [\(reticleMinZ), \(reticleMaxZ)] mm)")

        let cubeMinZ = try #require(cubeMesh.positions.map(\.z).min())
        let cubeMaxZ = try #require(cubeMesh.positions.map(\.z).max())
        #expect(cubeMinZ < -10.0 && cubeMinZ >= -20.0, "cube recesses behind disc plane (minZ=\(cubeMinZ) mm)")
        #expect(cubeMaxZ > 10.0 && cubeMaxZ <= 25.0, "cube floats in front of disc plane (maxZ=\(cubeMaxZ) mm)")

        // Every foreground vertex (z > 0.05 mm) across the entire composition must stay strictly inside r ∈ [31, 51] mm.
        for mesh in placed {
            for p in mesh.positions where p.z > 0.05 {
                let r = hypot(Double(p.x), Double(p.y))
                #expect(r >= 31.0 && r <= 51.0,
                        "foreground vertex \(p) at r=\(r) mm violates stereo window [31, 51] mm")
            }
        }

        // Project field and verify > 85% 2-view separation under white light + signed depthMm.
        let field = AnimationComposer.compose(
            project,
            options: .init(radialBins: 120, angularBins: 720, rasterSize: 384)
        )
        let anim = try #require(field.animation)
        #expect(anim.frameCount == 2)
        #expect(anim.carriers.count == 2)
        #expect(anim.usesContinuousTrellis)
        #expect(anim.separation.separation > 0.90,
                "2-view straight-on white-light separation must exceed 90% (got \(anim.separation.percent)%)")
        #expect(field.depthMm.contains { $0 < -5.0 }, "field.depthMm preserves negative recessed depth")
        #expect(field.depthMm.contains { $0 > 5.0 }, "field.depthMm preserves positive foreground depth")

        // Verify StarterTemplate.trueStereoV2 and ProjectStore save/load round-trip.
        let tpl = StarterTemplate.trueStereoV2.project(title: "HOLODISC")
        #expect(tpl.title == "HOLODISC_STEREO_V2")
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-stereo-v2-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let pkgURL = scratch.appending(path: "HOLODISC_STEREO_V2.holodisc")
        let saved = try DiscProject.createTrueStereoShowcasePackage(at: pkgURL)
        let loaded = try ProjectStore.load(from: pkgURL).project
        #expect(loaded == saved)

        // End-to-end HybridISOWriter trellis cluster synthesis + channel verification on an active cluster!
        var labProject = project
        labProject.discSpan = .lab
        let writer = try HybridISOWriter(project: labProject, field: field)
        let stream = writer.makeClusterStream()
        let batch = try #require(try stream.nextBatch(maxClusters: 4))
        #expect(batch.clusterCount == 4)
        // Cluster 2 is a pure hologram cluster (past ISO metadata in cluster 0).
        let cluster2 = Array(batch.data[(2 * BD.payloadBytesPerCluster)..<(3 * BD.payloadBytesPerCluster)])
        let psn2 = UInt32(BD.firstLayer0PSN + 2 * BD.sectorsPerCluster)
        var rows2 = [UInt8](repeating: 0, count: Int(BD_FRAMES * BD_FRAME_BYTES))
        bd_ecc_cluster(cluster2, psn2, 0, &rows2)

        // Verify 0/8 End/Pre bit differences on the ISO-streamed trellis cluster!
        let initSt = bd_initial_state()
        var st0 = initSt
        var cbs0 = [UInt8](repeating: 0, count: Int(BD_RUB_CBS))
        _ = bd_modulate_cluster(rows2, &st0, 0, &cbs0, nil)
        var cbsV = [UInt8](repeating: 0, count: Int(BD_RUB_CBS))
        let checkStart = Int(BD_FRAME_CBS)
        let checkEnd = Int(BD_DESIGN_FRAMES * BD_FRAME_CBS) - 12
        for code: UInt32 in [0, 1, 4, 5, 8, 9, 12, 13] {
            var stV = initSt
            _ = bd_modulate_cluster(rows2, &stV, code, &cbsV, nil)
            var l1 = Int(initSt.level), l2 = Int(initSt.level)
            var diff = 0
            for n in 0..<checkEnd {
                if cbs0[n] != 0 { l1 = -l1 }
                if cbsV[n] != 0 { l2 = -l2 }
                if n >= checkStart && l1 != l2 { diff += 1 }
            }
            #expect(diff == 0, "ISO-streamed trellis cluster variant \(code) must have 0 diffs (got \(diff))")
        }
    }

    // MARK: - 5. Apple Silicon Trellis Cluster Throughput Benchmark

    @Test func benchmarkTrellisClusterThroughput() throws {
        var project = DiscProject.trueStereoShowcase(preset: .cmcmagBA5, shearTrimDeg: -3.0, viewPreset: .ultraBrightPair)
        project.discSpan = .lab // 64 clusters
        let field = AnimationComposer.compose(
            project,
            options: .init(radialBins: 120, angularBins: 720, rasterSize: 384)
        )
        let writer = try HybridISOWriter(project: project, field: field)

        // Warm memo caches with a quick pass, then benchmark 64 clusters through the parallel pipeline.
        do {
            let warmStream = writer.makeClusterStream()
            _ = try warmStream.nextBatch(maxClusters: 8)
        }

        let t0 = Date()
        let stream = writer.makeClusterStream()
        var count = 0
        while let batch = try stream.nextBatch(maxClusters: 64) {
            count += batch.clusterCount
        }
        let elapsed = max(1e-6, Date().timeIntervalSince(t0))
        let clustersPerSec = Double(count) / elapsed
        let mibPerSec = Double(count * BD.payloadBytesPerCluster) / (1024.0 * 1024.0) / elapsed
        print(String(format: "[TrellisBench] %d clusters in %.3f s -> %.1f clusters/s (%.2f MiB/s)",
                     count, elapsed, clustersPerSec, mibPerSec))
        #expect(count == 64)
        #expect(clustersPerSec > 10.0, "parallel trellis throughput should exceed 10 clusters/s (got \(clustersPerSec))")
    }

    // MARK: - 6. Full-Band Continuous 8-View Stereo (15.2T–5.6T on 4.45T Ultra-Deep UV Dark, Zero Cosine-Warp Cliffs)

    @Test func continuousFullBand8CentersBothEyesUnderWhiteAndPhoneLight() {
        let preset = StereoViewPreset.continuousFullBand8
        #expect(GratingCodebook.straightOnLampAngleDeg == 40.5)
        #expect(GratingCodebook.fullBandLampAngleDeg == 55.1)
        for illuminant in [Illuminant.whiteFlashlight, .phoneLED] {
            let eyes = preset.eyePreviewTiltDeg(illuminant: illuminant)
            #expect(eyes.right == -5.3 && eyes.center == 0 && eyes.left == 5.3)
            let sweep = GratingCodebook.continuousFullBandStereoResponse(
                illuminant: illuminant, poses: 3, rangeDeg: eyes.right...eyes.left
            )
            let luminance = sweep.response.map { $0.reduce(0, +) }
            let means = sweep.response.map { row in
                let moment = zip(row, preset.viewAnglesDeg).reduce(0.0) { $0 + Double($1.0) * $1.1 }
                return moment / Double(row.reduce(0, +))
            }
            #expect(means[0] < -3 && means[2] > 3)
            #expect(abs(means[0] + means[2]) < 0.1)
            #expect(abs(means[1]) < 0.5)
            #expect(min(luminance[0], luminance[2]) > 0.95 * max(luminance[0], luminance[2]))
        }
    }

    @Test func continuousFullBand8PreservesTurntableAndDVDResponse() throws {
        let options = MultiviewProjector.Options(radialBins: 16, angularBins: 128, rasterSize: 96)
        let layer = DiscLayer(name: "Box", content: .model3D(ShapeLibrary.cube()))
        var project = DiscProject(layers: [layer], renderStyle: .stereoParallax3D, stereoViewPreset: .continuousFullBand8)
        let centered = try #require(AnimationComposer.compose(project, options: options).animation)
        #expect(centered.response == GratingCodebook.continuousFullBandStereoResponse().response)
        #expect(project.viewingInstruction.contains("55°"))
        project.animation = DiscAnimation(mode: .turntable, frameCount: 2)
        let spin = try #require(AnimationComposer.compose(project, options: options).animation)
        #expect(!project.viewingInstruction.contains("55°"))
        project.animation.mode = .tiltFlipbook
        let flip = try #require(AnimationComposer.compose(project, options: options).animation)
        #expect(flip.mode == .tiltFlipbook)
        #expect(flip.response != centered.response)
        #expect(!project.viewingInstruction.contains("55°"))
        project.animation = DiscAnimation()
        project.mediaPreset = .dvdR47
        let dvd = try #require(AnimationComposer.compose(project, options: options).animation)
        #expect(!project.viewingInstruction.contains("55°"))
        let original = GratingCodebook.continuousFullBandStereoResponse(lampAngleDeg: 40.5)
        #expect(spin.response == original.response)
        #expect(dvd.response == original.response)
        project.mediaPreset = .cdR700
        #expect(AnimationComposer.compose(project, options: options).animation == nil)
        #expect(project.viewingInstruction == CD.effectDescription)
        project.mediaPreset = .standard
        project.stereoViewPreset = .ultraBrightPair
        #expect(!project.viewingInstruction.contains("55°"))
    }

    @Test func continuousFullBand8BalancesExtrudedSidewallsInLocalCoordinates() throws {
        for mode in [StereoProjectionMode.uprightTopArc, .tangential] {
            // At 3 o'clock local horizontal points down the disc, so flipping world X fails.
            let top = mode == .uprightTopArc
            var box = ShapeLibrary.cube()
            box.normals = [] // Use flat face normals for a sharp extrusion.
            box.positions = box.positions.map { p in
                top ? SIMD3(6 * p.x, 41 + 6 * p.y, 4 * p.z) : SIMD3(41 + 6 * p.y, -6 * p.x, 4 * p.z)
            }
            let layer = DiscLayer(name: "Box", content: .model3D(box), angleDeg: top ? 90 : 0, repeatCount: 4)
            let project = DiscProject(layers: [layer], renderStyle: .stereoParallax3D,
                                      stereoViewPreset: .continuousFullBand8, stereoProjectionMode: mode)
            let field = MultiviewProjector.projectStereoParallax(
                project, placed: [box], options: .init(radialBins: 17, angularBins: 1440, rasterSize: 640)
            )
            let anim = try #require(field.animation)
            // Sample the central radius at 41 mm. Beyond the original ±6 mm footprint,
            // each receding wall extends 4 mm × 1.6 × tan(|tau|) in its matching view.
            let row = (field.radialBins / 2) * field.angularBins
            let center = top ? field.angularBins / 4 : 0
            let step = 2 * Double.pi / Double(field.angularBins)
            for view in 0...1 {
                var left = [Float](), right = [Float]()
                for offset in 0..<(field.angularBins / 12) {
                    let distance = 41 * sin((Double(offset) + 0.5) * step)
                    guard distance > 6 else { continue }
                    let a = (center + offset) % field.angularBins
                    let b = (center - offset - 1 + field.angularBins) % field.angularBins
                    left.append(anim.patternWeights[Int(anim.patternIndex[row + a])][7 - view])
                    right.append(anim.patternWeights[Int(anim.patternIndex[row + b])][view])
                }
                let tau = abs(StereoViewPreset.continuousFullBand8.viewAnglesDeg[view])
                let expected = 4 * 1.6 * tan(tau * .pi / 180)
                let width = Double(left.filter { $0 > 0 }.count) * 41 * step
                #expect(abs(width - expected) < 0.3)
                #expect(left == right)
            }
        }
    }

    @Test func continuousFullBand8EliminatesMidAngleBlackoutStepsAndDarkEscape() throws {
        // 1. Verify 4.45T ultra-deep UV dark field & full-gamut boundary carriers (15.20T, 5.60T) pass RLL + 16-variant DC lock.
        var lp = bd_lock_params_default()
        let planner = try #require(bd_planner_create(&lp, 1))
        defer { bd_planner_destroy(planner) }

        var user = [UInt8](repeating: 0, count: Int(BD_CLUSTER_USER))
        for (idx, periodT) in [4.45, 5.60, 15.20].enumerated() {
            let psn: UInt32 = 0x0012_0000 + UInt32(idx * 32)
            let stats = bd_synthesize_uniform_cluster(planner, psn, 0, periodT * BD.channelBitLengthNm / 1000.0, 0, 4, &user)
            #expect(stats.ok == 1 && stats.nonrobust == 0)
            let res = analyzeSynthesizedCluster(user: user, psn: psn, targetPeriodT: periodT)
            #expect(res.rllValid)
            #expect(res.endPreDiffs.allSatisfy { $0 == 0 }, "\(periodT)T must have 0 End/Pre diffs")
            #expect(res.fourierEffOf2OverPi >= 0.88, "\(periodT)T Fourier eff must be >= 88% (got \(res.fourierEffOf2OverPi * 100)%)")
        }

        // 2. Verify optical flatness (no mid-angle dark gap) & smooth monotonic parallax across [-5°, +25°].
        let resp = GratingCodebook.continuousFullBandStereoResponse(illuminant: .whiteFlashlight)
        let taus = StereoViewPreset.continuousFullBand8.viewAnglesDeg
        var prevMeanTau = -100.0
        var minLum = Double.infinity
        var maxLum = 0.0
        for (idx, pose) in resp.posesDeg.enumerated() where pose >= -5.0 && pose <= 25.0 {
            let row = resp.response[idx].map(Double.init)
            let lum = row.reduce(0, +) / Double(row.count)
            minLum = min(minLum, lum)
            maxLum = max(maxLum, lum)
            let meanTau = zip(row, taus).reduce(0) { $0 + $1.0 * $1.1 } / max(1e-9, row.reduce(0, +))
            #expect(meanTau >= prevMeanTau - 0.05, "mean view angle must glide monotonically at \(pose)°")
            prevMeanTau = meanTau
        }
        #expect(minLum > maxLum * 0.90, "luminance across [-5°, +25°] must stay gap-free (>90% of peak; min=\(minLum), max=\(maxLum))")

        // 3. End-to-end projection + ISO cluster synthesis with 4.45T dark & unwarped full-gamut carriers
        //    (zero ±20°/34°/43°/50° radial drop-off cliffs, 100% carrier survival around all 360°).
        var project = DiscProject.trueStereoShowcase(
            preset: .cmcmagBA5,
            shearTrimDeg: -3.0,
            viewPreset: .continuousFullBand8
        )
        project.discSpan = .lab
        let field = AnimationComposer.compose(project, options: .init(radialBins: 120, angularBins: 720, rasterSize: 384))
        let anim = try #require(field.animation)
        #expect(anim.frameCount == 8)
        #expect(anim.carriers.count == 8)
        #expect(anim.usesContinuousTrellis)
        #expect(anim.disableStereoCosineWarp)
        #expect(!anim.noAliasCosineWarp)
        #expect(abs(anim.trellisDarkPeriodUm - 4.45 * BD.channelBitLengthNm / 1000.0) < 1e-6)
        #expect(abs(anim.carriers.first!.periodUm - 15.20 * BD.channelBitLengthNm / 1000.0) < 1e-6)
        #expect(abs(anim.carriers.last!.periodUm - 5.60 * BD.channelBitLengthNm / 1000.0) < 1e-6)

        let writer = try HybridISOWriter(project: project, field: field)
        let stream = writer.makeClusterStream()
        let batch = try #require(try stream.nextBatch(maxClusters: 4))
        let cluster2 = Array(batch.data[(2 * BD.payloadBytesPerCluster)..<(3 * BD.payloadBytesPerCluster)])
        let psn2 = UInt32(BD.firstLayer0PSN + 2 * BD.sectorsPerCluster)
        var rows2 = [UInt8](repeating: 0, count: Int(BD_FRAMES * BD_FRAME_BYTES))
        bd_ecc_cluster(cluster2, psn2, 0, &rows2)

        let initSt = bd_initial_state()
        var st0 = initSt
        var cbs0 = [UInt8](repeating: 0, count: Int(BD_RUB_CBS))
        _ = bd_modulate_cluster(rows2, &st0, 0, &cbs0, nil)
        var cbsV = [UInt8](repeating: 0, count: Int(BD_RUB_CBS))
        let checkStart = Int(BD_FRAME_CBS)
        let checkEnd = Int(BD_DESIGN_FRAMES * BD_FRAME_CBS) - 12
        for code: UInt32 in [0, 1, 4, 5, 8, 9, 12, 13] {
            var stV = initSt
            _ = bd_modulate_cluster(rows2, &stV, code, &cbsV, nil)
            var l1 = Int(initSt.level), l2 = Int(initSt.level)
            var diff = 0
            for n in 0..<checkEnd {
                if cbs0[n] != 0 { l1 = -l1 }
                if cbsV[n] != 0 { l2 = -l2 }
                if n >= checkStart && l1 != l2 { diff += 1 }
            }
            #expect(diff == 0, "continuousFullBand8 ISO cluster variant \(code) must have 0 diffs (got \(diff))")
        }
    }

    @Test func continuousFullBand8PerLayerSpectralTintPreservesBoundsAndSeparatesBands() throws {
        // Verify every spectral tint profile sums to 1.0 and stays non-negative.
        for tint in LayerSpectralTint.allCases {
            let p = tint.fullBand8Profile
            #expect(p.count == 8)
            #expect(p.allSatisfy { $0 >= 0 })
            #expect(abs(p.reduce(0, +) - 1.0) < 1e-6)
        }

        // Two spatially distinct 3D layers: Crimson at 12:00 and Electric Blue at 6:00.
        let redLayer = DiscLayer(
            name: "Crimson Top",
            content: .model3D(ShapeLibrary.uvSphere(radius: 1, rings: 10, segments: 18)),
            radiusMm: 41, angleDeg: 90, scale: 8, depthScale: 1.0,
            spectralTint: .crimson
        )
        let blueLayer = DiscLayer(
            name: "Electric Blue Bottom",
            content: .model3D(ShapeLibrary.uvSphere(radius: 1, rings: 10, segments: 18)),
            radiusMm: 41, angleDeg: 270, scale: 8, depthScale: 1.0,
            spectralTint: .electricBlue
        )
        let project = DiscProject(
            title: "TINT_TEST",
            layers: [redLayer, blueLayer],
            discSpan: .lab,
            renderStyle: .stereoParallax3D,
            stereoViewPreset: .continuousFullBand8,
            stereoProjectionMode: .uprightTopArc
        )

        // Round-trip spectralTint through ProjectStore.
        let tmp = FileManager.default.temporaryDirectory
            .appending(path: "tint-roundtrip-\(UUID().uuidString).holodisc", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try ProjectStore.save(project, to: tmp)
        let loaded = try ProjectStore.load(from: tmp).project
        #expect(loaded.layers.count == 2)
        #expect(loaded.layers[0].spectralTint == .crimson)
        #expect(loaded.layers[1].spectralTint == .electricBlue)

        // Compose stereo field and verify crimson weighs long carriers while electricBlue weighs short carriers.
        let field = AnimationComposer.compose(loaded, options: .init(radialBins: 80, angularBins: 360, rasterSize: 256))
        let anim = try #require(field.animation)
        for w in anim.patternWeights {
            #expect(w.reduce(0, +) <= 1.0001, "pattern weights must never exceed 1.0 area budget")
        }

        var redWeighted = 0.0, redEnergy = 0.0
        var blueWeighted = 0.0, blueEnergy = 0.0
        for c in 0..<field.layerIndex.count {
            let pid = Int(anim.patternIndex[c])
            guard pid > 0 else { continue }
            let w = anim.patternWeights[pid]
            let s = Double(w.reduce(0, +))
            guard s > 1e-4 else { continue }
            let weightedIdx = zip(w.indices, w).reduce(0.0) { $0 + Double($1.0) * Double($1.1) }
            if field.layerIndex[c] == 0 {
                #expect(w[5] == 0 && w[6] == 0 && w[7] == 0, "crimson cells must zero out short blue carriers")
                redWeighted += weightedIdx; redEnergy += s
            } else if field.layerIndex[c] == 1 {
                blueWeighted += weightedIdx; blueEnergy += s
            }
        }
        #expect(redEnergy > 1.0 && blueEnergy > 1.0)
        let redMean = redWeighted / redEnergy
        let blueMean = blueWeighted / blueEnergy
        #expect(redMean < 1.5, "crimson energy must concentrate on long carriers (got \(redMean))")
        #expect(blueMean > 3.5, "electricBlue energy must concentrate on short carriers (got \(blueMean))")
        #expect(blueMean - redMean > 2.2, "crimson and electricBlue must separate by >2.2 carrier rungs")
    }

    @Test func continuousFullBand8PrismCombsAndViewMaskedMotionPreserveBounds() throws {
        // Verify complementary even/odd prism combs are disjoint on alternating carriers.
        let solar = LayerSpectralTint.prismSolar.fullBand8Profile
        let nebula = LayerSpectralTint.prismNebula.fullBand8Profile
        for k in 0..<8 {
            if k % 2 == 0 {
                #expect(solar[k] > 0 && nebula[k] == 0)
            } else {
                #expect(nebula[k] > 0 && solar[k] == 0)
            }
        }

        // Two view-masked animated motion layers at the same spatial spot: pose A on view 0, pose B on view 7.
        let poseA = DiscLayer(
            name: "Wing Pose 0",
            content: .model3D(ShapeLibrary.uvSphere(radius: 1, rings: 8, segments: 14)),
            radiusMm: 41, angleDeg: 90, scale: 8, depthScale: 1.0,
            spectralTint: .prismMotion, stereoViewMask: 0x01
        )
        let poseB = DiscLayer(
            name: "Wing Pose 7",
            content: .model3D(ShapeLibrary.uvSphere(radius: 1, rings: 8, segments: 14)),
            radiusMm: 41, angleDeg: 90, scale: 8, depthScale: 1.0,
            spectralTint: .prismMotion, stereoViewMask: 0x80
        )
        let project = DiscProject(
            title: "PRISM_MOTION_TEST",
            layers: [poseA, poseB],
            discSpan: .lab,
            renderStyle: .stereoParallax3D,
            stereoViewPreset: .continuousFullBand8,
            stereoProjectionMode: .uprightTopArc
        )

        // Round-trip stereoViewMask and prismMotion through ProjectStore.
        let tmp = FileManager.default.temporaryDirectory
            .appending(path: "prism-motion-\(UUID().uuidString).holodisc", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try ProjectStore.save(project, to: tmp)
        let loaded = try ProjectStore.load(from: tmp).project
        #expect(loaded.layers[0].spectralTint == .prismMotion)
        #expect(loaded.layers[0].stereoViewMask == 0x01)
        #expect(loaded.layers[1].stereoViewMask == 0x80)

        let field = AnimationComposer.compose(loaded, options: .init(radialBins: 64, angularBins: 360, rasterSize: 220))
        let anim = try #require(field.animation)
        var foundBoosted = false
        for w in anim.patternWeights.dropFirst() {
            #expect(w.reduce(0, +) <= 1.0001)
            // Views 1..6 must remain completely dark because neither mask enables them.
            for mid in 1...6 {
                #expect(w[mid] == 0, "unmasked intermediate view \(mid) must remain zero")
            }
            if w[0] > 0.25 && w[7] > 0.25 { foundBoosted = true }
        }
        #expect(foundBoosted, "prismMotion view-masked poses should concentrate weight >0.25 into views 0 and 7")
    }

    @Test func continuousFullBand8DenseMultiTintDeepParallaxNeverOverflowsUInt16() throws {
        // Dense 5-tint, 20mm-deep parallax scene: previously overflowed UInt16.max pattern IDs at r~40mm
        // and left the outer disc blank. Effective post-tint quantization must cover the full 24..58mm band.
        let tints: [LayerSpectralTint] = [.neutral, .prismSolar, .prismNebula, .prismSpectrum, .warmGold]
        let zOffsets: [Double] = [-10.0, -5.0, 0.0, 5.0, 10.0]
        var layers: [DiscLayer] = []
        for i in 0..<5 {
            layers.append(DiscLayer(
                name: "Deep Ring \(i)",
                content: .model3D(ShapeLibrary.uvSphere(radius: 1, rings: 12, segments: 18)),
                radiusMm: 41, angleDeg: Double(i) * 24, scale: 16, depthScale: 1.0, zOffsetMm: zOffsets[i],
                spectralTint: tints[i], repeatCount: 12, symmetryMode: .radial, fillMode: .ring
            ))
        }
        let project = DiscProject(
            title: "DEEP_MULTI_TINT_OVERFLOW_GUARD",
            layers: layers,
            discSpan: .full,
            renderStyle: .stereoParallax3D,
            stereoViewPreset: .continuousFullBand8,
            stereoProjectionMode: .uprightTopArc
        )
        let field = MultiviewProjector.project(project, options: .init(radialBins: 180, angularBins: 720, rasterSize: 480))
        let anim = try #require(field.animation)
        #expect(anim.patternWeights.count < Int(UInt16.max), "pattern table must stay cleanly below UInt16.max")
        let outer = try #require(field.activeOuterRadiusMm())
        #expect(outer >= 54.0, "outer disc must not be truncated by pattern overflow (got activeOuter=\(outer) mm)")
    }
}
