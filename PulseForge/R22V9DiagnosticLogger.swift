import Foundation

/// Diagnostic logger for WHOOP 5.0 R22 (revision 9) passive capture frames.
///
/// R22 v9 carries research/diagnostic telemetry. This logger preserves raw frames
/// with feature flag detection for offline analysis. No decoder - just raw byte
/// preservation with metadata. Controlled by a feature flag to avoid noise.
enum R22V9DiagnosticLogger {
    enum DecodeError: Error, Equatable {
        case invalidFrameLength(Int)
        case invalidInnerHeader
        case invalidRevision(Int)
    }

    private static let INNER_LEN = 176
    private static let TAG_OFFSET = 13
    private static let V9_TAG = 9

    struct DiagnosticRecord: Equatable {
        let receivedAt: Date
        let recordIndex: UInt32
        let unix: UInt32
        let subsecQ15: UInt16
        let tag: UInt8
        let isV9: Bool
        let rawBody: Data
        let featureFlags: [String]
    }

    /// Feature flag to enable R22 v9 diagnostic capture.
    /// Default: false (disabled). Enable via UserDefaults or config.
    static var isEnabled: Bool {
        get {
            UserDefaults.standard.bool(forKey: "pulseforge.r22v9.diagnostic.enabled")
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "pulseforge.r22v9.diagnostic.enabled")
        }
    }

    /// Maximum number of diagnostic records to retain in memory.
    static var maxRecords: Int = 100

    private static var records: [DiagnosticRecord] = []
    private static let recordsLock = NSLock()

    /// Processes a potential R22 frame for diagnostic capture.
    ///
    /// - Parameter inner: Complete inner frame (176 bytes) including type/revision bytes
    /// - Returns: DiagnosticRecord if captured, nil if not R22 v9 or disabled
    @discardableResult
    static func process(_ inner: [UInt8]) -> DiagnosticRecord? {
        guard isEnabled else { return nil }
        guard inner.count == INNER_LEN, inner[0] == 0x2F, inner[1] == 22 else { return nil }

        let tag = inner[TAG_OFFSET]
        let isV9 = tag == V9_TAG
        guard isV9 else { return nil } // Only capture v9

        let recordIndex = UInt32(inner[3]) | (UInt32(inner[4]) << 8) | (UInt32(inner[5]) << 16) | (UInt32(inner[6]) << 24)
        let unix = UInt32(inner[7]) | (UInt32(inner[8]) << 8) | (UInt32(inner[9]) << 16) | (UInt32(inner[10]) << 24)
        let subsecQ15 = UInt16(inner[11]) | (UInt16(inner[12]) << 8)

        // Extract feature flags from raw body (heuristic: non-zero bytes after tag)
        let bodyStart = TAG_OFFSET + 1
        let rawBody = Data(inner[bodyStart..<INNER_LEN])
        let featureFlags = extractFeatureFlags(from: rawBody)

        let record = DiagnosticRecord(
            receivedAt: Date(),
            recordIndex: recordIndex,
            unix: unix,
            subsecQ15: subsecQ15,
            tag: tag,
            isV9: true,
            rawBody: rawBody,
            featureFlags: featureFlags
        )

        recordsLock.lock()
        records.append(record)
        if records.count > maxRecords {
            records.removeFirst(records.count - maxRecords)
        }
        recordsLock.unlock()

        // Log for immediate visibility
        let timestamp = ISO8601DateFormatter().string(from: record.receivedAt)
        print("[R22v9] \(timestamp) idx=\(recordIndex) unix=\(unix) subsec=\(subsecQ15) flags=\(featureFlags.joined(separator: ",")) hex=\(rawBody.map { String(format: "%02X", $0) }.joined())")

        return record
    }

    /// Returns all captured diagnostic records (thread-safe copy).
    static func capturedRecords() -> [DiagnosticRecord] {
        recordsLock.lock()
        defer { recordsLock.unlock() }
        return records
    }

    /// Clears all captured records.
    static func clear() {
        recordsLock.lock()
        records.removeAll()
        recordsLock.unlock()
    }

    /// Exports captured records as JSON for offline analysis.
    static func exportJSON() -> Data? {
        let records = capturedRecords()
        struct Export: Codable {
            let exportedAt: String
            let count: Int
            let records: [DiagnosticRecord]
        }
        let export = Export(
            exportedAt: ISO8601DateFormatter().string(from: Date()),
            count: records.count,
            records: records
        )
        return try? JSONEncoder().encode(export)
    }

    private static func extractFeatureFlags(from body: Data) -> [String] {
        var flags: [String] = []
        let bytes = [UInt8](body)

        // Heuristic feature flag detection (based on observed patterns)
        // These are speculative and should be validated against real captures
        if bytes.count > 0 {
            // Byte 0: often indicates subsystem
            if bytes[0] != 0 { flags.append("subsystem=\(bytes[0])") }
        }
        if bytes.count > 1 {
            // Byte 1: often indicates mode/state
            if bytes[1] != 0 { flags.append("mode=\(bytes[1])") }
        }
        if bytes.count > 4 {
            // Bytes 2-5: often a timestamp or counter
            let counter = UInt32(bytes[2]) | (UInt32(bytes[3]) << 8) | (UInt32(bytes[4]) << 16) | (UInt32(bytes[5]) << 24)
            if counter != 0 { flags.append("counter=\(counter)") }
        }
        // Check for known patterns in the rest
        for i in 6..<min(bytes.count, 20) where bytes[i] != 0 {
            flags.append("byte[\(i)]=\(bytes[i])")
        }

        return flags.isEmpty ? ["empty"] : flags
    }
}

// Codable conformance for DiagnosticRecord
extension R22V9DiagnosticLogger.DiagnosticRecord: Codable {
    enum CodingKeys: String, CodingKey {
        case receivedAt, recordIndex, unix, subsecQ15, tag, isV9, rawBody, featureFlags
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ISO8601DateFormatter().string(from: receivedAt), forKey: .receivedAt)
        try container.encode(recordIndex, forKey: .recordIndex)
        try container.encode(unix, forKey: .unix)
        try container.encode(subsecQ15, forKey: .subsecQ15)
        try container.encode(tag, forKey: .tag)
        try container.encode(isV9, forKey: .isV9)
        try container.encode(rawBody.map { String(format: "%02X", $0) }.joined(), forKey: .rawBody)
        try container.encode(featureFlags, forKey: .featureFlags)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let dateString = try container.decode(String.self, forKey: .receivedAt)
        guard let date = ISO8601DateFormatter().date(from: dateString) else {
            throw DecodingError.dataCorruptedError(forKey: .receivedAt, in: container, debugDescription: "Invalid date")
        }
        receivedAt = date
        recordIndex = try container.decode(UInt32.self, forKey: .recordIndex)
        unix = try container.decode(UInt32.self, forKey: .unix)
        subsecQ15 = try container.decode(UInt16.self, forKey: .subsecQ15)
        tag = try container.decode(UInt8.self, forKey: .tag)
        isV9 = try container.decode(Bool.self, forKey: .isV9)
        let hexString = try container.decode(String.self, forKey: .rawBody)
        var bytes: [UInt8] = []
        var index = hexString.startIndex
        while index < hexString.endIndex {
            let next = hexString.index(index, offsetBy: 2)
            bytes.append(UInt8(hexString[index..<next], radix: 16)!)
            index = next
        }
        rawBody = Data(bytes)
        featureFlags = try container.decode([String].self, forKey: .featureFlags)
    }
}