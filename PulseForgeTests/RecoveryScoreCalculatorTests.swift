import XCTest
@testable import PulseForge

final class RecoveryScoreCalculatorTests: XCTestCase {
    func testRequiresThreePriorDailyBaselineValues() {
        XCTAssertNil(RecoveryScoreCalculator.calculate(
            currentHRV: 55, currentRestingHeartRate: 50,
            baselineHRV: [50, 52], baselineRestingHeartRate: [52, 51]
        ))
    }

    func testUsesMedianBaselineAndWeightedComponents() throws {
        let result = try XCTUnwrap(RecoveryScoreCalculator.calculate(
            currentHRV: 60, currentRestingHeartRate: 48,
            baselineHRV: [50, 52, 200],
            baselineRestingHeartRate: [52, 50, 90]
        ))
        XCTAssertEqual(result.hrvBaseline, 52, accuracy: 0.0001)
        XCTAssertEqual(result.restingHeartRateBaseline, 52, accuracy: 0.0001)
        XCTAssertEqual(result.score, 73)
    }

    func testRejectsNonFiniteOrNonPositiveMeasurements() {
        XCTAssertNil(RecoveryScoreCalculator.calculate(
            currentHRV: .nan, currentRestingHeartRate: 50,
            baselineHRV: [50, 51, 52], baselineRestingHeartRate: [50, 51, 52]
        ))
    }

    func testScoreIsClampedToZeroThroughOneHundred() throws {
        let low = try XCTUnwrap(RecoveryScoreCalculator.calculate(
            currentHRV: 1, currentRestingHeartRate: 100,
            baselineHRV: [60, 61, 62], baselineRestingHeartRate: [50, 51, 52]
        ))
        XCTAssertEqual(low.score, 0)
    }
}

final class RECLRecoveryScorerTests: XCTestCase {
    private let hrvBaseline = [50, 52, 55, 51, 53, 49, 54] // median 52
    private let sleepBaseline = [0.85, 0.90, 0.88, 0.92, 0.87, 0.89, 0.91] // median 0.89
    private let rhrBaseline = [52, 50, 51, 53, 49, 50, 52] // median 51

    func testRequiresSevenPriorDailyBaselineValues() {
        XCTAssertNil(RECLRecoveryScorer.calculate(
            currentHRV: 55, currentSleepPerformance: 0.9, currentRestingHeartRate: 50,
            baselineHRV: hrvBaseline, baselineSleepPerformance: sleepBaseline,
            baselineRestingHeartRate: Array(rhrBaseline.prefix(6))
        ))
    }

    func testValidInputsProduceScore() throws {
        let result = try XCTUnwrap(RECLRecoveryScorer.calculate(
            currentHRV: 60, currentSleepPerformance: 0.95, currentRestingHeartRate: 48,
            baselineHRV: hrvBaseline, baselineSleepPerformance: sleepBaseline,
            baselineRestingHeartRate: rhrBaseline
        ))
        XCTAssertEqual(result.hrvBaseline, 52, accuracy: 0.0001)
        XCTAssertEqual(result.sleepBaseline, 0.89, accuracy: 0.0001)
        XCTAssertEqual(result.rhrBaseline, 51, accuracy: 0.0001)
        XCTAssertTrue((0...100).contains(result.score))
    }

    func testRHRCorrectionOfPlus4Point6Applied() throws {
        // Same inputs but RHR 4.6 higher should produce lower RHR component
        let resultNormal = try XCTUnwrap(RECLRecoveryScorer.calculate(
            currentHRV: 55, currentSleepPerformance: 0.90, currentRestingHeartRate: 50,
            baselineHRV: hrvBaseline, baselineSleepPerformance: sleepBaseline,
            baselineRestingHeartRate: rhrBaseline
        ))
        let resultCorrected = try XCTUnwrap(RECLRecoveryScorer.calculate(
            currentHRV: 55, currentSleepPerformance: 0.90, currentRestingHeartRate: 54.6,
            baselineHRV: hrvBaseline, baselineSleepPerformance: sleepBaseline,
            baselineRestingHeartRate: rhrBaseline
        ))
        // The corrected RHR (54.6 + 4.6 = 59.2) should give lower component than normal (50 + 4.6 = 54.6)
        XCTAssertLessThan(resultCorrected.rhrComponent, resultNormal.rhrComponent)
    }

