import CoreAudio
import Foundation

@main
struct TempoTests {
    static func main() throws {
        for tempo in [55.0, 72, 95, 120, 137, 176, 209] {
            let input = try TestAudio(sampleRate: 44_100)
            let readings = input.play(seconds: 7) { kick($0, bpm: tempo) }
            requireTempo(readings, bpm: tempo, name: "\(Int(tempo)) BPM kick")
        }

        let input = try TestAudio(sampleRate: 48_000)
        let groove = input.play(seconds: 8) { drums($0, bpm: 126) }
        requireTempo(groove, bpm: 126, name: "Stereo drum groove")

        let changed = input.play(seconds: 9) { drums($0, bpm: 98) }
        requireTempo(changed, bpm: 98, name: "Change from 126 to 98 BPM")

        let silence = input.play(seconds: 2) { _ in 0 }
        require(silence.last == .quiet, "Silence clears a previous tempo within two seconds", silence)

        for pitch in [45.0, 61, 123, 440] {
            let tone = input.play(seconds: 8) { Float(0.1 * sin(2 * .pi * pitch * $0)) }
            require(tone.allSatisfy { $0 == .listening }, "Sustained \(Int(pitch)) Hz tone has no tempo", tone)
        }
        let startedAgain = input.play(seconds: 8) { 0.03 * kick($0, bpm: 105) }
        requireTempo(startedAgain, bpm: 105, name: "A quiet beat after a sustained tone")
    }

    private static func kick(_ time: Double, bpm: Double) -> Float {
        let elapsed = unwrappedBeat(time, bpm: bpm)
        return Float(sin(2 * .pi * 62 * elapsed) * exp(-elapsed * 40) * 0.7)
    }

    private static func drums(_ time: Double, bpm: Double) -> Float {
        let step = Int(time * bpm / 60)
        let elapsed = unwrappedBeat(time, bpm: bpm)
        let offbeat = unwrappedBeat(time, bpm: bpm * 2)
        let hat = 0.12 * sin(2 * .pi * 6380 * offbeat) * exp(-offbeat * 100)
        let snare = 0.48 * sin(2 * .pi * 820 * elapsed) * exp(-elapsed * 70)
        let backbeat = step.isMultiple(of: 2) ? Double(kick(time, bpm: bpm)) : snare
        let bassline = 0.08 * sin(2 * .pi * 108 * time) * (0.7 + 0.3 * cos(2 * .pi * bpm / 60 * time))
        return Float(hat + backbeat + bassline)
    }

    private static func unwrappedBeat(_ time: Double, bpm: Double) -> Double {
        time.truncatingRemainder(dividingBy: 60 / bpm)
    }

    private static func requireTempo(_ readings: [TempoReading], bpm: Double, name: String) {
        let lastThreeCorrect = readings.suffix(3).allSatisfy { reading in
            guard case let .bpm(value) = reading else { return false }
            return abs(Double(value) - bpm) <= 1
        }
        require(lastThreeCorrect, name, readings)
    }

    private static func require(_ result: Bool, _ name: String, _ readings: [TempoReading]) {
        guard result else {
            print("FAIL \(name)\n\(readings)")
            exit(1)
        }
        print("PASS \(name)")
    }
}

private final class TestAudio {
    private let sampleRate: Int
    private let features: AudioFeatureBuffer
    private var estimator: TempoEstimator
    private var frames = Array(repeating: TempoAudioFrame(), count: 512)

    init(sampleRate: Int) throws {
        self.sampleRate = sampleRate
        features = try AudioFeatureBuffer(sampleRate: Double(sampleRate))
        estimator = TempoEstimator(frameRate: features.frameRate)
    }

    func play(seconds: Int, signal: (Double) -> Float) -> [TempoReading] {
        let samplesPerReading = sampleRate / 2
        var samples = [Float](repeating: 0, count: 2 * samplesPerReading)
        return (0..<(seconds * 2)).map { reading in
            for index in 0..<samplesPerReading {
                let time = Double(reading * samplesPerReading + index) / Double(sampleRate)
                samples[2 * index] = signal(time)
                samples[2 * index + 1] = -samples[2 * index]
            }
            samples.withUnsafeMutableBufferPointer { samples in
                let start = samples.baseAddress!
                for offset in stride(from: 0, to: samples.count, by: 1024) {
                    let count = min(1024, samples.count - offset)
                    let buffer = AudioBuffer(
                        mNumberChannels: 2,
                        mDataByteSize: UInt32(count * MemoryLayout<Float>.stride),
                        mData: start + offset
                    )
                    var input = AudioBufferList(mNumberBuffers: 1, mBuffers: buffer)
                    features.push(&input)
                }
            }
            let count = features.read(into: &frames)
            estimator.add(frames.prefix(count))
            return estimator.reading()
        }
    }
}
