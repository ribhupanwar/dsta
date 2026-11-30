import XCTest
@testable import PulseForge

final class Gen5R26WaveformDecoderTests: XCTestCase {
    private func makeValidInner() -> [UInt8] {
        var inner = [UInt8](repeating: 0, count: Gen5R26WaveformDecoder.INNER_LEN)
        inner[0] = 0x2F
        inner[1] = 26
        inner[2] = 0x80 // 25 Hz (bit 7 set)
        // recordIndex at 3..6
        inner[3] = 0xE7
        inner[4] = 0x0F
        inner[5] = 0x5C
        inner[6] = 0x01
        // unix at 7..10
        inner[7] = 0x3B
        inner[8] = 0xE5
        inner[9] = 0x01
        inner[10] = 0xC3
        // subsec at 11..12
        inner[11] = 0xE6
        inner[12] = 0x67

        // Anchor at 15..18 (20-bit, ~365169)
        let anchor: Int32 = 365169
        inner[15] = UInt8(anchor & 0xFF)
        inner[16] = UInt8((anchor >> 8) & 0xFF)
        inner[17] = UInt8((anchor >> 16) & 0xFF)
        inner[18] = UInt8((anchor >> 24) & 0xFF)

        // 24 deltas at 19..66
        let deltas: [Int16] = [
            0x0071, 0x0092, 0x0005, 0x008E, 0x006D, 0x0094, 0x009C, 0x0091,
            0x00EF, 0xFF12, 0xFFFE, 0xFFEE, 0xFFCA, 0xFFFE, 0xFF22, 0xFFA1,
            0xFFFE, 0xFF28, 0x00AA, 0xFF99, 0xFFBA, 0xFFFE, 0xFFE0, 0xFFB5
        ]
        for (i, delta) in deltas.enumerated() {
            let offset = 19 + i * 2
            inner[offset] = UInt8(delta & 0xFF)
            inner[offset + 1] = UInt8((delta >> 8) & 0xFF)
        }

        // Dynamic accel at 67..70 (float32 ~0.00679076)
        let accelBits = Float(0.00679076).bitPattern
        inner[67] = UInt8(accelBits & 0xFF)
        inner[68] = UInt8((accelBits >> 8) & 0xFF)
        inner[69] = UInt8((accelBits >> 16) & 0xFF)
        inner[70] = UInt8((accelBits >> 24) & 0xFF)

        // Channel state at 71..72
        inner[71] = 0x30
        inner[72] = 0x0A

        // Morphology pass at 73
        inner[73] = 1

        return inner
    }

    func testRealRecordFields() throws {
        let inner = makeValidInner()
        let wave = Gen5R26WaveformDecoder.decode(inner)
        XCTAssertNotNil(wave)
        guard let w = wave else { return }

        XCTAssertEqual(w.header.version, 26)
        XCTAssertEqual(w.header.unix, 1_794_217_667)
        XCTAssertEqual(w.header.recordIndex, 31_808_527)
        XCTAssertEqual(w.header.subsecQ15, 26542)
        XCTAssertEqual(w.sampleRateHz, 25)
        XCTAssertFalse(w.saturated)
        XCTAssertEqual(w.samples.count, Gen5R26WaveformDecoder.SAMPLE_COUNT)
        XCTAssertEqual(w.samples[0], 365169)
        XCTAssertEqual(w.samples.last, 364799)
        XCTAssertEqual(w.dynamicAccelG, 0.00679076, accuracy: 0.000001)
        XCTAssertEqual(w.channelState, 2640)
        XCTAssertEqual(w.morphologyPass, 1)
    }

    func testOneRecordIsExactlyOneSecondAt25Hz() {
        let inner = makeValidInner()
        let wave = Gen5R26WaveformDecoder.decode(inner)!
        XCTAssertEqual(wave.duration, 1.0, accuracy: 0.000001)
    }

    func testFlagClearMeans50HzAndHalfSecond() {
        var inner = makeValidInner()
        inner[2] = 0x00 // bit 7 clear = 50 Hz
        let wave = Gen5R26WaveformDecoder.decode(inner)!
        XCTAssertEqual(wave.sampleRateHz, 50)
        XCTAssertEqual(wave.duration, 0.5, accuracy: 0.000001)
    }

    func testEveryStepEqualsStoredDelta() {
        let inner = makeValidInner()
        let wave = Gen5R26WaveformDecoder.decode(inner)!
        for i in 0..<Gen5R26WaveformDecoder.DELTA_COUNT {
            let offset = Gen5R26WaveformDecoder.DELTA_OFFSET + i * 2
            let delta = Int16(bitPattern: UInt16(inner[offset]) | (UInt16(inner[offset + 1]) << 8))
            XCTAssertEqual(wave.samples[i + 1] - wave.samples[i], Int(delta))
        }
    }