    func testHRVRatioMapsViaLogisticCurve() throws {
        // HRV at baseline (ratio 1.0) should give ~50
        let atBaseline = try XCTUnwrap(RECLRecoveryScorer.calculate(
            currentHRV: 52, currentSleepPerformance: 0.89, currentRestingHeartRate: 51,
            baselineHRV: hrvBaseline, baselineSleepPerformance: sleepBaseline,
            baselineRestingHeartRate: rhrBaseline
        ))
        XCTAssertEqual(atBaseline.hrvComponent, 50, accuracy: 1.0)

        // HRV well above baseline should approach 100
        let highHRV = try XCTUnwrap(RECLRecoveryScorer.calculate(
            currentHRV: 100, currentSleepPerformance: 0.89, currentRestingHeartRate: 51,
            baselineHRV: hrvBaseline, baselineSleepPerformance: sleepBaseline,
            baselineRestingHeartRate: rhrBaseline
        ))
        XCTAssertGreaterThan(highHRV.hrvComponent, 90)

        // HRV well below baseline should approach 0
        let lowHRV = try XCTUnwrap(RECLRecoveryScorer.calculate(
            currentHRV: 20, currentSleepPerformance: 0.89, currentRestingHeartRate: 51,
            baselineHRV: hrvBaseline, baselineSleepPerformance: sleepBaseline,
            baselineRestingHeartRate: rhrBaseline
        ))
        XCTAssertLessThan(lowHRV.hrvComponent, 10)
    }

    func testSleepPerformanceLinearMapping() throws {
        // Sleep at baseline should give ~50
        let atBaseline = try XCTUnwrap(RECLRecoveryScorer.calculate(
            currentHRV: 52, currentSleepPerformance: 0.89, currentRestingHeartRate: 51,
            baselineHRV: hrvBaseline, baselineSleepPerformance: sleepBaseline,
            baselineRestingHeartRate: rhrBaseline
        ))
        XCTAssertEqual(atBaseline.sleepComponent, 50, accuracy: 1.0)

        // Sleep 0.20 above baseline should approach 100
        let highSleep = try XCTUnwrap(RECLRecoveryScorer.calculate(
            currentHRV: 52, currentSleepPerformance: 1.09, currentRestingHeartRate: 51,
            baselineHRV: hrvBaseline, baselineSleepPerformance: sleepBaseline,
            baselineRestingHeartRate: rhrBaseline
        ))
        XCTAssertEqual(highSleep.sleepComponent, 100, accuracy: 1.0)

        // Sleep 0.20 below baseline should approach 0
        let lowSleep = try XCTUnwrap(RECLRecoveryScorer.calculate(
            currentHRV: 52, currentSleepPerformance: 0.69, currentRestingHeartRate: 51,
            baselineHRV: hrvBaseline, baselineSleepPerformance: sleepBaseline,
            baselineRestingHeartRate: rhrBaseline
        ))
        XCTAssertEqual(lowSleep.sleepComponent, 0, accuracy: 1.0)
    }

    func testWeightedCombination() throws {
        // HRV 50%, Sleep 30%, RHR 20%
        let result = try XCTUnwrap(RECLRecoveryScorer.calculate(
            currentHRV: 52, currentSleepPerformance: 0.89, currentRestingHeartRate: 51,
            baselineHRV: hrvBaseline, baselineSleepPerformance: sleepBaseline,
            baselineRestingHeartRate: rhrBaseline
        ))
        // All at baseline -> 50*0.5 + 50*0.3 + 50*0.2 = 50
        XCTAssertEqual(result.score, 50)
    }

    func testRejectsNonFiniteOrOutOfRangeMeasurements() {
        XCTAssertNil(RECLRecoveryScorer.calculate(
            currentHRV: .nan, currentSleepPerformance: 0.9, currentRestingHeartRate: 50,
            baselineHRV: hrvBaseline, baselineSleepPerformance: sleepBaseline,
            baselineRestingHeartRate: rhrBaseline
        ))
        XCTAssertNil(RECLRecoveryScorer.calculate(
            currentHRV: 55, currentSleepPerformance: -0.1, currentRestingHeartRate: 50,
            baselineHRV: hrvBaseline, baselineSleepPerformance: sleepBaseline,
            baselineRestingHeartRate: rhrBaseline
        ))
        XCTAssertNil(RECLRecoveryScorer.calculate(
            currentHRV: 55, currentSleepPerformance: 1.1, currentRestingHeartRate: 50,
            baselineHRV: hrvBaseline, baselineSleepPerformance: sleepBaseline,
            baselineRestingHeartRate: rhrBaseline
        ))
    }

    func testScoreIsClampedToZeroThroughOneHundred() throws {
        let low = try XCTUnwrap(RECLRecoveryScorer.calculate(
            currentHRV: 1, currentSleepPerformance: 0, currentRestingHeartRate: 100,
            baselineHRV: hrvBaseline, baselineSleepPerformance: sleepBaseline,
            baselineRestingHeartRate: rhrBaseline
        ))
        XCTAssertEqual(low.score, 0)

        let high = try XCTUnwrap(RECLRecoveryScorer.calculate(
            currentHRV: 200, currentSleepPerformance: 1.0, currentRestingHeartRate: 40,
            baselineHRV: hrvBaseline, baselineSleepPerformance: sleepBaseline,
            baselineRestingHeartRate: rhrBaseline
        ))
        XCTAssertEqual(high.score, 100)
    }
}
