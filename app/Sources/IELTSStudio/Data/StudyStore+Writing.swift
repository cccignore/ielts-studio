import Foundation

/// 写作四项分数：Task Achievement / Task Response、Coherence and Cohesion、Lexical Resource、Grammatical Range and Accuracy
struct WritingScores: Hashable {
    var task: Double
    var cc: Double
    var lr: Double
    var gra: Double
    var overall: Double

    /// 按 0.5 分一档取整
    static func half(_ x: Double) -> Double { (x * 2).rounded() / 2 }

    /// 写作单项分：大作文占两份
    static func band(task1: Double?, task2: Double?) -> Double? {
        switch (task1, task2) {
        case let (a?, b?): return half((a + 2 * b) / 3)
        case let (a?, nil): return a
        case let (nil, b?): return b
        default: return nil
        }
    }
}

struct WritingReview: Identifiable, Hashable {
    var id: Int64
    var unitId: String
    var task: Int
    var essay: String
    var words: Int
    var model: String
    var scores: WritingScores?
    var report: String
    var at: Date
}

extension StudyStore {
    // MARK: 写作批改

    @discardableResult
    func saveWritingReview(unitId: String, task: Int, essay: String, model: String,
                           scores: WritingScores?, report: String) -> Int64? {
        guard let db else { return nil }
        let words = WritingTest.count(essay)
        _ = try? db.execute("""
            INSERT INTO writing_reviews(unit_id,task,essay,words,model,c1,cc,lr,gra,overall,report,at)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?)
            """, [unitId, task, essay, words, model, scores?.task, scores?.cc, scores?.lr, scores?.gra,
                  scores?.overall, report, Date().timeIntervalSince1970])
        return db.lastInsertRowID
    }

    private func writingReview(_ r: SQLiteDB.Row) -> WritingReview {
        var scores: WritingScores?
        if let o = r.double("overall") {
            scores = WritingScores(task: r.double("c1") ?? 0, cc: r.double("cc") ?? 0, lr: r.double("lr") ?? 0,
                                   gra: r.double("gra") ?? 0, overall: o)
        }
        return WritingReview(id: Int64(r.int("id") ?? 0), unitId: r.string("unit_id") ?? "", task: r.int("task") ?? 2,
                             essay: r.string("essay") ?? "", words: r.int("words") ?? 0, model: r.string("model") ?? "",
                             scores: scores, report: r.string("report") ?? "",
                             at: Date(timeIntervalSince1970: r.double("at") ?? 0))
    }

    /// 这一题的批改记录，新的在前
    func writingReviews(unitId: String) -> [WritingReview] {
        guard let rows = try? db?.query("SELECT * FROM writing_reviews WHERE unit_id=? ORDER BY at DESC", [unitId]) else { return [] }
        return rows.map(writingReview)
    }

    /// 每题最近一次批改的总分，写作列表用
    func writingScores() -> [String: Double] {
        guard let rows = try? db?.query("""
            SELECT unit_id, overall FROM writing_reviews w
            WHERE overall IS NOT NULL AND at = (SELECT MAX(at) FROM writing_reviews w2 WHERE w2.unit_id = w.unit_id AND w2.overall IS NOT NULL)
            """) else { return [:] }
        var out: [String: Double] = [:]
        for r in rows { if let u = r.string("unit_id"), let o = r.double("overall") { out[u] = o } }
        return out
    }

    func deleteWritingReview(_ id: Int64) {
        _ = try? db?.execute("DELETE FROM writing_reviews WHERE id=?", [id])
    }

    func setMockBand(_ id: String, band: Double) {
        _ = try? db?.execute("UPDATE mocks SET band=? WHERE id=?", [band, id])
    }

    // MARK: 题目笔记

    func questionNotes(unitId: String) -> [String: String] {
        guard let rows = try? db?.query("SELECT q_number, text FROM question_notes WHERE unit_id=?", [unitId]) else { return [:] }
        var out: [String: String] = [:]
        for r in rows { if let q = r.string("q_number"), let t = r.string("text"), !t.isEmpty { out[q] = t } }
        return out
    }

    /// 有笔记的题，键是 unitId#qNumber
    func noteKeys() -> Set<String> {
        guard let rows = try? db?.query("SELECT unit_id, q_number FROM question_notes WHERE text<>''") else { return [] }
        return Set(rows.compactMap { r in r.string("unit_id").flatMap { u in r.string("q_number").map { "\(u)#\($0)" } } })
    }

    func setQuestionNote(unitId: String, qNumber: String, text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty {
            _ = try? db?.execute("DELETE FROM question_notes WHERE unit_id=? AND q_number=?", [unitId, qNumber])
        } else {
            _ = try? db?.execute("INSERT OR REPLACE INTO question_notes VALUES(?,?,?,?)",
                                 [unitId, qNumber, t, Date().timeIntervalSince1970])
        }
    }

    /// 追加一段到这题的笔记；同样的内容不重复追加。返回追加后的全文。
    @discardableResult
    func appendQuestionNote(unitId: String, qNumber: String, text: String) -> String {
        let add = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let old = questionNotes(unitId: unitId)[qNumber] ?? ""
        guard !add.isEmpty, !old.contains(add) else { return old }
        let new = old.isEmpty ? add : old + "\n\n---\n\n" + add
        setQuestionNote(unitId: unitId, qNumber: qNumber, text: new)
        return new
    }
}
