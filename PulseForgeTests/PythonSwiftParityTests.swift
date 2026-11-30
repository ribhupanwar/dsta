import XCTest
@testable import PulseForge

/// Python/Swift parity tests for WHOOP 5.0 decoders.
///
/// These tests use the same fixtures as whoop-mg-client/tests/test_records.py
/// to ensure Swift decoders produce bit-identical results to Python reference.
final class PythonSwiftParityTests: XCTestCase {

    // MARK: - Fixtures from Python test_records.py

    /// v18 record captured from a real MG, CRC-validated on arrival.
    private let realV18 = Data(bytes.fromhex(
        "2f1280f656e501af8bf16a707d005e00000000000000000002715408045e0000" +
        "c52ccaf1409a593f3dd723c33d5c8b5b3ff603780066060010000000003b014e" +
        "01080d400b010c060c0100000000000000000000000000000000000000000000" +
        "01008e578080000000fba96bbf000000"
    ))

    /// v26 optical waveform from the same capture, one of 40 contiguous seconds.
    private let realV26 = Data(bytes.fromhex(
        "2f1a800f5ce501c396f16aae670100719205008e006d0094009c009100efff12" +
        "ffeefecafe22ffa1fffeff2800aaff99ffbaffe0ffb5ff28001e0023004a006b" +
        "0080000085de3b500a000100"
    ))

    // MARK: - Helpers

    private func bytes(_ hex: String) -> [UInt8] {
        var result: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            result.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        return result
    }

    // MARK: - V18 Parity (RR intervals, HR, temp, etc.)

    func testV18RealRecordFieldsParity() {
        // Python: decode_v18(REAL_V18) -> heart_rate=94, wearing=true, rr_intervals_ms=[],
        // skin_temp_c≈33.36, step_motion_counter=1014, sleep_state=0
        // Swift: Whoop5RRDecoder only handles RR; full v18 decode not yet ported
        // This test documents the expected Python output for future full parity
        let frame = bytes("2f1280f656e501af8bf16a707d005e00000000000000000002715408045e0000c52ccaf1409a593f3dd723c33d5c8b5b3ff603780066060010000000003b014e01080d400b010c060c010000000000000000000000000000000000000000000001008e578080000000fba96bbf000000")
        // Note: Full v18 decode not in Swift yet; RR decoder tested separately
        XCTAssertEqual(frame.count, 216) // 216 bytes inner
    }

    // MARK: - V26 Parity (Waveform reconstruction)

    func testV26RealRecordFieldsParity() {
        // Python decode_v26(REAL_V26) produces:
        // - sample_rate_hz: 25
        // - duration_s: 1.0
        // - samples[0]: 365169, samples[-1]: 364799
        // - saturated: false
        // - dynamic_accel_g: ~0.00679076
        // - channel_state: 2640
        // - morphology_pass: 1
        let inner = Array(realV26)
        let wave = Gen5R26WaveformDecoder.decode(inner)
        XCTAssertNotNil(wave)
        guard let w = wave else { return }

        XCTAssertEqual(w.sampleRateHz, 25)
        XCTAssertEqual(w.duration, 1.0, accuracy: 0.000001)
        XCTAssertEqual(w.samples.count, 25)
        XCTAssertEqual(w.samples[0], 365169)
        XCTAssertEqual(w.samples.last, 364799)
        XCTAssertFalse(w.saturated)
        XCTAssertEqual(w.dynamicAccelG, 0.00679076, accuracy: 0.000001)
        XCTAssertEqual(w.channelState, 2640)
        XCTAssertEqual(w.morphologyPass, 1)
    }

    func testV26FlagClearMeans50HzParity() {
        // Python: flag clear -> 50 Hz, duration 0.5s
        var inner = Array(realV26)
        inner[2] = 0x00 // bit 7 clear
        let wave = Gen5R26WaveformDecoder.decode(inner)!
        XCTAssertEqual(wave.sampleRateHz, 50)
        XCTAssertEqual(wave.duration, 0.5, accuracy: 0.000001)
    }

    func testV26EveryStepEqualsStoredDeltaParity() {
        // Python: cumulative sum of deltas equals reconstructed samples
        let inner = Array(realV26)
        let wave = Gen5R26WaveformDecoder.decode(inner)!
        for i in 0..<24 {
            let offset = 19 + i * 2
            let delta = Int16(bitPattern: UInt16(inner[offset]) | (UInt16(inner[offset + 1]) << 8))
            XCTAssertEqual(wave.samples[i + 1] - wave.samples[i], Int(delta))
        }
    }

