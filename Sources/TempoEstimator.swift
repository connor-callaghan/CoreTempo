import Foundation

enum TempoReading: Equatable {
    case quiet
    case listening
    case bpm(Int)
}

/// Compares a short history of note and drum attacks at different beat intervals.
struct TempoEstimator {
    private let frameRate: Double
    private let minimumFrames: Int
    private let silenceLimit: Int
    private var history: [Double]
    private var nextFrame = 0
    private var frameCount = 0
    private var silentFrames = 0
    private var lastBass = 0.0
    private var lastMid = 0.0
    private var lastTreble = 0.0
    private var stableTempo: Double?
    private var pendingTempo: Double?
    private var missedEstimates = 0

    init(frameRate: Double) {
        self.frameRate = frameRate
        minimumFrames = Int((frameRate * 3.2).rounded())
        silenceLimit = Int((frameRate * 1.4).rounded())
        history = Array(repeating: 0, count: Int((frameRate * 6.5).rounded()))
        silentFrames = silenceLimit
    }

    mutating func add(_ frames: ArraySlice<TempoAudioFrame>) {
        for frame in frames {
            let power = frame.bass + frame.mid + frame.treble
            if !power.isFinite || power < 0.000_000_16 {
                if silentFrames < silenceLimit {
                    silentFrames += 1
                    if silentFrames == silenceLimit { reset() }
                }
                if silentFrames == silenceLimit { continue }
            } else {
                silentFrames = 0
            }

            let bass = log1p(30_000 * Double(max(0, frame.bass)))
            let mid = log1p(30_000 * Double(max(0, frame.mid)))
            let treble = log1p(30_000 * Double(max(0, frame.treble)))
            let bassAttack = max(0, bass - lastBass - 0.075)
            let midAttack = max(0, mid - lastMid - 0.075)
            let trebleAttack = max(0, treble - lastTreble - 0.075)
            history[nextFrame] = bassAttack + 0.7 * midAttack + 0.4 * trebleAttack
            lastBass = bass
            lastMid = mid
            lastTreble = treble
            nextFrame = (nextFrame + 1) % history.count
            frameCount = min(frameCount + 1, history.count)
        }
    }

    mutating func reset() {
        nextFrame = 0
        frameCount = 0
        silentFrames = silenceLimit
        lastBass = 0
        lastMid = 0
        lastTreble = 0
        stableTempo = nil
        pendingTempo = nil
        missedEstimates = 0
    }

    mutating func reading() -> TempoReading {
        guard silentFrames < silenceLimit else { return .quiet }

        if let candidate = estimate() {
            missedEstimates = 0
            if let stableTempo, abs(candidate - stableTempo) <= max(2, stableTempo * 0.025) {
                self.stableTempo = 0.65 * stableTempo + 0.35 * candidate
                pendingTempo = nil
            } else if let pendingTempo, abs(candidate - pendingTempo) <= max(2, candidate * 0.025) {
                stableTempo = (candidate + pendingTempo) / 2
                self.pendingTempo = nil
            } else {
                pendingTempo = candidate
            }
        } else {
            pendingTempo = nil
            missedEstimates = min(2, missedEstimates + 1)
            if missedEstimates == 2 { stableTempo = nil }
        }

        return stableTempo.map { .bpm(Int($0.rounded())) } ?? .listening
    }

    private func estimate() -> Double? {
        guard frameCount >= minimumFrames else { return nil }

        let first = (nextFrame + history.count - frameCount) % history.count
        let frames = (0..<frameCount).map { history[(first + $0) % history.count] }
        // A short smoothing window lets slightly early and late attacks reinforce one another.
        let onsets = (2..<(frames.count - 2)).map { index in
            let early = frames[index - 2] + 2 * frames[index - 1]
            let late = frames[index + 2] + 2 * frames[index + 1]
            return (early + 3 * frames[index] + late) / 9
        }
        let shortest = Int((60 * frameRate / 210).rounded(.down))
        let longest = Int((60 * frameRate / 55).rounded(.up))
        let correlations = autocorrelation(onsets, through: 2 * longest + 3)

        var candidates: [(period: Double, score: Double)] = []
        for lag in shortest...longest {
            let left = correlations[lag - 1]
            let peak = correlations[lag]
            let right = correlations[lag + 1]
            guard peak >= 0.23, peak >= left, peak > right else { continue }

            let repeatPeak = correlations[(2 * lag - 2)...(2 * lag + 2)].max() ?? 0
            let strength = 0.72 * peak + 0.28 * repeatPeak
            guard repeatPeak >= 0.13, strength >= 0.31 else { continue }

            let curvature = (peak - left) + (peak - right)
            let offset = 0.5 * (right - left) / curvature
            let period = Double(lag) + offset
            let bpm = 60 * frameRate / period
            guard (54.5...210.5).contains(bpm) else { continue }

            // Resolve near ties toward a common beat rate. Stronger evidence can override it.
            let preference = 0.035 * max(0, 1 - abs(bpm - 118) / 80)
            candidates.append((period, strength + preference))
        }

        guard let best = candidates.max(by: { $0.score < $1.score }) else { return nil }
        let faster = candidates.first { candidate in
            let ratio = best.period / candidate.period
            let multiple = ratio.rounded()
            return (2...3).contains(multiple) && abs(ratio - multiple) < 0.06
                && candidate.score >= best.score - 0.10
        }
        return 60 * frameRate / (faster ?? best).period
    }

    private func autocorrelation(_ onsets: [Double], through maxLag: Int) -> [Double] {
        var sums = [0.0]
        var squares = [0.0]
        sums.reserveCapacity(onsets.count + 1)
        squares.reserveCapacity(onsets.count + 1)
        for value in onsets {
            sums.append(sums[sums.count - 1] + value)
            squares.append(squares[squares.count - 1] + value * value)
        }

        let end = onsets.count
        var result = Array(repeating: 0.0, count: maxLag + 1)
        for lag in 1...maxLag {
            let overlap = end - lag
            let count = Double(overlap)
            let earlySum = sums[overlap]
            let lateSum = sums[end] - sums[lag]
            let earlyEnergy = squares[overlap] - earlySum * earlySum / count
            let lateEnergy = squares[end] - squares[lag] - lateSum * lateSum / count
            guard earlyEnergy > 0.0001, lateEnergy > 0.0001 else { continue }
            var product = 0.0
            for index in 0..<overlap {
                product += onsets[index] * onsets[index + lag]
            }
            result[lag] = (product - earlySum * lateSum / count) / sqrt(earlyEnergy * lateEnergy)
        }
        return result
    }
}
