import XCTest
@testable import PulseForge

final class Gen5Type51IMUDecoderTests: XCTestCase {
    private func makeFrame(innerType: UInt8 = 0x2B, revision: UInt8 = 51, accelCount: Int = 2, gyroCount: Int = 2) -> [UInt8] {
        // Calculate inner payload size
        // Header: 13 bytes (type + revision + flags + unix(4) + subsec(2) + reserved(2) + accel_count(2) + gyro_count(2 at 622))
        // Accel: 3 axes × (4 header + 2 × count) = 12 + 6 × count
        // Gyro: same
        // But the layout has fixed offsets: accel at 20, gyro at 632
        // So inner size = 13 + 600 (accel block) + 600 (gyro block) = 1213 for 100 samples
        // For smaller counts, the capacity is still 100 but only 'count' samples are valid
        let accelBlockSize = 600 // Fixed capacity of 100 samples
        let gyroBlockSize = 600
        let innerLen = 13 + accelBlockSize + gyroBlockSize
        let frameLen = 8 + innerLen + 4 // header + inner + CRC32
        
        var frame = [UInt8](repeating: 0, count: frameLen)
        let innerStart = 8
        
        frame[innerStart] = innerType
        frame[innerStart + 1] = revision
        frame[innerStart + 2] = 0x00 // flags
        let epoch: UInt32 = 1_700_000_000
        for i in 0..<4 { frame[innerStart + 3 + i] = UInt8((epoch >> (8 * i)) & 0xFF) }
        frame[innerStart + 7] = 0 // subsec low
        frame[innerStart + 8] = 0 // subsec high
        frame[innerStart + 9] = 0 // reserved
        frame[innerStart + 10] = 0 // reserved
        putU16(accelCount, at: innerStart + 11, in: &frame)
        putU16(gyroCount, at: innerStart + 617, in: &frame) // 11 + 600 + 6 = 617
        
        // Accel data starts at innerStart + 20 (relative to inner start = frame index 28)
        let accelBase = innerStart + 20
        putI16(4096, at: accelBase + 0, in: &frame)      // ax[0] = 1.0 g
        putI16(-2048, at: accelBase + 200, in: &frame)   // ay[0] = -0.5 g
        putI16(8192, at: accelBase + 400, in: &frame)    // az[0] = 2.0 g
        putI16(16384, at: accelBase + 600, in: &frame)   // gx[0] = 1000 dps
        putI16(-8192, at: accelBase + 800, in: &frame)   // gy[0] = -500 dps
        putI16(32767, at: accelBase + 1000, in: &frame)  // gz[0] = 2000 dps
        
        // Gyro data starts at innerStart + 632
        let gyroBase = innerStart + 632
        putI16(16384, at: gyroBase + 0, in: &frame)
        putI16(-8192, at: gyroBase + 200, in: &frame)
        putI16(32767, at: gyroBase + 400, in: &frame)
        
        return frame
    }
    
