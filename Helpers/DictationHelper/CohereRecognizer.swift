import CTranscribe
import DictationCore
import Foundation

enum DictationInferenceError: Error {
    case incompatibleModel, invalidAudio, parentExited
}

final class CohereRecognizer {
    private let model: OpaquePointer
    private let session: OpaquePointer

    init(weights: URL) throws {
        // The library logs to standard error by default, which nobody reads.
        transcribe_log_set({ _, _, _ in }, nil)
        guard transcribe_init_backends_default() == TRANSCRIBE_OK else {
            throw DictationInferenceError.incompatibleModel
        }
        var loading = transcribe_model_load_params()
        transcribe_model_load_params_init(&loading)
        var model: OpaquePointer?
        guard transcribe_model_load_file(weights.path, &loading, &model) == TRANSCRIBE_OK, let model else {
            throw DictationInferenceError.incompatibleModel
        }
        var options = transcribe_session_params()
        transcribe_session_params_init(&options)
        var session: OpaquePointer?
        guard transcribe_session_init(model, &options, &session) == TRANSCRIBE_OK, let session else {
            transcribe_model_free(model)
            throw DictationInferenceError.incompatibleModel
        }
        self.model = model
        self.session = session
        transcribe_set_abort_callback(session, { _ in getppid() == 1 }, nil)
    }

    deinit {
        transcribe_session_free(session)
        transcribe_model_free(model)
    }

    func transcribe(
        _ samples: [Float], style: DictationWire.Style, timed: Bool
    ) throws -> DictationTranscript {
        var options = transcribe_run_params()
        transcribe_run_params_init(&options)
        options.timestamps = timed ? TRANSCRIBE_TIMESTAMPS_WORD : TRANSCRIBE_TIMESTAMPS_NONE
        options.transcript_style =
            style == .clean ? TRANSCRIBE_TRANSCRIPT_STYLE_CLEAN : TRANSCRIBE_TRANSCRIPT_STYLE_VERBATIM
        let status = "en".withCString { language in
            options.language = language
            return transcribe_run(session, samples, Int32(samples.count), &options)
        }
        // Too short and runaway repetition both leave usable text, or none, rather than a fault.
        let usable = [
            TRANSCRIBE_OK, TRANSCRIBE_ERR_INPUT_TOO_SHORT, TRANSCRIBE_ERR_OUTPUT_TRUNCATED,
            TRANSCRIBE_ERR_OUTPUT_REPETITION
        ]
        guard usable.contains(status) else {
            throw status == TRANSCRIBE_ERR_ABORTED
                ? DictationInferenceError.parentExited : DictationInferenceError.invalidAudio
        }
        let text = transcribe_full_text(session).map { String(cString: $0) } ?? ""
        return DictationTranscript(text, segments: DictationTranscript.sentences(from: words()))
    }

    private func words() -> [DictationTranscript.Segment] {
        (0..<max(0, transcribe_n_words(session))).compactMap { index in
            var word = transcribe_word()
            transcribe_word_init(&word)
            guard transcribe_get_word(session, index, &word) == TRANSCRIBE_OK, let text = word.text
            else { return nil }
            return .init(
                start: Double(word.t0_ms) / 1000, end: Double(word.t1_ms) / 1000,
                text: String(cString: text))
        }
    }
}
