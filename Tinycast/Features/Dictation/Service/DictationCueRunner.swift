import AppKit

@MainActor
final class DictationCueRunner {
    enum Cue { case start, stop }

    @MainActor protocol Sound {
        @discardableResult func play() -> Bool
        @discardableResult func stop() -> Bool
        func setLevel(_ level: Double)
    }

    private let load: (URL) -> (any Sound)?
    private var sounds: [URL: any Sound] = [:]
    private var playing: (any Sound)?

    init(load: @escaping (URL) -> (any Sound)? = { NSSound(contentsOf: $0, byReference: true) }) {
        self.load = load
    }

    /// Opening a sound file takes long enough to be heard as a late cue.
    func prepare(_ set: DictationSoundSet) {
        _ = sound(.start, set)
        _ = sound(.stop, set)
    }

    func play(_ cue: Cue, set: DictationSoundSet = .system, volume: Double = 1) {
        playing?.stop()
        playing = sound(cue, set)
        playing?.setLevel(volume)
        playing?.play()
    }

    private func sound(_ cue: Cue, _ set: DictationSoundSet) -> (any Sound)? {
        let url = Self.url(cue, set)
        if let sound = sounds[url] { return sound }
        sounds[url] = load(url)
        return sounds[url]
    }

    private static func url(_ cue: Cue, _ set: DictationSoundSet) -> URL {
        let assistant = "/System/Library/PrivateFrameworks/AssistantServices.framework/Resources"
        let system =
            "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system"
        let path =
            switch (set, cue) {
            case (.system, .start): "\(assistant)/dt-begin.caf"
            case (.system, .stop): "\(assistant)/dt-confirm.caf"
            case (.simple, .start): "\(system)/begin_record.caf"
            case (.simple, .stop): "\(system)/end_record.caf"
            case (.classic, .start): "/System/Library/Sounds/Tink.aiff"
            case (.classic, .stop): "/System/Library/Sounds/Pop.aiff"
            case (.mechanical, .start): "\(system)/Grab.aif"
            case (.mechanical, .stop): "\(system)/Media Keys.aif"
            }
        return URL(filePath: path)
    }
}

extension DictationCueRunner.Sound {
    func setLevel(_ level: Double) {}
}

extension NSSound: DictationCueRunner.Sound {
    func setLevel(_ level: Double) { volume = Float(level) }
}
