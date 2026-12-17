import XCTest
@testable import IELTSStudio

final class DailyWordsTests: XCTestCase {
    private let cal = Calendar.current
    private func noon(_ offset: Int = 0) throws -> Date {
        let day = try XCTUnwrap(cal.date(byAdding: .day, value: offset, to: Date()))
        return try XCTUnwrap(cal.date(bySettingHour: 12, minute: 0, second: 0, of: day))
    }

    func testLocalDeckAndSpelling() throws {
        let deck = WordBank.shared
        XCTAssertGreaterThan(deck.entries.count, 4500)
        XCTAssertEqual(deck.entries.count, deck.byWord.count)
        XCTAssertTrue(deck.entries.allSatisfy { !$0.meaning.isEmpty && !$0.topic.isEmpty && $0.accepts($0.word.uppercased()) })
        XCTAssertTrue(deck.entries.prefix(120).allSatisfy { $0.phrase.contains($0.word) })
        XCTAssertTrue(deck.entries.allSatisfy { !$0.phonetic.isEmpty && !$0.meaning.lowercased().contains($0.word) })
        XCTAssertEqual(deck.search("ANALYZE").first?.word, "analyse")
        XCTAssertEqual(deck.search("student accommodation").first?.word, "accommodation")
        XCTAssertTrue(deck.search("住处").contains { $0.word == "accommodation" })
        let item = try XCTUnwrap(deck.byWord["analyse"])
        XCTAssertTrue(item.accepts(" ANALYZE\n"))
        XCTAssertFalse(item.accepts("analyses"))
        XCTAssertFalse(item.accepts(""))
        XCTAssertFalse(item.accepts("an alyse"))
        let broken = WordBank(tsv: "missing\tfields\nword\t释义\t测试\t\t\t-\nword\t释义\t测试\t\t\t-")
        XCTAssertEqual(broken.entries.count, 1)
        XCTAssertThrowsError(try StudyStore(databasePath: ":memory:").wordDay(minutes: 15, bank: WordBank(tsv: "")))
    }

    func testFSRSInitialIntervalsAndRecall() throws {
        let now = try noon()
        let initial = VocabGrade.allCases.map { WordMemory.next(nil, grade: $0, at: now) }
        XCTAssertEqual(initial.map(\.stability), [0.212,1.2931,2.3065,8.2956])
        XCTAssertEqual(initial[0].due.timeIntervalSince(now), 600)
        XCTAssertEqual(initial.map { $0.days(to: $0.due) }, [0,1,2,8])
        XCTAssertEqual(initial[2].difficulty, 2.118103970459015, accuracy: 0.00001)
        let old = WordMemory(reviewed: now, stability: 10, difficulty: 4, due: try noon(10))
        XCTAssertEqual(old.retrievability(after: 10), 0.9, accuracy: 1e-10)
        let forgotten = WordMemory.next(old, grade: .again, at: try noon(10))
        XCTAssertLessThan(forgotten.stability,old.stability)
        XCTAssertGreaterThan(forgotten.difficulty,old.difficulty)
        let same = WordMemory.next(forgotten, grade: .good, at: forgotten.due)
        XCTAssertGreaterThanOrEqual(same.stability,forgotten.stability)
        let later = WordMemory.next(old, grade: .good, at: try noon(10))
        XCTAssertGreaterThan(later.stability,old.stability)
        XCTAssertLessThan(later.difficulty,old.difficulty)
        XCTAssertEqual(later.days(to: later.due), Int(later.stability.rounded()))
    }

    func testShortReviewAcrossMidnight() throws {
        let store = StudyStore(databasePath: ":memory:")
        let midnight = cal.startOfDay(for: try noon(1))
        let now = midnight.addingTimeInterval(-180)
        let tomorrow = WordMemory.next(nil, grade: .hard, at: now)
        XCTAssertEqual(tomorrow.dueLabel(for: .hard), "明天")
        let step = try store.gradeWord("survey", previous: nil, grade: .again, mode: .spell, seconds: 20, at: now)
        XCTAssertEqual(step.dueLabel(for: .again), "10 分钟后")
        let early = try store.wordDay(minutes: 5, on: midnight, start: true)
        XCTAssertTrue(early.due.isEmpty)
        XCTAssertEqual(early.nextReview, step.due)
        let later = try store.wordDay(minutes: 5, on: step.due)
        XCTAssertEqual(later.due, ["survey"])
        XCTAssertNil(later.nextReview)
        XCTAssertEqual(later.plan, early.plan)
        XCTAssertEqual(try store.roundDashboard(on: step.due).round.queue.first, RoundCard("survey", .review))
    }

    func testRebudgetKeepsCompletedWordsAndAccountsForReviewTime() {
        let done = (1...20).map(String.init)
        let unseen = (21...50).map(String.init)
        let pace = WordPace()
        let small = pace.plan(minutes: 5, due: [], unseen: unseen, daysToExam: nil, completed: done)
        XCTAssertEqual(small.words, done)
        XCTAssertEqual(small.estimate, 5)
        let extended = pace.plan(minutes: 15, due: [], unseen: unseen, daysToExam: nil, completed: done)
        XCTAssertEqual(extended.reviewCount, 20)
        XCTAssertEqual(extended.newCount, 11)
        XCTAssertEqual(extended.estimate, 14)
        let reduced = pace.plan(minutes: 5, due: ["review"], unseen: unseen,
                                daysToExam: nil, completed: done, completedNew: 18)
        XCTAssertEqual(reduced.words, done)
        XCTAssertEqual(reduced.newCount, 18)
    }

