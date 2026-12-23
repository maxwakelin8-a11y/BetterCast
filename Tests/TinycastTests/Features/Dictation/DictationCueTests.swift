import Foundation
import Testing

@testable import Tinycast

extension DictationSuite {
    @MainActor
    @Suite("Cue")
    struct DictationCueTests {
        @MainActor
        final class Speaker {
            let missing: Set<String>
            private(set) var loaded: [String] = []
            private(set) var events: [String] = []

            init(missing: Set<String>) {
                self.missing = missing
            }

            func load(_ url: URL) -> (any DictationCueRunner.Sound)? {
                loaded.append(url.path)
                let name = url.lastPathComponent
                return missing.contains(name) ? nil : Sound(name: name, speaker: self)
            }

            func record(_ event: String) { events.append(event) }
        }

        struct Sound: DictationCueRunner.Sound {
            let name: String
            let speaker: Speaker

            func play() -> Bool {
                speaker.record("play \(name)")
                return true
            }

            func stop() -> Bool {
                speaker.record("stop \(name)")
                return true
            }
        }

        nonisolated private static let begin = "dt-begin.caf"
        nonisolated private static let confirm = "dt-confirm.caf"
        nonisolated private static let missingSets: [Set<String>] = [
            [], [begin], [confirm], [begin, confirm]
        ]
        private static let resources =
            "/System/Library/PrivateFrameworks/AssistantServices.framework/Resources/"

        @Test(arguments: missingSets)
        func preparingLoadsEachSoundOnce(_ missing: Set<String>) {
            let speaker = Speaker(missing: missing)
            let runner = DictationCueRunner(load: speaker.load)
            #expect(speaker.loaded.isEmpty)
            runner.prepare(.system)
            #expect(speaker.loaded == [Self.resources + Self.begin, Self.resources + Self.confirm])
            guard missing.isEmpty else { return }
            runner.prepare(.system)
            #expect(speaker.loaded.count == 2)
        }

        @Test func aCueStopsTheOneBeforeIt() {
            let speaker = Speaker(missing: [])
            let runner = DictationCueRunner(load: speaker.load)
            runner.play(.start)
            runner.play(.stop)
            #expect(
                speaker.events == ["play \(Self.begin)", "stop \(Self.begin)", "play \(Self.confirm)"])
        }

        @Test func aMissingSoundIsSilent() {
            let speaker = Speaker(missing: [Self.confirm])
            let runner = DictationCueRunner(load: speaker.load)
            runner.play(.stop)
            #expect(speaker.events.isEmpty)
        }

        @Test(arguments: DictationSoundSet.allCases)
        func everySetNamesSoundsThisMacHas(_ set: DictationSoundSet) {
            var urls: [URL] = []
            let runner = DictationCueRunner { url in
                urls.append(url)
                return nil
            }
            runner.prepare(set)
            #expect(urls.count == 2)
            #expect(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        }
    }
}
