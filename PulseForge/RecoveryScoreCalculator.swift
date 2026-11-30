import Foundation

/// Transparent readiness estimate. Requires at least three prior daily baseline
/// observations for both metrics and uses medians to reduce single-day outliers.
enum RecoveryScoreCalculator {
    struct Result: Equatable {
        let score: Int
        let hrvComponent: Double
        let restingHeartRateComponent: Double
        let hrvBaseline: Double
        let restingHeartRateBaseline: Double
    }

    static func calculate(currentHRV: Double,
                          currentRestingHeartRate: Double,
                          baselineHRV: [Double],
                          baselineRestingHeartRate: [Double],
                          minimumBaselineDays: Int = 3) -> Result? {
        guard currentHRV.isFinite, currentRestingHeartRate.isFinite,
              currentHRV > 0, currentRestingHeartRate > 0,
              minimumBaselineDays >= 1,
              baselineHRV.count >= minimumBaselineDays,
              baselineRestingHeartRate.count >= minimumBaselineDays,
              baselineHRV.allSatisfy({ $0.isFinite && $0 > 0 }),
              baselineRestingHeartRate.allSatisfy({ $0.isFinite && $0 > 0 }) else {
            return nil
        }

        let hrvBaseline = median(baselineHRV)
        let rhrBaseline = median(baselineRestingHeartRate)
        guard hrvBaseline > 0, rhrBaseline > 0 else { return nil }

        let hrv = clamp(50 + 50 * ((currentHRV / hrvBaseline) - 1) / 0.30, 0...100)
        let rhr = clamp(50 + 5 * (rhrBaseline - currentRestingHeartRate), 0...100)
        let score = Int((0.60 * hrv + 0.40 * rhr).rounded())
        return Result(score: score, hrvComponent: hrv,
                      restingHeartRateComponent: rhr,
                      hrvBaseline: hrvBaseline,
                      restingHeartRateBaseline: rhrBaseline)
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[middle - 1] + sorted[middle]) / 2
        }
        return sorted[middle]
    }

    private static func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        min(range.upperBound, max(range.lowerBound, value))
    }
}

/// Experimental REC-L recovery scorer (logistic HRV baseline + sleep performance + RHR with +4.6 correction).
///
/// This is an EXPERIMENTAL algorithm derived from wire observations, NOT the production
/// RecoveryScoreCalculator. It must be explicitly opted into and its results are never
/// mixed with production recovery scores. Guardrails: ALGORITHM_FREEZE.md protects
/// the production algorithm; this is for research/comparison only.
enum RECLRecoveryScorer {
    struct Result: Equatable {
        let score: Int
        let hrvComponent: Double
        let sleepComponent: Double
        let rhrComponent: Double
        let hrvBaseline: Double
        let sleepBaseline: Double
        let rhrBaseline: Double
    }

    /// Calculates experimental REC-L recovery score.
    ///
    /// - Parameters:
    ///   - currentHRV: Current HRV in ms (RMSSD)
    ///   - currentSleepPerformance: Sleep performance ratio 0.0-1.0 (actual/need)
    ///   - currentRestingHeartRate: Current RHR in bpm
    ///   - baselineHRV: Historical HRV baselines (ms), minimum 7 days
    ///   - baselineSleepPerformance: Historical sleep performance ratios, minimum 7 days
    ///   - baselineRestingHeartRate: Historical RHR baselines (bpm), minimum 7 days
    /// - Returns: Experimental REC-L result, or nil if inputs invalid
    static func calculate(currentHRV: Double,
                          currentSleepPerformance: Double,
                          currentRestingHeartRate: Double,
                          baselineHRV: [Double],
                          baselineSleepPerformance: [Double],
                          baselineRestingHeartRate: [Double],
                          minimumBaselineDays: Int = 7) -> Result? {
        guard currentHRV.isFinite, currentSleepPerformance.isFinite, currentRestingHeartRate.isFinite,
              currentHRV > 0, currentSleepPerformance >= 0, currentSleepPerformance <= 1.0,
              currentRestingHeartRate > 0,
              minimumBaselineDays >= 1,
              baselineHRV.count >= minimumBaselineDays,
              baselineSleepPerformance.count >= minimumBaselineDays,
              baselineRestingHeartRate.count >= minimumBaselineDays,
              baselineHRV.allSatisfy({ $0.isFinite && $0 > 0 }),
              baselineSleepPerformance.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1.0 }),
              baselineRestingHeartRate.allSatisfy({ $0.isFinite && $0 > 0 }) else {
            return nil
        }

        let hrvBaseline = median(baselineHRV)
        let sleepBaseline = median(baselineSleepPerformance)
        let rhrBaseline = median(baselineRestingHeartRate)
        guard hrvBaseline > 0, sleepBaseline > 0, rhrBaseline > 0 else { return nil }

        // Logistic HRV component: maps ratio to 0-100 via logistic curve
        let hrvRatio = currentHRV / hrvBaseline
        let hrvComponent = clamp(100 / (1 + exp(-10 * (hrvRatio - 1))), 0...100)

        // Sleep performance component: linear mapping with baseline center
        let sleepComponent = clamp(50 + 50 * (currentSleepPerformance - sleepBaseline) / 0.20, 0...100)

        // RHR component with +4.6 bpm correction (WHOOP observed offset)
        let correctedRHR = currentRestingHeartRate + 4.6
        let rhrComponent = clamp(50 + 5 * (rhrBaseline - correctedRHR), 0...100)

        // Weighted combination: HRV 50%, Sleep 30%, RHR 20%
        let score = Int((0.50 * hrvComponent + 0.30 * sleepComponent + 0.20 * rhrComponent).rounded())
        return Result(score: score,
                      hrvComponent: hrvComponent,
                      sleepComponent: sleepComponent,
                      rhrComponent: rhrComponent,
                      hrvBaseline: hrvBaseline,
                      sleepBaseline: sleepBaseline,
                      rhrBaseline: rhrBaseline)
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[middle - 1] + sorted[middle]) / 2
        }
        return sorted[middle]
    }

    private static func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        min(range.upperBound, max(range.lowerBound, value))
    }
}
