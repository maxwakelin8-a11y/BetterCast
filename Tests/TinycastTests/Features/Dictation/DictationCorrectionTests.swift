import DictationCore
import Foundation
import Testing

@testable import Tinycast

extension DictationSuite {
    @Suite("Corrections")
    struct DictationCorrectionTests {
        // MARK: Which sentences are asked about

        @Test(arguments: [
            "Send it to John, no, Sarah.", "Leave at nine, sorry, ten.", "Leave at nine no wait ten",
            "The meeting is Tuesday. No, Wednesday.", "Let's do Tuesday, or actually Wednesday.",
            "I need the March report, I mean April.", "Order three, make that four."
        ])
        func aCueIsAskedAbout(_ text: String) {
            #expect(DictationCorrections.passages(in: text) == [.init(text: text, mayCorrect: true)])
        }

        @Test(arguments: [
            "No, leave it at the station.", "He said no and left.", "I actually liked it.",
            "Move the box to the left."
        ])
        func ordinaryWordsAreNot(_ text: String) {
            #expect(DictationCorrections.passages(in: text) == [.init(text: text, mayCorrect: false)])
        }

        @Test func onlyTheSentenceWithTheCueIsAskedAboutAndNothingIsLost() {
            let text = "One is fine.\n\nCall Tom, no, Tim. Three is fine."
            let passages = DictationCorrections.passages(in: text)
            #expect(passages.filter(\.mayCorrect).map(\.text) == ["Call Tom, no, Tim. "])
            #expect(passages.map(\.text).joined() == text)
        }

        // MARK: Which answers are believed

        @Test(arguments: [
            ("Send it to John, no, Sarah, today.", "Send it to Sarah, today."),
            ("Open the settings page, wait no, the profile page.", "Open the profile page."),
            ("A table for four people, no, five, please.", "A table for five people, please."),
            ("Order three pizzas, actually make that four, and drinks.", "Order four pizzas, and drinks."),
            ("The meeting is Tuesday. No, Wednesday.", "The meeting is Wednesday."),
            ("Monday, no, Tuesday, with Tom, sorry, Tim.", "Tuesday, with Tim.")
        ])
        func takingWordsBackIsBelieved(_ said: String, _ answer: String) {
            #expect(DictationCorrections.accepted(answer, for: said) == answer)
        }

        /// The first four are answers the on-device model really gave.
        @Test(arguments: [
            ("I'm sorry I missed your call, I'll ring you Wednesday.", "I'll ring you Wednesday."),
            ("No, wait for me at the station.", "Wait for me at the station."),
            ("Wait, is it on Monday or on Tuesday?", "Wait, is it on Tuesday?"),
            ("Do we ship today, or wait, or ask the others first?", "Do we ask the others first?"),
            ("Send it to John, no, Sarah.", "Send it to Sarah and Tim."),
            ("Send it to John, no, Sarah.", "Send it to John, no, Sarah."),
            ("Send it to John, no.", "Send it to."), ("Send it to John, no, Sarah.", "")
        ])
        func anythingElseIsNot(_ said: String, _ answer: String) {
            #expect(DictationCorrections.accepted(answer, for: said) == nil)
        }

        @Test func theGapToTheNextSentenceStays() {
            #expect(
                DictationCorrections.accepted("Call Tim.", for: "Call Tom, no, Tim.\n\n") == "Call Tim.\n\n")
        }

        // MARK: In a dictation

        @MainActor
        private func finish(
            _ text: String, _ profile: DictationProfile, correction: String?
        ) async -> (text: String, asked: Int) {
            var asked = 0
            let processor = DictationProcessor(
                transcribe: { _, _, _, _ in DictationTranscript("") },
                rewrite: { prompt, _ in
                    asked += 1
                    if prompt.instructions.contains("self-corrections") {
                        guard let correction else { throw CancellationError() }
                        return correction
                    }
                    let words = prompt.prompt.components(separatedBy: "<dictation>").last ?? ""
                    return words.replacingOccurrences(of: "</dictation>", with: "")
                })
            let outcome = await processor.finish(
                text, profile: profile, context: DictationContext(), library: DictationLibrary())
            return (outcome.text, asked)
        }

        @Test func theRewriteGetsTheCorrectedWords() async {
            let message = DictationProfile(name: "", preset: .message)
            let said = "Send it to John, no, Sarah, today."
            let fixed = await finish(said, message, correction: "Send it to Sarah, today.")
            #expect(fixed.text == "Send it to Sarah, today.")
            #expect(fixed.asked == 2)
            #expect(await finish(said, message, correction: "Send it.").text == said)
            #expect(await finish(said, message, correction: nil).text == said)
            #expect(await finish("Send it to Sarah today.", message, correction: nil).asked == 1)
        }

        @Test func customModesAndOtherModelsAreNotAskedTwice() async {
            let said = "Send it to John, no, Sarah, today."
            let custom = DictationProfile(name: "", preset: .custom)
            #expect(await finish(said, custom, correction: "").asked == 1)
            var other = DictationProfile(name: "", preset: .message)
            other.languageModel = .claude(model: "sonnet", effort: nil)
            #expect(await finish(said, other, correction: "").asked == 1)
        }
    }
}
