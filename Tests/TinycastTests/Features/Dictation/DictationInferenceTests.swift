import DictationCore
import Foundation
import Testing

@testable import Tinycast

extension DictationSuite {
    @Suite("Inference")
    struct DictationInferenceTests {
        // MARK: Listening bands

        @Test func silenceLeavesTheWaveformFlat() throws {
            let waveform = try DictationSpectrum()
            #expect(
                waveform.levels(for: [Float](repeating: 0, count: 512)[...])
                    == [Float](repeating: 0, count: 21))
            #expect(waveform.levels(for: [Float]()[...]).allSatisfy { $0 == 0 })
        }

        @Test(arguments: [(440.0, 11), (2500.0, 18)])
        func toneLandsInItsListeningBand(_ frequency: Double, _ band: Int) throws {
            let waveform = try DictationSpectrum()
            let tone = (0..<800).map { Float(0.2 * sin(2 * .pi * frequency * Double($0) / 16_000)) }
            let levels = waveform.levels(for: tone[...])
            let peak = try #require(levels.indices.max { levels[$0] < levels[$1] })
            #expect(levels.count == 21)
            #expect(abs(peak - band) <= 1)
            #expect(levels.allSatisfy { $0.isFinite && (0...1).contains($0) })
            #expect(levels == waveform.levels(for: tone.suffix(512)))
        }

        // MARK: Audio chunks and live cuts

        struct Samples: Sendable, CustomTestStringConvertible {
            let count: Int
            var level: Float = 0.5
            var pause: Range<Int>?

            var values: [Float] {
                var values = [Float](repeating: level, count: count)
                if let pause { values.replaceSubrange(pause, with: repeatElement(0, count: pause.count)) }
                return values
            }

            var testDescription: String {
                "\(count) at \(level)" + (pause.map { ", silent \($0.lowerBound)..<\($0.upperBound)" } ?? "")
            }
        }

        @Test func chunksCoverTheAudioAndCutOnlyInAPause() throws {
            let samples = Samples(count: 480_001, pause: 210_000..<218_000).values
            let ranges = DictationAudioChunks.ranges(in: samples, maximum: 240_000)
            let first = try #require(ranges.first)
            #expect(first.lowerBound == 0)
            #expect(ranges.last?.upperBound == samples.count)
            #expect((210_000..<218_000).contains(first.upperBound))
            #expect(ranges.allSatisfy { !$0.isEmpty && $0.count <= 240_000 })
            #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
        }

        @Test func noAudioHasNoChunks() {
            #expect(DictationAudioChunks.ranges(in: [], maximum: 240_000).isEmpty)
        }

        private static let live = Samples(count: 48_000, pause: 40_000..<43_200)

        @Test(arguments: [
            (live, 0, 48_000, 41_600), (Samples(count: 48_000), 0, 48_000, 46_400),
            (live, 46_400, 48_000, 46_400), (Samples(count: 0), 0, 0, 0)
        ])
        func liveCut(_ samples: Samples, _ start: Int, _ end: Int, _ cut: Int) {
            #expect(DictationAudioChunks.liveCut(in: samples.values, from: start, to: end) == cut)
        }

        private static let steady = Samples(count: 100_000, pause: 80_000..<83_200)

        @Test(arguments: [
            (steady, 90_000, 81_520), (Samples(count: 100_000), 90_000, 58_000), (steady, 10_000, 0)
        ])
        func liveOverlapStart(_ samples: Samples, _ start: Int, _ overlap: Int) {
            #expect(DictationAudioChunks.liveOverlapStart(in: samples.values, before: start) == overlap)
        }

        @Test(arguments: [
            (Samples(count: 48_000, pause: 32_000..<48_000), true), (Samples(count: 48_000), false),
            (Samples(count: 48_000, level: 0), false), (Samples(count: 16_000), false)
        ])
        func endsInPause(_ samples: Samples, _ pauses: Bool) {
            #expect(
                DictationAudioChunks.endsInPause(in: samples.values, from: 0, to: samples.count) == pauses)
        }
    }
}
