import XCTest
@testable import IELTSStudio

final class WordMasteryTests: XCTestCase {
    private let now = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date())!
    private func store() -> StudyStore { StudyStore(databasePath: ":memory:") }
    private func item(_ key: String) throws -> StudyWord { try XCTUnwrap(WordBank.shared.byWord[key]) }

    func testGuidesAndFormAnswerKeys() throws {
        let first = Array(WordBank.shared.entries.prefix(120))
        XCTAssertEqual(Set(WordFocus.guides.keys), Set(first.map(\.word)))
        for entry in first {
            let guide = try XCTUnwrap(WordFocus.guides[entry.word])
            XCTAssertEqual(guide.chunks.replacingOccurrences(of: "·", with: ""), entry.word)
            XCTAssertFalse(guide.paraphrase.isEmpty)
            XCTAssertFalse(entry.recognitionOnly)
        }
        XCTAssertEqual(WordExample.families.values.flatMap { $0 }.count, 62)
        for form in WordExample.families.values.flatMap({ $0 }) {
            let head = try item(form.word)
            XCTAssertTrue(form.valid(for: head), form.sentence)
            XCTAssertFalse(form.accepts(head.word, item: head))
            XCTAssertTrue(form.accepts(form.answer, item: head))
            XCTAssertNotNil(form.transformationLabel)
            XCTAssertFalse(form.blank(showInitial: false).contains(form.answer))
        }
        let enrol = try XCTUnwrap(WordExample.families["enrol"]?.first)
        XCTAssertTrue(try enrol.accepts("enrollment", item: item("enrol")))
        XCTAssertFalse(try WordExample.isFamilyMember("deteriorateing", of: item("deteriorate")))
        XCTAssertFalse(try WordExample.isFamilyMember("assesss", of: item("assess")))
        XCTAssertTrue(try item("curriculum").uses.contains(.listening))
        XCTAssertTrue(try item("curriculum").uses.contains(.production))
    }

    func testNewWordsSeparatedAcrossRoundsButNotExcludedForever() {
        let bank = WordBank(tsv: """
        decline	下降	数据与趋势			-
        decrease	减少	数据与趋势			-
        deteriorate	恶化	环境与资源			-
        adopt	采用	基础常用			-
        adept	熟练	拓展词汇			-
        adapt	适应	基础常用			-
        cost	费用	基础常用			-
        fee	费用	基础常用			-
        """)
        let first = WordFocus.newWords(bank: bank, learned: [], today: [], limit: 12)
        XCTAssertEqual(first, ["decline", "adopt", "cost"])
        XCTAssertEqual(WordFocus.newWords(bank: bank, learned: Set(first), today: Set(first), limit: 12), [])
        XCTAssertEqual(WordFocus.newWords(bank: bank, learned: Set(first), today: [], limit: 12),
                       ["decrease", "adept", "fee"])
        XCTAssertEqual(WordFocus.newWords(bank: bank, learned: [], today: [], limit: 1), ["decline"])
    }

    func testReadingWordsCanCompleteWithoutSpelling() throws {
        let niche = WordBank.shared.entries.filter(\.recognitionOnly)
        XCTAssertEqual(niche.count, 37)
        for word in niche {
            XCTAssertNotNil(WordExample.bundled[word.word])
            let choices = WordFocus.choices(for: word)
            XCTAssertEqual(Set(choices).count, 4)
            XCTAssertTrue(choices.contains(word.word))
            XCTAssertTrue(Set(choices).isDisjoint(with: WordFocus.groups[word.word] ?? []))
        }
        let cards = WordPace().roundCards(due: [], checks: [], unseen: ["geology"], rounds: 0,
                                          daysToExam: nil, spelling: RoundScore())
        XCTAssertEqual(cards.map(\.task), [.look, .reading])
        var r = WordRound(queue: cards)
        XCTAssertNil(r.answer(.good, seconds: 7, at: now))
        let result = r.answer(.good, seconds: 8, at: now)
        XCTAssertEqual(result?.grade, .good)
        XCTAssertEqual(r.spelling.total, 0)
        XCTAssertEqual(r.context.correct, 1)
    }

    func testProgressionAndPersistentWeakness() throws {
        let entry = try item("evidence")
        var m = WordMastery(word: entry.word)
        m.record(.look, skill: .meaning, grade: 0, at: now)
        XCTAssertTrue(m.records.isEmpty)
        XCTAssertFalse(m.stubborn)
        for task in [WordExercise.meaning, .listening, .dictation, .initial, .independent, .form, .paraphrase] {
            XCTAssertEqual(m.next(for: entry), task)
            m.record(task, skill: task.skill, grade: 2, at: now)
        }
        XCTAssertNil(m.focus)
        for task in [WordExercise.meaning, .listening, .dictation, .initial] {
            m.record(task, skill: task.skill, grade: 0, at: now)
        }
        XCTAssertTrue(m.stubborn)
        var f = WordMastery(word: entry.word)
        for grade in [0, 0, 2, 1, 2] { f.record(.form, skill: .form, grade: grade, at: now) }
        XCTAssertTrue(f.stubborn)
        XCTAssertEqual(f.next(for: entry), .form)
        f.record(.form, skill: .form, grade: 2, at: now)
        XCTAssertFalse(f.stubborn)
        XCTAssertNil(f.focus)
        for _ in 0..<10 { f.record(.form, skill: .form, grade: 2, at: now) }
        XCTAssertEqual(f.records[.form]?.recent.count, 8)
    }

    func testStubbornPracticeRequiresSpacedSuccessWithoutChangingFutureDueDate() throws {
        let db = store()
        var previous: WordMemory?
        for n in 1...3 {
            previous = try db.gradeWord("accommodation", previous: previous, grade: .again,
                                        mode: .spell, seconds: 9, at: now.addingTimeInterval(Double(n - 4) * 86400))
        }
        let first = try db.roundDashboard(on: now, focusOnly: true)
        XCTAssertEqual(first.focusCount, 1)
        XCTAssertEqual(first.round.queue.count, 1)
        XCTAssertEqual(first.round.current?.intensive, true)
        XCTAssertEqual(first.round.current?.task, .dictation)
        let a = try db.openRound(first)
        _ = try db.recordRound(a, grade: .good, seconds: 4, memory: first.day.memory, at: now)
        let soon = try db.roundDashboard(on: now.addingTimeInterval(599))
        XCTAssertEqual(soon.focusCount, 0)
        XCTAssertTrue(soon.weak.first?.stubborn == true)
        let later = try db.roundDashboard(on: now.addingTimeInterval(601), focusOnly: true)
        XCTAssertEqual(later.focusCount, 1)
        let b = try db.openRound(later)
        XCTAssertEqual(b.current?.stage, .probe)
        _ = try db.recordRound(b, grade: .good, seconds: 5, memory: later.day.memory, at: now.addingTimeInterval(602))
        let result = try db.roundDashboard(on: now.addingTimeInterval(604))
        XCTAssertTrue(result.weak.isEmpty)
        XCTAssertEqual(result.day.memory["accommodation"], soon.day.memory["accommodation"])
        XCTAssertEqual(result.mastery["accommodation"]?.records[.spelling]?.recent, [0, 0, 0, 2, 2])
        XCTAssertEqual(db.db?.scalar("SELECT COUNT(*) FROM word_reviews") as Int?, 4)
    }

    func testAudioChoiceResumesAndRetryCannotRaiseScore() throws {
        let db = store()
        let key = "evidence"
        try db.gradeWord(key, previous: nil, grade: .good, mode: .spell, seconds: 6, at: now.addingTimeInterval(-864000))
        let dashboard = try db.roundDashboard(on: now)
        var round = try db.prepareCard(db.openRound(dashboard))
        let choices = try XCTUnwrap(round.current?.options)
        XCTAssertEqual(round.current?.task, .listening)
        XCTAssertEqual(choices.count, 4)
        XCTAssertTrue(try XCTUnwrap(round.current).accepts(key, item: item(key)))
        let resumed = try db.roundDashboard(on: now, focusOnly: true)
        XCTAssertTrue(resumed.resuming)
        XCTAssertEqual(resumed.round.current?.options, choices)
        let stale = round
        round = try db.recordRound(round, grade: .again, seconds: 8, memory: dashboard.day.memory, at: now)
        XCTAssertThrowsError(try db.recordRound(stale, grade: .good, seconds: 1, memory: dashboard.day.memory, at: now))
        XCTAssertEqual(round.queue.last?.task, .listening)
        XCTAssertEqual(round.queue.last?.stage, .retry)
        XCTAssertEqual(round.spelling.total, 0)
        while round.current != nil {
            round = try db.prepareCard(round)
            round = try db.recordRound(round, grade: .good, seconds: 2, memory: dashboard.day.memory, at: now)
        }
        let next = try db.roundDashboard(on: now.addingTimeInterval(620))
        let profile = try XCTUnwrap(next.mastery[key])
        XCTAssertEqual(profile.records[.listening]?.recent, [0])
        XCTAssertEqual(profile.records[.spelling]?.recent, [2])
        XCTAssertNil(profile.records[.meaning])
        XCTAssertEqual(next.spelling.total, round.spelling.total)
        XCTAssertEqual(next.round.current?.task, .listening)
        XCTAssertEqual(next.round.queue.filter { $0.word == key }.count, 1)
    }

    func testWrongInflectionRedirectsToFreshFormThenDirectConversion() throws {
        let db = store()
        let key = "deteriorate"
        let entry = try item(key)
        let card = RoundCard(key, .dueContext)
        let r = WordRound(queue: [card])
        let raw = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        try db.db?.execute("INSERT INTO word_rounds(id,version,state) VALUES (?,0,?)", [r.id, raw])
        let ready = try db.prepareCard(r)
        let first = try XCTUnwrap(ready.current)
        XCTAssertEqual(first.example?.answer, "deteriorated")
        XCTAssertEqual(first.assessedSkill(grade: .again, input: "reduced"), .context)
        XCTAssertEqual(first.assessedSkill(grade: .again, input: "deteriorate"), .form)
        let retry = try db.recordRound(ready, grade: .again, seconds: 5, memory: [:], at: now, input: key)
        XCTAssertEqual(retry.context.total, 0)
        XCTAssertEqual(retry.otherResults?[WordSkill.form.title]?.total, 1)
        let changed = try db.prepareCard(retry)
        XCTAssertEqual(changed.current?.task, .form)
        XCTAssertNotEqual(changed.current?.example?.sentence, first.example?.sentence)
        _ = try db.recordRound(changed, grade: .good, seconds: 3, memory: [:], at: now)
        let next = try db.roundDashboard(on: now.addingTimeInterval(601), focusOnly: true)
        XCTAssertEqual(next.context.total, 0)
        XCTAssertEqual(next.spelling.total, 0)
        XCTAssertEqual(next.mastery[key]?.records[.form]?.recent, [0])
        XCTAssertNil(next.mastery[key]?.records[.context])
        let another = try db.prepareCard(db.openRound(next))
        XCTAssertEqual(another.current?.task, .form)
        XCTAssertNotEqual(changed.current?.example?.sentence, another.current?.example?.sentence)
        let failed = try db.recordRound(another, grade: .again, seconds: 4, memory: next.day.memory,
                                        at: now.addingTimeInterval(602), input: key)
        XCTAssertEqual(failed.context.total, 0)
        XCTAssertEqual(failed.otherResults?[WordSkill.form.title]?.total, 1)
        XCTAssertEqual(try db.roundDashboard(on: now.addingTimeInterval(603)).context.total, 0)
        let fallback = try XCTUnwrap(db.prepareCard(failed).current)
        XCTAssertNil(fallback.example)
        XCTAssertEqual(fallback.task, .form)
        XCTAssertEqual(fallback.transformation?.transformationLabel, "名词")
        XCTAssertTrue(fallback.accepts("deterioration", item: entry))
        XCTAssertFalse(fallback.accepts(key, item: entry))
        XCTAssertTrue(try db.wordMastery(on: now.addingTimeInterval(603))[key]?.stubborn == true)
    }

    func testLegacyAndFirstPhaseEventsCountOnlyOnce() throws {
        let db = store()
        let key = "evidence"
        let first = try db.gradeWord(key, previous: nil, grade: .good, mode: .recall, seconds: 5, at: now)
        let later = now.addingTimeInterval(900)
        try db.gradeWord(key, previous: first, grade: .again, mode: .spell, seconds: 8, at: later)
        for (i, phase) in ["look", "spell", "cloze", "retry"].enumerated() {
            try db.db?.execute("INSERT INTO word_steps VALUES('phase1',?, ?, ?, ?, 2, ?)",
                               [i, key, phase, later, phase == "spell" ? 0 : 2])
        }
        let m = try XCTUnwrap(db.wordMastery(on: later)[key])
        XCTAssertEqual(m.records[.meaning]?.recent, [2])
        XCTAssertEqual(m.records[.spelling]?.recent, [0])
        XCTAssertEqual(m.records[.context]?.recent, [2])
        XCTAssertNil(m.records[.listening])
        XCTAssertNil(m.records[.form])
        let old = #"{"word":"evidence","stage":"review","hint":false,"spent":4}"#
        let restored = try JSONDecoder().decode(RoundCard.self, from: Data(old.utf8))
        XCTAssertEqual(restored.task, .dictation)
        XCTAssertEqual(restored.spent, 4)
    }

    func testOfflineProgressionWithoutRepeatingASentence() throws {
        let db = store()
        let entry = try item("evidence")
        try db.cacheExamples(try XCTUnwrap(WordExample.bundled[entry.word]))
        // Some machines have a bilingual macOS dictionary installed as another source.
        try db.cacheExamples(WordExample.dictionary(entry))
        try db.db?.execute("UPDATE word_sentences SET used=?", [now])
        let blank = RoundCard.practice(entry, task: .independent, due: true, intensive: false)
        let r = WordRound(queue: [blank])
        let raw = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        try db.db?.execute("INSERT INTO word_rounds(id,version,state) VALUES (?,0,?)", [r.id, raw])
        let changed = try db.prepareCard(r)
        XCTAssertEqual(changed.current?.task, .form)
        XCTAssertEqual(changed.current?.example?.answer, "evident")
        let judged = try db.recordRound(changed, grade: .good, seconds: 10, memory: [:], at: now)
        XCTAssertEqual(judged.otherResults?[WordSkill.form.title]?.correct, 1)
        XCTAssertEqual(judged.context.total, 0)
        let info = try db.roundDashboard(on: now.addingTimeInterval(1))
        XCTAssertEqual(info.context.total, 0)
        XCTAssertEqual(info.mastery[entry.word]?.records[.form]?.correct, 1)
        XCTAssertNil(info.mastery[entry.word]?.records[.context])
    }

    func testChunkHintAndStubbornRecovery() throws {
        let entry = try item("accommodation")
        XCTAssertEqual(WordFocus.spellingHint(entry), "a_ · c__ · m_ · d_ · t___")
        var progress = WordMastery(word: entry.word)
        for grade in [0, 0, 0, 1, 2] { progress.record(.dictation, skill: .spelling, grade: grade, at: now) }
        XCTAssertTrue(progress.stubborn)
        XCTAssertEqual(progress.records[.spelling]?.correct, 1)
        progress.record(.dictation, skill: .spelling, grade: 2, at: now)
        XCTAssertFalse(progress.stubborn)
    }
}
