import Foundation
import FoundationModels

/// Runs a prompt through the Mac's own model, or through one the person set up in AI settings.
@MainActor
final class DictationRewriter {
    enum Failure: LocalizedError {
        case timedOut

        var errorDescription: String? { String(localized: "The language model took too long.") }
    }

    private struct Prepared {
        let instructions: String
        let turns: [DictationPrompt.Turn]
        let session: LanguageModelSession
    }

    private let makeProvider: @MainActor (AIModelSelection) throws -> any AIProvider
    private let timeout: Duration
    private var prepared: Prepared?

    init(
        timeout: Duration = .seconds(25),
        makeProvider: @escaping @MainActor (AIModelSelection) throws -> any AIProvider
    ) {
        self.timeout = timeout
        self.makeProvider = makeProvider
    }

    /// Loads the model and reads the instructions while the person is still talking.
    func prepare(_ profile: DictationProfile) {
        guard profile.rewrites, profile.usesOnDeviceModel,
            SystemLanguageModel.default.isAvailable
        else { return }
        let prompt = DictationPrompt(profile: profile, transcript: "")
        if let prepared, prepared.instructions == prompt.instructions, prepared.turns == prompt.turns {
            prepared.session.prewarm()
            return
        }
        let session = Self.session(for: prompt)
        session.prewarm()
        prepared = Prepared(instructions: prompt.instructions, turns: prompt.turns, session: session)
    }

    func rewrite(_ prompt: DictationPrompt, with model: AIModelSelection?) async throws -> String {
        let work: Task<String, Error>
        if let model, !Self.isOnDevice(model) {
            let provider = try makeProvider(model)
            work = Task { try await Self.collect(from: provider, prompt: prompt) }
        } else {
            if let message = AppleIntelligenceProvider.status().message {
                throw AIProviderError.unavailable(message)
            }
            let session: LanguageModelSession
            if let prepared, prepared.instructions == prompt.instructions, prepared.turns == prompt.turns {
                session = prepared.session
                // A session remembers what it wrote, so the next dictation gets a fresh one.
                self.prepared = nil
            } else {
                session = Self.session(for: prompt)
            }
            // Greedy, so the same words always come out the same way.
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 2_048)
            work = Task { try await session.respond(to: prompt.prompt, options: options).content }
        }
        let timeout = timeout
        let deadline = Task {
            try await Task.sleep(for: timeout)
            work.cancel()
        }
        defer { deadline.cancel() }
        do {
            return try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            }
        } catch {
            if work.isCancelled, !Task.isCancelled { throw Failure.timedOut }
            throw error
        }
    }

    private static func isOnDevice(_ model: AIModelSelection?) -> Bool {
        guard let model else { return true }
        if case .appleIntelligence = model { return true }
        return false
    }

    private static func session(for prompt: DictationPrompt) -> LanguageModelSession {
        func segments(_ text: String) -> [Transcript.Segment] { [.text(.init(content: text))] }
        var entries: [Transcript.Entry] = [
            .instructions(.init(segments: segments(prompt.instructions), toolDefinitions: []))
        ]
        for turn in prompt.turns {
            entries.append(.prompt(.init(segments: segments(turn.input))))
            entries.append(.response(.init(assetIDs: [], segments: segments(turn.output))))
        }
        // The default guardrails refuse ordinary swearing, which dictation has to carry through.
        return LanguageModelSession(
            model: SystemLanguageModel(guardrails: .permissiveContentTransformations),
            transcript: Transcript(entries: entries))
    }

    private static func collect(from provider: any AIProvider, prompt: DictationPrompt) async throws -> String
    {
        let messages = prompt.turns.flatMap {
            [AIMessage(role: .user, text: $0.input), AIMessage(role: .assistant, text: $0.output)]
        }
        let request = AIRequest(
            instructions: prompt.instructions,
            messages: messages + [AIMessage(role: .user, text: prompt.prompt)])
        var text = ""
        for try await event in provider.stream(request) {
            if case .text(let delta) = event { text += delta }
        }
        try Task.checkCancellation()
        return text
    }
}
