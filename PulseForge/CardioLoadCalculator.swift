import Foundation

/// Transparent cardio-load estimate from timestamped workout heart-rate samples.
/// This is not WHOOP Strain; it is an auditable intensity-weighted duration metric.
enum CardioLoadCalculator {
    struct Sample: Equatable {
        let timestamp: Date
        let endDate: Date
        let bpm: Double
    }

    static func calculate(samples: [Sample], measuredMaxHeartRate: Int,
                          maximumCreditedGapSeconds: TimeInterval = 60) -> Double? {
        guard (100...240).contains(measuredMaxHeartRate),
              maximumCreditedGapSeconds.isFinite,
              maximumCreditedGapSeconds > 0 else { return nil }

        let valid = samples
            .filter { $0.timestamp <= $0.endDate && $0.bpm.isFinite && (30...240).contains($0.bpm) }
            .sorted { $0.timestamp < $1.timestamp }

        var unique: [Sample] = []
        for sample in valid where unique.last?.timestamp != sample.timestamp {
            unique.append(sample)
        }
        guard !unique.isEmpty else { return nil }

        var points = 0.0
        for index in unique.indices {
            let sample = unique[index]
            let duration = unique.indices.contains(index + 1)
                ? unique[index + 1].timestamp.timeIntervalSince(sample.timestamp)
                : sample.endDate.timeIntervalSince(sample.timestamp)
            let creditedMinutes = min(maximumCreditedGapSeconds, max(0, duration)) / 60
            let intensity = min(1, max(0, sample.bpm / Double(measuredMaxHeartRate)))
            points += creditedMinutes * intensity * 100
        }
        return points.isFinite && points > 0 ? points : nil
    }
}

/// Experimental DS-E strain scorer (exp-weighted minutes >94 bpm strap scale).
///
/// This is an EXPERIMENTAL algorithm derived from wire observations, NOT the production
/// CardioLoadCalculator. It must be explicitly opted into and its results are never
/// mixed with production strain scores. Guardrails: ALGORITHM_FREEZE.md protects
/// the production algorithm; this is for research/comparison only.
enum DSEStrainScorer {
    struct Result: Equatable {
        let strain: Double
        let weightedMinutesAbove94: Double
        let totalMinutes: Double
    }

    /// Calculates experimental DS-E strain score.
    ///
    /// DS-E computes exponentially weighted minutes where heart rate exceeds 94 bpm,
    /// scaled for chest-strap heart rate characteristics. The exponential weighting
    /// emphasizes sustained high-intensity effort over brief spikes.
    ///
    /// - Parameters:
    ///   - samples: Timestamped heart rate samples from a workout
    ///   - halfLifeMinutes: Exponential decay half-life in minutes (default 5.0)
    ///   - thresholdBPM: Heart rate threshold for strain accumulation (default 94)
    ///   - strapScale: Scaling factor for strap HR vs optical (default 1.0)
    /// - Returns: Experimental DS-E result, or nil if inputs invalid
    static func calculate(samples: [CardioLoadCalculator.Sample],
                          halfLifeMinutes: Double = 5.0,
                          thresholdBPM: Double = 94.0,
                          strapScale: Double = 1.0) -> Result? {
        guard halfLifeMinutes > 0, halfLifeMinutes.isFinite,
              thresholdBPM > 0, thresholdBPM.isFinite,
              strapScale > 0, strapScale.isFinite else { return nil }

        let valid = samples
            .filter { $0.timestamp <= $0.endDate && $0.bpm.isFinite && (30...240).contains($0.bpm) }
            .sorted { $0.timestamp < $1.timestamp }

        var unique: [CardioLoadCalculator.Sample] = []
        for sample in valid where unique.last?.timestamp != sample.timestamp {
            unique.append(sample)
        }
        guard !unique.isEmpty else { return nil }

        let decayConstant = log(2) / halfLifeMinutes // λ = ln(2) / half-life
        var weightedMinutes = 0.0
        var totalMinutes = 0.0

        for index in unique.indices {
            let sample = unique[index]
            let duration = unique.indices.contains(index + 1)
                ? unique[index + 1].timestamp.timeIntervalSince(sample.timestamp)
                : sample.endDate.timeIntervalSince(sample.timestamp)
            let minutes = max(0, duration) / 60
            totalMinutes += minutes

            if sample.bpm > thresholdBPM {
                // Exponential weight: e^(-λ * t) where t is minutes from start
                // For simplicity, weight each minute by its position in the workout
                let timeFromStart = unique.prefix(index).reduce(0) { acc, s in
                    let d = unique.indices.contains(unique.firstIndex(of: s)! + 1)
                        ? unique[unique.firstIndex(of: s)! + 1].timestamp.timeIntervalSince(s.timestamp)
                        : s.endDate.timeIntervalSince(s.timestamp)
                    return acc + max(0, d) / 60
                }
                let weight = exp(-decayConstant * timeFromStart)
                weightedMinutes += minutes * weight * strapScale
            }
        }

        // Strain is weighted minutes above threshold, scaled to 0-21 range (like WHOOP)
        let strain = min(21, weightedMinutes * 2.0) // ~2 min per strain point
        return Result(strain: strain, weightedMinutesAbove94: weightedMinutes, totalMinutes: totalMinutes)
    }
}