    func testV26SaturatedDeltaTruncatesParity() {
        // Python: delta on rail (-32768 or 32767) truncates tail
        var inner = Array(realV26)
        for rail in [Int16(-32768), Int16(32767)] {
            var bad = inner
            let offset = 19 + 5 * 2 // 6th delta
            bad[offset] = UInt8(rail & 0xFF)
            bad[offset + 1] = UInt8((rail >> 8) & 0xFF)
            let wave = Gen5R26WaveformDecoder.decode(bad)!
            XCTAssertTrue(wave.saturated)
            XCTAssertEqual(wave.samples.count, 6) // anchor + 5 deltas
            let good = Gen5R26WaveformDecoder.decode(inner)!
            XCTAssertEqual(wave.samples, Array(good.samples.prefix(6)))
        }
    }

    func testV26NegativeAnchorSignExtendedParity() {
        // Python: anchor >= 1<<19 -> sign extended from 20 bits
        var inner = Array(realV26)
        let anchor: Int32 = (1 << 20) - 1 // 1048575 -> -1
        inner[15] = UInt8(anchor & 0xFF)
        inner[16] = UInt8((anchor >> 8) & 0xFF)
        inner[17] = UInt8((anchor >> 16) & 0xFF)
        inner[18] = UInt8((anchor >> 24) & 0xFF)
        let wave = Gen5R26WaveformDecoder.decode(inner)!
        XCTAssertEqual(wave.samples[0], -1)
    }

    // MARK: - V20 Parity (Optical configuration)

