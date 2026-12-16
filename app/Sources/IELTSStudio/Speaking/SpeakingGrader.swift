import Foundation

/// 口语批改结果：四项分数和中文说明
struct SpeakingReport: Hashable {
    struct Issue: Hashable { var word: String; var issue: String }
    struct Fix: Hashable { var original: String; var better: String; var why: String }
    struct Expression: Hashable { var phrase: String; var meaning: String; var example: String }
    struct Answer: Hashable { var question: String; var answer: String }

    var fc: Double
    var lr: Double
    var gra: Double
    var p: Double
    var summary: String
    var criteria: [String: String]
    var pronunciation: [Issue]
    var fixes: [Fix]
    var expressions: [Expression]
    /// 按你的内容改成 7.5 分左右的参考回答
    var answers: [Answer]
    var next: String

    /// 四项平均，按 0.5 分一档取整（6.25 记 6.5，6.75 记 7）
    var overall: Double { WritingScores.half((fc + lr + gra + p) / 4) }

    static func parse(_ text: String) -> SpeakingReport? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}") { s = String(s[a...b]) }
        guard let data = s.data(using: .utf8),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        func num(_ k: String) -> Double? {
            if let d = o[k] as? Double { return d }
            if let st = o[k] as? String { return Double(st) }
            return nil
        }
        func str(_ v: Any?) -> String { (v as? String) ?? "" }
        func list(_ k: String) -> [[String: Any]] { o[k] as? [[String: Any]] ?? [] }
        guard let fc = num("fc"), let lr = num("lr"), let gra = num("gra"), let p = num("p") else { return nil }
        let clamp = { (x: Double) in min(9, max(0, WritingScores.half(x))) }
        return SpeakingReport(
            fc: clamp(fc), lr: clamp(lr), gra: clamp(gra), p: clamp(p),
            summary: str(o["summary"]),
            criteria: (o["criteria"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String },
            pronunciation: list("pronunciation").map { Issue(word: str($0["word"]), issue: str($0["issue"])) },
            fixes: list("fixes").map { Fix(original: str($0["original"]), better: str($0["better"]), why: str($0["why"])) },
            expressions: list("expressions").map { Expression(phrase: str($0["phrase"]), meaning: str($0["meaning"]), example: str($0["example"])) },
            answers: list("answers").map { Answer(question: str($0["question"]), answer: str($0["answer"])) }.filter { !$0.answer.isEmpty },
            next: str(o["next"]))
    }
}

struct SpeakingRecord: Identifiable, Hashable {
    var id: Int64
    var mode: SpeakingMode
    var startedAt: Date
    var duration: Double
    var turns: [SpeakingTurn]
    var audioPath: String
    var liveModel: String
    var graderModel: String
    var report: SpeakingReport?
    var reportText: String
    var error: String?
    /// 这次练的题库话题
    var topicIds: [Int64] = []

