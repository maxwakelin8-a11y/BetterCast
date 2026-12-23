import AVFoundation
import SwiftUI

struct DictationAudioSection: View {
    let microphones: [AVCaptureDevice]

    @Environment(AppSettings.self) private var settings
    @Environment(DictationLibraryStore.self) private var store
    @State private var cues = DictationCueRunner()

    var body: some View {
        @Bindable var settings = settings
        Section {
            Picker(selection: microphone) {
                Text(microphones.isEmpty ? "No microphone available" : "System default")
                    .tag("")
                if !microphones.isEmpty { Divider() }
                ForEach(microphones, id: \.uniqueID) { microphone in
                    Text(microphone.localizedName).tag(microphone.uniqueID)
                }
            } label: {
                SettingsRowTitle(.dictationAudio, "Microphone")
            }
            Toggle(isOn: store.option(\.raisesMicrophoneVolume)) {
                SettingsRowTitle(.dictationAudio, "Raise the microphone's volume")
                Text("Turns it all the way up while recording, then puts it back.")
            }
            Toggle(isOn: store.option(\.normalizesVolume)) {
                SettingsRowTitle(.dictationAudio, "Even out loud and quiet speech")
                Text("Helps when you whisper or move away from the microphone.")
            }
            Toggle(isOn: store.option(\.removesSilence)) {
                SettingsRowTitle(.dictationAudio, "Skip silence")
                Text("Leaves long pauses out, which is faster and avoids made-up words.")
            }
            Picker(selection: store.option(\.backgroundAudio)) {
                ForEach(DictationBackgroundAudio.allCases) { Text($0.title).tag($0) }
            } label: {
                SettingsRowTitle(.dictationAudio, "Other sound while recording")
            }
            Toggle(isOn: $settings.dictationPlaysSounds) {
                SettingsRowTitle(.dictationAudio, "Play sounds")
                Text("Play a sound when recording starts and stops.")
            }
            if settings.dictationPlaysSounds {
                Picker("Sound", selection: store.option(\.soundSet)) {
                    ForEach(DictationSoundSet.allCases) { Text($0.title).tag($0) }
                }
                .onChange(of: store.library.options.soundSet, preview)
                Slider(value: store.option(\.soundVolume), in: 0...1) {
                    Text("Sound volume")
                } onEditingChanged: { editing in
                    if !editing { preview() }
                }
            }
        } header: {
            SettingsSectionHeader(.dictationAudio)
        }
    }

    private var microphone: Binding<String> {
        Binding(
            get: { settings.dictationMicrophone ?? "" },
            set: { settings.dictationMicrophone = $0.isEmpty ? nil : $0 })
    }

    private func preview() {
        let options = store.library.options
        cues.play(.start, set: options.soundSet, volume: options.soundVolume)
    }
}

struct DictationWindowSection: View {
    @Environment(DictationLibraryStore.self) private var store

    var body: some View {
        Section {
            Picker(selection: store.option(\.panelStyle)) {
                ForEach(DictationPanelStyle.allCases) { Text($0.title).tag($0) }
            } label: {
                SettingsRowTitle(.dictationWindow, "Style")
            }
            Toggle(isOn: store.option(\.staysVisible)) {
                SettingsRowTitle(.dictationWindow, "Always show the mini window")
                Text("Keeps a small pill on screen to click when you want to talk.")
            }
            Toggle(isOn: store.option(\.showsInMenuBar)) {
                SettingsRowTitle(.dictationWindow, "Show dictation in the menu bar")
                Text("Click it to record, or right-click it for modes, microphones and history.")
            }
        } header: {
            SettingsSectionHeader(.dictationWindow)
        }
    }
}

struct DictationCleanupSection: View {
    @Environment(DictationLibraryStore.self) private var store

