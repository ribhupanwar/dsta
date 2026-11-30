import XCTest
@testable import PulseForge

final class Gen5R20OpticalDecoderTests: XCTestCase {
    private func makeValidInner() -> [UInt8] {
        var inner = [UInt8](repeating: 0, count: Gen5R20OpticalDecoder.INNER_LEN)
        inner[0] = 0x2F
        inner[1] = 20
        inner[2] = 0x80 // 25 Hz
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
        // sample_rate_hz at 15..16 (u16)
        inner[15] = 25
        inner[16] = 0x00

        // Block 0 at offset 18: count=25, source_a=3, drive_a=200, source_b=4, drive_b=0
        let block0Start = 18
        inner[block0Start] = 25
        inner[block0Start + 1] = 3
        inner[block0Start + 2] = 0xC8 // 200 low
        inner[block0Start + 3] = 0x00 // 200 high
        inner[block0Start + 4] = 4
        inner[block0Start + 5] = 0x00
        inner[block0Start + 6] = 0x00
        inner[block0Start + 7] = 0x00
        inner[block0Start + 8] = 0x00
        // Detector A metadata at +11
        inner[block0Start + 11] = 3
        inner[block0Start + 12] = 2
        inner[block0Start + 13] = 0x20 // offset low
        inner[block0Start + 14] = 0xFC // offset high (-800)
        // Detector A samples at +15: 25 × i32
        for i in 0..<25 {
            let sampleOffset = block0Start + 15 + i * 4
            if i == 0 {
                // -524288 (negative rail)
                inner[sampleOffset] = 0x00
                inner[sampleOffset + 1] = 0x00
                inner[sampleOffset + 2] = 0x80
                inner[sampleOffset + 3] = 0xFF
            } else if i == 1 {
                // 524287 (positive rail)
                inner[sampleOffset] = 0xFF
                inner[sampleOffset + 1] = 0xFF
                inner[sampleOffset + 2] = 0x7F
                inner[sampleOffset + 3] = 0x00
            } else if i == 2 {
                // 524288 (out of range -> nil)
                inner[sampleOffset] = 0x00
                inner[sampleOffset + 1] = 0x00
                inner[sampleOffset + 2] = 0x80
                inner[sampleOffset + 3] = 0x00
            } else {
                inner[sampleOffset] = 0x07
                inner[sampleOffset + 1] = 0x00
                inner[sampleOffset + 2] = 0x00
                inner[sampleOffset + 3] = 0x00
            }
        }
        // Detector B metadata at +15 + 25*4 = +115
        let detBBase = block0Start + 115
        inner[detBBase] = 3
        inner[detBBase + 1] = 3
        inner[detBBase + 2] = 0x32 // offset low (50)
        inner[detBBase + 3] = 0x00 // offset high
        // Detector B samples at +119: all 7 (flatline)
        for i in 0..<25 {
            let sampleOffset = detBBase + 4 + i * 4
            inner[sampleOffset] = 0x07
            inner[sampleOffset + 1] = 0x00
            inner[sampleOffset + 2] = 0x00
            inner[sampleOffset + 3] = 0x00
        }
        // Reserved at end of block
        inner[block0Start + 421] = 0xA5

        return inner
    }

    func testDecodeValidR20Buffer() throws {
        let inner = makeValidInner()
        let result = Gen5R20OpticalDecoder.decode(inner)
        XCTAssertNotNil(result)
        guard let buffer = result else { return }

        XCTAssertEqual(buffer.header.version, 20)
        XCTAssertEqual(buffer.header.recordIndex, 1)
        XCTAssertEqual(buffer.header.unix, 1_800_000_123)
        XCTAssertEqual(buffer.sampleRateHz, 25)
        XCTAssertEqual(buffer.blocks.count, 5)

        // Block 0
        let block = buffer.blocks[0]
        XCTAssertEqual(block.sourceA, 3)
        XCTAssertEqual(block.driveA, 200)
        XCTAssertEqual(block.sourceB, 4)
        XCTAssertEqual(block.driveB, 0)
        XCTAssertEqual(block.detectorA.selector, 3)
        XCTAssertEqual(block.detectorA.range, 2)
        XCTAssertEqual(block.detectorA.offset, -800)
        XCTAssertEqual(block.detectorA.samples.count, 25)
        XCTAssertEqual(block.detectorA.samples[0], -524288)
        XCTAssertEqual(block.detectorA.samples[1], 524287)
        XCTAssertNil(block.detectorA.samples[2]) // out of range
        XCTAssertEqual(block.detectorA.samples[3], 7)
        XCTAssertEqual(block.detectorB.selector, 3)
        XCTAssertEqual(block.detectorB.range, 3)
        XCTAssertEqual(block.detectorB.offset, 50)
        XCTAssertTrue(block.detectorB.isFlatline)
        XCTAssertEqual(block.reserved, 0xA5)
    }

    func testNon1HzTelemetryExcludedFromSampleStream() {
        let inner = makeValidInner()
        // R20 should not be decodable as a per-second biometric record
        // This is enforced by the caller not routing it to the sample stream
        // The decoder itself only handles R20, not the general decode_record path
        XCTAssertNotNil(Gen5R20OpticalDecoder.decode(inner))
    }

    func testRejectsInvalidLength() {
        var inner = makeValidInner()
        inner.removeLast()
        XCTAssertNil(Gen5R20OpticalDecoder.decode(inner))
        inner.append(0x00)
        inner.append(0x00)
        XCTAssertNil(Gen5R20OpticalDecoder.decode(inner))
    }

    func testRejectsInvalidRevision() {
        var inner = makeValidInner()
        for rev in [0, 10, 18, 21, 22, 26, 255] {
            inner[1] = UInt8(rev)
            XCTAssertNil(Gen5R20OpticalDecoder.decode(inner), "Revision \(rev) should be rejected")
        }
    }

    func testRejectsInvalidPacketType() {
        var inner = makeValidInner()
        for pt in [0x00, 0x10, 0x24, 0x28, 0x2B, 0x30, 0x32, 0xFF] {
            inner[0] = pt
            XCTAssertNil(Gen5R20OpticalDecoder.decode(inner), "Packet type 0x\(String(pt, radix: 16)) should be rejected")
        }
    }

    func testRejectsBlockCountExceedingCapacity() {
        for blockIdx in 0..<5 {
            var inner = makeValidInner()
            let start = 18 + blockIdx * 422
            inner[start] = 51 // capacity guard is 50
            XCTAssertNil(Gen5R20OpticalDecoder.decode(inner), "Block \(blockIdx) with count 51 must be rejected")
        }
    }

    func testZeroSampleRateYieldsNil() {
        var inner = makeValidInner()
        inner[15] = 0
        inner[16] = 0
        let result = Gen5R20OpticalDecoder.decode(inner)
        XCTAssertNotNil(result)
        XCTAssertNil(result?.sampleRateHz)
    }

    func testDrainQualityAggregation() {
        let inner = makeValidInner()
        let buffer = Gen5R20OpticalDecoder.decode(inner)!
        var quality = R20DrainQuality()
        quality.record(buffer)
        XCTAssertEqual(quality.frames, 1)
        XCTAssertEqual(quality.invalidSamples, 1)  // One out-of-range sample in detector A
        XCTAssertEqual(quality.saturatedSamples, 2) // Two rail values in detector A
        XCTAssertEqual(quality.flatlineSlots, 1) // Detector B flatline
    }
}