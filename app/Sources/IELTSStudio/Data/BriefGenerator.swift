import Foundation

/// One user gesture starts one batch. There is no retry loop or background prefetch.
@MainActor @Observable
final class BriefGenerator {
    private let request = PracticeRequest()
    private(set) var status: String?
    private(set) var subject: BriefSubject?
    private(set) var revision = 0
    var running: Bool { request.running }
    var issue: String? { request.issue }

    func cancel() {
        request.cancel()
        request.issue = nil
        status = nil
        subject = nil
    }

    func generate(_ config: BriefRequest, provider: TutorProvider, store: StudyStore) {
        guard !running, !config.choices.isEmpty else { return }
        subject = nil
        status = "正在分析近 30 天表现并出题…"
        request.request(provider, instructions: BriefRequest.instructions, material: config) { [weak self] text in
            guard let self else { return false }
            let prompts = BriefBatch.parse(text, request: config, provider: provider)
            guard let first = prompts.first else { return false }
            if first.focus?.selfReport == true { return self.keep(prompts, store: store) }
            self.status = "正在独立复核答案…"
            self.request.request(provider, instructions: BriefRequest.reviewInstructions,
                                 material: BriefBatch.blindQuestions(prompts)) { [weak self] answer in
                self?.keep(BriefBatch.verified(prompts, response: answer), store: store) ?? false
            }
            return true
        }
    }

    private func keep(_ prompts: [BriefPrompt], store: StudyStore) -> Bool {
        guard let first = prompts.first, let focus = first.focus else { return false }
        do {
            let count = try store.cacheBriefs(prompts)
            guard count > 0 else {
                request.issue = "这批题与已有材料重复，请重新生成或先练内置题。"
                return true
            }
            subject = first.subject
            status = "已备好 \(count) 道\(first.subject.title) · \(focus.title)"
            revision += 1
        } catch {
            request.issue = "题目保存失败，请检查本地学习库后重试。"
        }
        return true
    }
}