    var body: some View {
        Section {
            Toggle(isOn: store.option(\.removesFillers)) {
                SettingsRowTitle(.dictationCleanup, "Remove filler words")
                Text("Drops “um” and “uh”.")
            }
            Toggle(isOn: store.option(\.removesRepeats)) {
                SettingsRowTitle(.dictationCleanup, "Remove repeated words")
                Text("Tidies stutters such as “the the”.")
            }
            Toggle(isOn: store.option(\.spokenFormatting)) {
                SettingsRowTitle(.dictationCleanup, "Spoken formatting")
                Text("Say “new line”, “new paragraph” or “quote … end quote”.")
            }
        } header: {
            SettingsSectionHeader(.dictationCleanup)
        } footer: {
            Text("Voice to text modes keep every word you say.")
        }
    }
}

struct DictationOutputSection: View {
    @Environment(AppSettings.self) private var settings
    @Environment(DictationLibraryStore.self) private var store

    var body: some View {
        @Bindable var settings = settings
        Section {
            Picker(selection: $settings.dictationDestination) {
                ForEach(DictationDestination.allCases) { destination in
                    Text(destination.title).tag(destination)
                }
            } label: {
                SettingsRowTitle(.dictationOutput, "When finished")
            }
            Toggle(isOn: $settings.dictationLiveInsertion) {
                SettingsRowTitle(.dictationOutput, "Insert while recording")
                Text("Paste each chunk as you speak, instead of only when finished.")
            }
            .disabled(store.library.options.typesText)
            Toggle(isOn: $settings.dictationAdaptsCapitalization) {
                SettingsRowTitle(.dictationOutput, "Adapt capitalization")
                Text("Match the first letter to the text before the cursor.")
            }
            Toggle(isOn: store.option(\.typesText)) {
                SettingsRowTitle(.dictationOutput, "Type the text")
                Text("Presses keys instead of pasting, for apps that refuse a paste. Slower.")
            }
            Toggle(isOn: store.option(\.shiftSends)) {
                SettingsRowTitle(.dictationOutput, "Hold Shift to send")
                Text("Holding Shift as you finish also presses Return after the text.")
            }
            Toggle(isOn: store.option(\.keepsOutOfClipboardHistory)) {
                SettingsRowTitle(.dictationOutput, "Keep out of clipboard history")
                Text("Asks clipboard managers, including this one, not to save dictations.")
            }
            Toggle(isOn: store.option(\.showsCopiedNotice)) {
                SettingsRowTitle(.dictationOutput, "Say when text was copied")
                Text("Shows a short notice when a dictation goes to the clipboard instead.")
            }
        } header: {
            SettingsSectionHeader(.dictationOutput)
        } footer: {
            Text(
                "Press Return to finish dictating or Escape to cancel. Protected fields may refuse insertion."
            )
        }
    }
}

struct DictationHistorySection: View {
    @Environment(DictationLibraryStore.self) private var store
    @Environment(MainAppLink.self) private var mainApp

    var body: some View {
        Section {
            LabeledContent {
                Button("Open…") { mainApp.send(.showDictationHistory) }
            } label: {
                SettingsRowTitle(.dictationHistory, "Dictation history")
                Text("Search, play back and copy what you've said.")
            }
            LabeledContent {
                Button("Choose…") { mainApp.send(.transcribeFiles) }
            } label: {
                SettingsRowTitle(.dictationHistory, "Transcribe a file")
                Text("Turns an audio or video file into text with the active mode.")
            }
            Picker(selection: store.option(\.textRetention)) {
                ForEach(DictationRetention.allCases) { Text($0.title).tag($0) }
            } label: {
                SettingsRowTitle(.dictationHistory, "Keep text")
            }
            Picker(selection: store.option(\.audioRetention)) {
                ForEach(DictationRetention.allCases) { Text($0.title).tag($0) }
            } label: {
                SettingsRowTitle(.dictationHistory, "Keep recordings")
            }
        } header: {
            SettingsSectionHeader(.dictationHistory)
        } footer: {
            Text("Both stay on this Mac. A shorter time deletes older ones right away.")
        }
    }
}
