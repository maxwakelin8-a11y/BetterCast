import Foundation
import Testing

@testable import Tinycast

extension DictationSuite {
    @Suite("Modes")
    struct DictationLibraryTests {
        private func library(
            _ change: (inout DictationProfile, inout DictationProfile) -> Void
        ) -> DictationLibrary {
            var library = DictationLibrary()
            var mail = DictationProfile(name: "Mail", preset: .mail)
            var code = DictationProfile(name: "Code", preset: .message)
            change(&mail, &code)
            library.profiles += [mail, code]
            return library
        }

        @Test func aSiteBeatsAnAppAndAnAppBeatsACategory() {
            let library = library { mail, code in
                mail.categories = [.browsers, .mail]
                mail.sites = ["news.example.com"]
                code.applications = ["com.apple.Safari"]
            }
            #expect(library.profile(bundleID: "com.apple.Safari", address: nil).name == "Code")
            #expect(
                library.profile(bundleID: "com.apple.safari", address: "https://news.example.com/a").name
                    == "Mail")
            #expect(library.profile(bundleID: "com.google.Chrome", address: nil).name == "Mail")
            #expect(
                library.profile(bundleID: "com.example.other", address: nil).id == library.activeProfileID)
        }

        @Test func aWebAppCountsAsItsOwnKindBeforeItsBrowser() {
            let library = library { mail, code in
                code.categories = [.mail]
                mail.categories = [.browsers]
            }
            let gmail = "https://mail.google.com/mail/u/0/#inbox"
            #expect(library.profile(bundleID: "com.google.Chrome", address: gmail).name == "Code")
            #expect(library.profile(bundleID: "com.google.Chrome", address: "example.com").name == "Mail")
        }

        @Test func switchingByAppCanBeTurnedOff() {
            var library = library { mail, _ in mail.categories = [.mail] }
            library.options.switchesModeByApp = false
            #expect(library.profile(bundleID: "com.apple.mail", address: nil).id == library.activeProfileID)
        }

        @Test(arguments: [
            ("example.com", "https://www.example.com/a?b", true), ("example.com", "docs.example.com", true),
            ("example.com", "notexample.com", false), ("example.com/docs", "example.com/docs/a", true),
            ("example.com/docs", "example.com/blog", false), ("", "example.com", false)
        ])
        func sitesMatchSubdomainsAndPaths(_ pattern: String, _ address: String, _ expected: Bool) {
            #expect(DictationSite.matches(pattern, host: address) == expected)
        }

        @Test func cyclingWrapsBothWays() {
            let library = library { _, _ in }
            let first = library.profiles[0].id
            #expect(library.profile(after: first, offset: -1).name == "Code")
            #expect(library.profile(after: library.profiles[2].id).id == first)
        }

        @Test func theLastModeCannotBeRemoved() {
            var library = library { _, _ in }
            library.remove(library.activeProfileID)
            #expect(library.activeProfile.name == "Mail")
            library.remove(library.profiles[0].id)
            library.remove(library.profiles[0].id)
            #expect(library.profiles.count == 1)
        }

        @Test func lightPolishAndVoiceToTextNeedNoModel() {
            var message = DictationProfile(name: "", preset: .message)
            #expect(message.rewrites)
            message.polish = .light
            #expect(!message.rewrites)
            #expect(!DictationProfile(name: "", preset: .voiceToText).rewrites)
        }

        @Test func aLibraryRoundTripsAndToleratesUnknownValues() throws {
            var original = library { mail, _ in
                mail.examples = [.init(input: "a", output: "b")]
                mail.capitalizesInsert = false
            }
            original.vocabulary = [DictationVocabularyEntry(written: "Kathryn")]
            original.options.mouseButton = 3
            let data = try JSONEncoder().encode(original)
            #expect(try JSONDecoder().decode(DictationLibrary.self, from: data) == original)

            let id = UUID()
            let partial = """
                {"profiles": [{"id": "\(id)", "name": "Old", "tone": "shouting"}, {"name": "No ID"}],
                 "options": {"soundVolume": 9, "panelStyle": "huge"}}
                """
            let library = try JSONDecoder().decode(DictationLibrary.self, from: Data(partial.utf8))
            #expect(library.profiles.map(\.name) == ["Old"])
            #expect(library.activeProfileID == id)
            #expect(library.activeProfile.tone == .balanced)
            #expect(library.options.soundVolume == 1)
            #expect(library.options.panelStyle == .classic)
        }

        @Test func aFileWithNoReadableModeIsRefusedNotReplaced() {
            #expect(throws: DecodingError.self) {
                try JSONDecoder().decode(DictationLibrary.self, from: Data(#"{"profiles": []}"#.utf8))
            }
        }

        // MARK: History

        @Test func retentionCountsWholeDays() {
            let now = Date(timeIntervalSince1970: 10_000_000)
            #expect(DictationRetention.week.keeps(now.addingTimeInterval(-6 * 86_400), now: now))
            #expect(!DictationRetention.week.keeps(now.addingTimeInterval(-8 * 86_400), now: now))
            #expect(DictationRetention.forever.keeps(.distantPast, now: now))
            #expect(!DictationRetention.none.keeps(now, now: now))
        }

        @Test func statisticsLeaveTranscribedFilesOut() {
            var spoken = DictationRecord()
            spoken.duration = 60
            spoken.text = Array(repeating: "word", count: 120).joined(separator: " ")
            var file = spoken
            file.source = .file
            let statistics = DictationStatistics([spoken, file])
            #expect(statistics.dictations == 1)
            #expect(statistics.words == 120)
            #expect(statistics.wordsPerMinute == 120)
            #expect(statistics.minutesSaved == 2)
        }

        @Test func searchNeedsEveryWordSomewhere() {
            var record = DictationRecord()
            record.text = "Buy oat milk"
            record.applicationName = "Notes"
            #expect(record.matches("MILK notes"))
            #expect(!record.matches("milk bread"))
        }
    }
}
