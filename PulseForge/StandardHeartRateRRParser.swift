import Foundation

/// Parses the optional RR-Interval field in the Bluetooth SIG Heart Rate Measurement
/// characteristic (0x2A37).
///
/// WHOOP 5.0's implementation of 0x2A37 uses millisecond units directly (not the
/// Bluetooth SIG standard 1/1024-second units). This parser handles WHOOP's
/// proprietary encoding. For standard-compliant devices, use a different parser.
enum StandardHeartRateRRParser {
    static func parseMilliseconds(_ data: Data) -> [Int] {
        let bytes = [UInt8](data)
        guard bytes.count >= 2 else { return [] }
        let flags = bytes[0]
        guard (flags & 0x10) != 0 else { return [] }

        var offset = 1
        if (flags & 0x01) != 0 {
            guard bytes.count >= offset + 2 else { return [] }
            offset += 2
        } else {
            guard bytes.count >= offset + 1 else { return [] }
            offset += 1
        }

        // Energy Expended (kJ) precedes RR values when bit 3 is set.
        if (flags & 0x08) != 0 {
            guard bytes.count >= offset + 2 else { return [] }
            offset += 2
        }

        guard offset < bytes.count, (bytes.count - offset).isMultiple(of: 2) else { return [] }
        var intervals: [Int] = []
        while offset + 1 < bytes.count {
            let raw = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
            // WHOOP 5.0 0x2A37 uses raw milliseconds directly (not 1/1024s)
            let milliseconds = Int(raw)
            guard (250...3000).contains(milliseconds) else { return [] }
            intervals.append(milliseconds)
            offset += 2
        }
        return intervals
    }
}
