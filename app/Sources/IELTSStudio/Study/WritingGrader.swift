import AppKit
import Foundation

/// 用本机 Claude CLI 按雅思写作评分标准批改一篇作文。Task 1 会把图表图片一起发过去。
@Observable
final class WritingGrader {
    enum State: Equatable { case idle, loadingImage, running, failed(String) }

    let unitId: String
    let isTask1: Bool
    private let store: StudyStore
    var state: State = .idle
    /// 批改中流式收到的全文（含第一行分数）
    var streaming = ""
    /// 最近一次保存的批改
    var review: WritingReview?
    /// 图表图片没能发给 Claude 时提示
    var imageMissing = false
    private let runner = ClaudeProcess()

    init(unitId: String, isTask1: Bool, store: StudyStore) {
        self.unitId = unitId
        self.isTask1 = isTask1
        self.store = store
        review = store.writingReviews(unitId: unitId).first
    }

    var busy: Bool { state == .loadingImage || state == .running }

    /// 正在显示的批改正文（去掉分数行）
    var report: String { Self.stripScores(busy ? streaming : (review?.report ?? "")) }
    var scores: WritingScores? { busy ? Self.parseScores(streaming) : review?.scores }

    /// 这次批改对应的是不是当前这版作文
    func isCurrent(for essay: String) -> Bool {
        guard let r = review else { return false }
        return Self.normalize(r.essay) == Self.normalize(essay)
    }

    func stop() { runner.stop() }

    // MARK: 批改

    func grade(essay: String, doc: WritingDoc?, seconds: Int, onSaved: @escaping () -> Void) {
        guard !busy, !essay.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        streaming = ""
        imageMissing = false
        let part = doc?.parts.first
        let urls = isTask1 ? (part?.imageURLs ?? []) : []
        state = urls.isEmpty ? .running : .loadingImage
        Task { @MainActor in
            var blocks: [[String: Any]] = []
            for url in urls {
                if let b = await Self.imageBlock(url) { blocks.append(b) }
            }
            if isTask1 && blocks.isEmpty { imageMissing = true }
            let prompt = Self.prompt(part: part, essay: essay, isTask1: isTask1, seconds: seconds,
                                     hasImage: !blocks.isEmpty)
            blocks.append(["type": "text", "text": prompt])
            let msg: [String: Any] = ["type": "user", "message": ["role": "user", "content": blocks]]
            guard let line = try? JSONSerialization.data(withJSONObject: msg) else {
                state = .failed("没能组装请求")
                return
            }
            state = .running
            let args = ClaudeCLI.baseArgs(system: Self.systemPrompt) + ["--input-format", "stream-json", "--no-session-persistence"]
            let model = ClaudeCLI.model
            runner.start(args: args, input: line + Data("\n".utf8), onText: { [weak self] t in
                self?.streaming = t
            }, onFinish: { [weak self] out in
                guard let self else { return }
                if out.failed {
                    self.state = .failed(ClaudeChat.friendly(out.failureText))
                    return
                }
                if out.stopped {
                    self.state = .idle
                    self.streaming = ""
                    return
                }
                let scores = Self.parseScores(out.text)
                if let id = self.store.saveWritingReview(unitId: self.unitId, task: self.isTask1 ? 1 : 2, essay: essay,
                                                         model: model, scores: scores, report: out.text) {
                    self.review = self.store.writingReviews(unitId: self.unitId).first { $0.id == id }
                }
                self.state = .idle
                self.streaming = ""
                onSaved()
            })
        }
    }

    // MARK: 请求内容

    static func prompt(part: WritingPart?, essay: String, isTask1: Bool, seconds: Int, hasImage: Bool) -> String {
        var s = "这是一篇雅思学术类写作 \(isTask1 ? "Task 1" : "Task 2") 的作文，请按考官标准批改。\n\n【题目】\n"
        if let p = part {
            s += p.promptSentences.joined(separator: "\n")
            for sup in p.supplements {
                let t = String(HTMLText.attributed(sup).characters).trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { s += "\n" + t }
            }
        }
        if isTask1 {
            s += hasImage ? "\n（题目附带的图表见上面的图片）" : "\n（图表图片没能加载，请只根据文字题目和作文内容评分，并说明这一点）"
        }
        let words = WritingTest.count(essay)
        let minWords = isTask1 ? 150 : 250
        let minutes = isTask1 ? 20 : 40
        s += "\n\n【学生作文】（\(words) 词，要求至少 \(minWords) 词"
        if seconds > 0 { s += "；用时 \(Double(seconds).mmss)，建议 \(minutes) 分钟" }
        s += "）\n\n" + essay.trimmingCharacters(in: .whitespacesAndNewlines)
        return s
    }

