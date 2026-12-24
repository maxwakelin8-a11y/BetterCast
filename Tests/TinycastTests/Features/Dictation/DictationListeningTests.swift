import DictationCore
import Foundation
import Testing

@testable import Tinycast

/// A recording opens on the room, never in the middle of a sound.
private func spoken(seconds: Double) -> [Float] {
    Speech.silence(seconds: 0.1) + Speech.tone(seconds: seconds - 0.1)
}

extension DictationSuite {
    @Suite("Listening")
    struct ListeningTests {
        typealias Sound = DictationSpeechLevel.Sound

        // MARK: Levels

        @Test func aVoiceStandsOutFromTheRoom() {
            let sounds = DictationSpeechLevel.sounds(
                in: Speech.noise(seconds: 1) + Speech.tone(seconds: 1) + Speech.noise(seconds: 1))
            #expect(sounds.count == 150)
            #expect(sounds[..<50].allSatisfy { $0 != .speech })
            #expect(sounds[51..<100].allSatisfy { $0 == .speech })
            #expect(sounds[101...].allSatisfy { $0 != .speech })
        }

        // MARK: Pauses

        /// The seconds at which a recording is worth hearing, starting afresh after each.
        private func moments(_ samples: [Float]) -> [Double] {
            var listener = DictationPauseListener()
            var moments: [Double] = []
            // Microphones hand over whatever they have, never whole frames.
            for start in stride(from: 0, to: samples.count, by: 1_111) {
                listener.listen(to: Array(samples[start..<min(start + 1_111, samples.count)]))
                guard listener.isReady else { continue }
                moments.append(Double(listener.received) / 16_000)
                listener.startStretch()
            }
            #expect(listener.received == samples.count)
            return moments
        }

        @Test func aPauseIsAMomentToHearWhatWasSaid() throws {
            let moments = moments(
                spoken(seconds: 5) + Speech.silence(seconds: 1) + Speech.tone(seconds: 5)
                    + Speech.silence(seconds: 1))
            #expect(moments.count == 2)
            #expect((5.4...5.6).contains(try #require(moments.first)))
            #expect((11.4...11.6).contains(try #require(moments.last)))
        }

        @Test(arguments: [
            spoken(seconds: 2) + Speech.silence(seconds: 0.9),
            spoken(seconds: 3) + Speech.silence(seconds: 0.2) + Speech.tone(seconds: 2),
            Speech.silence(seconds: 20)
        ])
        func nothingIsHeardTooShortTooSoonOrSilent(_ samples: [Float]) {
            #expect(moments(samples).isEmpty)
        }

        @Test func somebodyWhoNeverPausesIsHeardAnyway() {
            let word = Speech.silence(seconds: 0.1) + Speech.tone(seconds: 0.4)
            #expect(moments((0..<30).flatMap { _ in word }).count == 2)
        }

        @Test func aClickIsNotSpeech() {
            let quiet = Speech.silence(seconds: 0.5)
            #expect(
                !DictationPauseListener.hasSpeech(in: quiet + Speech.tone(seconds: 0.05) + quiet, from: 0))
            #expect(DictationPauseListener.hasSpeech(in: quiet + Speech.tone(seconds: 0.3), from: 0))
        }

        @Test func speechIsNoticedFromTheMomentAsked() {
            let samples = spoken(seconds: 3) + Speech.silence(seconds: 3)
            #expect(!DictationPauseListener.hasSpeech(in: samples, from: 4 * 16_000))
            // Stopping in the middle of a word leaves the rest of it to hear.
            #expect(DictationPauseListener.hasSpeech(in: samples, from: 3 * 16_000 - 400))
            #expect(!DictationPauseListener.hasSpeech(in: samples, from: samples.count))
        }

        // MARK: Letting go

        /// Each frame of 20 ms as a letter: `s` speech, `q` quiet.
        @Test(arguments: [
            ("qqqqqqqqqqqq", "qq", true), ("qqqqqqqqqqqq", "sq", false),
            ("ssssssssssss", "qqqqqqqqq", false), ("ssssssssssss", "qqqqqqqqqq", true),
            ("ssssssssssss", "ssssssssssssssssssss", false),
            ("ssssssssssss", "ssssssssssssssqqqqqqqq", true),
            ("ssssssssssss", "ssssssssssssssssssssssssssssss", true), ("", "", false)
        ])
        func theTailLastsAsLongAsTheLastWord(_ before: String, _ after: String, _ isOver: Bool) {
            let sounds = (before + after).map { $0 == "s" ? Sound.speech : .quiet }
            #expect(DictationReleaseTail.isOver(sounds, release: before.count) == isOver)
        }

        // MARK: Seams

        @Test(arguments: [
            ("I went to the.", "Shop yesterday.", "I went to the shop yesterday."),
            ("I went home.", "Then I slept.", "I went home. Then I slept."),
            ("It was because.", "They left.", "It was because. They left."),
            ("We flew to", "Paris in May.", "We flew to Paris in May."),
            ("Then", "I left.", "Then I left."),
            ("Open the", "README file.", "Open the README file."),
            ("Ask", "Quiet about it.", "Ask Quiet about it."),
            ("Wait...", "What?", "Wait... What?"),
            ("", "Hello.", "Hello."), ("Hello.", " ", "Hello.")
        ])
        func piecesReadAsOneRecording(_ first: String, _ second: String, _ joined: String) {
            let result = DictationSeams.join(
                [first, second].map {
                    DictationTranscript($0, segments: [.init(start: 0, end: 1, text: $0)])
                },
                terms: ["Quiet"])
            #expect(result.text == joined)
            #expect(result.segments.map(\.text).joined(separator: " ") == joined)
        }

