import Foundation

extension StudyStore {
    func claudeMessages(unitId: String) -> [(role: String, text: String, session: String)] {
        guard let rows = try? db?.query("SELECT role, text, session_id FROM claude_chats WHERE unit_id=? ORDER BY id", [unitId]) else { return [] }
        return rows.map { ($0.string("role") ?? "", $0.string("text") ?? "", $0.string("session_id") ?? "") }
    }

    func addClaudeMessage(unitId: String, session: String, role: String, text: String) {
        _ = try? db?.execute("INSERT INTO claude_chats(unit_id,session_id,role,text,at) VALUES(?,?,?,?,?)",
                             [unitId, session, role, text, Date().timeIntervalSince1970])
    }

    func clearClaude(unitId: String) {
        _ = try? db?.execute("DELETE FROM claude_chats WHERE unit_id=?", [unitId])
    }

    func claudeChatCount(unitId: String) -> Int {
        db?.scalar("SELECT COUNT(*) FROM claude_chats WHERE unit_id=? AND role='user'", [unitId]) ?? 0
    }
}
