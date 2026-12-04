import Foundation

/// Represents a single sample point for Rest Mode analysis.
struct RestSampleInput: Equatable, Sendable {
    let timestamp: Date
    let bpm: Double
    let isStationary: Bool
}

/// Summary metrics computed from continuous Rest Mode monitoring.
struct RestAnalysisResult: Equatable, Sendable {
    let sessionRestingHR: Double
    let avgBPM: Double
    let minBPM: Double
    let maxBPM: Double
    let stationaryAvgBPM: Double
    let hrDriftBPM: Double
    let sampleVariabilityIndex: Double
    let stationaryRatio: Double
    let sampleCount: Int
    let stationarySampleCount: Int
}

/// Pure analytics engine for stationary Rest Mode HR streams.
enum RestMetricsAnalyzer {
    static func analyze(samples: [RestSampleInput]) -> RestAnalysisResult? {
        let valid = samples.filter { $0.bpm >= 30 && $0.bpm <= 230 }
            .sorted { $0.timestamp < $1.timestamp }
        guard !valid.isEmpty else { return nil }

        let allBPMs = valid.map(\.bpm)
        let overallAvg = allBPMs.reduce(0, +) / Double(allBPMs.count)
        let overallMin = allBPMs.min() ?? overallAvg
        let overallMax = allBPMs.max() ?? overallAvg

        let stationarySamples = valid.filter(\.isStationary)
        let stationaryRatio = Double(stationarySamples.count) / Double(valid.count)

        // Fall back to all samples if insufficient stationary points exist yet.
        let analysisSet = stationarySamples.count >= 3 ? stationarySamples : valid
        let analysisBPMs = analysisSet.map(\.bpm)
        let stationaryAvg = analysisBPMs.reduce(0, +) / Double(analysisBPMs.count)

        let sessionRestingHR = computeRestingHR(from: analysisSet)
        let drift = computeDrift(from: analysisBPMs)
        let variability = computeSampleVariabilityIndex(from: analysisBPMs)

        return RestAnalysisResult(
            sessionRestingHR: sessionRestingHR,
            avgBPM: overallAvg,
            minBPM: overallMin,
            maxBPM: overallMax,
            stationaryAvgBPM: stationaryAvg,
            hrDriftBPM: drift,
            sampleVariabilityIndex: variability,
            stationaryRatio: stationaryRatio,
            sampleCount: valid.count,
            stationarySampleCount: stationarySamples.count
        )
    }

    /// Computes sustained 60-second minimum rolling average BPM while stationary,
    /// falling back to the 10th percentile for short sessions (< 90s or sparse samples).
    private static func computeRestingHR(from samples: [RestSampleInput]) -> Double {
        guard let firstTime = samples.first?.timestamp,
              let lastTime = samples.last?.timestamp else {
            return 0
        }

        let totalSpan = lastTime.timeIntervalSince(firstTime)
        if totalSpan >= 90 {
            var bestWindowAvg: Double?
            var left = 0
            var runningSum = 0.0

            for right in samples.indices {
                runningSum += samples[right].bpm
                while samples[right].timestamp.timeIntervalSince(samples[left].timestamp) > 60.0 {
                    runningSum -= samples[left].bpm
                    left += 1
                }
                let windowDuration = samples[right].timestamp.timeIntervalSince(samples[left].timestamp)
                let count = right - left + 1
                if windowDuration >= 45.0 && count >= 4 {
                    let avg = runningSum / Double(count)
                    if let currentBest = bestWindowAvg {
                        bestWindowAvg = min(currentBest, avg)
                    } else {
                        bestWindowAvg = avg
                    }
                }
            }
            if let bestWindowAvg {
                return bestWindowAvg
            }
        }

        // Short session fallback: 10th percentile stationary BPM
        let sortedBPM = samples.map(\.bpm).sorted()
        let idx = max(0, min(sortedBPM.count - 1, Int((Double(sortedBPM.count - 1) * 0.10).rounded())))
        return sortedBPM[idx]
    }

    /// Difference between final 25% mean BPM and initial 25% mean BPM.
    private static func computeDrift(from bpms: [Double]) -> Double {
        guard bpms.count >= 4 else { return 0 }
        let sliceCount = max(1, bpms.count / 4)
        let head = bpms.prefix(sliceCount)
        let tail = bpms.suffix(sliceCount)
        let headMean = head.reduce(0, +) / Double(head.count)
        let tailMean = tail.reduce(0, +) / Double(tail.count)
        return tailMean - headMean
    }

    /// Sample-interval variability proxy (RMSSD of consecutive BPM-derived IBI equivalents in ms).
    private static func computeSampleVariabilityIndex(from bpms: [Double]) -> Double {
        guard bpms.count >= 2 else { return 0 }
        let ibis = bpms.map { 60000.0 / max(30.0, $0) }
        var sumSqDiff = 0.0
        for i in 1..<ibis.count {
            let diff = ibis[i] - ibis[i - 1]
            sumSqDiff += diff * diff
        }
        return sqrt(sumSqDiff / Double(ibis.count - 1))
    }
}
