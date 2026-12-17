import XCTest
@testable import IELTSStudio

final class FlexiblePlanTests: XCTestCase {
    private let calendar = Calendar.current
    private func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: Date()))!
    }

    func testAllBudgetsAndManualChoicesStayWithinBreak() {
        let plan = FlexiblePlan(activity: .init(), dueWords: 40, wordsAvailable: true,
                                appliedAvailable: true, wrong: 10, notebook: 20)
        XCTAssertEqual(plan.steps(for: .six).first?.task, .mistakes)
        XCTAssertEqual(plan.steps(for: .three).first?.task, .skill(.listening))
        for length in BreakLength.allCases {
            for first in plan.alternatives(minutes: length.slots[0], avoiding: []) {
                let steps = plan.steps(for: length, first: first)
                XCTAssertEqual(steps.count, length.slots.count)
                XCTAssertLessThanOrEqual(steps.map(\.minutes).reduce(0, +), length.rawValue)
                XCTAssertEqual(Set(steps.map(\.task.subject)).count, steps.count)
                XCTAssertEqual(steps.first, first)
            }
        }
    }

    func testBalanceWeaknessAndRotatingReviews() {
        var plan = FlexiblePlan(activity: .init(), weak: [.reading], dueWords: 12, wordsAvailable: true)
        XCTAssertEqual(plan.steps(for: .six).first?.task, .words)
        plan.activity.reviewOnlyYesterday = true
        XCTAssertEqual(plan.steps(for: .six).first?.task, .skill(.reading))
        XCTAssertEqual(plan.steps(for: .twelve).last?.task, .words)
        plan.activity.days = [.reading: 3, .listening: 2, .speaking: 1]
        XCTAssertEqual(plan.steps(for: .six).first?.task, .skill(.writing))
        plan.activity.practiced.insert(.writing)
        plan.activity.days[.writing] = 1
        XCTAssertEqual(plan.steps(for: .six).first?.task, .words)
        plan.activity.today[.words] = 1
        XCTAssertEqual(plan.steps(for: .six).first?.task, .skill(.speaking))
        plan.activity.drafts[.reading] = 6
        XCTAssertEqual(plan.steps(for: .six).first?.task, .skill(.reading))
        XCTAssertEqual(plan.steps(for: .three).first?.task, .skill(.speaking))
        plan.resumeWords = true
        XCTAssertEqual(plan.steps(for: .six).first?.task, .words)
    }

    func testNewWordsRejoinRotationWithoutCrowdingOutNeglectedSkills() {
        var plan = FlexiblePlan(activity: .init(), wordsAvailable: true)
        XCTAssertEqual(plan.steps(for: .six).first?.task, .skill(.listening))
        for subject in BriefSubject.allCases { plan.activity.days[subject] = 1 }
        XCTAssertEqual(plan.steps(for: .six).first?.task, .words)
        plan.activity.wordDays = 1
        XCTAssertEqual(plan.steps(for: .six).first?.task, .skill(.listening))
    }

    func testWeekBoundariesAndNoCreditForEmptyPractice() throws {
        let store = StudyStore(databasePath: ":memory:")
        let db = try XCTUnwrap(store.db)
        try db.execute("INSERT INTO attempts(id,channel,total,finished_at) VALUES('a','reading',10,?),('b','reading',10,?),('c','reading',5,?),('d','listening',0,?)",
                       [day(-7),day(-6),day(-6),day(0)])
        try db.execute("INSERT INTO speaking_sessions(started_at,transcript) VALUES(?,?)",
                       [day(0), #"[{"role":"examiner","text":"Hello"}]"#])
        try db.execute("INSERT INTO word_rounds(id,version,state) VALUES('open',1,'{}')")
        try db.execute("INSERT INTO word_use_rounds(id,version,state,finished) VALUES('done',1,'{}',?)", [day(-1)])
        try db.execute("INSERT INTO writing_days VALUES('a',?)", [day(1)])
        let now = try store.breakActivity(on: day(0))
        XCTAssertFalse(now.completed)
        XCTAssertTrue(now.reviewOnlyYesterday)
        XCTAssertEqual(now.wordDays, 1)
        XCTAssertEqual(now.days, [.reading: 1])
        try db.execute("INSERT INTO speaking_sessions(started_at,transcript) VALUES(?,?)",
                       [day(0), #"[{"role":"candidate","text":"Hello"}]"#])
        let updated = try store.breakActivity(on: day(0))
        XCTAssertTrue(updated.completed)
        XCTAssertEqual(updated.practiced, [.speaking])
        XCTAssertEqual(updated.days, [.reading: 1, .speaking: 1])
        XCTAssertFalse(try store.breakActivity(on: day(1)).reviewOnlyYesterday)
    }

    func testOnlyNewCompletionsMarkStepsAndNoCarryOver() throws {
        let store = StudyStore(databasePath: ":memory:")
        let db = try XCTUnwrap(store.db)
        let plan = FlexiblePlan(activity: .init(), dueWords: 10, wordsAvailable: true)
        let steps = plan.steps(for: .fifteen)
        try db.execute("INSERT INTO word_rounds(id,version,state,finished) VALUES('one',1,'{}',?)", [day(0)])
        let now = try store.breakActivity(on: day(0))
        XCTAssertTrue(now.completed)
        XCTAssertEqual(steps.filter { $0.done(in: now) }.count, 1)
        let another = try XCTUnwrap(FlexiblePlan(activity: now, wordsAvailable: true)
            .alternatives(minutes: 6, avoiding: []).first { $0.task == .words })
        XCTAssertFalse(another.done(in: now))
        XCTAssertFalse(try store.breakActivity(on: day(1)).completed)
        try db.execute("INSERT INTO review_log(key,at) VALUES('test',?)", [day(1)])
        XCTAssertTrue(try store.breakActivity(on: day(1)).completed)
    }

    func testBankAndRotation() throws {
        for subject in BriefSubject.allCases {
            let prompts = try XCTUnwrap(BriefPrompt.bank[subject])
            XCTAssertEqual(prompts.count, 14)
            XCTAssertEqual(Set(prompts.map(\.passage)).count, 14)
            let round = try XCTUnwrap(BriefRound.make(subject, minutes: 6, offset: 13))
            XCTAssertEqual(round.current.title, prompts[13].title)
            XCTAssertEqual(round.prompts.count, [.reading,.listening].contains(subject) ? 2 : 1)
            if round.prompts.count == 2 { XCTAssertEqual(round.prompts.last?.title, prompts[0].title) }
            XCTAssertFalse(round.canCheck)
            XCTAssertFalse(round.canFinish)
        }
        XCTAssertNil(BriefRound.make(.reading, minutes: 15, offset: 0))
    }

    func testDraftResumptionStaleWritesAndNoInflatedScores() throws {
        let store = StudyStore(databasePath: ":memory:")
        var round = try store.currentBrief(.reading, minutes: 6)
        let duplicate = try store.currentBrief(.reading, minutes: 6)
        XCTAssertThrowsError(try store.saveBrief(round, finish: true))
        round.answer = round.current.key
        round.check()
        XCTAssertEqual(round.correct, true)
        XCTAssertFalse(round.canFinish)
        round = try store.saveBrief(round, finish: false)
        XCTAssertThrowsError(try store.saveBrief(duplicate, finish: false))
        XCTAssertFalse(try store.breakActivity().completed)
        XCTAssertEqual(try store.breakActivity().drafts[.reading], 6)
        XCTAssertFalse(round.prompts.map(\.title).contains(try store.currentBrief(.reading, minutes: 3).current.title))
        var resumed = try store.currentBrief(.reading, minutes: 6)
        XCTAssertEqual(resumed.id, round.id)
        XCTAssertTrue(resumed.revealed)
        resumed.advance()
        XCTAssertFalse(resumed.canCheck)
        resumed.answer = resumed.current.key == "FALSE" ? "TRUE" : "FALSE"
        resumed.check()
        XCTAssertEqual(resumed.correct, false)
        XCTAssertTrue(resumed.canFinish)
        try store.saveBrief(resumed, finish: true, at: day(0))
        XCTAssertThrowsError(try store.saveBrief(round, finish: false))
        XCTAssertThrowsError(try store.saveBrief(resumed, finish: true))
        let activity = try store.breakActivity(on: day(0))
        XCTAssertTrue(activity.completed)
        XCTAssertEqual(activity.today[.skill(.reading)], 1)
        XCTAssertTrue(activity.drafts.isEmpty)
        XCTAssertEqual(store.dailyActivity(on: day(0)).streak, 1)
        XCTAssertEqual(store.dayProgress(on: day(0)).completed, 0)
        XCTAssertNil(store.skillEstimate().reading.band)
    }

    func testListeningWritingAndSpeakingRequireParticipation() throws {
        var listening = try XCTUnwrap(BriefRound.make(.listening, minutes: 3, offset: 1))
        listening.answer = " 10.30 "
        XCTAssertFalse(listening.canCheck)
        listening.played = true
        listening.check()
        XCTAssertEqual(listening.correct, true)
        XCTAssertTrue(listening.canFinish)
        var writing = try XCTUnwrap(BriefRound.make(.writing, minutes: 3, offset: 0))
        writing.answer = "   1234  --- ...   "
        XCTAssertFalse(writing.canCheck)
        writing.answer = "Better public transport would help commuters save money."
        writing.check()
        XCTAssertTrue(writing.canFinish)
        XCTAssertNil(writing.correct)
        var speaking = try XCTUnwrap(BriefRound.make(.speaking, minutes: 6, offset: 0))
        speaking.spokenSeconds = 29
        XCTAssertFalse(speaking.canCheck)
        speaking.spokenSeconds = 30
        speaking.check()
        XCTAssertTrue(speaking.canFinish)
        XCTAssertNil(speaking.correct)
    }
}
