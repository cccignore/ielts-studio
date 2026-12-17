import XCTest
@testable import IELTSStudio

/// 背词范围（真题高频）、「已认识」跳过，以及背词和拼写练习之间的衔接
final class WordScopeTests: XCTestCase {
    private let start = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date())!

    private func entry(_ word: String, _ meaning: String, _ topic: String, alt: String = "-") -> String {
        [word, meaning, topic, "", "", alt].joined(separator: "\t")
    }

    private var bank: WordBank {
        WordBank(tsv: [
            entry("habitat", "n. 栖息地", "核心进阶"),
            entry("evidence", "n. 证据", "研究与论证"),
            entry("study", "v. 学习", "基础常用"),
            entry("deposit", "n. 押金", "核心进阶"),
            entry("color", "n. 颜色", "核心进阶", alt: "colour"),
            entry("apply", "v. 申请", "核心进阶"),
            entry("plan", "v. 计划", "核心进阶"),
            entry("scientists", "n. 科学家（复数）", "拓展词汇"),
            entry("scientist", "n. 科学家", "拓展词汇"),
            entry("glacier", "n. 冰川", "拓展词汇"),
        ].joined(separator: "\n"))
    }

    func testHeadwordsFromInflectionsAndSpellings() {
        let lookup = WordScope.Lookup(bank)
        XCTAssertEqual(lookup.headword("habitats"), "habitat")
        XCTAssertEqual(lookup.headword("studies"), "study")
        XCTAssertEqual(lookup.headword("applied"), "apply")
        XCTAssertEqual(lookup.headword("planning"), "plan")
        XCTAssertEqual(lookup.headword("planned"), "plan")
        XCTAssertEqual(lookup.headword("colours"), "color")
        XCTAssertEqual(lookup.headword("scientists"), "scientist")
        XCTAssertNil(lookup.headword("the"))
    }

    func testCountsUnitsOnceAndStripsMarkup() {
        let units = [
            (unit: "a", text: "<p class=\"study\">Habitats need evidence. More habitat loss.</p>"),
            (unit: "b", text: "The deposit and the habitat."),
            (unit: "c", text: "Habitat"),
            (unit: "d", text: "A habitat survey."),
        ]
        let freq = WordScope.count(units: units, answers: ["deposit", "£50 deposit", "glacier"], bank: bank)
        XCTAssertEqual(freq["habitat"], .init(units: 4, answers: 0))
        XCTAssertEqual(freq["evidence"]?.units, 1)
        XCTAssertNil(freq["study"], "标签里的词不算")
        XCTAssertEqual(freq["deposit"], .init(units: 1, answers: 2))
        XCTAssertEqual(freq["glacier"], .init(units: 0, answers: 1))
    }

    func testPoolKeepsFrequentWordsAndSkipsBasics() {
        let freq: [String: WordScope.Freq] = [
            "habitat": .init(units: 9), "evidence": .init(units: 4), "study": .init(units: 40),
            "deposit": .init(units: 1, answers: 2), "color": .init(units: 2), "scientist": .init(units: 5),
        ]
        XCTAssertEqual(WordScope.pool(.frequent, freq: freq, bank: bank), ["habitat", "deposit", "scientist", "evidence"])
        XCTAssertEqual(WordScope.pool(.withBasic, freq: freq, bank: bank).first, "study")
        // 带例句的场景词排在前面，内部保持词库顺序
        XCTAssertEqual(WordScope.pool(.frequent, freq: freq, bank: bank, first: ["evidence", "deposit"]),
                       ["evidence", "deposit", "habitat", "scientist"])
        XCTAssertEqual(WordScope.pool(.all, freq: freq, bank: bank).count, 10)
        // 没有题库时：核心词按词库顺序，不含基础词、扩展词和复数词条
        XCTAssertEqual(WordScope.pool(.frequent, freq: nil, bank: bank), ["habitat", "evidence", "deposit", "color", "apply", "plan"])
    }

    func testDailyRoundUsesPoolOrder() throws {
        let db = StudyStore(databasePath: ":memory:")
        db.wordPool = ["deposit", "evidence", "habitat", "not-a-word"]
        let info = try db.roundDashboard(on: start)
        XCTAssertEqual(info.round.queue.filter { $0.stage == .look }.map(\.word), ["deposit", "evidence", "habitat"])
        XCTAssertEqual(try db.wordDay(minutes: 6, on: start).extra, ["deposit", "evidence", "habitat"])
    }

    func testKnownWordSkipsLaterPassesAndCountsSeparately() throws {
        let db = StudyStore(databasePath: ":memory:")
        db.wordPool = ["deposit", "evidence", "habitat"]
        var round = try db.openRound(try db.roundDashboard(on: start))
        round = try db.prepareCard(round)
        let word = try XCTUnwrap(round.current?.word)
        XCTAssertEqual(round.current?.stage, .look)
        round = try db.recordKnown(round, seconds: 2, memory: [:], at: start.addingTimeInterval(2))
        XCTAssertFalse(round.queue.contains { $0.word == word })
        XCTAssertEqual(round.known, [word])
        if round.current?.stage != .look {
            XCTAssertThrowsError(try db.recordKnown(round, seconds: 1, memory: [:]), "不在看词阶段时不能跳过")
        }
        let day = try db.wordDay(minutes: 6, on: start.addingTimeInterval(10))
        let memory = try XCTUnwrap(day.memory[word])
        XCTAssertGreaterThanOrEqual(memory.days(to: memory.due), 7, "按「容易」排到一周后左右")
        XCTAssertTrue(day.pace.newSeconds.isEmpty, "跳过的词不算学新词的用时")
        let info = try db.roundDashboard(on: start.addingTimeInterval(10))
        XCTAssertEqual(info.known, 1)
        XCTAssertEqual(info.fresh, 0)
        XCTAssertEqual(info.reviewed, 0)
    }

    func testKnownSkipOnlyOnLookCards() {
        var round = WordRound(queue: [RoundCard("deposit", .spell), RoundCard("deposit", .cloze)])
        XCTAssertNil(round.skipKnown(seconds: 1, at: start))
        round = WordRound(queue: [RoundCard("deposit", .look), RoundCard("habitat", .look),
                                  RoundCard("deposit", .spell), RoundCard("habitat", .spell), RoundCard("deposit", .cloze)])
        let schedule = round.skipKnown(seconds: 1, at: start)
        XCTAssertEqual(schedule?.grade, .easy)
        XCTAssertEqual(schedule?.mode, WordRound.knownMode)
        XCTAssertEqual(round.queue.map(\.word), ["habitat", "habitat"])
        XCTAssertNil(round.finished)
    }

    func testDailyWordsAcceptBritishAndAmericanSpelling() throws {
        let item = StudyWord(word: "organize", meaning: "v. 组织", topic: "核心进阶", phrase: "", phonetic: "", alternate: "")
        XCTAssertTrue(item.accepts("organise"))
        XCTAssertTrue(item.accepts("Organize "))
        XCTAssertFalse(item.accepts("organs"))
        let rumour = StudyWord(word: "rumour", meaning: "n. 谣言", topic: "核心进阶", phrase: "", phonetic: "", alternate: "")
        XCTAssertTrue(rumour.accepts("rumor"))
        let color = try XCTUnwrap(WordBank.shared.byWord["color"])
        XCTAssertTrue(color.accepts("colour"))
    }

    func testDailyAndSpellingDoNotIntroduceTheSameWordTwice() throws {
        let db = StudyStore(databasePath: ":memory:")
        try db.gradeWord("museum", previous: nil, grade: .good, mode: .recall, seconds: 5, at: start)
        let cards = db.introduceCore([.init(word: "museum", units: 5), .init(word: "insects", units: 4)], limit: 3)
        XCTAssertEqual(cards.map(\.word), ["insects"], "背词学过的词不再进拼写，复数照常加")
        XCTAssertEqual(db.dailyWords(), ["museum"])

        db.upsertSpellCard(key: "core#evidence", unitId: "", qNumber: "", word: "Evidence", source: "core")
        db.reviewSpell(try XCTUnwrap(db.spellCard("core#evidence")), correct: true, answer: "evidence")
        XCTAssertTrue(db.spelledWords().contains("evidence"))
        db.wordPool = ["evidence", "habitat", "deposit"]
        let looks = try db.roundDashboard(on: start).round.queue.filter { $0.stage == .look }.map(\.word)
        XCTAssertFalse(looks.contains("evidence"), "拼写里拼对过的词，背词不再当新词")
        XCTAssertTrue(looks.contains("habitat"))
    }

    func testFlexiblePlanOffersSpelling() {
        var plan = FlexiblePlan(activity: .init(), spelling: 6)
        XCTAssertEqual(plan.steps(for: .six).first?.task, .spelling)
        XCTAssertEqual(plan.steps(for: .six).first?.minutes, 5)
        XCTAssertFalse(plan.alternatives(minutes: 3, avoiding: []).contains { $0.task == .spelling })
        plan.activity.today[.spelling] = 1
        XCTAssertFalse(plan.alternatives(minutes: 6, avoiding: []).contains { $0.task == .spelling })
        plan = FlexiblePlan(activity: .init(), spellingNew: true)
        XCTAssertTrue(plan.alternatives(minutes: 6, avoiding: []).contains { $0.task == .spelling })
    }

    func testSpellingAndLetterDrillsCountAsSpellingTask() throws {
        let db = StudyStore(databasePath: ":memory:")
        XCTAssertNil(try db.breakActivity().today[.spelling])
        db.logLetter(kind: .postcode, target: "CB2 1TN", answer: "CB2 1TN", correct: true, timed: false)
        XCTAssertEqual(try db.breakActivity().today[.spelling], 1)
    }
}
