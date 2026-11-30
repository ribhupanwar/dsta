import Foundation

/// Decoder for WHOOP 5.0 Type 47 Revision 26 (R26) optical waveform with saturated delta reconstruction.
///
/// R26 carries a 20-bit absolute anchor followed by 24 int16 deltas = 25 samples.
/// At 25 Hz (flag bit 7 set), this is exactly 1 second per record.
/// At 50 Hz (flag bit 7 clear), it's 0.5 seconds.
///
/// The cumulative sum reconstruction is load-bearing: raw deltas are ~3.6x rougher
/// than the reconstructed signal. Only the reconstruction reproduces correct beat detection.
///
/// A delta on an int16 rail (-32768, 32767) means the true step overflowed.
/// All samples after the saturated delta are dropped and `saturated` flag is set.
///
/// Wire format (from Python whoop-mg-client records.py decode_v26):
/// - Inner length: 96 bytes
/// - Header: 13 bytes (type, revision, flags, unix(4), subsec(2), reserved(2))
/// - Anchor: 4 bytes at offset 15 (20-bit sign-extended)
/// - Deltas: 24 × int16 at offset 19
/// - Dynamic accel: float32 at offset 67
/// - Channel state: u16 at offset 71
/// - Morphology pass: u8 at offset 73
enum Gen5R26WaveformDecoder {
    enum DecodeError: Error, Equatable {
        case invalidFrameLength(Int)
        case invalidInnerHeader
        case invalidRevision(Int)
        case truncatedPayload(expected: Int, actual: Int)
    }

    private static let INNER_LEN = 96
    private static let SAMPLE_COUNT = 25
    private static let DELTA_COUNT = 24
    private static let ANCHOR_OFFSET = 15
    private static let DELTA_OFFSET = 19
    private static let ACCEL_OFFSET = 67
    private static let CHANNEL_STATE_OFFSET = 71
    private static let MORPHOLOGY_OFFSET = 73
    private static let ANCHOR_BITS = 20
    private static let DELTA_RAILS: Set<Int16> = [-32768, 32767]
    private static let FULL_SCALE_G = 16.0

    struct Waveform {
        let header: RecordHeader
        let samples: [Int]
        let saturated: Bool
        let dynamicAccelG: Float?
        let channelState: UInt16
        let morphologyPass: UInt8

        var sampleRateHz: Int { header.ppgSampleRateHz }
        var duration: Double { Double(samples.count) / Double(sampleRateHz) }
        var unix: UInt32 { header.unix }
    }

    struct RecordHeader {
        let version: UInt8
        let flags: UInt8
        let recordIndex: UInt32
        let unix: UInt32
        let subsecQ15: UInt16
        let ppgSampleRateHz: Int
        let timestamp: Double
    }

    /// Decodes a historical Type 47 Revision 26 frame from a CRC-validated inner payload.
    ///
    /// - Parameter inner: Complete inner frame (96 bytes) including type/revision bytes
    /// - Returns: Waveform with reconstructed absolute samples, or nil if invalid
    static func decode(_ inner: [UInt8]) -> Waveform? {
        guard inner.count == INNER_LEN, inner[0] == 0x2F, inner[1] == 26 else {
            return nil
        }
        guard let header = parseHeader(inner) else { return nil }

        // Decode 20-bit sign-extended anchor
        let anchorRaw = Int32(bitPattern: UInt32(inner[ANCHOR_OFFSET]) |
            (UInt32(inner[ANCHOR_OFFSET + 1]) << 8) |
            (UInt32(inner[ANCHOR_OFFSET + 2]) << 16) |
            (UInt32(inner[ANCHOR_OFFSET + 3]) << 24))
        let anchor: Int
        if anchorRaw >= 1 << (ANCHOR_BITS - 1) {
            anchor = Int(anchorRaw) - (1 << ANCHOR_BITS)
        } else {
            anchor = Int(anchorRaw)
        }

        var samples = [anchor]
        var saturated = false
        for i in 0..<DELTA_COUNT {
            let offset = DELTA_OFFSET + i * 2
            let delta = Int16(bitPattern: UInt16(inner[offset]) | (UInt16(inner[offset + 1]) << 8))
            if DELTA_RAILS.contains(delta) {
                saturated = true
                break
            }
            samples.append(samples.last! + Int(delta))
        }

        // Dynamic accel (float32)
        var accel: Float? = nil
        if ACCEL_OFFSET + 4 <= inner.count {
            let accelBits = UInt32(inner[ACCEL_OFFSET]) |
                (UInt32(inner[ACCEL_OFFSET + 1]) << 8) |
                (UInt32(inner[ACCEL_OFFSET + 2]) << 16) |
                (UInt32(inner[ACCEL_OFFSET + 3]) << 24)
            let accelValue = Float(bitPattern: accelBits)
            if accelValue.isFinite && (0...FULL_SCALE_G).contains(accelValue) {
                accel = accelValue
            }
        }

        let channelState = UInt16(inner[CHANNEL_STATE_OFFSET]) | (UInt16(inner[CHANNEL_STATE_OFFSET + 1]) << 8)
        let morphologyPass = inner[MORPHOLOGY_OFFSET]

        return Waveform(
            header: header,
            samples: samples,
            saturated: saturated,
            dynamicAccelG: accel,
            channelState: channelState,
            morphologyPass: morphologyPass
        )
    }

    private static func parseHeader(_ inner: [UInt8]) -> RecordHeader? {
        guard inner.count >= 13 else { return nil }
        let version = inner[1]
        let flags = inner[2]
        let recordIndex = UInt32(inner[3]) | (UInt32(inner[4]) << 8) | (UInt32(inner[5]) << 16) | (UInt32(inner[6]) << 24)
        let unix = UInt32(inner[7]) | (UInt32(inner[8]) << 8) | (UInt32(inner[9]) << 16) | (UInt32(inner[10]) << 24)
        let subsecQ15 = UInt16(inner[11]) | (UInt16(inner[12]) << 8)
        let ppgSampleRateHz = (flags & 0x80) != 0 ? 25 : 50
        let timestamp = Double(unix) + Double(subsecQ15) / 32768.0
        return RecordHeader(version: version, flags: flags, recordIndex: recordIndex,
                           unix: unix, subsecQ15: subsecQ15, ppgSampleRateHz: ppgSampleRateHz,
                           timestamp: timestamp)
    }
}