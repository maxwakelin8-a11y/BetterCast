import DictationCore
import Foundation
import Testing

@testable import Tinycast

extension DictationSuite {
    @Suite("Finishing a dictation")
    @MainActor
    struct ProcessorTests {
        private struct Offline: LocalizedError { var errorDescription: String? { "Offline" } }

        private func processor(
            _ rewrite: @escaping DictationProcessor.Rewrite
        ) -> DictationProcessor {
            DictationProcessor(
                transcribe: { _, _, _, _ in DictationTranscript("") }, rewrite: rewrite)
        }

        private let spoken = "please send the report to Anna before lunch on Friday"

        @Test("A good rewrite is used and its prompt kept")
        func acceptedRewrite() async {
            let result = "Please send the report to Anna before lunch on Friday."
            let outcome = await processor { _, _ in result }.finish(
                spoken, profile: DictationProfile(name: "Test", preset: .message),
                context: DictationContext(),
                library: DictationLibrary())
            #expect(outcome.text == result)
            #expect(outcome.prompt?.contains("Anna") == true)
            #expect(outcome.fallback == nil)
        }

        @Test("A model that fails or refuses leaves the spoken words")
        func fallback() async {
            let profile = DictationProfile(name: "Test", preset: .message)
            let failed = await processor { _, _ in throw Offline() }.finish(
                spoken, profile: profile, context: DictationContext(), library: DictationLibrary())
            #expect(failed.text == spoken)
            #expect(failed.rewriteError == "Offline")
            let empty = await processor { _, _ in "" }.finish(
                spoken, profile: profile, context: DictationContext(), library: DictationLibrary())
            #expect(empty.text == spoken)
            #expect(empty.fallback != nil)
            #expect(empty.rewriteError == nil)
        }

        @Test("Voice to text never asks a model")
        func voiceToText() async {
            let outcome = await processor { _, _ in
                Issue.record("Asked"); return ""
            }.finish(
                spoken, profile: DictationProfile(name: "Test", preset: .voiceToText),
                context: DictationContext(),
                library: DictationLibrary())
            #expect(outcome.text == spoken)
        }

        @Test("A failed edit leaves the selection as it was")
        func failedEdit() async {
            var context = DictationContext()
            context.selection = "The original sentence."
            let outcome = await processor { _, _ in throw Offline() }.finish(
                "make this shorter", profile: DictationProfile(name: "Test", preset: .assistant),
                context: context,
                library: DictationLibrary())
            #expect(outcome.text == "The original sentence.")
        }

        @Test("Long speech is rewritten in parts")
        func longSpeech() async {
            let sentence = "This is a sentence with exactly nine words inside. "
            var asked = 0
            let outcome = await processor { _, _ in
                asked += 1
                return ""
            }.finish(
                String(repeating: sentence, count: 100),
                profile: DictationProfile(name: "Test", preset: .message),
                context: DictationContext(), library: DictationLibrary())
            #expect(asked > 1)
            #expect(outcome.text.split(separator: " ").count == 900)
        }

        @Test("Requests to the speech model never overlap")
        func oneAtATime() async throws {
            var running = 0
            var most = 0
            let processor = DictationProcessor(transcribe: { _, _, _, _ in
                running += 1
                most = max(most, running)
                await Task.yield()
                running -= 1
                return DictationTranscript("ok")
            })
            let tone = Speech.tone(seconds: 1.5)
            async let first = processor.transcribe(tone, model: .cohere, options: DictationOptions())
            async let second = processor.transcribe(tone, model: .cohere, options: DictationOptions())
            _ = try await (first, second)
            #expect(most == 1)
        }

        @Test("A file is transcribed in parts whose times run on")
        func file() async throws {
            let scratch = try ScratchDirectory("dictation-file")
            let url = scratch.url.appending(path: "talk.m4a")
            try DictationAudioFile.write(Speech.tone(seconds: 130), to: url)
            let processor = DictationProcessor(transcribe: { _, _, _, _ in
                DictationTranscript("word", segments: [.init(start: 0, end: 1, text: "word")])
            })
            var progress: [Double] = []
            let result = try await processor.transcribe(
                file: DictationAudioFile.open(url), model: .cohere, options: DictationOptions(),
                onProgress: { progress.append($0) })
            #expect(result.transcript.text == "word word")
            #expect(result.transcript.segments.count == 2)
            #expect(try #require(result.transcript.segments.last?.start) > 60)
            #expect(progress == progress.sorted())
            #expect(abs(result.duration - 130) < 1)
        }
    }

    @Suite("Transcribing while recording")
    @MainActor
    struct BackgroundTranscriberTests {
        @Test("Settled sentences are not heard again")
        func settledSentences() async throws {
            let samples = Speech.tone(seconds: 40)
            var heard: [Int] = []
            var passes = 0
            var shown: [String] = []
            let transcriber = DictationBackgroundTranscriber(
                snapshot: { Array(samples[$0..<(16_000 * 20)]) },
                transcribe: { part in
                    heard.append(part.count)
                    let length = Double(part.count) / 16_000
                    return DictationTranscript(
                        "One. Two.",
                        segments: [
                            .init(start: 0, end: length / 2 - 0.5, text: "One."),
                            .init(start: length / 2 + 0.5, end: length, text: "Two.")
                        ])
                },
                pace: { _ in
                    passes += 1
                    if passes > 1 { throw CancellationError() }
                }, onText: { shown.append($0) })
            transcriber.start {}
            await transcriber.waitUntilStopped()
            let result = try await transcriber.finish(samples)
            #expect(shown == ["One. Two."])
            #expect(heard == [16_000 * 20, 16_000 * 30])
            #expect(result.text == "One. One. Two.")
            #expect(try #require(result.segments.last?.end) == 40)
        }

        @Test("A pause at the end reuses the last pass")
        func quietEnding() async throws {
            let samples = Speech.tone(seconds: 5) + Speech.silence(seconds: 1.5)
            var count = 0
            var passes = 0
            let transcriber = DictationBackgroundTranscriber(
                snapshot: { Array(samples[$0..<(16_000 * 6)]) },
                transcribe: { _ in
                    count += 1
                    return DictationTranscript("Hello.")
                },
                pace: { _ in
                    passes += 1
                    if passes > 1 { throw CancellationError() }
                }, onText: { _ in })
            transcriber.start {}
            await transcriber.waitUntilStopped()
            #expect(try await transcriber.finish(samples).text == "Hello.")
            #expect(count == 1)
        }
    }
}
