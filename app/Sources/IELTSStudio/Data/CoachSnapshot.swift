import Foundation

struct CoachSnapshot {
    struct Skill: Identifiable {
        var channel: String
        var key: String
        var name: String
        var id: String { channel + ":" + key }
        var title: String { (channel == "listening" ? "听力" : "阅读") + " · " + name }
        var total = 0
        var missed = 0
        var causes: [String:Int] = [:]
        var cards: [ReviewCard] = []
        var latestRetest: String?
        var reviewCount = 0
        var reviewMisses = 0
        var causeText: String {
            causes.keys.sorted().map { "\($0) \(causes[$0] ?? 0)" }.joined(separator: "、")
        }
        var accuracy: Double { Double(total - missed) / Double(max(1,total)) }
        var line: String {
            var s = "\(title) 首答 \(total - missed)/\(total)，未掌握错题 \(cards.count)"
            if reviewCount > 0 { s += "，复习错 \(reviewMisses)/\(reviewCount)" }
            if let latestRetest { s += "，" + latestRetest + "（新题已包含在首答内）" }
            if !causes.isEmpty { s += "，错因标注 " + causeText }
            return s
        }
    }

    var skills: [Skill] = []
    var scores: [String] = []
    /// 拼错的类型（做题和拼写练习），按次数排序
    var spelling: [SpellErrorCount] = []
    /// 拼写练习第一次作答
    var spellFirst = (correct: 0, total: 0)
    var count: Int { skills.reduce(0) { $0 + $1.total } }
    var isEmpty: Bool { skills.isEmpty && scores.isEmpty && spelling.isEmpty && spellFirst.total == 0 }
    var spellLine: String? {
        guard !spelling.isEmpty || spellFirst.total > 0 else { return nil }
        var s = "拼写（本地自动归类）："
        s += spelling.isEmpty ? "无拼错记录" : spelling.map { "\($0.error.title) \($0.count)" }.joined(separator: "、")
        if spellFirst.total > 0 { s += "；拼写练习第一次拼对 \(spellFirst.correct)/\(spellFirst.total)" }
        return s
    }
    var summary: String { (skills.map(\.line) + scores + [spellLine].compactMap { $0 }).joined(separator: "\n") }

    static let system = """
    你是雅思学习教练。仅依据匿名统计，用中文 Markdown，最多 400 字。不要调用工具。
    先选最值得练的 1～2 项，引用题型原名、首答分子分母或评分样本量，结合错因和复习表现。
    首答与复习必须分开，少于 5 题或 3 次评分只作初步观察。没有错因标注时只提待验证假设。
    不编造题目经历、具体错误、趋势、分数或目标。写作口语为 AI 估分，拼写错误类型由本地规则归类。表现好时建议验证而非强找弱点。
    给一份今天能做完的 20 分钟训练，列出步骤、时间和一个原创微练习（附核对要点），最后给出三天后用新题复测的标准。
    """

