import Foundation

/// 四科估分：按最近的成绩估算每科分数和总分
struct SkillEstimate: Hashable {
    struct Skill: Hashable {
        var band: Double?
        var basis: String
    }

    var listening = Skill(band: nil, basis: "还没做过")
    var reading = Skill(band: nil, basis: "还没做过")
    var writing = Skill(band: nil, basis: "还没批改过")
    var speaking = Skill(band: nil, basis: "还没练过")

    /// 四科平均，按雅思规则取整（x.25 进到 x.5，x.75 进到下一个整数）；四科都有成绩才算
    var overall: Double? {
        let all = [listening.band, reading.band, writing.band, speaking.band].compactMap { $0 }
        guard all.count == 4 else { return nil }
        return WritingScores.half(all.reduce(0, +) / 4)
    }
}

extension StudyStore {
    func skillEstimate() -> SkillEstimate {
        var e = SkillEstimate()
        guard let db else { return e }
        let monthAgo = Date().addingTimeInterval(-30 * 86400).timeIntervalSince1970

        // 听力、阅读：30 天内有整套模考就用最近一次模考，否则用最近 5 篇单篇的平均
        func objective(_ channel: String) -> SkillEstimate.Skill? {
            if let m = try? db.query("SELECT band FROM mocks WHERE kind=? AND band >= 0 AND finished_at >= ? ORDER BY finished_at DESC LIMIT 1",
                                     [channel, monthAgo]).first, let b = m.double("band"), b > 0 {
                return .init(band: b, basis: "最近一次模考")
            }
            let rows = (try? db.query("""
                SELECT a.correct, a.total FROM attempts a
                WHERE a.channel=? AND a.total>0
                  AND NOT EXISTS (SELECT 1 FROM retests t WHERE t.attempt_id=a.id)
                ORDER BY a.finished_at DESC LIMIT 5
                """, [channel])) ?? []
            let bands = rows.map { Band.score(channel: channel, correct: $0.int("correct") ?? 0, total: $0.int("total") ?? 0) }
            guard !bands.isEmpty else { return nil }
            return .init(band: WritingScores.half(bands.reduce(0, +) / Double(bands.count)), basis: "最近 \(bands.count) 篇平均")
        }
        if let s = objective("listening") { e.listening = s }
        if let s = objective("reading") { e.reading = s }

        // 写作：最近几篇批改，大作文占两份
        let reviews = (try? db.query("SELECT task, overall FROM writing_reviews WHERE overall IS NOT NULL ORDER BY at DESC LIMIT 6")) ?? []
        func avg(_ task: Int) -> Double? {
            let v = reviews.filter { ($0.int("task") ?? 2) == task }.prefix(3).compactMap { $0.double("overall") }
            return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
        }
        if let w = WritingScores.band(task1: avg(1), task2: avg(2)) {
            e.writing = .init(band: WritingScores.half(w), basis: "最近 \(reviews.count) 篇批改")
        }

        // 口语：最近 3 次批改的平均
        let sp = ((try? db.query("SELECT overall FROM speaking_sessions WHERE overall IS NOT NULL ORDER BY started_at DESC LIMIT 3")) ?? [])
            .compactMap { $0.double("overall") }
        if !sp.isEmpty {
            e.speaking = .init(band: WritingScores.half(sp.reduce(0, +) / Double(sp.count)), basis: "最近 \(sp.count) 次平均")
        }
        return e
    }
}
