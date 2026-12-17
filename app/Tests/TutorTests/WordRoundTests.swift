import XCTest
@testable import IELTSStudio

final class WordRoundTests: XCTestCase {
    private let start = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date())!
    private func store() -> StudyStore { StudyStore(databasePath: ":memory:") }

    func testRoundOrderPaceAndBacklog() throws {
        let db = store()
        let info = try db.roundDashboard(on: start)
        XCTAssertFalse(info.complete)
        let cards = info.round.queue
        XCTAssertEqual(cards.count, 12)
        XCTAssertEqual(cards.prefix(4).map(\.stage), Array(repeating: .look, count: 4))
        XCTAssertEqual(cards[4..<8].map(\.stage), Array(repeating: .spell, count: 4))
        XCTAssertEqual(cards.suffix(4).map(\.stage), Array(repeating: .cloze, count: 4))
        let targets = Set(cards.prefix(4).map(\.word))
        XCTAssertEqual(Set(cards.suffix(4).map(\.word)), targets)
        XCTAssertEqual(Set(cards[4..<8].map(\.word)), targets)
        XCTAssertFalse(zip(cards, cards.dropFirst()).contains { $0.word == $1.word })
        let before = start.addingTimeInterval(-1200)
        for item in WordBank.shared.entries.prefix(40) {
            try db.gradeWord(item.word, previous: nil, grade: .again, mode: .spell, seconds: 8, at: before)
        }
        let busy = try db.roundDashboard(on: start)
        XCTAssertFalse(busy.round.queue.isEmpty)
        XCTAssertTrue(busy.round.queue.allSatisfy { $0.stage == .review })
        XCTAssertLessThanOrEqual(busy.round.queue.count, 20)
    }

    func testOneGradePerWordAcrossThreePassesAndMoreRounds() throws {
        let db = store()
        let info = try db.roundDashboard(on: start)
        var r = try db.openRound(info)
        let first = r
        let keys = Set(r.queue.map(\.word))
        var i = 0
        while r.current != nil {
            r = try db.prepareCard(r)
            i += 1
            if i <= 8 { XCTAssertTrue(try db.wordDay(minutes: 6, on: start).memory.isEmpty) }
            r = try db.recordRound(r, grade: .good, seconds: 5, memory: [:], at: start.addingTimeInterval(Double(i * 5)))
            if i == 1 { XCTAssertThrowsError(try db.recordRound(first, grade: .good, seconds: 10, memory: [:])) }
            if i > 15 { return XCTFail("unexpected retries") }
        }
        XCTAssertEqual(r.newWords, keys)
        XCTAssertEqual(r.elapsed, 60)
        XCTAssertEqual(r.spelling.correct, 4)
        XCTAssertEqual(r.context.correct, 4)
        let next = try db.roundDashboard(on: start.addingTimeInterval(180))
        XCTAssertTrue(next.complete)
        XCTAssertEqual(next.count, 1)
        XCTAssertEqual(next.fresh, 4)
        XCTAssertEqual(next.activeTime, 60)
        XCTAssertEqual(next.day.memory.count, 4)
        XCTAssertTrue(keys.isDisjoint(with: next.round.queue.map(\.word)))
        XCTAssertEqual(db.db?.scalar("SELECT COUNT(*) FROM word_reviews") as Int?, 4)
        XCTAssertEqual(db.db?.scalar("SELECT COUNT(*) FROM word_sentences WHERE used IS NOT NULL") as Int?, 4)
        let check = try db.roundDashboard(on: start.addingTimeInterval(3900))
        XCTAssertEqual(Set(check.round.queue.filter { $0.stage == .probe }.map(\.word)), keys)
        let later = try db.roundDashboard(on: start.addingTimeInterval(14500))
        XCTAssertEqual(Set(later.round.queue.filter { $0.stage == .contextReview }.map(\.word)), keys)
        var second = try db.openRound(next)
        while second.current != nil {
            second = try db.prepareCard(second)
            second = try db.recordRound(second, grade: .good, seconds: 6, memory: next.day.memory,
                                        at: start.addingTimeInterval(200))
        }
        let two = try db.roundDashboard(on: start.addingTimeInterval(300))
        XCTAssertEqual(two.count, 2)
        let goals = DailyGoals(listening: 0, reading: 0, writing: false, wordMinutes: 6)
        XCTAssertEqual(goals.completed(day: .init(), activity: .init(), wordsDone: two.complete), 1)
        XCTAssertEqual(try db.roundDashboard(on: start.addingTimeInterval(86400)).count, 0)
    }

    func testRestorePinnedSentenceAndCutoff() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: file) }
        let path = file.appendingPathComponent("words.db").path
        let db = StudyStore(databasePath: path)
        var round = try db.openRound(db.roundDashboard(on: start))
        let first = round
        round = try db.recordRound(round, grade: .good, seconds: 310, memory: [:], at: start)
        XCTAssertNotNil(round.finished)
        XCTAssertEqual(round.queue, Array(first.queue.dropFirst()))
        let next = try db.roundDashboard(on: start)
        XCTAssertFalse(next.resuming)
        var continued = try db.openRound(next)
        XCTAssertNotEqual(continued.id, first.id)
        while continued.current?.stage != .cloze {
            continued = try db.recordRound(continued, grade: .good, seconds: 5, memory: [:], at: start)
        }
        let pinned = try db.prepareCard(continued)
        XCTAssertNotNil(pinned.current?.example)
        try db.checkpoint(pinned, seconds: 7, hint: true)
        let reopened = StudyStore(databasePath: path)
        let info = try reopened.roundDashboard(on: start.addingTimeInterval(86400))
        XCTAssertTrue(info.resuming)
        var same = try reopened.openRound(info)
        XCTAssertEqual(same.current?.spent, 7)
        XCTAssertEqual(same.current?.hint, true)
        XCTAssertEqual(same.current?.example, pinned.current?.example)
        XCTAssertEqual(same.id, pinned.id)
        same = try reopened.recordRound(same, grade: .hard, seconds: 331, memory: [:], at: start.addingTimeInterval(86400))
        XCTAssertEqual(same.elapsed, 366)
        XCTAssertNotNil(same.finished)
        XCTAssertEqual(same.queue.count, 3)
        XCTAssertEqual(same.context.correct, 0)
        XCTAssertEqual(same.context.total, 1)
    }

    func testSingleMissSchedulesDelayedRetryAndDoesNotInflateSpelling() throws {
        let db = store()
        let info = try db.roundDashboard(on: start)
        var r = try db.openRound(info)
        let key = try XCTUnwrap(r.queue.first?.word)
        var seenRetry = false
        while let card = r.current {
            r = try db.prepareCard(r)
            if card.stage == .retry { seenRetry = true; XCTAssertEqual(card.word, key) }
            let grade: VocabGrade = card.stage == .spell && card.word == key ? .again : .good
            r = try db.recordRound(r, grade: grade, seconds: 3, memory: [:], at: start)
        }
        XCTAssertTrue(seenRetry)
        XCTAssertEqual(r.spelling.correct, 3)
        XCTAssertEqual(r.spelling.total, 4)
        let later = try db.roundDashboard(on: start.addingTimeInterval(605))
        XCTAssertEqual(later.round.current, RoundCard(key, .review))
        XCTAssertEqual(later.spelling.correct, 3)
        XCTAssertEqual(later.day.memory[key]?.due, start.addingTimeInterval(600))
        let changes = SpellingDifference.differences("accomodation", "accommodation")
        XCTAssertTrue(changes.extra.isEmpty)
        XCTAssertEqual(changes.missing.count, 1)
    }

    func testExampleQualityInflectionAndNoReuse() throws {
        let all = WordExample.bundled.values.flatMap { $0 }
        XCTAssertGreaterThanOrEqual(all.count, 120)
        for word in WordBank.shared.entries.prefix(120) { XCTAssertNotNil(WordExample.bundled[word.word]) }
        for e in all {
            let word = try XCTUnwrap(WordBank.shared.byWord[e.word])
            XCTAssertTrue(e.valid(for: word), e.sentence)
            XCTAssertTrue(e.accepts(e.answer.uppercased(), item: word))
            XCTAssertFalse(WordExample.tokens(e.blank).contains(e.answer))
        }
        let item = try XCTUnwrap(WordBank.shared.byWord["deteriorate"])
        let ex = try XCTUnwrap(WordExample.bundled[item.word]?.first)
        XCTAssertFalse(ex.accepts("deteriorate", item: item))
        XCTAssertTrue(ex.accepts("deteriorated", item: item))
        let data = """
        Output
        [{"word":"deteriorate","sentence":"The old buildings have deteriorated since the school closed.","translation":"学校关闭后旧楼日渐破败。","answer":"deteriorated"},
        {"word":"deteriorate","sentence":"The old buildings have deteriorated since the college closed.","translation":"学院关闭后旧楼日渐破败。","answer":"deteriorated"},
        {"word":"deteriorate","sentence":"We cannot afford to lose any more time.","translation":"不能再耽误了。","answer":"lose"},
        {"word":"deteriorate","sentence":"The roads may deteriorate and bridges may deteriorate too.","translation":"道路和桥梁都会破损。","answer":"deteriorate"},
        {"word":"deteriorate","sentence":"broken"}]
        """
        let examples = WordExample.parse(data, requested: [item], provider: .agy)
        XCTAssertEqual(examples.count, 1)
        let db = store()
        XCTAssertEqual(try db.cacheExamples(examples), 1)
        XCTAssertEqual(try db.cacheExamples(examples), 0)
        let before = try db.nextExample(item)
        XCTAssertEqual(before, examples.first)
        try db.db?.execute("UPDATE word_sentences SET used=?", [start])
        let after = try db.nextExample(item)
        XCTAssertNotNil(after)
        XCTAssertNotEqual(before, after)
    }

    func testLegacyCreditAndAtomicRollback() throws {
        let db = store()
        let old = try db.wordDay(minutes: 5, on: start, start: true)
        for key in old.remaining {
            try db.gradeWord(key, previous: nil, grade: .again, mode: .spell, seconds: 8, at: start)
        }
        let now = start.addingTimeInterval(610)
        let info = try db.roundDashboard(on: now)
        XCTAssertTrue(info.legacyComplete)
        XCTAssertEqual(info.count, 0)
        XCTAssertEqual(info.spelling.total, old.plan.words.count)
        XCTAssertEqual(info.activeTime, Double(old.plan.words.count * 8))
        let r = try db.openRound(info)
        XCTAssertThrowsError(try db.recordRound(r, grade: .good, seconds: 8, memory: [:], at: now))
        XCTAssertEqual(db.db?.scalar("SELECT COUNT(*) FROM word_steps") as Int?, 0)
        XCTAssertEqual(try db.roundDashboard(on: now).round.version, 0)
        XCTAssertEqual(try db.roundDashboard(on: now).day.memory.count, old.plan.words.count)
    }

    func testDeferredQuestionIsUnscoredAndResurfacesWhenCacheArrives() throws {
        let db = store()
        var r = try db.openRound(db.roundDashboard(on: start))
        while r.current?.stage != .cloze {
            r = try db.recordRound(r, grade: .good, seconds: 2, memory: [:], at: start)
        }
        let key = try XCTUnwrap(r.current?.word)
        r = try db.recordRound(r, grade: nil, seconds: 1, memory: [:], at: start)
        while r.current != nil {
            r = try db.prepareCard(r)
            r = try db.recordRound(r, grade: .good, seconds: 2, memory: [:], at: start)
        }
        let waiting = try db.roundDashboard(on: start)
        XCTAssertEqual(waiting.pending, [key])
        XCTAssertEqual(waiting.context.total, 3)
        XCTAssertEqual(waiting.context.rate, "100%")
        XCTAssertTrue(waiting.day.due.isEmpty)
        try db.cacheExamples(try XCTUnwrap(WordExample.bundled[key]))
        let available = try db.roundDashboard(on: start)
        XCTAssertEqual(available.round.current, RoundCard(key, .supplement))
        let first = try db.prepareCard(db.openRound(available))
        _ = try db.recordRound(first, grade: .good, seconds: 12, memory: available.day.memory, at: start)
        let refreshed = try db.roundDashboard(on: start)
        XCTAssertTrue(refreshed.pending.isEmpty)
        XCTAssertEqual(refreshed.context.total, 4)
        XCTAssertEqual(refreshed.day.memory[key], waiting.day.memory[key])
    }

    func testFailedContextUsesFreshSentencesAtTailAndWhenDue() throws {
        let db = store()
        var r = try db.openRound(db.roundDashboard(on: start))
        let key = "evidence"
        let third = WordExample(word: key, sentence: "There is strong evidence linking noise to poor sleep.",
                                answer: key, translation: "有充分的证据表明噪声与睡眠质量差有关。")
        try db.cacheExamples([third])
        var used = Set<String>()
        while r.current != nil {
            r = try db.prepareCard(r)
            let card = try XCTUnwrap(r.current)
            if card.word == key, let example = card.example { used.insert(example.fingerprint) }
            r = try db.recordRound(r, grade: card.stage == .cloze && key == card.word ? .again : .good,
                                   seconds: 4, memory: [:], at: start)
        }
        XCTAssertEqual(used.count, 2)
        let next = try db.roundDashboard(on: start.addingTimeInterval(601))
        XCTAssertEqual(next.round.current?.stage, .dueContext)
        let review = try db.prepareCard(db.openRound(next))
        let example = try XCTUnwrap(review.current?.example)
        XCTAssertFalse(used.contains(example.fingerprint))
        XCTAssertEqual(next.context.total, 4)
        XCTAssertEqual(next.context.correct, 3)
    }
}