        @Test(arguments: [
            ("I saw Dr.", true), ("Ask J.", true), ("Bring some, e.g.", true), ("I went home.", false),
            ("It was I.", false), ("Really?", false), ("", false)
        ])
        func anAbbreviationEndsNoSentence(_ text: String, _ isAbbreviation: Bool) {
            #expect(DictationSeams.endsInAbbreviation(text) == isAbbreviation)
        }
    }

    @Suite("Transcribing while recording")
    @MainActor
    struct PieceTranscriberTests {
        /// Hears each piece as its length in seconds, and stops listening after `passes`.
        /// The sentences of a reply share its time evenly.
        @MainActor
        private final class Listener {
            var heard: [Int] = []
            var shown: [String] = []
            var replies: [[String]]

            init(_ replies: [[String]]) { self.replies = replies }

            /// The recording grows to the next of `lengths` in seconds with every pass.
            func transcriber(_ samples: [Float], lengths: [Double]) -> DictationPieceTranscriber {
                var left = lengths
                var count = 0
                return DictationPieceTranscriber(
                    snapshot: { Array(samples.prefix(count).dropFirst($0)) },
                    transcribe: { part in
                        self.heard.append(Int((Double(part.count) / 16_000).rounded()))
                        guard !self.replies.isEmpty else { throw Failure() }
                        let reply = self.replies.removeFirst()
                        let share = Double(part.count) / 16_000 / Double(max(reply.count, 1))
                        return DictationTranscript(
                            reply.joined(separator: " "),
                            segments: reply.enumerated().map {
                                .init(
                                    start: Double($0.offset) * share, end: Double($0.offset + 1) * share,
                                    text: $0.element)
                            })
                    },
                    pace: { _ in
                        guard !left.isEmpty else { throw CancellationError() }
                        count = min(Int(left.removeFirst() * 16_000), samples.count)
                    }, onText: { self.shown.append($0) })
            }
        }

        private struct Failure: Error {}

        private let pause = Speech.silence(seconds: 1)
        private let sentence = spoken(seconds: 9)

        @Test("Finished sentences are set aside and the open one is heard again")
        func openSentence() async throws {
            let listener = Listener([["One.", "I went to."], ["I went to the shop.", "Then"], ["Then home."]])
            let samples = sentence + pause + sentence + pause + sentence
            let transcriber = listener.transcriber(samples, lengths: [10, 20])
            transcriber.start()
            await transcriber.waitUntilStopped()
            #expect(listener.shown == ["One. I went to.", "One. I went to the shop. Then"])
            let result = try await transcriber.finish(samples)
            #expect(result.text == "One. I went to the shop. Then home.")
            #expect(result.segments.map(\.text) == ["One.", "I went to the shop.", "Then home."])
            #expect(zip(result.segments, [0, 5, 12.5]).allSatisfy { abs($0.start - $1) < 0.4 })
            #expect(listener.heard.prefix(2) == [10, 15])
            #expect((16...17).contains(listener.heard.last ?? 0))
        }

        @Test("Nothing said since the last pause leaves nothing to wait for")
        func quietEnding() async throws {
            let listener = Listener([["One.", "Two."]])
            let samples = sentence + pause + pause
            let transcriber = listener.transcriber(samples, lengths: [10])
            transcriber.start()
            #expect(try await transcriber.finish(samples).text == "One. Two.")
            #expect(listener.heard == [10])
        }

        @Test("A short recording is heard whole")
        func short() async throws {
            let listener = Listener([["Hello."]])
            let samples = spoken(seconds: 2)
            let transcriber = listener.transcriber(samples, lengths: [2])
            transcriber.start()
            #expect(try await transcriber.finish(samples).text == "Hello.")
            #expect(listener.heard == [2])
        }

        @Test("A title is not where a sentence ends")
        func abbreviation() async throws {
            let listener = Listener([["I saw Dr.", "Smith at"], ["I saw Dr.", "Smith at home."]])
            let samples = sentence + pause + sentence
            let transcriber = listener.transcriber(samples, lengths: [10])
            transcriber.start()
            #expect(try await transcriber.finish(samples).text == "I saw Dr. Smith at home.")
            #expect(listener.heard == [10, 19])
        }

        @Test("A sentence that never ends is cut at a pause, and its seam mended")
        func endlessSentence() async throws {
            let long = spoken(seconds: 31)
            let listener = Listener([["We drove to the."], ["Sea."]])
            let samples = long + pause + sentence
            let transcriber = listener.transcriber(samples, lengths: [32])
            transcriber.start()
            #expect(try await transcriber.finish(samples).text == "We drove to the sea.")
            #expect(listener.heard == [32, 9])
        }

        @Test("What failed is heard again at the end")
        func failure() async throws {
            let listener = Listener([])
            let samples = sentence + pause
            let transcriber = listener.transcriber(samples, lengths: [10, 10, 10])
            transcriber.start()
            await transcriber.waitUntilStopped()
            #expect(listener.heard.count == 1)
            await #expect(throws: Failure.self) { try await transcriber.finish(samples) }
            listener.replies = [["One."]]
            #expect(try await transcriber.finish(samples).text == "One.")
        }
    }
}
