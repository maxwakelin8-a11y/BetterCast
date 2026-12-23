import DictationCore
import Foundation
import Testing

@testable import Tinycast

extension DictationSuite {
    @Suite("Transcription")
    struct DictationTests {
        // MARK: Formatting

        @Test func withoutContextOnlyTheSurroundingWhitespaceGoes() {
            #expect(DictationTextFormatter.format("  Hello. \n", context: nil) == "Hello.")
        }

        @Test(arguments: [
            ("hello", "", "", "Hello"), ("World", "Hello", "", " world"), ("world", "Hello.", "", " World"),
            ("hello", "Wait. ", "", "Hello"), ("hello", "Wait\n  ", "", "Hello"),
            ("World", "Hello ", "again", "world "), ("hello", "(", ")", "hello"),
            ("application", "l’", "", "application")
        ])
        func capitalizationAndSpacingFollowTheText(
            _ transcription: String, _ before: String, _ after: String, _ expected: String
        ) {
            let context = DictationTextFormatter.Context(before: before[...], after: after[...])
            #expect(DictationTextFormatter.format(transcription, context: context) == expected)
        }

        @Test(arguments: [
            ("BetterCast", "Use", "again", " BetterCast "), ("world", "Hello.", "", " world"),
            ("hello", "", "", "hello"), ("World.", "Hello ", ")", "World.")
        ])
        func withoutAdaptingCapitalizationOnlySpacingChanges(
            _ transcription: String, _ before: String, _ after: String, _ expected: String
        ) {
            let context = DictationTextFormatter.Context(before: before[...], after: after[...])
            let formatted = DictationTextFormatter.format(
                transcription, context: context, adaptCapitalization: false)
            #expect(formatted == expected)
        }

        @Test func contextCanBeSlicesOfALargerDocument() {
            let document = "prefix. Text to replace suffix"
            let context = DictationTextFormatter.Context(
                before: document.prefix(7), after: document.suffix(6))
            #expect(DictationTextFormatter.format("world", context: context) == " World ")
        }

        @Test(arguments: [
            (" world peace", "Hello world", " peace"), ("theatre tickets", "said the", "theatre tickets"),
            (" world", "Hello world", ""), ("good morning", "Hello world", "good morning"),
            (" hello", "", " hello"), ("Für, Jonathan", "kein kuchen für", " Jonathan"),
            ("ein Kuchen für Jonathan", "aber kein Kuchen für", " Jonathan"),
            ("äh also weiter gehts", "und dann", "äh also weiter gehts")
        ])
        func echoOfThePreviousWordsIsStripped(_ text: String, _ previous: String, _ expected: String) {
            #expect(DictationTextFormatter.stripEcho(text, after: previous) == expected)
        }

        // MARK: Models

        @Test(arguments: DictationModel.allCases)
        func installationMetadataIsComplete(_ model: DictationModel) {
            #expect(model.requiredFiles == [model.weights])
            #expect(model.revision.count == 40)
        }

        @Test func timedWordsBecomeSentences() {
            let words = ["Hello", " there.", " ", "How", "are you"].enumerated().map { index, text in
                DictationTranscript.Segment(start: Double(index), end: Double(index) + 0.5, text: text)
            }
            #expect(
                DictationTranscript.sentences(from: words) == [
                    .init(start: 0, end: 1.5, text: "Hello there."),
                    .init(start: 3, end: 4.5, text: "How are you")
                ])
        }

        // MARK: Settings

        @Test func idleReleaseOffersItsMinutesInOrder() {
            #expect(DictationIdleRelease.allCases.map(\.rawValue) == [0, 1, 2, 5, 10, 15, 20, 30, 60])
        }

        @Test(arguments: [
            (DictationIdleRelease.never, "en_US", "Never"), (.oneHour, "en_US", "1 hour"),
            (.oneHour, "fr_FR", "1\u{00a0}heure")
        ])
        func idleReleaseTitleIsLocalized(_ release: DictationIdleRelease, _ locale: String, _ title: String) {
            #expect(release.title(locale: Locale(identifier: locale)) == title)
        }
    }
}
