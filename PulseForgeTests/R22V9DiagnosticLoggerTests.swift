import XCTest
@testable import PulseForge

final class R22V9DiagnosticLoggerTests: XCTestCase {
    override func setUp() {
        super.setUp()
        R22V9DiagnosticLogger.isEnabled = true
        R22V9DiagnosticLogger.clear()
    }

    override func tearDown() {
        R22V9DiagnosticLogger.isEnabled = false
        R22V9DiagnosticLogger.clear()
        super.tearDown()
    }

    private func makeV9Inner() -> [UInt8] {
        var inner = [UInt8](repeating: 0, count: R22V9DiagnosticLogger.INNER_LEN)
        inner[0] = 0x2F
        inner[1] = 22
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
        // tag at 13 = 9 (v9)
        inner[13] = 9
        // Body with some feature flag patterns
        inner[14] = 0x03 // subsystem
        inner[15] = 0x02 // mode
        inner[16] = 0x10 // counter low
        inner[17] = 0x27 // counter high (10000)
        inner[18] = 0x00
        inner[19] = 0x00
        return inner
    }

    private func makeNonV9Inner(tag: UInt8 = 4) -> [UInt8] {
        var inner = [UInt8](repeating: 0, count: R22V9DiagnosticLogger.INNER_LEN)
        inner[0] = 0x2F
        inner[1] = 22
        inner[13] = tag
        return inner
    }

    func testDisabledByDefault() {
        R22V9DiagnosticLogger.isEnabled = false
        let inner = makeV9Inner()
        let result = R22V9DiagnosticLogger.process(inner)
        XCTAssertNil(result)
        XCTAssertTrue(R22V9DiagnosticLogger.capturedRecords().isEmpty)
    }

    func testEnabledCapturesV9() {
        R22V9DiagnosticLogger.isEnabled = true
        let inner = makeV9Inner()
        let result = R22V9DiagnosticLogger.process(inner)
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.tag, 9)
        XCTAssertTrue(result?.isV9 ?? false)
        XCTAssertEqual(result?.recordIndex, 1)
        XCTAssertEqual(result?.unix, 1_800_000_123)
        XCTAssertEqual(R22V9DiagnosticLogger.capturedRecords().count, 1)
    }

    func testRejectsNonV9Tags() {
        R22V9DiagnosticLogger.isEnabled = true
        for tag in [0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 255] {
            let inner = makeNonV9Inner(tag: UInt8(tag))
            let result = R22V9DiagnosticLogger.process(inner)
            XCTAssertNil(result, "Tag \(tag) should not be captured")
        }
        XCTAssertTrue(R22V9DiagnosticLogger.capturedRecords().isEmpty)
    }

    func testRejectsWrongRevision() {
        R22V9DiagnosticLogger.isEnabled = true
        var inner = makeV9Inner()
        inner[1] = 20 // Wrong revision
        let result = R22V9DiagnosticLogger.process(inner)
        XCTAssertNil(result)
    }

    func testRejectsWrongPacketType() {
        R22V9DiagnosticLogger.isEnabled = true
        var inner = makeV9Inner()
        inner[0] = 0x28 // Wrong type
        let result = R22V9DiagnosticLogger.process(inner)
        XCTAssertNil(result)
    }

    func testRejectsTruncatedFrame() {
        R22V9DiagnosticLogger.isEnabled = true
        var inner = makeV9Inner()
        inner.removeLast(10)
        let result = R22V9DiagnosticLogger.process(inner)
        XCTAssertNil(result)
    }

    func testFeatureFlagExtraction() {
        R22V9DiagnosticLogger.isEnabled = true
        let inner = makeV9Inner()
        let result = R22V9DiagnosticLogger.process(inner)!
        XCTAssertTrue(result.featureFlags.contains("subsystem=3"))
        XCTAssertTrue(result.featureFlags.contains("mode=2"))
        XCTAssertTrue(result.featureFlags.contains("counter=10000"))
    }

    func testMaxRecordsLimit() {
        R22V9DiagnosticLogger.isEnabled = true
        R22V9DiagnosticLogger.maxRecords = 3
        for i in 1...5 {
            var inner = makeV9Inner()
            inner[3] = UInt8(i) // Different recordIndex
            _ = R22V9DiagnosticLogger.process(inner)
        }
        let records = R22V9DiagnosticLogger.capturedRecords()
        XCTAssertEqual(records.count, 3)
        // Should keep most recent 3
        XCTAssertEqual(records[0].recordIndex, 3)
        XCTAssertEqual(records[2].recordIndex, 5)
    }

    func testClearRemovesRecords() {
        R22V9DiagnosticLogger.isEnabled = true
        _ = R22V9DiagnosticLogger.process(makeV9Inner())
        XCTAssertEqual(R22V9DiagnosticLogger.capturedRecords().count, 1)
        R22V9DiagnosticLogger.clear()
        XCTAssertTrue(R22V9DiagnosticLogger.capturedRecords().isEmpty)
    }

    func testExportJSON() {
        R22V9DiagnosticLogger.isEnabled = true
        _ = R22V9DiagnosticLogger.process(makeV9Inner())
        let json = R22V9DiagnosticLogger.exportJSON()
        XCTAssertNotNil(json)
        if let data = json {
            let str = String(data: data, encoding: .utf8)!
            XCTAssertTrue(str.contains("10000")) // counter
            XCTAssertTrue(str.contains("subsystem=3"))
        }
    }

    func testThreadSafety() {
        R22V9DiagnosticLogger.isEnabled = true
        let expectation = XCTestExpectation(description: "Concurrent access")
        expectation.expectedFulfillmentCount = 10

        DispatchQueue.concurrentPerform(iterations: 10) { i in
            var inner = makeV9Inner()
            inner[3] = UInt8(i + 100)
            _ = R22V9DiagnosticLogger.process(inner)
            expectation.fulfill()
        }

        wait(for: [expectation], timeout: 5.0)
        XCTAssertEqual(R22V9DiagnosticLogger.capturedRecords().count, 10)
    }
}