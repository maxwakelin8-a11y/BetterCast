import DictationCore
import Foundation

/// Turns audio into finished text: the speech model, the word rules, then a rewrite if asked for.
@MainActor
final class DictationProcessor {
    typealias Transcribe =
        @MainActor ([Float], DictationModel, DictationWire.Style, Bool) async throws -> DictationTranscript
    typealias Rewrite = @MainActor (DictationPrompt, AIModelSelection?) async throws -> String

    struct Outcome: Equatable {
        var text: String
        var prompt: String?
        var rewriteTime: Double?
        var languageModel: String?
        var fallback: String?
        /// The model couldn't be used at all, as opposed to answering badly.
        var rewriteError: String?

        fileprivate mutating func add(_ part: Outcome) {
            text += (text.isEmpty || part.text.isEmpty ? "" : " ") + part.text
            prompt = [prompt, part.prompt].compactMap(\.self).joined(separator: "\n\n———\n\n")
            if prompt?.isEmpty == true { prompt = nil }
            if let time = part.rewriteTime { rewriteTime = (rewriteTime ?? 0) + time }
            languageModel = languageModel ?? part.languageModel
            fallback = fallback ?? part.fallback
            rewriteError = rewriteError ?? part.rewriteError
        }
    }

    /// Past this, a rewrite that keeps the wording works in parts so nothing gets summarised.
    private static let wordsPerPart = 350
    private static let shortestRewrite = 4
    private static let filePart = DictationWire.sampleRate * 120

    private let run: Transcribe
    private let load: @MainActor (DictationModel) async -> Void
    private let rewrite: Rewrite?
    private var tail: Task<Void, Never>?

    init(
        transcribe: @escaping Transcribe,
        warmUp: @escaping @MainActor (DictationModel) async -> Void = { _ in },
        rewrite: Rewrite? = nil
    ) {
        run = transcribe
        load = warmUp
        self.rewrite = rewrite
    }

    func warmUp(_ model: DictationModel) async {
        _ = try? await inTurn { [load] in await load(model) }
    }

    func transcribe(
        _ samples: [Float], model: DictationModel, options: DictationOptions
    ) async throws -> DictationTranscript {
        let style = options.removesFillers ? DictationWire.Style.clean : .verbatim
        let conditioned = await Self.condition(
            samples, removesSilence: options.removesSilence, normalizes: options.normalizesVolume)
        guard let conditioned else { return DictationTranscript("") }
        let transcript = try await inTurn { [run] in
            try await run(conditioned.samples, model, style, true)
        }
        return conditioned.restoringTimes(in: transcript)
    }

    /// Goes part by part, so a dictation started meanwhile only waits for the part in hand.
    func transcribe(
        file: sending DictationAudioFile, model: DictationModel, options: DictationOptions,
        keep: (@MainActor ([Float]) -> Void)? = nil,
        onProgress: @MainActor (Double) -> Void
    ) async throws -> (transcript: DictationTranscript, duration: Double) {
        let length = file.duration
        let reader = DictationFileParts(file: file, length: Self.filePart)
        var segments: [DictationTranscript.Segment] = []
        var texts: [String] = []
        var start = 0
        while let part = try await reader.next() {
            try Task.checkCancellation()
            keep?(part)
            let transcript = try await transcribe(part, model: model, options: options)
            let offset = Double(start) / Double(DictationWire.sampleRate)
            if !transcript.text.isBlank { texts.append(transcript.text) }
            segments += transcript.segments.map {
                .init(start: $0.start + offset, end: $0.end + offset, text: $0.text)
            }
            start += part.count
            let done = Double(start) / Double(DictationWire.sampleRate)
            onProgress(length > 0 ? min(done / length, 1) : 0)
        }
        return (
            DictationTranscript(texts.joined(separator: " "), segments: segments),
            Double(start) / Double(DictationWire.sampleRate)
        )
    }

    func tidied(_ text: String, library: DictationLibrary) -> String {
        let named = DictationVocabulary(library.vocabulary).apply(to: text)
        return DictationCleanup.clean(named, options: library.options)
    }

    func finish(
        _ transcript: String, profile: DictationProfile, context: DictationContext,
        library: DictationLibrary
    ) async -> Outcome {
        let plain = tidied(transcript, library: library)
        var outcome = Outcome(text: plain)
        let edits = profile.preset == .assistant && context.selection?.isBlank == false
        let words = plain.split(whereSeparator: \.isWhitespace).count
        if let rewrite, profile.rewrites, !plain.isBlank, edits || words >= Self.shortestRewrite {
            let started = ContinuousClock.now
            outcome.languageModel = profile.languageModel?.dictationName ?? "Apple Intelligence"
            var results: [String] = []
            let corrected = edits ? plain : await corrected(plain, profile: profile, rewrite: rewrite)
            for part in Self.parts(of: corrected, profile: profile, edits: edits) {
                let prompt = DictationPrompt(profile: profile, transcript: part, context: context)
                outcome.prompt = [outcome.prompt, prompt.readable].compactMap(\.self)
                    .joined(separator: "\n\n———\n\n")
                do {
                    let answer = try await rewrite(prompt, profile.languageModel)
                    switch DictationRewriteGuard(profile: profile, edits: edits).check(answer, against: part)
                    {
                    case .accepted(let text): results.append(text)
                    case .rejected(let reason):
                        outcome.fallback = reason.explanation
                        results.append(part)
                    }
                } catch {
                    outcome.fallback = error.localizedDescription
                    outcome.rewriteError = error.localizedDescription
                    results.append(part)
                }
                if Task.isCancelled { break }
            }
            outcome.text = results.joined(separator: plain.contains("\n") ? "\n\n" : " ")
            outcome.rewriteTime = started.duration(to: .now).seconds
        }
        // An edit that failed must not replace the selection with the spoken order.
        if edits, outcome.fallback != nil { outcome.text = context.selection ?? "" }
        if profile.preset == .message, profile.tone == .casual {
            outcome.text = DictationCleanup.casualEnding(outcome.text)
        }
        return outcome
    }

