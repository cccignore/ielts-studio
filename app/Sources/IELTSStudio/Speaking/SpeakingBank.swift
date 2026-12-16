import AppKit
import Foundation
import PDFKit

/// 口语题库里的一个话题：Part 1 话题带一组问题；Part 2 题卡带要点、末行和它的 Part 3 问题
struct SpeakingTopic: Identifiable, Hashable {
    var id: Int64
    var bank: String
    var part: Int
    var title: String
    var questions: [String]
    var ending: String
    var followups: [String]
    var isNew: Bool
    var sort: Int

    /// Part 1 开场话题（工作、学习、住处、家乡），真实考试总是先问其中一个
    var isIntro: Bool {
        guard part == 1 else { return false }
        let t = title.lowercased()
        return ["work", "study", "studies", "job", "home", "hometown", "where you live", "accommodation", "living"]
            .contains { t == $0 || t.hasPrefix($0 + " ") || t.hasSuffix(" " + $0) || t.contains("your " + $0) }
    }
}

struct SpeakingTopicStat: Hashable {
    var count = 0
    var last: Double?
}

struct SpeakingBankInfo: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var season: String
    var source: String
    var importedAt: Date
    var part1: Int
    var part2: Int
}

extension StudyStore {
    // MARK: 题库

    func speakingBanks() -> [SpeakingBankInfo] {
        guard let rows = try? db?.query("""
            SELECT b.*, (SELECT COUNT(*) FROM speaking_topics t WHERE t.bank=b.name AND t.part=1) AS p1,
                        (SELECT COUNT(*) FROM speaking_topics t WHERE t.bank=b.name AND t.part=2) AS p2
            FROM speaking_banks b ORDER BY imported_at DESC
            """) else { return [] }
        return rows.map {
            SpeakingBankInfo(name: $0.string("name") ?? "", season: $0.string("season") ?? "", source: $0.string("source") ?? "",
                             importedAt: Date(timeIntervalSince1970: $0.double("imported_at") ?? 0),
                             part1: $0.int("p1") ?? 0, part2: $0.int("p2") ?? 0)
        }
    }

    /// 当前用的题库：设置里选的那个，没选或已删除时用最近导入的
    func activeSpeakingBank() -> SpeakingBankInfo? {
        let banks = speakingBanks()
        let chosen = UserDefaults.standard.string(forKey: "speakingBank")
        return banks.first { $0.name == chosen } ?? banks.first
    }

    func speakingTopics(bank: String) -> [SpeakingTopic] {
        guard let rows = try? db?.query("SELECT * FROM speaking_topics WHERE bank=? ORDER BY part, sort", [bank]) else { return [] }
        return rows.map(speakingTopic)
    }