    var audioURL: URL? {
        guard !audioPath.isEmpty else { return nil }
        let u = Paths.speakingDir.appendingPathComponent(audioPath)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    /// 给批改模型看的转写
    var transcriptText: String {
        turns.map { t in
            switch t.role {
            case "examiner": return "Examiner: \(t.text)"
            case "candidate": return "Candidate: \(t.text)"
            default: return "[\(t.text)]"
            }
        }.joined(separator: "\n")
    }
}

extension StudyStore {
    @discardableResult
    func saveSpeakingSession(mode: SpeakingMode, startedAt: Date, duration: Double, turns: [SpeakingTurn],
                             audioFile: String, liveModel: String, topicIds: [Int64] = []) -> Int64? {
        guard let db else { return nil }
        let json = (try? JSONEncoder().encode(turns)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let topics = "[" + topicIds.map(String.init).joined(separator: ",") + "]"
        _ = try? db.execute("""
            INSERT INTO speaking_sessions(mode,started_at,duration,transcript,audio,live_model,topics)
            VALUES(?,?,?,?,?,?,?)
            """, [mode.rawValue, startedAt.timeIntervalSince1970, duration, json, audioFile, liveModel, topics])
        return db.lastInsertRowID
    }

    func saveSpeakingGrade(id: Int64, graderModel: String, report: SpeakingReport?, raw: String, error: String?) {
        _ = try? db?.execute("""
            UPDATE speaking_sessions SET grader_model=?, fc=?, lr=?, gra=?, p=?, overall=?, report=?, error=? WHERE id=?
            """, [graderModel, report?.fc, report?.lr, report?.gra, report?.p, report?.overall, raw, error, id])
    }

    func speakingSessions(limit: Int = 100) -> [SpeakingRecord] {
        guard let rows = try? db?.query("SELECT * FROM speaking_sessions ORDER BY started_at DESC LIMIT ?", [limit]) else { return [] }
        return rows.map(speakingRecord)
    }

    func speakingSession(id: Int64) -> SpeakingRecord? {
        (try? db?.query("SELECT * FROM speaking_sessions WHERE id=?", [id]))?.first.map(speakingRecord)
    }

    /// 同一组题、同一模式上一次批改过的练习，用来对比分数
    func previousSpeakingSession(sameAs r: SpeakingRecord) -> SpeakingRecord? {
        guard !r.topicIds.isEmpty else { return nil }
        let key = r.topicIds.sorted()
        let rows = (try? db?.query("""
            SELECT * FROM speaking_sessions WHERE mode=? AND started_at < ? AND overall IS NOT NULL
            ORDER BY started_at DESC LIMIT 200
            """, [r.mode.rawValue, r.startedAt.timeIntervalSince1970])) ?? []
        return rows.map(speakingRecord).first { $0.topicIds.sorted() == key }
    }

    /// 今天练过的口语
    func speakingToday() -> [SpeakingRecord] {
        let start = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        return ((try? db?.query("SELECT * FROM speaking_sessions WHERE started_at >= ? ORDER BY started_at DESC", [start])) ?? [])
            .map(speakingRecord)
    }

    func deleteSpeakingSession(_ r: SpeakingRecord) {
        _ = try? db?.execute("DELETE FROM speaking_sessions WHERE id=?", [r.id])
        if let u = r.audioURL { try? FileManager.default.removeItem(at: u) }
    }

    private func speakingRecord(_ r: SQLiteDB.Row) -> SpeakingRecord {
        let turns = (r.string("transcript")?.data(using: .utf8)).flatMap { try? JSONDecoder().decode([SpeakingTurn].self, from: $0) } ?? []
        let raw = r.string("report") ?? ""
        return SpeakingRecord(
            id: Int64(r.int("id") ?? 0), mode: SpeakingMode(rawValue: r.string("mode") ?? "") ?? .full,
            startedAt: Date(timeIntervalSince1970: r.double("started_at") ?? 0), duration: r.double("duration") ?? 0,
            turns: turns, audioPath: r.string("audio") ?? "", liveModel: r.string("live_model") ?? "",
            graderModel: r.string("grader_model") ?? "", report: raw.isEmpty ? nil : SpeakingReport.parse(raw),
            reportText: raw, error: r.string("error"), topicIds: Self.topicIds(r.string("topics")))
    }
}

/// 结束后批改：录音和完整转写一起交给 Gemini，按四项评分标准给分并写中文点评
enum SpeakingGrader {
    static func grade(_ record: SpeakingRecord) async throws -> (model: String, report: SpeakingReport, raw: String) {
        guard let key = await Task.detached(operation: { Gemini.key() }).value else {
            throw Gemini.Failure(message: "还没有填 Gemini API key。")
        }
        var model = SpeakingSettings.graderModel
        if model == nil {
            _ = try? await SpeakingSettings.detect(key: key)
            model = SpeakingSettings.graderModel
        }
        guard let model else { throw Gemini.Failure(message: "没有找到可用的批改模型，请在设置 › AI 口语 里点「检查」或手动填写。") }
        guard record.turns.contains(where: { $0.role == "candidate" && !$0.text.isEmpty }) || record.audioURL != nil else {
            throw Gemini.Failure(message: "这次没有录到你的回答，无法批改。")
        }
        var parts: [[String: Any]] = []
        if let url = record.audioURL, let data = try? Data(contentsOf: url), !data.isEmpty {
            parts.append(["inlineData": ["mimeType": "audio/m4a", "data": data.base64EncodedString()]])
        }
        parts.append(["text": """
            Session type: \(record.mode.isExam ? "IELTS Speaking test (\(record.mode.title))" : "practice conversation with a coach")
            Duration: \(Int(record.duration / 60)) min \(Int(record.duration) % 60) s

            Transcript:
            \(record.transcriptText)
            """])
        let raw = try await Gemini.generate(model: model, key: key, system: SpeakingPrompts.graderSystem, parts: parts, timeout: 300)
        guard let report = SpeakingReport.parse(raw) else {
            throw Gemini.Failure(message: "批改结果的格式不对，请重试。", raw: raw)
        }
        return (model, report, raw)
    }
}