    static func read(store: StudyStore, days: Int, now: Date = Date()) throws -> Self {
        guard let db = store.db else { throw SQLiteDB.DBError.open("无法读取学习记录") }
        let cutoff = days == 0 ? 0.0 : now.addingTimeInterval(-Double(days)*86400).timeIntervalSince1970
        // Rank before filtering by date. Repeated attempts never turn into first attempts.
        let rows = try db.query("""
            WITH firsts AS (
              SELECT unit_id,q_number,channel,type_key,type_name,correct,at,
                     ROW_NUMBER() OVER(PARTITION BY unit_id,q_number,channel ORDER BY at,attempt_id) AS position
              FROM responses WHERE channel IN ('listening','reading') AND trim(right_answer)<>''
            ), practice AS (
              SELECT key,COUNT(*) AS n,SUM(1-correct) AS mistakes FROM review_log WHERE at>=? GROUP BY key
            )
            SELECT f.*,c.cause,p.n,p.mistakes FROM firsts f
            LEFT JOIN causes c ON c.unit_id=f.unit_id AND c.q_number=f.q_number AND c.channel=f.channel
            LEFT JOIN practice p ON p.key=f.unit_id||'#'||f.q_number
            WHERE position=1 AND f.at>=? AND NOT EXISTS
              (SELECT 1 FROM disputes d WHERE d.unit_id=f.unit_id AND d.q_number=f.q_number)
            """, [cutoff, cutoff])
        let active = Dictionary(uniqueKeysWithValues: store.allCards().filter { !$0.mastered }.map { ($0.key,$0) })
        var map = [String:Skill]()
        for row in rows {
            guard let channel = row.string("channel"), let key = row.string("type_key"),
                  let unit = row.string("unit_id"), let q = row.string("q_number") else { continue }
            let base = Skill(channel: channel, key: key, name: row.string("type_name") ?? key)
            var group = map[base.id] ?? base
            group.total += 1
            if row.int("correct") == 0 { group.missed += 1 }
            if let cause = row.string("cause"), WrongCause(rawValue: cause) != nil {
                group.causes[cause, default: 0] += 1
            }
            if let card = active[unit + "#" + q] { group.cards.append(card) }
            group.reviewCount += row.int("n") ?? 0
            group.reviewMisses += row.int("mistakes") ?? 0
            map[base.id] = group
        }
        let trials = try db.query("""
            SELECT a.channel, r.type_key, t.previous_correct, t.previous_total, t.days,
                   SUM(r.correct) AS correct, COUNT(*) AS total
            FROM retests t JOIN attempts a ON a.id=t.attempt_id JOIN responses r ON r.attempt_id=a.id
            WHERE t.repeated=0 AND a.finished_at>=? AND NOT EXISTS
                (SELECT 1 FROM disputes d WHERE d.unit_id=r.unit_id AND d.q_number=r.q_number)
            GROUP BY a.id,r.type_key ORDER BY a.finished_at DESC
            """, [cutoff])
        for trial in trials {
            guard let channel = trial.string("channel"), let key = trial.string("type_key") else { continue }
            let id = channel + ":" + key
            guard map[id]?.latestRetest == nil else { continue }
            let days = trial.int("days") ?? 0
            let period = days == 0 ? "全部" : "近 \(days) 天"
            map[id]?.latestRetest = "复测前\(period) \(trial.int("previous_correct") ?? 0)/\(trial.int("previous_total") ?? 0) → 最近新题 \(trial.int("correct") ?? 0)/\(trial.int("total") ?? 0)"
        }
        var result = Self()
        result.skills = map.values.sorted {
            if ($0.total >= 5) != ($1.total >= 5) { return $0.total >= 5 }
            if $0.accuracy != $1.accuracy { return $0.accuracy < $1.accuracy }
            if $0.total != $1.total { return $0.total > $1.total }
            return $0.id < $1.id
        }
        let scores = try db.query("""
            SELECT '写作 Task '||task AS kind, COUNT(*) n, AVG(c1) a, AVG(cc) b, AVG(lr) c, AVG(gra) d
            FROM writing_reviews WHERE at>=? AND c1+cc+lr+gra IS NOT NULL GROUP BY task
            UNION ALL
            SELECT '口语',COUNT(*),AVG(fc),AVG(lr),AVG(gra),AVG(p)
            FROM speaking_sessions WHERE started_at>=? AND fc+lr+gra+p IS NOT NULL HAVING COUNT(*)>0
            """, [cutoff,cutoff])
        for row in scores {
            let kind = row.string("kind") ?? ""
            let labels = kind == "口语" ? ["流利与连贯","词汇","语法","发音"] : ["任务回应","连贯","词汇","语法"]
            let parts = zip(labels,["a","b","c","d"]).map { name,key in
                name + " " + String(format:"%.1f",row.double(key) ?? 0)
            }
            result.scores.append("\(kind) · \(row.int("n") ?? 0) 次批改均分 · " + parts.joined(separator: "  "))
        }
        let since = Date(timeIntervalSince1970: cutoff)
        result.spelling = store.spellErrorCounts(since: since).filter { $0.error != .blank }
        result.spellFirst = store.spellFirstTry(since: since)
        return result
    }
}

struct CoachReport {
    let summary: String
    let text: String
    let date: Date

    func save(in store: StudyStore, provider: TutorProvider, days: Int) throws {
        try store.db?.execute("INSERT OR REPLACE INTO coach_reports VALUES(?,?,?,?,?)",
                              [provider.rawValue, days, summary, text, date])
    }

    static func load(_ store: StudyStore, provider: TutorProvider, days: Int) -> Self? {
        guard let row = try? store.db?.query("SELECT * FROM coach_reports WHERE provider=? AND days=?",
                                              [provider.rawValue, days]).first,
              let text = row.string("report"), let summary = row.string("summary"), let at = row.double("at") else { return nil }
        return .init(summary: summary, text: text, date: Date(timeIntervalSince1970: at))
    }
}
