import Foundation

/// Decoder for WHOOP 5.0 Type 47 Revision 20 (R20) optical configuration metadata.
///
/// R20 is a non-1Hz telemetry record carrying per-block optical sensor configuration:
/// detector selection, drive current, ADC range/offset, and raw samples. It is NOT
/// a heart-rate or RR interval record. Decoded frames are routed to diagnostics,
/// never to the biometric sample stream.
///
/// Wire format (from Python whoop-mg-client records.py decode_v20):
/// - Inner length: 2128 bytes (0x2F + revision 20 + 2114 body)
/// - Header: 13 bytes (type, revision, flags, unix(4), subsec(2), reserved(2), sample_rate_hz(2))
/// - 5 blocks × 422 bytes each starting at offset 18
/// - Each block: count(u8), source_a(u8), drive_a(u16), source_b(u8), drive_b(u16), reserved(u32)
///   detector_a: selector(u8), range(u8), offset(i16), samples(count × i32)
///   detector_b: selector(u8), range(u8), offset(i16), samples(count × i32)
///   reserved(u8) at block end
/// - ADC saturation: -524288 (negative rail), 524287 (positive rail)
/// - Sample rate from header u16 at offset 15 (0 = unknown)
enum Gen5R20OpticalDecoder {
    enum DecodeError: Error, Equatable {
        case invalidFrameLength(Int)
        case invalidInnerHeader
        case invalidRevision(Int)
        case invalidBlockCount(Int)
        case truncatedPayload(expected: Int, actual: Int)
    }

    private static let INNER_LEN = 2128
    private static let NUM_BLOCKS = 5
    private static let BLOCK_LEN = 422
    private static let BODY_START = 18
    private static let MAX_SAMPLES_PER_BLOCK = 50

    private struct Detector {
        let selector: UInt8
        let range: UInt8
        let offset: Int16
        let samples: [Int32?]  // nil = saturated/out-of-range
    }

    private struct Block {
        let sourceA: UInt8
        let driveA: UInt16
        let sourceB: UInt8
        let driveB: UInt16
        let detectorA: Detector
        let detectorB: Detector
        let reserved: UInt8
    }

    struct OpticalBuffer {
        let header: RecordHeader
        let rawBody: Data
        let sampleRateHz: UInt16?  // nil if 0
        let blocks: [Block]
    }

    struct RecordHeader {
        let version: UInt8
        let flags: UInt8
        let recordIndex: UInt32
        let unix: UInt32
        let subsecQ15: UInt16
        let ppgSampleRateHz: UInt16
        let timestamp: Double
    }

    /// Decodes a historical Type 47 Revision 20 frame from a CRC-validated inner payload.
    ///
    /// - Parameter inner: Complete inner frame (2128 bytes) including type/revision bytes
    /// - Returns: OpticalBuffer with all 5 configuration blocks, or nil if invalid
    static func decode(_ inner: [UInt8]) -> OpticalBuffer? {
        guard inner.count == INNER_LEN, inner[0] == 0x2F, inner[1] == 20 else {
            return nil
        }
        guard let header = parseHeader(inner) else { return nil }

        var blocks: [Block] = []
        for index in 0..<NUM_BLOCKS {
            let start = BODY_START + index * BLOCK_LEN
            guard start + BLOCK_LEN <= inner.count else { return nil }

            let count = Int(inner[start])
            guard count <= MAX_SAMPLES_PER_BLOCK else { return nil }

            let sourceA = inner[start + 1]
            let driveA = UInt16(inner[start + 2]) | (UInt16(inner[start + 3]) << 8)
            let sourceB = inner[start + 4]
            let driveB = UInt16(inner[start + 5]) | (UInt16(inner[start + 6]) << 8)
            // reserved u32 at start + 7..10

            // Detector A metadata at start + 11
            let detASelector = inner[start + 11]
            let detARange = inner[start + 12]
            let detAOffset = Int16(bitPattern: UInt16(inner[start + 13]) | (UInt16(inner[start + 14]) << 8))
            // Detector A samples at start + 15 (count × 4 bytes)
            var detASamples: [Int32?] = []
            for i in 0..<count {
                let offset = start + 15 + i * 4
                let raw = Int32(bitPattern: UInt32(inner[offset]) |
                    (UInt32(inner[offset + 1]) << 8) |
                    (UInt32(inner[offset + 2]) << 16) |
                    (UInt32(inner[offset + 3]) << 24))
                detASamples.append((-524288...524287).contains(raw) ? raw : nil)
            }

            // Detector B metadata at start + 11 + 1 + 1 + 2 + count*4 = start + 15 + count*4
            let detBBase = start + 15 + count * 4
            let detBSelector = inner[detBBase]
            let detBRange = inner[detBBase + 1]
            let detBOffset = Int16(bitPattern: UInt16(inner[detBBase + 2]) | (UInt16(inner[detBBase + 3]) << 8))
            // Detector B samples at detBBase + 4
            var detBSamples: [Int32?] = []
            for i in 0..<count {
                let offset = detBBase + 4 + i * 4
                let raw = Int32(bitPattern: UInt32(inner[offset]) |
                    (UInt32(inner[offset + 1]) << 8) |
                    (UInt32(inner[offset + 2]) << 16) |
                    (UInt32(inner[offset + 3]) << 24))
                detBSamples.append((-524288...524287).contains(raw) ? raw : nil)
            }

            let reserved = inner[start + BLOCK_LEN - 1]

            blocks.append(Block(
                sourceA: sourceA,
                driveA: driveA,
                sourceB: sourceB,
                driveB: driveB,
                detectorA: Detector(selector: detASelector, range: detARange, offset: detAOffset, samples: detASamples),
                detectorB: Detector(selector: detBSelector, range: detBRange, offset: detBOffset, samples: detBSamples),
                reserved: reserved
            ))
        }

        let sampleRateRaw = UInt16(inner[15]) | (UInt16(inner[16]) << 8)
        let sampleRate = sampleRateRaw == 0 ? nil : sampleRateRaw

        return OpticalBuffer(
            header: header,
            rawBody: Data(inner[13..<INNER_LEN]),
            sampleRateHz: sampleRate,
            blocks: blocks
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

/// Aggregate quality metrics for R20 optical frames (diagnostic only).
struct R20DrainQuality {
    var frames = 0
    var invalidSamples = 0
    var saturatedSamples = 0
    var flatlineSlots = 0

    mutating func record(_ frame: Gen5R20OpticalDecoder.OpticalBuffer) {
        frames += 1
        for block in frame.blocks {
            for detector in [block.detectorA, block.detectorB] {
                for sample in detector.samples {
                    if sample == nil { invalidSamples += 1 }
                    else if sample == -524288 || sample == 524287 { saturatedSamples += 1 }
                }
                // Flatline: all valid samples equal
                let valid = detector.samples.compactMap { $0 }
                if valid.count > 1, let first = valid.first, valid.allSatisfy({ $0 == first }) {
                    flatlineSlots += 1
                }
            }
        }
    }
}