    func speakingTopics(ids: [Int64]) -> [SpeakingTopic] {
        guard !ids.isEmpty else { return [] }
        let list = ids.map(String.init).joined(separator: ",")
        let rows = (try? db?.query("SELECT * FROM speaking_topics WHERE id IN (\(list))")) ?? []
        let byId = Dictionary(rows.map(speakingTopic).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ids.compactMap { byId[$0] }
    }

    /// 导入一份题库；同名的旧题库整份替换（已练次数按话题 id 记，替换后从零开始）
    func saveSpeakingBank(name: String, season: String, source: String, topics: [SpeakingTopic]) {
        guard let db else { return }
        func json(_ a: [String]) -> String {
            (try? JSONSerialization.data(withJSONObject: a)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        }
        _ = try? db.executeScript("BEGIN")
        _ = try? db.execute("DELETE FROM speaking_topics WHERE bank=?", [name])
        _ = try? db.execute("INSERT OR REPLACE INTO speaking_banks(name,season,source,imported_at) VALUES(?,?,?,?)",
                            [name, season, source, Date().timeIntervalSince1970])
        for (i, t) in topics.enumerated() {
            _ = try? db.execute("""
                INSERT INTO speaking_topics(bank,part,title,questions,ending,followups,is_new,sort) VALUES(?,?,?,?,?,?,?,?)
                """, [name, t.part, t.title, json(t.questions), t.ending, json(t.followups), t.isNew, i])
        }
        _ = try? db.executeScript("COMMIT")
        UserDefaults.standard.set(name, forKey: "speakingBank")
    }

    func deleteSpeakingBank(_ name: String) {
        _ = try? db?.execute("DELETE FROM speaking_topics WHERE bank=?", [name])
        _ = try? db?.execute("DELETE FROM speaking_banks WHERE name=?", [name])
    }

    /// 每个话题练过几次、最近一次的口语分
    func speakingTopicStats() -> [Int64: SpeakingTopicStat] {
        guard let rows = try? db?.query("SELECT topics, overall FROM speaking_sessions WHERE topics IS NOT NULL AND topics != '[]' ORDER BY started_at") else { return [:] }
        var out: [Int64: SpeakingTopicStat] = [:]
        for r in rows {
            let ids = Self.topicIds(r.string("topics"))
            let score = r.double("overall")
            for id in ids {
                out[id, default: SpeakingTopicStat()].count += 1
                if let score { out[id]?.last = score }
            }
        }
        return out
    }

    static func topicIds(_ s: String?) -> [Int64] {
        guard let d = s?.data(using: .utf8), let a = try? JSONSerialization.jsonObject(with: d) as? [Any] else { return [] }
        return a.compactMap { ($0 as? NSNumber)?.int64Value }
    }

    private func speakingTopic(_ r: SQLiteDB.Row) -> SpeakingTopic {
        func list(_ k: String) -> [String] {
            guard let d = r.string(k)?.data(using: .utf8) else { return [] }
            return (try? JSONSerialization.jsonObject(with: d) as? [String]) ?? []
        }
        return SpeakingTopic(id: Int64(r.int("id") ?? 0), bank: r.string("bank") ?? "", part: r.int("part") ?? 1,
                             title: r.string("title") ?? "", questions: list("questions"), ending: r.string("ending") ?? "",
                             followups: list("followups"), isNew: (r.int("is_new") ?? 0) != 0, sort: r.int("sort") ?? 0)
    }
}

// MARK: 选题

/// 按题库给一次练习选题：没练过的优先，其次新题；同分时按种子打散（今日计划用当天日期做种子，一天之内不变）
enum SpeakingPlanner {
    static func plan(mode: SpeakingMode, topics: [SpeakingTopic], stats: [Int64: SpeakingTopicStat],
                     pick: SpeakingTopic? = nil, seed: UInt64 = .random(in: 0...UInt64.max)) -> [SpeakingTopic] {
        guard !topics.isEmpty else { return pick.map { [$0] } ?? [] }
        func order(_ list: [SpeakingTopic]) -> [SpeakingTopic] {
            list.sorted { a, b in
                let ca = stats[a.id]?.count ?? 0, cb = stats[b.id]?.count ?? 0
                if ca != cb { return ca < cb }
                if a.isNew != b.isNew { return a.isNew }
                return mix(a.id, seed) < mix(b.id, seed)
            }
        }
        let p1 = topics.filter { $0.part == 1 }
        let p2 = topics.filter { $0.part == 2 }
        let intro = order(p1.filter(\.isIntro))
        let others = order(p1.filter { !$0.isIntro })

        /// 开场话题一个（工作和学习成对给，考官先问在工作还是在读书）+ 另外两个话题
        func part1Set(including chosen: SpeakingTopic?) -> [SpeakingTopic] {
            var out: [SpeakingTopic] = []
            if let lead = (chosen?.isIntro == true ? chosen : nil) ?? intro.first {
                out.append(lead)
                if let mate = workStudyMate(lead, in: p1) { out.append(mate) }
            }
            var extra: [SpeakingTopic] = []
            if let chosen, !chosen.isIntro { extra.append(chosen) }
            for t in others where extra.count < 2 && !extra.contains(t) { extra.append(t) }
            return out + extra
        }
        let card = (pick?.part == 2 ? pick : nil) ?? order(p2).first

        switch mode {
        case .part1:
            if let pick, pick.part == 1 { return [pick] }
            return part1Set(including: nil)
        case .part2, .part3:
            return card.map { [$0] } ?? []
        case .full:
            return part1Set(including: pick?.part == 1 ? pick : nil) + (card.map { [$0] } ?? [])
        case .coach:
            if let pick { return [pick] }
            return Array(others.prefix(2)) + (card.map { [$0] } ?? [])
        }
    }

    static let workTitles: Set<String> = ["work", "job", "your job", "your work"]
    static let studyTitles: Set<String> = ["study", "studies", "your studies", "your study"]

    /// Work 配 Study，Study 配 Work
    static func workStudyMate(_ t: SpeakingTopic, in list: [SpeakingTopic]) -> SpeakingTopic? {
        let title = t.title.lowercased()
        let other = workTitles.contains(title) ? studyTitles : studyTitles.contains(title) ? workTitles : []
        return list.first { other.contains($0.title.lowercased()) }
    }

    private static func mix(_ id: Int64, _ seed: UInt64) -> UInt64 {
        var x = UInt64(bitPattern: id) &+ seed &* 0x9E37_79B9_7F4A_7C15
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        return x ^ (x >> 31)
    }

    /// 今日计划的种子：同一天不变
    static var todaySeed: UInt64 {
        UInt64(Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0)
    }
}

/// 打开一次口语练习：模式和这次要问的题（没有题库时为空，考官自己出题）
struct SpeakingLaunch: Identifiable {
    let id = UUID()
    let mode: SpeakingMode
    var topics: [SpeakingTopic] = []

    /// 从当前题库按模式选题；pick 是在题库里指定要练的话题
    static func make(_ mode: SpeakingMode, study: StudyStore, pick: SpeakingTopic? = nil,
                     seed: UInt64 = .random(in: 0...UInt64.max)) -> SpeakingLaunch {
        guard let bank = study.activeSpeakingBank() else { return SpeakingLaunch(mode: mode, topics: pick.map { [$0] } ?? []) }
        let topics = study.speakingTopics(bank: bank.name)
        return SpeakingLaunch(mode: mode, topics: SpeakingPlanner.plan(mode: mode, topics: topics, stats: study.speakingTopicStats(),
                                                                      pick: pick, seed: seed))
    }

    /// 一行说明：这次练哪些题
    var summary: String {
        let p1 = topics.filter { $0.part == 1 }.map(\.title)
        let card = topics.first { $0.part == 2 }?.title
        switch mode {
        case .part1: return p1.joined(separator: " · ")
        case .part2, .part3: return card ?? ""
        default: return (p1 + (card.map { [$0] } ?? [])).joined(separator: " · ")
        }
    }
}

// MARK: 导入

/// 把任意格式的口语题库（PDF、Word、Markdown、文本、截图，或粘贴的文字）交给 Gemini 整理成话题列表
enum SpeakingBankImporter {
    struct Result {
        var season: String
        var topics: [SpeakingTopic]
    }

    static let textTypes = ["md", "markdown", "txt", "text"]
    static let richTypes = ["docx", "doc", "rtf", "rtfd", "odt", "html", "htm", "webarchive"]
    static let imageTypes = ["png", "jpg", "jpeg", "heic", "webp"]
    static var allTypes: [String] { textTypes + richTypes + imageTypes + ["pdf"] }

    /// 一次请求最多带的文字；更长的按段落切开分几次整理
    private static let chunkLimit = 40_000

    static func importFiles(_ urls: [URL], progress: @escaping @MainActor (String) -> Void) async throws -> Result {
        var text = ""
        var blobs: [(mime: String, data: Data)] = []
        for url in urls {
            let ext = url.pathExtension.lowercased()
            if textTypes.contains(ext) {
                text += (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            } else if richTypes.contains(ext) {
                let s = try? NSAttributedString(url: url, options: [:], documentAttributes: nil).string
                text += s ?? ""
            } else if ext == "pdf" {
                let s = PDFDocument(url: url)?.string ?? ""
                // 扫描版 PDF 没有文字层：整份交给模型识别
                if s.trimmingCharacters(in: .whitespacesAndNewlines).count > 500 { text += s } else if let d = try? Data(contentsOf: url) {
                    blobs.append(("application/pdf", d))
                }
            } else if imageTypes.contains(ext), let d = try? Data(contentsOf: url) {
                blobs.append((ext == "png" ? "image/png" : ext == "webp" ? "image/webp" : ext == "heic" ? "image/heic" : "image/jpeg", d))
            }
            text += "\n\n"
        }
        let size = blobs.reduce(0) { $0 + $1.data.count }
        guard size < 18_000_000 else { throw Gemini.Failure(message: "文件太大（超过 18 MB），请拆成几份分别导入，或先导出成文字。") }
        return try await run(text: text, blobs: blobs, progress: progress)
    }

    static func importText(_ text: String, progress: @escaping @MainActor (String) -> Void) async throws -> Result {
        try await run(text: text, blobs: [], progress: progress)
    }

    private static func run(text: String, blobs: [(mime: String, data: Data)],
                            progress: @escaping @MainActor (String) -> Void) async throws -> Result {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty || !blobs.isEmpty else { throw Gemini.Failure(message: "没有读到内容。") }
        guard let key = await Task.detached(operation: { Gemini.key() }).value else {
            throw Gemini.Failure(message: "还没有填 Gemini API key。")
        }
        var model = SpeakingSettings.graderModel
        if model == nil {
            _ = try? await SpeakingSettings.detect(key: key)
            model = SpeakingSettings.graderModel
        }
        guard let model else { throw Gemini.Failure(message: "没有找到可用的模型，请在设置 › AI 口语 里点「检查」。") }

        var requests: [[[String: Any]]] = []
        if !blobs.isEmpty {
            requests.append(blobs.map { ["inlineData": ["mimeType": $0.mime, "data": $0.data.base64EncodedString()]] }
                            + (body.isEmpty ? [] : [["text": body]]))
        } else {
            requests = chunks(body).map { [["text": $0]] }
        }
        let total = requests.count
        await progress(total > 1 ? "正在整理题库（分 \(total) 段，同时进行）…" : "正在整理题库…")

        let results = try await withThrowingTaskGroup(of: (Int, [String: Any]).self) { group in
            for (i, parts) in requests.enumerated() {
                group.addTask {
                    let raw = try await Gemini.generate(model: model, key: key, system: system, parts: parts,
                                                        timeout: 600, extra: ["maxOutputTokens": 65_536, "responseSchema": schema,
                                                                              "temperature": 0.1])
                    guard let d = raw.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                        throw Gemini.Failure(message: "整理结果不完整（可能题库太长），请把文件拆成几份分别导入。")
                    }
                    return (i, o)
                }
            }
            var out: [(Int, [String: Any])] = []
            for try await r in group {
                out.append(r)
                if total > 1 { await progress("正在整理题库（已完成 \(out.count)/\(total) 段）…") }
            }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return merge(results)
    }

    /// 按标题或空行切成不超过 chunkLimit 的段
    static func chunks(_ s: String) -> [String] {
        guard s.count > chunkLimit else { return [s] }
        var out: [String] = []
        var rest = Substring(s)
        while rest.count > chunkLimit {
            let limit = rest.index(rest.startIndex, offsetBy: chunkLimit)
            let head = rest[..<limit]
            let cut = ["\n## ", "\n### ", "\n\n", "\n"].lazy.compactMap { head.range(of: $0, options: .backwards)?.lowerBound }
                .first { rest.distance(from: rest.startIndex, to: $0) > chunkLimit / 2 } ?? limit
            out.append(String(rest[..<cut]))
            rest = rest[cut...]
        }
        if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(String(rest)) }
        return out
    }

    private static func merge(_ objs: [[String: Any]]) -> Result {
        var season = ""
        var p1: [SpeakingTopic] = []
        var p2: [SpeakingTopic] = []
        func strs(_ v: Any?) -> [String] {
            ((v as? [Any]) ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        func str(_ v: Any?) -> String { ((v as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        for o in objs {
            if season.isEmpty { season = str(o["season"]) }
            for t in o["part1"] as? [[String: Any]] ?? [] {
                let title = str(t["title"]), qs = strs(t["questions"])
                guard !title.isEmpty, !qs.isEmpty else { continue }
                if let i = p1.firstIndex(where: { $0.title.lowercased() == title.lowercased() }) {
                    p1[i].questions += qs.filter { !p1[i].questions.contains($0) }
                } else {
                    p1.append(SpeakingTopic(id: 0, bank: "", part: 1, title: title, questions: qs, ending: "", followups: [],
                                            isNew: t["isNew"] as? Bool ?? false, sort: 0))
                }
            }
            for t in o["part2"] as? [[String: Any]] ?? [] {
                let task = str(t["task"]), points = strs(t["points"]), part3 = strs(t["part3"])
                // 分段时 Part 3 问题可能落在下一段开头，没有题卡：接到上一张题卡后面
                if task.isEmpty {
                    if !part3.isEmpty, !p2.isEmpty { p2[p2.count - 1].followups += part3 }
                    continue
                }
                if let i = p2.firstIndex(where: { $0.title.lowercased() == task.lowercased() }) {
                    p2[i].followups += part3.filter { !p2[i].followups.contains($0) }
                    continue
                }
                p2.append(SpeakingTopic(id: 0, bank: "", part: 2, title: task, questions: points, ending: str(t["ending"]),
                                        followups: part3, isNew: t["isNew"] as? Bool ?? false, sort: 0))
            }
        }
        return Result(season: season, topics: p1 + p2)
    }

    static let system = """
    You convert an IELTS Speaking question bank into structured JSON. The input may be a PDF, images or text, often mixing Chinese and English, published by test-prep companies.
    Extract every Part 1 topic with all of its questions, and every Part 2 cue card with its "You should say" points, its final "and explain ..." line, and the Part 3 questions that belong to that cue card.
    Copy the English questions exactly as written; fix only obvious OCR or typing errors. Keep the original order.
    Ignore Chinese explanations, sample answers, vocabulary lists, advertisements, QR-code text, page headers and footers.
    Set isNew to true when the bank marks a topic as new for this season (for example 新题 or NEW).
    title: the English topic name of a Part 1 topic, such as "Work" or "Parks and gardens".
    task: the first line of a cue card, such as "Describe a person who has helped you".
    ending: the final line starting with "and explain", or an empty string.
    season: the period the bank covers as written in the document (for example "2026年5-8月"), or an empty string.
    If the text begins in the middle of a cue card's Part 3 questions, output one part2 item with an empty task and those questions in part3.
    """

    static let schema: [String: Any] = [
        "type": "OBJECT",
        "properties": [
            "season": ["type": "STRING"],
            "part1": ["type": "ARRAY", "items": [
                "type": "OBJECT",
                "properties": [
                    "title": ["type": "STRING"],
                    "questions": ["type": "ARRAY", "items": ["type": "STRING"]],
                    "isNew": ["type": "BOOLEAN"],
                ],
                "required": ["title", "questions"],
            ]],
            "part2": ["type": "ARRAY", "items": [
                "type": "OBJECT",
                "properties": [
                    "task": ["type": "STRING"],
                    "points": ["type": "ARRAY", "items": ["type": "STRING"]],
                    "ending": ["type": "STRING"],
                    "part3": ["type": "ARRAY", "items": ["type": "STRING"]],
                    "isNew": ["type": "BOOLEAN"],
                ],
                "required": ["task", "points", "part3"],
            ]],
        ],
        "required": ["season", "part1", "part2"],
    ]
}
