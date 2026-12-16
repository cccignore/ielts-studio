import XCTest
@testable import IELTSStudio

final class TutorTests: XCTestCase {
    func testFirstAttemptsAndDrill() throws {
        let store = StudyStore(databasePath: ":memory:")
        let now = Date()
        XCTAssertTrue(try CoachSnapshot.read(store: store, days: 30).isEmpty)
        func submit(_ id: String, _ number: String, _ age: Double, _ correct: Bool, key: String = "confidential") {
            let date = now.addingTimeInterval(-age * 86400)
            let item = QuestionOutcome(qNumber: number, user: "private", right: key, isCorrect: correct, typeKey: "fill", typeName: "填空")
            store.saveAttempt(id: id, unitId: "u", channel: "listening", title: "private", started: date, finished: date, outcomes: [item])
        }
        submit("a","1",40,false)
        submit("b","1",1,true)
        submit("c","2",2,false)
        submit("d","2",1,true)
        submit("e","3",1,true)
        submit("f","4",1,false,key:"")
        submit("g","5",1,false)
        store.addDispute(unitId: "u", qNumber: "5", note: "private")
        store.setCause(unitId: "u", qNumber: "2", channel: "listening", cause: WrongCause.spelling.rawValue)
        let first = try CoachSnapshot.read(store: store, days: 30)
        XCTAssertEqual(first.count,2)
        XCTAssertEqual(first.skills.first?.missed,1)
        XCTAssertEqual(first.skills.first?.causeText,"拼写/单复数 1")
        XCTAssertEqual(first.skills.first?.cards.map(\.qNumber),["2"])
        XCTAssertFalse(first.summary.contains("private"))
        XCTAssertFalse(first.summary.contains("confidential"))
        let card = try XCTUnwrap(first.skills.first?.cards.first)
        store.review(card, correct:false, answer:"private")
        store.setMastered(card.key, true)
        let next = try CoachSnapshot.read(store: store, days: 30)
        XCTAssertEqual(next.skills.first?.reviewMisses,1)
        XCTAssertEqual(next.skills.first?.cards.count,0)
        XCTAssertEqual(try CoachSnapshot.read(store: store, days: 0).count,3)
    }

    func testScoresAndReports() throws {
        let store = StudyStore(databasePath: ":memory:")
        let db = try XCTUnwrap(store.db)
        try db.execute("INSERT INTO writing_reviews(task,essay,c1,cc,lr,gra,at) VALUES(2,'private',5,6,7,8,?)",[Date()])
        try db.execute("INSERT INTO speaking_sessions(transcript,fc,lr,gra,p,started_at) VALUES('private',7,6,5,6,?)",[Date()])
        let s = try CoachSnapshot.read(store: store, days:7)
        XCTAssertTrue(s.summary.contains("发音 6.0"))
        XCTAssertTrue(s.summary.contains("词汇 7.0"))
        XCTAssertFalse(s.summary.contains("private"))
        try CoachReport(summary:s.summary,text:"plan",date:Date()).save(in:store,provider:.agy,days:7)
        XCTAssertNil(CoachReport.load(store,provider:.claude,days:7))
        XCTAssertNil(CoachReport.load(store,provider:.agy,days:30))
        XCTAssertEqual(CoachReport.load(store,provider:.agy,days:7)?.text,"plan")
    }

    func testSeparateHistories() {
        let store = StudyStore(databasePath: ":memory:")
        store.addClaudeMessage(unitId:"u",session:"original-uuid",role:"assistant",text:"original")
        store.addClaudeMessage(unitId:"u",session:"agy",role:"assistant",text:"other")
        let chat = ClaudeChat(unitId:"u",store:store,provider:.agy)
        XCTAssertEqual(chat.messages.map(\.text),["other"])
        chat.clear()
        XCTAssertEqual(store.claudeMessages(unitId:"u",provider:.claude).first?.text,"original")
        XCTAssertTrue(store.claudeMessages(unitId:"u",provider:.agy).isEmpty)
    }

    @MainActor
    func testLocalCLIProtocols() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        for provider in TutorProvider.allCases {
            let url = dir.appendingPathComponent(provider.id)
            let output = provider == .agy
                ? #"{"event":"result","result":{"status":"SUCCESS","response":"通过"}}"#
                : #"{"type":"result","result":"通过","is_error":false}"#
            let script = """
            #!/bin/sh
            cat > '\(dir.path)/prompt'
            printf '%s' '\(output)'
            """
            try script.write(to:url,atomically:true,encoding:.utf8)
            try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:url.path)
            let key = provider.rawValue+"Command"
            let prefs = UserDefaults.standard
            let before = prefs.object(forKey:key)
            defer { prefs.set(before,forKey:key) }
            prefs.set(url.path,forKey:key)
            let runner = TutorProcess()
            let result = await withCheckedContinuation { cont in
                runner.ask(provider,system:"讲题",prompt:"模拟\n题",onText:{ _ in },onFinish:{ cont.resume(returning:$0) })
            }
            XCTAssertFalse(result.failed)
            XCTAssertEqual(result.text,"通过")
            let sent = try Data(contentsOf:dir.appendingPathComponent("prompt"))
            if provider == .agy {
                let event = try JSONSerialization.jsonObject(with:sent) as? [String:Any]
                XCTAssertEqual(event?["event"] as? String,"user")
                XCTAssertTrue((event?["message"] as? [String:String])?["content"]?.contains("模拟\n题") == true)
            } else { XCTAssertEqual(String(decoding:sent,as:UTF8.self),"模拟\n题") }
        }
    }

    @MainActor
    func testLiveCLIIfRequested() async throws {
        guard let value = ProcessInfo.processInfo.environment["IELTS_LIVE_TEST"],
              let provider = TutorProvider(rawValue:value) else { throw XCTSkip("Optional provider check") }
        let runner = TutorProcess()
        let outcome = await withCheckedContinuation { c in
            runner.ask(provider,system:"Answer with only OK.",prompt:"Reply OK.",onText:{_ in},onFinish:{ c.resume(returning:$0) })
        }
        XCTAssertFalse(outcome.failed,String(outcome.failureText.prefix(120)))
        XCTAssertTrue(outcome.text.contains("OK"))
    }
}