    /// The Mac's own model misses most corrections while it also tidies, so they get a turn of their own.
    private func corrected(
        _ text: String, profile: DictationProfile, rewrite: Rewrite
    ) async -> String {
        guard profile.usesOnDeviceModel, profile.preset != .custom else { return text }
        var result = ""
        var failed = false
        for passage in DictationCorrections.passages(in: text) {
            guard passage.mayCorrect, !failed, !Task.isCancelled else {
                result += passage.text
                continue
            }
            do {
                let answer = try await rewrite(
                    DictationCorrections.prompt(for: passage.text), profile.languageModel)
                result += DictationCorrections.accepted(answer, for: passage.text) ?? passage.text
            } catch {
                // Each try can wait out the time limit; the rewrite that follows reports the failure.
                failed = true
                result += passage.text
            }
        }
        return result
    }

    /// Where the wording stays, drawings keep their place in it; otherwise they follow the text.
    func finish(
        _ pieces: [DictationPiece], profile: DictationProfile, context: DictationContext,
        library: DictationLibrary
    ) async -> (outcome: Outcome, pieces: [DictationPiece]) {
        let edits = profile.preset == .assistant && context.selection?.isBlank == false
        let texts = pieces.compactMap(\.text)
        guard texts.count > 1, profile.keepsWording, !edits else {
            guard !texts.isEmpty else { return (Outcome(text: ""), pieces) }
            let outcome = await finish(
                texts.joined(separator: " "), profile: profile, context: context, library: library)
            if texts.count == 1 {
                return (outcome, pieces.map { $0.text == nil ? $0 : .text(outcome.text) })
            }
            return (outcome, [.text(outcome.text)] + pieces.filter { $0.image != nil })
        }
        var whole = Outcome(text: "")
        var written: [DictationPiece] = []
        for piece in pieces {
            guard let text = piece.text else {
                written.append(piece)
                continue
            }
            let part = await finish(text, profile: profile, context: context, library: library)
            written.append(.text(part.text))
            whole.add(part)
        }
        return (whole, written)
    }

    private static func parts(of text: String, profile: DictationProfile, edits: Bool) -> [String] {
        guard profile.keepsWording, !edits else { return [text] }
        let words = text.split(whereSeparator: \.isWhitespace).count
        guard words > wordsPerPart else { return [text] }
        var parts: [String] = []
        var current = ""
        var count = 0
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { _, _, range, _ in
            let sentence = text[range]
            let length = sentence.split(whereSeparator: \.isWhitespace).count
            if count > 0, count + length > wordsPerPart {
                parts.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                current = ""
                count = 0
            }
            current += sentence
            count += length
        }
        if !current.isBlank { parts.append(current.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return parts
    }

    /// One request at a time, never cancelled mid-way: stopping the model would unload it.
    private func inTurn<Value: Sendable>(
        _ operation: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        let previous = tail
        let task = Task {
            await previous?.value
            return try await operation()
        }
        tail = Task { _ = await task.result }
        return try await task.value
    }

    @concurrent
    private static func condition(
        _ samples: [Float], removesSilence: Bool, normalizes: Bool
    ) async -> DictationConditionedAudio? {
        DictationAudioConditioner.condition(samples, removesSilence: removesSilence, normalizes: normalizes)
    }
}

/// Splits a file where it is quiet, holding only one part in memory.
private actor DictationFileParts {
    private let file: DictationAudioFile
    private let length: Int
    private var pending: [Float] = []
    private var ended = false

    init(file: sending DictationAudioFile, length: Int) {
        self.file = file
        self.length = length
    }

    func next() throws -> [Float]? {
        if !ended, pending.count <= length {
            let wanted = length + 1 - pending.count
            let read = try file.read(wanted)
            ended = read.count < wanted
            pending += read
        }
        guard let range = DictationAudioChunks.ranges(in: pending, maximum: length).first else { return nil }
        let part = Array(pending[range])
        pending.removeFirst(range.count)
        return part
    }
}

extension DictationRewriteGuard.Reason {
    var explanation: String {
        switch self {
        case .empty: String(localized: "The language model returned nothing.")
        case .refused: String(localized: "The language model declined to rewrite this.")
        case .invented: String(localized: "The rewrite added things you didn't say.")
        case .lost: String(localized: "The rewrite left out too much.")
        case .numbers: String(localized: "The rewrite changed a number.")
        }
    }
}

extension AIModelSelection {
    /// How History names the model that did a rewrite.
    fileprivate var dictationName: String {
        switch self {
        case .appleIntelligence: "Apple Intelligence"
        case .codex(let model, _), .claude(let model, _), .grok(let model, _), .openCode(let model, _),
            .cursor(let model, _):
            model
        case .api(_, let model, _): model
        }
    }
}

extension Duration {
    fileprivate var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