    /// 下载题目图片，缩到长边 1568 像素以内，铺白底转成 JPEG
    static func imageBlock(_ url: URL) async -> [String: Any]? {
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let img = NSImage(data: data),
              let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let scale = min(1, 1568 / max(w, h))
        let tw = Int((w * scale).rounded()), th = Int((h * scale).rounded())
        guard tw > 0, th > 0,
              let ctx = CGContext(data: nil, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: tw, height: th))
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: tw, height: th))
        guard let out = ctx.makeImage(),
              let jpeg = NSBitmapImageRep(cgImage: out).representation(using: .jpeg, properties: [.compressionFactor: 0.9])
        else { return nil }
        return ["type": "image",
                "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]]
    }

    // MARK: 解析

    /// 第一行 `SCORES: TR=6.0, CC=6.5, LR=6.0, GRA=5.5, OVERALL=6.0`
    static func parseScores(_ text: String) -> WritingScores? {
        guard let line = text.split(separator: "\n", omittingEmptySubsequences: true).prefix(4)
            .first(where: { $0.uppercased().contains("SCORES") }) else { return nil }
        var v: [String: Double] = [:]
        for m in String(line).uppercased().matches(of: #/(TA|TR|CC|LR|GRA|OVERALL)\s*[=:：]\s*(\d(?:\.\d)?)/#) {
            if let d = Double(m.2) { v[String(m.1)] = d }
        }
        guard let t = v["TA"] ?? v["TR"], let cc = v["CC"], let lr = v["LR"], let gra = v["GRA"] else { return nil }
        let overall = v["OVERALL"] ?? WritingScores.half((t + cc + lr + gra) / 4)
        return WritingScores(task: t, cc: cc, lr: lr, gra: gra, overall: overall)
    }

    static func stripScores(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        if let i = lines.prefix(4).firstIndex(where: { $0.uppercased().contains("SCORES") }) {
            lines.removeSubrange(0...i)
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalize(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    static let systemPrompt = """
    你是一位资深雅思写作考官，按雅思官方公开的写作评分标准（Band Descriptors）给学术类作文打分并讲评。

    评分要求：
    - 四项分别打分：Task 1 用 Task Achievement（TA），Task 2 用 Task Response（TR）；另外三项是 Coherence and Cohesion（CC）、Lexical Resource（LR）、Grammatical Range and Accuracy（GRA）。每项按 0.5 分一档。
    - 像真实考官一样严格，分数要和标准对得上，不因为鼓励而给高分。字数不足、跑题、Task 1 没有概述或数据描述错误、Task 2 立场不清或论证不展开，都要按标准扣分。
    - 总分是四项平均，按 0.5 分一档取整。

    输出格式必须严格如下。第一行是分数行，前面不要有任何文字：
    SCORES: TA=6.0, CC=6.5, LR=6.0, GRA=5.5, OVERALL=6.0
    （Task 2 把 TA 换成 TR）

    ## 总评
    两三句话：这篇主要卡在哪里，离下一个分数段差什么。

    ## 四项评分
    - **TA 6.0**：依据（引用作文里的原词原句作例子）；要到 7 分需要做到什么。
    （四项各一条）

    ## 逐句修改
    挑出最影响分数的 5 到 8 处，每处一条：
    - 原文：`…` → 修改：`…`（问题类型：语法 / 用词 / 搭配 / 逻辑 / 衔接；一句话说明）

    ## 改写范文
    保留学生原来的观点和段落结构，把整篇改写到 7.5 分左右的水平，方便逐段对照。直接给出全文，按段落换行。

    ## 下一篇重点
    1 到 3 条具体可执行的建议。

    其他要求：讲评用中文，引用和修改用英文；只用标题、列表、粗体和行内代码，不要用表格。
    """
}