    func testAdaptiveVolumeAndBacklog() {
        let words = (0..<150).map(String.init)
        func n(_ pace: WordPace, days: Int? = nil) -> Int {
            pace.plan(minutes: 15, due: [], unseen: words, daysToExam: days).newCount
        }
        var pace = WordPace()
        XCTAssertEqual(n(pace), 15)
        let busy = pace.plan(minutes: 5, due: words, unseen: ["new"], daysToExam: nil)
        XCTAssertEqual(busy.newCount, 0)
        XCTAssertEqual(busy.words, Array(words.prefix(20)))
        pace.newSeconds = Array(repeating: 12, count: 25)
        let fast = n(pace)
        XCTAssertGreaterThan(fast, 15)
        XCTAssertLessThan(n(pace, days: 2), fast)
        pace.reviews = 10
        pace.recalled = 5
        XCTAssertLessThan(n(pace), fast)
        pace.recalled = 10
        pace.recentCompletion = 0.3
        XCTAssertLessThan(n(pace), fast)
    }

    func testResumeAcrossOpeningsAndSeparateProgress() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: path) }
        let file = path.appendingPathComponent("study.db").path
        let now = try noon()
        let first = StudyStore(databasePath: file)
        let initial = try first.wordDay(minutes: 15, on: now, start: true)
        let key = try XCTUnwrap(initial.remaining.first)
        let after = try first.gradeWord(key, previous: nil, grade: .again, mode: .recall, seconds: 31, at: now)
        XCTAssertThrowsError(try first.gradeWord(key, previous: nil, grade: .easy, mode: .recall, seconds: 0, at: now))
        let restored = StudyStore(databasePath: file)
        let info = try restored.wordDay(minutes: 15, on: now.addingTimeInterval(601))
        XCTAssertEqual(info.plan, initial.plan)
        XCTAssertEqual(info.done, 1)
        XCTAssertEqual(info.remaining, Array(initial.remaining.dropFirst()))
        XCTAssertEqual(info.canSpell, [key])
        XCTAssertEqual(info.due, [key])
        let next = try restored.gradeWord(key, previous: after, grade: .good, mode: .spell, seconds: 8, at: after.due)
        let again = try restored.wordDay(minutes: 15, on: now.addingTimeInterval(610))
        XCTAssertEqual(again.done, 1)
        XCTAssertEqual(again.memory[key], next)
        XCTAssertTrue(again.canSpell.isEmpty)
        XCTAssertTrue(again.due.isEmpty)
        XCTAssertEqual(restored.dailyActivity(on: now).streak,1)
        XCTAssertEqual(restored.dailyActivity(on: now).vocabCount,0)
        XCTAssertTrue(restored.vocabItems().isEmpty)
        XCTAssertEqual(restored.dayProgress(on: now).completed,0)
        let reduced = try restored.wordDay(minutes: 5, on: now.addingTimeInterval(615), start: true)
        XCTAssertEqual(reduced.done, 1)
        XCTAssertLessThan(reduced.plan.words.count, initial.plan.words.count)
        let tomorrow = try restored.wordDay(minutes: 15, on: noon(1))
        XCTAssertEqual(tomorrow.done, 0)
        XCTAssertEqual(tomorrow.plan.words.first, key)
        XCTAssertEqual(tomorrow.plan.reviewCount, 1)
    }

    func testFirstCrossDayAnswerOnlyAndPlanCompletion() throws {
        let db = StudyStore(databasePath: ":memory:")
        let now = try noon()
        let wk = try noon(-2)
        let day = try noon(-1)
        let s = try db.gradeWord("evidence", previous: nil, grade: .hard, mode: .recall, seconds: 15, at: wk)
        let missed = try db.gradeWord("evidence", previous: s, grade: .again, mode: .recall, seconds: 10, at: day)
        try db.gradeWord("evidence", previous: missed, grade: .good, mode: .spell, seconds: 6, at: missed.due)
        let plan = try db.wordDay(minutes: 5, on: now, start: true)
        XCTAssertEqual(plan.pace.reviews, 1)
        XCTAssertEqual(plan.pace.recalled, 0)
        XCTAssertEqual(plan.pace.newSeconds,[15])
        for word in plan.remaining {
            try db.gradeWord(word, previous: plan.memory[word], grade: .good, mode: .recall, seconds: 5, at: now)
        }
        let end = try db.wordDay(minutes: 5, on: now)
        XCTAssertTrue(end.complete)
        XCTAssertTrue(end.remaining.isEmpty)
        XCTAssertEqual(end.done, plan.plan.words.count)
        let goals = DailyGoals(listening: 0, reading: 0, writing: false, speaking: false, wordMinutes: 5)
        XCTAssertEqual(goals.total,1)
        XCTAssertEqual(goals.completed(day: .init(), activity: .init(), wordsDone: end.complete),1)
        XCTAssertEqual(db.dailyActivity(on: now).streak,3)
        let oldJSON = Data(#"{"listening":2,"reading":1,"writing":false,"speaking":true}"#.utf8)
        let old = try JSONDecoder().decode(DailyGoals.self, from: oldJSON)
        XCTAssertEqual(old.minutes,0)
        XCTAssertEqual(old.total,4)
    }
}
