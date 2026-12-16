import XCTest
@testable import IELTSStudio

final class DailyActivityTests: XCTestCase {
    private let cal = Calendar.current
    private func day(_ relative: Int) -> Date {
        cal.date(byAdding: .day, value: relative, to: cal.startOfDay(for: Date()))!
    }

    func testMixedStreakAndGrace() throws {
        let store = StudyStore(databasePath: ":memory:")
        let db = try XCTUnwrap(store.db)
        XCTAssertEqual(store.streak(), 0)
        try db.execute("INSERT INTO attempts(id,finished_at,total) VALUES('a',?,8)",[day(-8)])
        try db.execute("INSERT INTO writing_days VALUES('w',?)",[day(-7)])
        try db.execute("INSERT INTO drafts(unit_id,words,done,updated_at) VALUES('legacy',1,1,?)",[day(-6)])
        try db.execute("INSERT INTO review_log(key,at) VALUES('u#2',?)",[day(-5)])
        try db.execute("INSERT INTO vocab_log(key,at) VALUES('owl',?)",[day(-4)])
        try db.execute("INSERT INTO spell_log(key,at) VALUES('u#3',?)",[day(-3)])
        store.saveDictation(unitId: "u", sentence: 4, score: 0, at: day(-2))
        try db.execute("INSERT INTO speaking_sessions(started_at,overall) VALUES(?,6.5)",[day(-1)])
        XCTAssertEqual(store.streak(), 8)
        XCTAssertEqual(store.dailyActivity(on: day(-4)).streak, 5)
        XCTAssertEqual(store.dailyActivity(on: day(1)).streak, 0)
        _ = try store.submitWarmup([.yes, .no, .unknown], on: day(0))
        XCTAssertEqual(store.dailyActivity().streak, 9)
        XCTAssertEqual(store.dailyActivity(on: day(1)).streak, 9)
        XCTAssertEqual(store.dailyActivity(on: day(2)).streak, 0)
    }

    func testActivityTotalsExcludeDuplicatesAndTomorrow() throws {
        let store = StudyStore(databasePath: ":memory:")
        let db = try XCTUnwrap(store.db)
        for table in ["spell_log","review_log","vocab_log"] {
            for (key, stamp) in [("a",day(0)),("a",day(0)),("b",day(1).addingTimeInterval(-1)),("c",day(1))] {
                try db.execute("INSERT INTO \(table)(key,at) VALUES(?,?)",[key,stamp])
            }
        }
        for (id,unit,repeated) in [("1","u",false),("2","u",false),("3","v",true)] {
            try db.execute("INSERT INTO attempts(id,unit_id,total,finished_at) VALUES(?,?,3,?)",[id,unit,day(0)])
            try db.execute("INSERT INTO retests(attempt_id,repeated) VALUES(?,?)",[id,repeated])
        }
        try db.execute("INSERT INTO drafts(unit_id,words,done,updated_at) VALUES('old',40,0,?),('new',50,0,?),('empty',0,0,?),('submitted',60,1,?)",
                       [day(-8),day(-1),day(0),day(0)])
        let today = store.dailyActivity()
        XCTAssertEqual(today.wrongCount,2)
        XCTAssertEqual(today.vocabCount,2)
        XCTAssertEqual(today.spellCount,2)
        XCTAssertEqual(today.retestCount,1)
        XCTAssertEqual(today.writingDrafts,["new","old"])
        XCTAssertEqual(today.streak,1)
        XCTAssertEqual(store.dailyActivity(on: day(-1)).streak,0)
    }

    func testDictationPreservesPreviousDaysAndLatestScore() throws {
        let store = StudyStore(databasePath: ":memory:")
        let db = try XCTUnwrap(store.db)
        try db.execute("INSERT INTO dictation VALUES('u',2,0.2,?)",[day(-2)])
        store.saveDictation(unitId: "u", sentence: 2, score: 0.5, at: day(-1))
        store.saveDictation(unitId: "u", sentence: 2, score: 0.75, at: day(0))
        store.saveDictation(unitId: "u", sentence: 2, score: 1, at: day(0))
        store.saveDictation(unitId: "other", sentence: 2, score: 1, at: day(0))
        XCTAssertEqual(store.dailyActivity(on: day(-2)).dictationCount,1)
        XCTAssertEqual(store.dailyActivity(on: day(-1)).dictationCount,1)
        XCTAssertEqual(store.dailyActivity().dictationCount,2)
        XCTAssertEqual(store.streak(),3)
        XCTAssertEqual(store.dictationScores(unitId: "u")[2],1)
    }

    func testSpeakingRequiresAnAnswerOrScore() throws {
        let store = StudyStore(databasePath: ":memory:")
        let db = try XCTUnwrap(store.db)
        for transcript in ["[]", "broken", #"[{"role":"examiner","text":"Hi"},{"role":"candidate","text":" "}]"#] {
            try db.execute("INSERT INTO speaking_sessions(started_at,transcript,duration) VALUES(?,?,30)",[day(0),transcript])
        }
        XCTAssertEqual(store.streak(),0)
        try db.execute("INSERT INTO speaking_sessions(started_at,transcript) VALUES(?,?)",
                       [day(0),#"[{"role":"candidate","text":"Hello"}]"#])
        try db.execute("INSERT INTO speaking_sessions(started_at,overall) VALUES(?,6)",[day(0)])
        XCTAssertEqual(store.dailyActivity().speakingCount,2)
        XCTAssertEqual(store.streak(),1)
    }

    func testStreakCanExceed120Days() throws {
        let store = StudyStore(databasePath: ":memory:")
        let db = try XCTUnwrap(store.db)
        for offset in -130...0 {
            try db.execute("INSERT INTO vocab_log(key,at) VALUES('practice',?)",[day(offset)])
        }
        XCTAssertEqual(store.streak(),131)
        try db.execute("DELETE FROM vocab_log WHERE at=?",[day(-5)])
        XCTAssertEqual(store.streak(),5)
    }
}
