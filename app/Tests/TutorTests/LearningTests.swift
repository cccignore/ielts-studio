import XCTest
@testable import IELTSStudio

final class LearningTests: XCTestCase {
    private let reading = #"""
    {"id":"u","channel":"reading","parts":[{"id":"p","articleJson":"{\"segments\":[{\"text\":\"The fee is 1.5 pounds.\"}]}","groups":[
      {"type":"single-choice","questions":[{"qNumber":"1"}]},
      {"type":"multiple-choice","questions":[{"qNumber":"2"},{"qNumber":"3"}]},
      {"type":"fill-in-the-blank","questions":[{"qNumber":"4"},{"qNumber":"5"}]}
    ]}]}
    """#
    private let keys = ["1":"A","2":"A","3":"B","4":"1.5","5":"3.50"]
    private func unit() throws -> ExamUnit { try JSONDecoder().decode(ExamUnit.self, from: Data(reading.utf8)) }

    func testTextGrading() {
        for (a,b) in [("15","1.5"),("5",".5"),("3.50","350"),("nowhere","now here"),("dogs","dog's"),("18","-18"),("3-5","35"),("trees","tree"),
                      ("carpark","car park"),("9","9am"),("9.30","930"),("a.m","pm")] {
            XCTAssertFalse(Grader.textMatches(user:a,key:b),a)
        }
        for (a,b) in [("  Check   IN ","check-in"),("River.","(the) river"),("blue","red|blue"),("don't","don’t"),("1.5","1.5"),
                      ("checkin","check-in"),("email","e-mail"),("e mail","e-mail"),("e-mail","email"),("UK","U.K."),("U.K.","UK"),
                      ("9am","9 am"),("9 a.m.","9am"),("9.30 pm","9.30pm"),("7 P.M.","7pm"),("St.Mary's","St Mary's|st.mary's")] {
            XCTAssertTrue(Grader.textMatches(user:a,key:b),a)
        }
    }

    func testMultipleChoiceUsesEachAnswerOnce() throws {
        let paper = try unit()
        let repeated = Grader.grade(unit:paper,answers:["2":"A","3":"A"],keys:keys)
        XCTAssertEqual(repeated.filter(\.isCorrect).count,1)
        let reversed = Grader.grade(unit:paper,answers:["2":"B","3":"A"],keys:keys)
        XCTAssertEqual(reversed.filter(\.isCorrect).count,2)
    }

    func testPendingAndRegrade() throws {
        let store = StudyStore(databasePath:":memory:")
        let s = ExamSession(unit:try unit(),summary:nil,keys:["1":"A","2":" "])
        s.answers = keys
        s.answers["4"] = "15"
        s.submit(store:store)
        XCTAssertFalse(s.hasKeys)
        XCTAssertTrue(store.allCards().isEmpty)
        XCTAssertEqual(store.totals().attempts,0)
        s.regrade(keys:keys,store:store)
        XCTAssertTrue(s.hasKeys)
        XCTAssertEqual(store.totals().correct,4)
        let card = try XCTUnwrap(store.allCards().first)
        store.review(card,correct:true,answer:"1.5")
        s.regrade(keys:keys,store:store)
        XCTAssertEqual(store.allCards().first?.lapses,1)
        XCTAssertEqual(store.allCards().first?.reps,1)
        s.regrade(keys:["4":"15"],store:store)
        XCTAssertEqual(store.totals().attempts,1)
        XCTAssertEqual(store.totals().correct,5)
        XCTAssertTrue(store.allCards().isEmpty)
        s.restart()
        s.submit(store:store)
        XCTAssertEqual(store.totals().attempts,2)
        XCTAssertEqual(store.dayProgress().completed,1)
    }

    func testPartialKeysKeepOnlyKeyedQuestions() throws {
        let store = StudyStore(databasePath:":memory:")
        let s = ExamSession(unit:try unit(),summary:nil,keys:["1":"A","4":"1.5"])
        s.answers = keys
        s.savePartial(store:store)
        XCTAssertEqual(store.totals().attempts,0, "还没交卷时不保存")
        s.submit(store:store)
        XCTAssertEqual(store.totals().attempts,0, "交卷后先等答案补齐")
        s.savePartial(store:store)
        XCTAssertTrue(s.partialSaved)
        XCTAssertEqual(s.keyedCount,2)
        XCTAssertEqual(store.totals().attempts,1)
        XCTAssertEqual(store.totals().questions,2)
        XCTAssertEqual(store.totals().correct,2)
        s.regrade(keys:keys,store:store)
        XCTAssertFalse(s.partialSaved)
        XCTAssertEqual(store.totals().attempts,1, "答案补齐后覆盖同一次作答")
        XCTAssertEqual(store.totals().questions,5)
        XCTAssertEqual(store.totals().correct,5)
        let none = ExamSession(unit:try unit(),summary:nil,keys:[:])
        none.answers = keys
        none.submit(store:store)
        none.savePartial(store:store)
        XCTAssertFalse(none.partialSaved)
        XCTAssertEqual(store.totals().attempts,1, "一题答案都没有时不记录")
    }

    func testPostponedCardLeavesTodayQueue() throws {
        let store = StudyStore(databasePath:":memory:")
        store.saveAttempt(id:"a",unitId:"u",channel:"reading",title:"",started:Date(),finished:Date(),
                          outcomes:[.init(qNumber:"1",user:"B",right:"A",isCorrect:false,typeKey:"single",typeName:"单选")])
        let db = try XCTUnwrap(store.db)
        try db.execute("UPDATE cards SET due=?",[Date().addingTimeInterval(-60)])
        let card = try XCTUnwrap(store.dueCards().first)
        store.postpone(card.key)
        XCTAssertTrue(store.dueCards().isEmpty)
        XCTAssertEqual(store.dueCards(now:Scheduler.startOfTomorrow).map(\.key),[card.key])
        let after = try XCTUnwrap(store.allCards().first)
        XCTAssertEqual(after.reps,card.reps)
        XCTAssertEqual(after.lapses,card.lapses)
        XCTAssertEqual(store.reviewsToday(),0, "跳过不算一次复习")
        store.setMastered(card.key,true)
        store.postpone(card.key)
        XCTAssertTrue(store.dueCards(now:Scheduler.startOfTomorrow).isEmpty, "已掌握的卡片不被改回待复习")
    }

    func testDailyGoalsAndMidnight() throws {
        let store = StudyStore(databasePath:":memory:")
        let start = Calendar.current.startOfDay(for:Date())
        func save(_ id:String,_ channel:String,_ date:Date) {
            store.saveAttempt(id:id,unitId:id,channel:channel,title:"",started:start.addingTimeInterval(-30),
                              finished:date,outcomes:[.init(qNumber:"1",user:"B",right:"B",isCorrect:true,typeKey:"single",typeName:"单选")])
        }
        save("old","reading",start.addingTimeInterval(-1))
        for i in 1...5 { save("l\(i)","listening",start) }
        XCTAssertEqual(store.dayProgress().tasks(listening:2,reading:2),2)
        save("new","reading",start)
        store.saveDraft("w",text:" ",seconds:5,done:true)
        XCTAssertEqual(store.dayProgress().tasks(listening:2,reading:2),3)
        store.saveDraft("w",text:"My essay",seconds:60,done:true)
        store.saveDraft("w",text:"A revision",seconds:10,done:false)
        XCTAssertEqual(store.dayProgress().writingCount,1)
        XCTAssertEqual(store.dayProgress().tasks(listening:2,reading:2),4)
        XCTAssertEqual(store.dayProgress().completed,7)
        XCTAssertEqual(store.dayProgress().tasks(listening:0,reading:0),1)
    }

    func testEstimatesExcludeFreshAndRepeatedRetests() throws {
        let store = StudyStore(databasePath: ":memory:")
        let db = try XCTUnwrap(store.db)
        try db.executeScript("""
            INSERT INTO attempts(id,channel,finished_at,correct,total) VALUES
                ('full','listening',1,30,40), ('fresh','listening',2,2,2), ('repeat','reading',3,2,2);
            INSERT INTO retests(attempt_id,repeated) VALUES ('fresh',0), ('repeat',1);
            """)
        let estimate = store.skillEstimate()
        XCTAssertEqual(estimate.listening.band, Band.score(channel: "listening", correct: 30, total: 40))
        XCTAssertNil(estimate.reading.band)
    }

    func testRetestSelectionScoreAndRepeat() throws {
        let db = try SQLiteDB(path:":memory:")
        try db.executeScript("""
            CREATE TABLE units(unit_id TEXT,channel TEXT,removed INTEGER,entry_mode TEXT);
            CREATE TABLE unit_content(unit_id TEXT,json TEXT);
            CREATE TABLE answer_keys(unit_id TEXT,q_number TEXT,right_answer TEXT);
            """)
        let spec = RetestSpec(skill:.init(channel:"reading",key:"fill-in-the-blank",name:"填空题",total:8,missed:4),days:30)
        for id in ["old","memory","partial","removed","new"] {
            try db.execute("INSERT INTO units VALUES(?,'reading',?,?)",[id,id=="removed",id=="memory" ? "memory_link": ""])
            try db.execute("INSERT INTO unit_content VALUES(?,?)",[id,reading])
            for (n,k) in keys where !(n=="4" && id=="partial") {
                try db.execute("INSERT INTO answer_keys VALUES(?,?,?)",[id,n,k])
            }
        }
        XCTAssertNil(try spec.select(db:db,excluding:["old","new"]))
        let material = try XCTUnwrap(spec.select(db:db,excluding:["old"]))
        XCTAssertEqual(material.unit.id,"new")
        XCTAssertEqual(material.unit.questionNumbers,["4","5"])
        XCTAssertEqual(material.keys,["4":"1.5","5":"3.50"])
        XCTAssertEqual(material.unit.parts.first?.document?.sentences.first?.text,"The fee is 1.5 pounds.")
        let s = ExamSession(unit:material.unit,summary:nil,keys:material.keys,retest:spec)
        let store = StudyStore(databasePath:":memory:")
        s.answers = ["4":"15","5":"3.50"]
        s.submit(store:store)
        XCTAssertFalse(s.repeated)
        XCTAssertTrue(store.progress().isEmpty)
        XCTAssertEqual(store.dayProgress().completed,0)
        XCTAssertEqual(store.allCards().map(\.qNumber),["4"])
        XCTAssertEqual(store.attemptedUnits(),["new"])
        s.restart()
        s.answers = keys
        s.submit(store:store)
        XCTAssertTrue(s.repeated)
        let skill = try XCTUnwrap(CoachSnapshot.read(store:store,days:30).skills.first)
        XCTAssertEqual(skill.total,2)
        XCTAssertEqual(skill.missed,1)
        XCTAssertEqual(skill.latestRetest,"复测前近 30 天 4/8 → 最近新题 1/2")
    }
}
