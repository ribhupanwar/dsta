import XCTest
@testable import PulseForge

final class StandardHeartRateRRParserTests: XCTestCase {
    func testParsesRRIntervalsInMilliseconds() {
        // Flags: RR present. HR 70 bpm. RR 1000ms and 984ms (raw uint16).
        let data = Data([0x10, 70, 0xE8, 0x03, 0xD8, 0x03]) // 1000, 984 in little-endian
        XCTAssertEqual(StandardHeartRateRRParser.parseMilliseconds(data), [1000, 984])
    }

    func testSkipsEnergyExpendedBeforeRRValues() {
        // Flags: Energy Expended + RR present. HR 70, energy 12 kJ, RR 1000ms.
        let data = Data([0x18, 70, 12, 0, 0xE8, 0x03])
        XCTAssertEqual(StandardHeartRateRRParser.parseMilliseconds(data), [1000])
    }

    func testSupportsUInt16HeartRateBeforeRRValues() {
        // Flags: 16-bit HR + RR present. HR 300, RR 1000ms.
        let data = Data([0x11, 44, 1, 0xE8, 0x03])
        XCTAssertEqual(StandardHeartRateRRParser.parseMilliseconds(data), [1000])
    }

    func testReturnsEmptyWhenRRFlagIsAbsentOrPayloadIsTruncated() {
        XCTAssertEqual(StandardHeartRateRRParser.parseMilliseconds(Data([0x00, 70])), [])
        XCTAssertEqual(StandardHeartRateRRParser.parseMilliseconds(Data([0x10, 70, 0xE8])), [])
    }

    func testSupportsUInt16HeartRateWithEnergyExpendedBeforeRR() {
        // Flags: 16-bit HR + Energy Expended + RR present.
        // HR 300 bpm, energy 12 kJ, RR 1000ms.
        let data = Data([0x19, 44, 1, 12, 0, 0xE8, 0x03])
        XCTAssertEqual(StandardHeartRateRRParser.parseMilliseconds(data), [1000])
    }

    func testRejectsTruncatedEnergyExpendedField() {
        // Energy Expended flag is set, but only one energy byte is present.
        let data = Data([0x18, 70, 12])
        XCTAssertEqual(StandardHeartRateRRParser.parseMilliseconds(data), [])
    }

    func testRejectsOddTrailingByteAfterRRIntervals() {
        let data = Data([0x10, 70, 0xE8, 0x03, 0xAA])
        XCTAssertEqual(StandardHeartRateRRParser.parseMilliseconds(data), [])
    }

    func testRejectsImplausibleRRValuesWithoutReturningPartialData() {
        // 0 and 5000ms are implausible
        let data = Data([0x10, 70, 0x00, 0x00, 0x88, 0x13])
        XCTAssertEqual(StandardHeartRateRRParser.parseMilliseconds(data), [])
    }
}