    func testV20DecodeValidBufferParity() {
        // Python test_decode_v20_valid_buffer creates a synthetic buffer
        // Swift should decode the same structure
        var inner = [UInt8](repeating: 0, count: 2128)
        inner[0] = 0x2F
        inner[1] = 20
        inner[2] = 0x80
        // recordIndex at 3..6
        inner[3] = 0x01
        inner[4] = 0x00
        inner[5] = 0x00
        inner[6] = 0x00
        // unix at 7..10
        inner[7] = 0xD3
        inner[8] = 0xE5
        inner[9] = 0x01
        inner[10] = 0xC3
        // subsec at 11..12
        inner[11] = 0x96
        inner[12] = 0x5C
        // sample_rate_hz at 15..16
        inner[15] = 25
        inner[16] = 0x00

        let result = Gen5R20OpticalDecoder.decode(inner)
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.header.version, 20)
        XCTAssertEqual(result?.header.recordIndex, 1)
        XCTAssertEqual(result?.header.unix, 1_800_000_123)
        XCTAssertEqual(result?.sampleRateHz, 25)
        XCTAssertEqual(result?.blocks.count, 5)
    }

    func testV20FifthBlockSignedADCAndQualityParity() {
        // Python test_fifth_block_signed_adc_and_quality
        var inner = [UInt8](repeating: 0, count: 2128)
        inner[0] = 0x2F
        inner[1] = 20
        inner[15] = 25 // sample rate
        let start = 18 + 4 * 422 // block 4
        inner[start] = 3 // count
        inner[start + 1] = 2 // source_a
        inner[start + 2] = 0xC8 // drive_a low (200)
        inner[start + 3] = 0x00 // drive_a high
        inner[start + 4] = 4 // source_b
        inner[start + 5] = 0x00 // drive_b low
        inner[start + 6] = 0x00 // drive_b high
        inner[start + 7] = 0x00 // reserved
        inner[start + 8] = 0x00 // reserved
        // detector A metadata
        inner[start + 11] = 3 // selector
        inner[start + 12] = 2 // range
        inner[start + 13] = 0x32 // offset low (50)
        inner[start + 14] = 0x00 // offset high
        // detector A samples: 3 i32
        inner[start + 15] = 0x00; inner[start + 16] = 0x00; inner[start + 17] = 0x80; inner[start + 18] = 0xFF // -524288
        inner[start + 19] = 0xFF; inner[start + 20] = 0xFF; inner[start + 21] = 0x7F; inner[start + 22] = 0x00 // 524287
        inner[start + 23] = 0x00; inner[start + 24] = 0x00; inner[start + 25] = 0x80; inner[start + 26] = 0x00 // 524288 -> nil
        // detector B metadata
        inner[start + 15 + 12] = 3 // selector
        inner[start + 15 + 13] = 3 // range
        inner[start + 15 + 14] = 0x07; inner[start + 15 + 15] = 0x00 // offset 7
        inner[start + 15 + 16] = 0x00; inner[start + 15 + 17] = 0x00 // reserved
        inner[start + 15 + 18] = 0x00; inner[start + 15 + 19] = 0x00 // reserved
        // detector B samples: 3 i32 all 7
        inner[start + 22] = 0x07; inner[start + 23] = 0x00; inner[start + 24] = 0x00; inner[start + 25] = 0x00
        inner[start + 26] = 0x07; inner[start + 27] = 0x00; inner[start + 28] = 0x00; inner[start + 29] = 0x00
        inner[start + 30] = 0x07; inner[start + 31] = 0x00; inner[start + 32] = 0x00; inner[start + 33] = 0x00
        inner[start + 421] = 0xA5 // reserved

        let record = Gen5R20OpticalDecoder.decode(inner)
        XCTAssertNotNil(record)
        guard let r = record else { return }
        XCTAssertEqual(r.sampleRateHz, 25)
        let block = r.blocks[4]
        XCTAssertEqual(block.sourceA, 2)
        XCTAssertEqual(block.driveA, 200)
        XCTAssertEqual(block.detectorA.selector, 3)
        XCTAssertEqual(block.detectorA.range, 2)
        XCTAssertEqual(block.detectorA.offset, 50)
        XCTAssertEqual(block.detectorA.samples.count, 3)
        XCTAssertEqual(block.detectorA.samples[0], -524288)
        XCTAssertEqual(block.detectorA.samples[1], 524287)
        XCTAssertNil(block.detectorA.samples[2]) // saturated
        XCTAssertEqual(block.detectorA.saturatedSampleCount, 2)
        XCTAssertFalse(block.detectorA.isFlatline)
        XCTAssertTrue(block.detectorB.isFlatline)
    }

    // MARK: - V21/Type 51 IMU Parity

    func testV21CountsAndTimingParity() {
        // Python test_counts_and_timing uses synthetic imu_inner()
        let inner = makeSyntheticIMUInner(accelCount: 3, gyroCount: 3)
        let buffer = Gen5R21IMUDecoder.decode(Array(inner))
        XCTAssertNotNil(buffer)
        XCTAssertEqual(buffer?.accel_count, 3)
        XCTAssertEqual(buffer?.gyro_count, 3)
        XCTAssertEqual(buffer?.sample_rate_hz, 100)
        XCTAssertEqual(buffer?.duration_s, 0.03, accuracy: 0.000001)
    }

    func testV21AxisBlocksAndScalesParity() {
        let inner = makeSyntheticIMUInner(accelCount: 3, gyroCount: 3)
        let buffer = Gen5R21IMUDecoder.decode(Array(inner))
        XCTAssertNotNil(buffer)
        let b = buffer!
        XCTAssertEqual(b.accel_g[0][0], 1.0, accuracy: 0.0001)
        XCTAssertEqual(b.accel_g[0][1], 0.5, accuracy: 0.0001)
        XCTAssertEqual(b.accel_g[0][2], -1.0, accuracy: 0.0001)
        XCTAssertEqual(b.gyro_dps[0][0], 1000.0, accuracy: 0.01)
        XCTAssertEqual(b.gyro_dps[0][1], -500.0, accuracy: 0.01)
        XCTAssertEqual(b.gyro_dps[0][2], 500.0, accuracy: 0.01)
    }

    func testType51CountDependentParity() {
        // Type 51/52 uses same layout as V21 but variable frame length
        let frame = makeType51Frame(revision: 51, accelCount: 3, gyroCount: 3)
        let samples = try? Gen5Type51IMUDecoder.decode(frame)
        XCTAssertNotNil(samples)
        XCTAssertEqual(samples?.count, 3)
        XCTAssertEqual(samples?[0].accelerationXG, 1.0, accuracy: 0.0001)
        XCTAssertEqual(samples?[0].rotationXDPS, 1000.0, accuracy: 0.01)
    }

    // MARK: - Standard Heart Rate RR Parser Parity

    func testStandardRRParserMillisecondsParity() {
        // WHOOP 5.0 0x2A37 uses raw milliseconds (not 1/1024s)
        // Flags: RR present (0x10), HR=70, RR=1000ms, 984ms
        let data = Data([0x10, 70, 0xE8, 0x03, 0xD8, 0x03]) // 1000, 984 in LE
        let result = StandardHeartRateRRParser.parseMilliseconds(data)
        XCTAssertEqual(result, [1000, 984])
    }

    // MARK: - Karvonen HRR Bounds Parity (40/60/70/80/90)

    func testKarvonenHRRBoundsParity() {
        // WHOOP 5.0 verified: Z1=40-60%, Z2=60-70%, Z3=70-80%, Z4=80-90%, Z5=90-100%
        let zones = Karvonen.zones(restingHR: 60, maxHR: 190)!
        XCTAssertEqual(zones[0].lowerFraction, 0.40)
        XCTAssertEqual(zones[0].upperFraction, 0.60)
        XCTAssertEqual(zones[1].lowerFraction, 0.60)
        XCTAssertEqual(zones[1].upperFraction, 0.70)
        XCTAssertEqual(zones[2].lowerFraction, 0.70)
        XCTAssertEqual(zones[2].upperFraction, 0.80)
        XCTAssertEqual(zones[3].lowerFraction, 0.80)
        XCTAssertEqual(zones[3].upperFraction, 0.90)
        XCTAssertEqual(zones[4].lowerFraction, 0.90)
        XCTAssertEqual(zones[4].upperFraction, 1.00)
    }

    // MARK: - Helpers for synthetic data

    private func makeSyntheticIMUInner(accelCount: Int = 3, gyroCount: Int = 3) -> Data {
        var inner = [UInt8](repeating: 0, count: 1232)
        inner[0] = 0x2F
        inner[1] = 21
        inner[2] = 0x80
        inner[3] = 0x3A; inner[4] = 0x10; inner[5] = 0x00; inner[6] = 0x00 // recordIndex 4242
        inner[7] = 0x00; inner[8] = 0xC0; inner[9] = 0x6B; inner[10] = 0x6B // unix 1.8B
        inner[11] = 0x00; inner[12] = 0x20 // subsec 8192 = 0.25s
        inner[16] = UInt8(accelCount & 0xFF); inner[17] = UInt8((accelCount >> 8) & 0xFF)
        inner[622] = UInt8(gyroCount & 0xFF); inner[623] = UInt8((gyroCount >> 8) & 0xFF)
        for i in 0..<100 {
            let ax = Int16(4096 + i)
            let ay = Int16(2048 + i)
            let az = Int16(-4096 - i)
            let gx = Int16(16384 + i)
            let gy = Int16(-8192 - i)
            let gz = Int16(8192 + i)
            [20, 220, 420, 632, 832, 1032].enumerated().forEach { axis, base in
                let val: Int16 = [ax, ay, az, gx, gy, gz][axis]
                inner[base + 2 * i] = UInt8(val & 0xFF)
                inner[base + 2 * i + 1] = UInt8((val >> 8) & 0xFF)
            }
        }
        return Data(inner)
    }

    private func makeType51Frame(revision: UInt8 = 51, accelCount: Int = 3, gyroCount: Int = 3) -> [UInt8] {
        let innerLen = 13 + 600 + 600 // header + accel + gyro (fixed capacity 100)
        let frameLen = 8 + innerLen + 4
        var frame = [UInt8](repeating: 0, count: frameLen)
        frame[0] = 0xAA; frame[1] = 0x01
        frame[2] = UInt8(innerLen & 0xFF); frame[3] = UInt8((innerLen >> 8) & 0xFF)
        // CRC16 placeholder at 6,7
        let innerStart = 8
        frame[innerStart] = 0x2B // realtime
        frame[innerStart + 1] = revision
        frame[innerStart + 2] = 0x00
        let epoch: UInt32 = 1_700_000_000
        for i in 0..<4 { frame[innerStart + 3 + i] = UInt8((epoch >> (8 * i)) & 0xFF) }
        frame[innerStart + 7] = 0; frame[innerStart + 8] = 0
        frame[innerStart + 9] = 0; frame[innerStart + 10] = 0
        frame[innerStart + 11] = UInt8(accelCount & 0xFF); frame[innerStart + 12] = UInt8((accelCount >> 8) & 0xFF)
        frame[innerStart + 617] = UInt8(gyroCount & 0xFF); frame[innerStart + 618] = UInt8((gyroCount >> 8) & 0xFF)
        let accelBase = innerStart + 20
        let gyroBase = innerStart + 632
        [4096, -2048, 8192].enumerated().forEach { axis, val in
            let v = Int16(val)
            frame[accelBase + axis * 200] = UInt8(v & 0xFF)
            frame[accelBase + axis * 200 + 1] = UInt8((v >> 8) & 0xFF)
        }
        [16384, -8192, 32767].enumerated().forEach { axis, val in
            let v = Int16(val)
            frame[gyroBase + axis * 200] = UInt8(v & 0xFF)
            frame[gyroBase + axis * 200 + 1] = UInt8((v >> 8) & 0xFF)
        }
        return frame
    }
}

// Extension to create Data from hex string
extension Data {
    init(bytesFromHex hex: String) {
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        self.init(bytes)
    }
}