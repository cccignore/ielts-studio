import Foundation

struct DayProgress {
    var attempts: [AttemptRecord] = []
    var writingCount = 0
    var completed: Int { attempts.count + writingCount }

    func tasks(listening: Int, reading: Int, writing: Bool = true) -> Int {
        let heard = attempts.filter { $0.channel == "listening" }.count
        let read = attempts.filter { $0.channel == "reading" }.count
        return min(heard, listening) + min(read, reading) + (writing ? min(writingCount, 1) : 0)
    }
}

extension StudyStore {
    /// Only whole passages count toward daily goals. Select the latest score per passage.
    func dayProgress(on date: Date = Date()) -> DayProgress {
        guard let db, let day = Calendar.current.dateInterval(of: .day, for: date) else { return .init() }
        let rows = try? db.query("""
            WITH ranked AS (
                SELECT a.*, ROW_NUMBER() OVER(PARTITION BY channel,unit_id ORDER BY finished_at DESC, rowid DESC) AS n
                FROM attempts a WHERE finished_at>=? AND finished_at<? AND channel IN ('listening','reading')
                  AND NOT EXISTS (SELECT 1 FROM retests t WHERE t.attempt_id=a.id)
            ) SELECT * FROM ranked WHERE n=1 ORDER BY finished_at DESC
            """, [day.start,day.end])
        let written: Int = db.scalar("""
            SELECT COUNT(*) FROM (
                SELECT unit_id FROM writing_days WHERE day=?
                UNION SELECT unit_id FROM drafts WHERE updated_at>=? AND updated_at<? AND done=1 AND words>0
            )
            """, [day.start,day.start,day.end]) ?? 0
        return DayProgress(attempts: (rows ?? []).map(Self.attempt), writingCount: written)
    }
}
