import Foundation

/// Decoder for WHOOP 5.0 Type 51/52 count-dependent IMU streaming frames.
///
/// Unlike the fixed 1244-byte R21 buffer (Gen5R21IMUDecoder), Type 51/52 frames
/// carry a variable number of accelerometer and gyroscope samples declared in
/// the frame header. This matches the whoop-rs live.rs imu_stream decoder
/// pattern with strict bounds validation.
///
/// Wire format (from WHOOP 5.0 captures):
/// - Frame header: 0xAA 0x01 + length + CRC16
/// - Inner payload: type (0x2B=realtime, 0x2F=historical) + revision (51/52)
/// - Count fields: u16 accel_count at offset 16, u16 gyro_count at offset 622
/// - Accel data: 3 axes × 200 bytes each from offset 20 (x: 20, y: 220, z: 420)
/// - Gyro data: 3 axes × 200 bytes each from offset 632 (x: 632, y: 832, z: 1032)
/// - Each axis block: u16 capacity, u16 count, u8 sensor, u8 flags, then int16 samples
/// - Sample pairing: only min(accel_count, gyro_count) paired samples are valid
/// - Scales: accel 1 LSB = 1/4096 g, gyro 1 LSB = 2000/32768 °/s
/// - Timestamp: unix_seconds + u16_subsec/32768 at offset 11
/// - 100 Hz sample spacing
///
/// The caller must validate the outer WHOOP frame CRC before calling.
enum Gen5Type51IMUDecoder {
    enum DecodeError: Error, Equatable {
        case invalidFrameLength(Int)
        case invalidInnerHeader
        case invalidRevision(Int)
        case invalidSampleCounts(accelerometer: Int, gyroscope: Int)
        case truncatedPayload(expected: Int, actual: Int)
    }

    /// Decodes a Type 51 or 52 IMU frame.
    ///
    /// - Parameter frame: Complete CRC-validated transport frame including 8-byte header
    /// - Returns: Array of paired IMU samples at 100 Hz
    /// - Throws: DecodeError for invalid frames or out-of-bounds counts
    static func decode(_ frame: [UInt8]) throws -> [WhoopIMUSample] {
        // Type 51/52 frames have variable length based on sample count
        // Minimum frame: 8-byte header + 13-byte inner header + 4-byte CRC32 = 25 bytes
        guard frame.count >= 25 else { throw DecodeError.invalidFrameLength(frame.count) }
        guard frame[0] == 0xAA, frame[1] == 0x01 else {
            throw DecodeError.invalidInnerHeader
        }

        let declared = Int(frame[2]) | (Int(frame[3]) << 8)
        let expectedLength = 8 + declared
        guard expectedLength == frame.count else {
            throw DecodeError.truncatedPayload(expected: expectedLength, actual: frame.count)
        }

        let inner = Array(frame[8..<frame.count - 4]) // Exclude trailing CRC32
        guard inner.count >= 13, (inner[0] == 0x2B || inner[0] == 0x2F) else {
            throw DecodeError.invalidInnerHeader
        }

        let revision = Int(inner[1])
        guard revision == 51 || revision == 52 else {
            throw DecodeError.invalidRevision(revision)
        }

        func u16(_ offset: Int) -> Int {
            Int(inner[offset]) | (Int(inner[offset + 1]) << 8)
        }
        func i16(_ offset: Int) -> Int16 {
            Int16(bitPattern: UInt16(u16(offset)))
        }

        let accelCount = u16(16)
        let gyroCount = u16(622)
        guard (1...100).contains(accelCount), (1...100).contains(gyroCount) else {
            throw DecodeError.invalidSampleCounts(accelerometer: accelCount, gyroscope: gyroCount)
        }

        // Verify inner payload has enough bytes for declared counts
        // Accel: 3 axes × (4 header + 2 × count) = 12 + 6 × count
        // Gyro: same at offset 622
        let minInnerLen = 13 + 6 * max(accelCount, gyroCount)
        guard inner.count >= minInnerLen else {
            throw DecodeError.truncatedPayload(expected: minInnerLen, actual: inner.count)
        }

        let pairedCount = min(accelCount, gyroCount)
        let unixSeconds = Double(
            UInt32(inner[7]) | (UInt32(inner[8]) << 8) |
            (UInt32(inner[9]) << 16) | (UInt32(inner[10]) << 24)
        )
        let frameTimestamp = unixSeconds + Double(u16(11)) / 32768.0
        let accelScale = 1.0 / 4096.0
        let gyroScale = 2000.0 / 32768.0

        var decodedSamples: [WhoopIMUSample] = []
        decodedSamples.reserveCapacity(pairedCount)
        for index in 0..<pairedCount {
            let sampleTimestamp = frameTimestamp + Double(index) / 100.0
            let ax = Double(i16(20 + 2 * index)) * accelScale
            let ay = Double(i16(220 + 2 * index)) * accelScale
            let az = Double(i16(420 + 2 * index)) * accelScale
            let gx = Double(i16(632 + 2 * index)) * gyroScale
            let gy = Double(i16(832 + 2 * index)) * gyroScale
            let gz = Double(i16(1032 + 2 * index)) * gyroScale
            let sample = WhoopIMUSample(
                timestamp: Date(timeIntervalSince1970: sampleTimestamp),
                accelerationXG: ax,
                accelerationYG: ay,
                accelerationZG: az,
                rotationXDPS: gx,
                rotationYDPS: gy,
                rotationZDPS: gz
            )
            decodedSamples.append(sample)
        }
        return decodedSamples
    }
}