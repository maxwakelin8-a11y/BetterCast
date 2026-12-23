import AppKit
import CoreAudio

/// Presses the keyboard's play key, the one control every player answers to.
@MainActor
struct DictationMediaPlayer {
    var isPlaying: @MainActor () -> Bool = {
        guard let device = try? AudioHardwareSystem.shared.defaultOutputDevice else { return false }
        return integer(of: device, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1
    }
    var pressPlay: @MainActor () -> Void = { DictationMediaPlayer.postPlayKey() }

    /// The key toggles, so pressing it over silence would start music instead.
    func pauseIfPlaying() -> Bool {
        guard isPlaying() else { return false }
        pressPlay()
        return true
    }

    func resume() { pressPlay() }

    private static func postPlayKey() {
        for state in [0xA, 0xB] {
            NSEvent.otherEvent(
                with: .systemDefined, location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                data1: Int(NX_KEYTYPE_PLAY) << 16 | state << 8, data2: -1
            )?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}

/// The microphone's own input level, where its hardware has one.
@MainActor
enum DictationInputVolume {
    static func raise(_ uid: String) -> Float? {
        guard let control = control(uid), let volume = try? control.volumeScalarValue, volume < 1 else {
            return nil
        }
        try? control.setVolumeScalarValue(1)
        return volume
    }

    static func set(_ volume: Float, on uid: String) {
        try? control(uid)?.setVolumeScalarValue(volume)
    }

    private static func control(_ uid: String) -> AudioHardwareControl? {
        guard let device = try? AudioHardwareSystem.shared.device(forUID: uid) else { return nil }
        return try? device.controls.first { control in
            guard (try? control.classID) == kAudioVolumeControlClassID else { return false }
            return integer(of: control, kAudioControlPropertyScope) == kAudioObjectPropertyScopeInput
        }
    }
}

private func integer(of object: AudioHardwareObject, _ selector: AudioObjectPropertySelector) -> UInt32? {
    let address = AudioObjectPropertyAddress(
        mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    guard let data = try? object.propertyData(address: address, qualifier: nil),
        data.count == MemoryLayout<UInt32>.size
    else { return nil }
    return data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
}
