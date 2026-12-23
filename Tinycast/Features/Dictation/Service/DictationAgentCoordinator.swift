import AppKit

/// Puts what coding agents ask on screen, one at a time, and hands each its answer.
@MainActor
@Observable
final class DictationAgentCoordinator {
    struct Request: Identifiable, Equatable {
        let id = UUID()
        let prompt: DictationAgentPrompt
        /// The processes the agent runs under, so its own window is recognised.
        let ancestors: [Int32]
    }

    private(set) var requests: [Request] = []
    /// Which of the current request's questions is up.
    private(set) var questionIndex = 0
    private(set) var picked: [String] = []
    private(set) var isTalking = false
    var draft = ""

    @ObservationIgnored private var answers: [String: String] = [:]
    @ObservationIgnored private var waiting: [UUID: CheckedContinuation<DictationAgentAnswer?, Never>] = [:]
    @ObservationIgnored private var talking: Task<Void, Never>?
    @ObservationIgnored private var frontObserver: (any NSObjectProtocol)?
    @ObservationIgnored private let dictate: @MainActor () async -> String?
    @ObservationIgnored private let frontProcess: @MainActor () -> Int32?
    @ObservationIgnored private let panel: (any DictationAgentPresenting)?

    init(
        panel: (any DictationAgentPresenting)? = DictationAgentPanelController(),
        frontProcess: @escaping @MainActor () -> Int32? = {
            NSWorkspace.shared.frontmostApplication?.processIdentifier
        },
        dictate: @escaping @MainActor () async -> String?
    ) {
        self.panel = panel
        self.frontProcess = frontProcess
        self.dictate = dictate
    }

    var current: Request? { requests.first }

    var question: DictationAgentPrompt.Question? {
        guard case .questions(let questions)? = current?.prompt.kind,
            questions.indices.contains(questionIndex)
        else { return nil }
        return questions[questionIndex]
    }

    /// Nil lets the agent carry on as if it had never asked here.
    func ask(_ prompt: DictationAgentPrompt, ancestors: [Int32]) async -> DictationAgentAnswer? {
        // Someone already looking at the agent answers it there.
        if let front = frontProcess(), ancestors.contains(front) { return nil }
        let request = Request(prompt: prompt, ancestors: ancestors)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                waiting[request.id] = continuation
                requests.append(request)
                if requests.count == 1 { showCurrent() }
                panel?.refresh(self)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(request.id, nil) }
        }
    }

    func dismiss() {
        guard let current else { return }
        finish(current.id, nil)
    }

    func dismissAll() {
        while current != nil { dismiss() }
    }

    func allow(always: Bool = false) {
        guard let current, case .approval = current.prompt.kind else { return }
        finish(current.id, always ? .alwaysAllow : .allow)
    }

    func deny() {
        guard let current, case .approval = current.prompt.kind else { return }
        finish(current.id, .deny(draft.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    func pick(_ label: String) {
        guard let question else { return }
        guard question.allowsSeveral else {
            answer(label)
            return
        }
        if picked.contains(label) { picked.removeAll { $0 == label } } else { picked.append(label) }
    }

    /// What was typed, or the options that were ticked.
    func submit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        switch current?.prompt.kind {
        case .finished: if !text.isEmpty, let current { finish(current.id, .reply(text)) }
        case .approval: if !text.isEmpty { deny() }
        case .questions:
            let labels = question?.options.map(\.label).filter(picked.contains) ?? []
            let answer = (labels + [text]).filter { !$0.isEmpty }.joined(separator: ", ")
            if !answer.isEmpty { self.answer(answer) }
        case nil: break
        }
    }

    // MARK: Talking

    func talk() {
        guard !isTalking, let id = current?.id else { return }
        isTalking = true
        panel?.refresh(self)
        talking = Task { [weak self, dictate] in
            let text = await dictate()
            guard let self, !Task.isCancelled else { return }
            isTalking = false
            if let text, current?.id == id { heard(text) }
            panel?.refresh(self)
        }
    }

    func heard(_ text: String) {
        switch current?.prompt.kind {
        case .finished:
            draft = text
            submit()
        case .approval(_, _, let canAlwaysAllow):
            if let answer = DictationAgentSpeech.approval(text, canAlwaysAllow: canAlwaysAllow), let current {
                finish(current.id, answer)
            } else {
                draft = text
            }
        case .questions: if let question { answer(DictationAgentSpeech.answer(text, to: question)) }
        case nil: break
        }
    }

    // MARK: Moving on

    private func answer(_ text: String) {
        guard let current, let question, case .questions(let questions) = current.prompt.kind else { return }
        answers[question.text] = text
        draft = ""
        picked = []
        if questionIndex + 1 < questions.count {
            questionIndex += 1
            panel?.refresh(self)
        } else {
            finish(current.id, .answers(answers))
        }
    }

    private func finish(_ id: UUID, _ answer: DictationAgentAnswer?) {
        guard let continuation = waiting.removeValue(forKey: id) else { return }
        let wasCurrent = current?.id == id
        requests.removeAll { $0.id == id }
        if wasCurrent { showCurrent() }
        panel?.refresh(self)
        continuation.resume(returning: answer)
    }

    private func showCurrent() {
        talking?.cancel()
        talking = nil
        isTalking = false
        questionIndex = 0
        answers = [:]
        picked = []
        draft = ""
        observeFront(current != nil)
    }

    /// Going to the agent's own window hands the question back to it.
    private func observeFront(_ observes: Bool) {
        let center = NSWorkspace.shared.notificationCenter
        guard observes != (frontObserver != nil) else { return }
        if let frontObserver {
            center.removeObserver(frontObserver)
            self.frontObserver = nil
            return
        }
        frontObserver = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.frontChanged() }
        }
    }

    func frontChanged() {
        guard let front = frontProcess() else { return }
        for request in requests where request.ancestors.contains(front) { finish(request.id, nil) }
    }
}