    private func putU16(_ value: Int, at offset: Int, in bytes: inout [UInt8]) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
    }
    
    private func putI16(_ value: Int16, at offset: Int, in bytes: inout [UInt8]) {
        putU16(Int(UInt16(bitPattern: value)), at: offset, in: &bytes)
    }

    func testDecodesType51Realtime() throws {
        let samples = try Gen5Type51IMUDecoder.decode(makeFrame(innerType: 0x2B, revision: 51))
        XCTAssertEqual(samples.count, 2)
        XCTAssertEqual(samples[0].accelerationXG, 1.0, accuracy: 0.000001)
        XCTAssertEqual(samples[0].accelerationYG, -0.5, accuracy: 0.000001)
        XCTAssertEqual(samples[0].accelerationZG, 2.0, accuracy: 0.000001)
        XCTAssertEqual(samples[0].rotationXDPS, 1000.0, accuracy: 0.000001)
        XCTAssertEqual(samples[0].rotationYDPS, -500.0, accuracy: 0.000001)
        XCTAssertEqual(samples[0].rotationZDPS, 2000.0 * 32767.0 / 32768.0, accuracy: 0.000001)
    }

    func testDecodesType52Historical() throws {
        let samples = try Gen5Type51IMUDecoder.decode(makeFrame(innerType: 0x2F, revision: 52))
        XCTAssertEqual(samples.count, 2)
        XCTAssertEqual(samples[0].accelerationXG, 1.0, accuracy: 0.000001)
    }

    func testDecodesType51WithHistoricalInnerType() throws {
        // Type 51 can also come in historical 0x2F wrapper
        let samples = try Gen5Type51IMUDecoder.decode(makeFrame(innerType: 0x2F, revision: 51))
        XCTAssertEqual(samples.count, 2)
        XCTAssertEqual(samples[0].accelerationXG, 1.0, accuracy: 0.000001)
    }

    func testUsesHundredHertzSampleSpacing() throws {
        let samples = try Gen5Type51IMUDecoder.decode(makeFrame())
        XCTAssertEqual(samples[1].timestamp.timeIntervalSince(samples[0].timestamp), 0.01, accuracy: 0.000001)
    }

    func testPairsOnlyCommonAccelerometerAndGyroscopeSamples() throws {
        XCTAssertEqual(try Gen5Type51IMUDecoder.decode(makeFrame(accelCount: 1, gyroCount: 2)).count, 1)
        XCTAssertEqual(try Gen5Type51IMUDecoder.decode(makeFrame(accelCount: 3, gyroCount: 1)).count, 1)
    }

    func testRejectsWrongRevision() {
        XCTAssertThrowsError(try Gen5Type51IMUDecoder.decode(makeFrame(revision: 21))) { error in
            XCTAssertEqual(error as? Gen5Type51IMUDecoder.DecodeError, .invalidRevision(21))
        }
        XCTAssertThrowsError(try Gen5Type51IMUDecoder.decode(makeFrame(revision: 26))) { error in
            XCTAssertEqual(error as? Gen5Type51IMUDecoder.DecodeError, .invalidRevision(26))
        }
    }

    func testRejectsInvalidCounts() {
        XCTAssertThrowsError(try Gen5Type51IMUDecoder.decode(makeFrame(accelCount: 0, gyroCount: 1))) { error in
            XCTAssertEqual(error as? Gen5Type51IMUDecoder.DecodeError, .invalidSampleCounts(accelerometer: 0, gyroscope: 1))
        }
        XCTAssertThrowsError(try Gen5Type51IMUDecoder.decode(makeFrame(accelCount: 101, gyroCount: 1))) { error in
            XCTAssertEqual(error as? Gen5Type51IMUDecoder.DecodeError, .invalidSampleCounts(accelerometer: 101, gyroscope: 1))
        }
        XCTAssertThrowsError(try Gen5Type51IMUDecoder.decode(makeFrame(accelCount: 1, gyroCount: 0))) { error in
            XCTAssertEqual(error as? Gen5Type51IMUDecoder.DecodeError, .invalidSampleCounts(accelerometer: 1, gyroscope: 0))
        }
        XCTAssertThrowsError(try Gen5Type51IMUDecoder.decode(makeFrame(accelCount: 1, gyroCount: 101))) { error in
            XCTAssertEqual(error as? Gen5Type51IMUDecoder.DecodeError, .invalidSampleCounts(accelerometer: 1, gyroscope: 101))
        }
    }

    func testRejectsTruncatedPayload() {
        let frame = makeFrame()
        // Truncate the frame
        let truncated = Array(frame.prefix(frame.count - 10))
        XCTAssertThrowsError(try Gen5Type51IMUDecoder.decode(truncated)) { error in
            XCTAssertEqual(error as? Gen5Type51IMUDecoder.DecodeError, .truncatedPayload(expected: frame.count, actual: truncated.count))
        }
    }

    func testRejectsInvalidFrameHeader() {
        var frame = makeFrame()
        frame[0] = 0xAB
        XCTAssertThrowsError(try Gen5Type51IMUDecoder.decode(frame)) { error in
            XCTAssertEqual(error as? Gen5Type51IMUDecoder.DecodeError, .invalidInnerHeader)
        }
    }

    func testRejectsWrongInnerType() {
        var frame = makeFrame()
        frame[8] = 0x34 // Invalid inner type
        XCTAssertThrowsError(try Gen5Type51IMUDecoder.decode(frame)) { error in
            XCTAssertEqual(error as? Gen5Type51IMUDecoder.DecodeError, .invalidInnerHeader)
        }
    }
}