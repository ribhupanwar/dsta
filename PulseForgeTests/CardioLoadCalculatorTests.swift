import XCTest
@testable import PulseForge

final class CardioLoadCalculatorTests: XCTestCase {
    func testWeightsCreditedDurationByHeartRateIntensity() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let samples = [
            CardioLoadCalculator.Sample(timestamp: start, endDate: start, bpm: 150),
            CardioLoadCalculator.Sample(timestamp: start.addingTimeInterval(60),
                                        endDate: start.addingTimeInterval(120), bpm: 180)
        ]
        let result = try XCTUnwrap(CardioLoadCalculator.calculate(samples: samples, measuredMaxHeartRate: 200))
        XCTAssertEqual(result, 165, accuracy: 0.001)
    }

    func testCapsLongGapsInsteadOfCreditingMissingMinutes() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let samples = [
            CardioLoadCalculator.Sample(timestamp: start, endDate: start, bpm: 160),
            CardioLoadCalculator.Sample(timestamp: start.addingTimeInterval(600),
                                        endDate: start.addingTimeInterval(600), bpm: 160)
        ]
        let result = try XCTUnwrap(CardioLoadCalculator.calculate(samples: samples, measuredMaxHeartRate: 200))
        XCTAssertEqual(result, 80, accuracy: 0.001)
    }

    func testDeduplicatesTimestampsAndRejectsInvalidInputs() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let duplicate = CardioLoadCalculator.Sample(timestamp: start, endDate: start, bpm: 150)
        let next = CardioLoadCalculator.Sample(timestamp: start.addingTimeInterval(60),
                                               endDate: start.addingTimeInterval(60), bpm: 150)
        let result = try XCTUnwrap(CardioLoadCalculator.calculate(samples: [duplicate, duplicate, next],
                                                                   measuredMaxHeartRate: 200))
        XCTAssertEqual(result, 75, accuracy: 0.001)
        XCTAssertNil(CardioLoadCalculator.calculate(samples: [duplicate], measuredMaxHeartRate: 99))
        XCTAssertNil(CardioLoadCalculator.calculate(samples: [
            .init(timestamp: start, endDate: start, bpm: .nan)
        ], measuredMaxHeartRate: 200))
    }

    func testUsesFinalSampleDurationWhenAvailable() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let sample = CardioLoadCalculator.Sample(timestamp: start,
                                                 endDate: start.addingTimeInterval(30), bpm: 100)
        let result = try XCTUnwrap(CardioLoadCalculator.calculate(samples: [sample], measuredMaxHeartRate: 200))
        XCTAssertEqual(result, 25, accuracy: 0.001)
    }
}

final class DSEStrainScorerTests: XCTestCase {
    private func makeSamples(bpms: [Double], start: Date = Date(timeIntervalSince1970: 1_000),
                             interval: TimeInterval = 60) -> [CardioLoadCalculator.Sample] {
        return bpms.enumerated().map { index, bpm in
            let ts = start.addingTimeInterval(TimeInterval(index) * interval)
            return CardioLoadCalculator.Sample(timestamp: ts, endDate: ts.addingTimeInterval(interval), bpm: bpm)
        }
    }

    func testRequiresValidParameters() {
        let samples = makeSamples(bpms: [100, 110])
        XCTAssertNil(DSEStrainScorer.calculate(samples: samples, halfLifeMinutes: 0))
        XCTAssertNil(DSEStrainScorer.calculate(samples: samples, halfLifeMinutes: -1))
        XCTAssertNil(DSEStrainScorer.calculate(samples: samples, halfLifeMinutes: .nan))
        XCTAssertNil(DSEStrainScorer.calculate(samples: samples, thresholdBPM: 0))
        XCTAssertNil(DSEStrainScorer.calculate(samples: samples, strapScale: 0))
    }

    func testOnlyCountsMinutesAboveThreshold() throws {
        // 30 min at 90 (below 94), 30 min at 100 (above 94)
        let samples = makeSamples(bpms: Array(repeating: 90, count: 30) + Array(repeating: 100, count: 30),
                                  interval: 60)
        let result = try XCTUnwrap(DSEStrainScorer.calculate(samples: samples))
        XCTAssertEqual(result.totalMinutes, 60, accuracy: 0.01)
        XCTAssertGreaterThan(result.weightedMinutesAbove94, 0)
        XCTAssertEqual(result.weightedMinutesAbove94, result.totalMinutes, accuracy: 1.0) // All weighted ~1.0 at start
    }

    func testExponentialDecayReducesWeightOverTime() throws {
        // Early high HR should have higher weight than late high HR
        let earlyHigh = makeSamples(bpms: Array(repeating: 150, count: 10) + Array(repeating: 90, count: 20),
                                    interval: 60)
        let lateHigh = makeSamples(bpms: Array(repeating: 90, count: 20) + Array(repeating: 150, count: 10),
                                   interval: 60)
        let earlyResult = try XCTUnwrap(DSEStrainScorer.calculate(samples: earlyHigh, halfLifeMinutes: 5))
        let lateResult = try XCTUnwrap(DSEStrainScorer.calculate(samples: lateHigh, halfLifeMinutes: 5))
        XCTAssertGreaterThan(earlyResult.weightedMinutesAbove94, lateResult.weightedMinutesAbove94)
    }

    func testStrapScaleAdjustsWeightedMinutes() throws {
        let samples = makeSamples(bpms: Array(repeating: 100, count: 10), interval: 60)
        let normal = try XCTUnwrap(DSEStrainScorer.calculate(samples: samples, strapScale: 1.0))
        let scaled = try XCTUnwrap(DSEStrainScorer.calculate(samples: samples, strapScale: 1.5))
        XCTAssertEqual(scaled.weightedMinutesAbove94, normal.weightedMinutesAbove94 * 1.5, accuracy: 0.01)
    }

    func testStrainClampedToTwentyOne() throws {
        // Very long high-intensity workout
        let samples = makeSamples(bpms: Array(repeating: 180, count: 120), interval: 60) // 2 hours
        let result = try XCTUnwrap(DSEStrainScorer.calculate(samples: samples))
        XCTAssertLessThanOrEqual(result.strain, 21)
    }

    func testRejectsInvalidSamples() {
        let start = Date(timeIntervalSince1970: 1_000)
        let samples = [CardioLoadCalculator.Sample(timestamp: start, endDate: start, bpm: .nan)]
        XCTAssertNil(DSEStrainScorer.calculate(samples: samples))
    }

    func testHandlesEmptySamples() {
        XCTAssertNil(DSEStrainScorer.calculate(samples: []))
    }
}