    func testDeltasAreNotTheSamples() {
        let inner = makeValidInner()
        let wave = Gen5R26WaveformDecoder.decode(inner)!
        // Raw deltas are small; reconstructed samples are ~365k
        XCTAssertGreaterThan(wave.samples.min() ?? 0, 300000)
        let rawDeltas = stride(from: 19, to: 19 + 48, by: 2).map { offset in
            Int16(bitPattern: UInt16(inner[offset]) | (UInt16(inner[offset + 1]) << 8))
        }
        XCTAssertLessThan(rawDeltas.map { abs($0) }.max() ?? 0, 1000)
        // The reconstructed samples are NOT the raw deltas
        XCTAssertNotEqual(Array(wave.samples.dropFirst()), rawDeltas.map { Int($0) })
    }

    func testNegativeAnchorSignExtendedFrom20Bits() {
        var inner = makeValidInner()
        // Set anchor to (1<<20) - 1 = 1048575 -> sign extended = -1
        let anchor: Int32 = (1 << 20) - 1
        inner[15] = UInt8(anchor & 0xFF)
        inner[16] = UInt8((anchor >> 8) & 0xFF)
        inner[17] = UInt8((anchor >> 16) & 0xFF)
        inner[18] = UInt8((anchor >> 24) & 0xFF)
        let wave = Gen5R26WaveformDecoder.decode(inner)!
        XCTAssertEqual(wave.samples[0], -1)
    }

    func testPositiveAnchorBelowSignBitUnchanged() {
        var inner = makeValidInner()
        // Anchor = (1<<19) - 1 = 524287 (below sign bit)
        let anchor: Int32 = (1 << 19) - 1
        inner[15] = UInt8(anchor & 0xFF)
        inner[16] = UInt8((anchor >> 8) & 0xFF)
        inner[17] = UInt8((anchor >> 16) & 0xFF)
        inner[18] = UInt8((anchor >> 24) & 0xFF)
        let wave = Gen5R26WaveformDecoder.decode(inner)!
        XCTAssertEqual(wave.samples[0], 524287)
    }

    func testSaturatedDeltaTruncatesPoisonedTail() {
        var inner = makeValidInner()
        for rail in [Int16(-32768), Int16(32767)] {
            withSubTest(rail: rail) {
                var bad = inner
                let offset = Gen5R26WaveformDecoder.DELTA_OFFSET + 5 * 2 // 6th delta
                bad[offset] = UInt8(rail & 0xFF)
                bad[offset + 1] = UInt8((rail >> 8) & 0xFF)
                let wave = Gen5R26WaveformDecoder.decode(bad)!
                XCTAssertTrue(wave.saturated)
                // Samples 0..5 survive (6 samples: anchor + 5 deltas)
                XCTAssertEqual(wave.samples.count, 6)
                let good = Gen5R26WaveformDecoder.decode(inner)!
                XCTAssertEqual(wave.samples, Array(good.samples.prefix(6)))
            }
        }
    }

    func testUnsaturatedRecordKeepsAllSamples() {
        let inner = makeValidInner()
        let wave = Gen5R26WaveformDecoder.decode(inner)!
        XCTAssertEqual(wave.samples.count, Gen5R26WaveformDecoder.SAMPLE_COUNT)
    }

    func testOutOfRangeAccelDroppedOnly() {
        var inner = makeValidInner()
        // Set accel to 99.0 (out of range)
        let accelBits = Float(99.0).bitPattern
        inner[67] = UInt8(accelBits & 0xFF)
        inner[68] = UInt8((accelBits >> 8) & 0xFF)
        inner[69] = UInt8((accelBits >> 16) & 0xFF)
        inner[70] = UInt8((accelBits >> 24) & 0xFF)
        let wave = Gen5R26WaveformDecoder.decode(inner)!
        XCTAssertNil(wave.dynamicAccelG)
        XCTAssertEqual(wave.samples.count, Gen5R26WaveformDecoder.SAMPLE_COUNT)
        XCTAssertEqual(wave.channelState, 2640)
    }

    func testWrongLengthRejected() {
        let inner = makeValidInner()
        XCTAssertNil(Gen5R26WaveformDecoder.decode(Array(inner.prefix(75))))
        XCTAssertNil(Gen5R26WaveformDecoder.decode(inner + [0x00]))
    }

    func testWrongVersionRejected() {
        var inner = makeValidInner()
        inner[1] = 18
        XCTAssertNil(Gen5R26WaveformDecoder.decode(inner))
    }

    func testNotHistoricalRejected() {
        var inner = makeValidInner()
        inner[0] = 0x28
        XCTAssertNil(Gen5R26WaveformDecoder.decode(inner))
    }
}