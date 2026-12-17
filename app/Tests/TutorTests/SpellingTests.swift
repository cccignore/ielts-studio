import AVFoundation
import XCTest
@testable import IELTSStudio

final class SpellingTests: XCTestCase {
    func testGraderAcceptsBritishAndAmericanSpelling() {
        for (a, b) in [("color", "colour"), ("colour", "color"), ("organize", "organise"), ("organization", "organisation"),
                       ("center", "centre"), ("meters", "metres"), ("traveling", "travelling"), ("catalog", "catalogue"),
                       ("behavior", "behaviour"), ("neighborhood", "neighbourhood"), ("analyze", "analyse"),
                       ("program", "programme"), ("defense", "defence"), ("gray", "grey"), ("jewelry", "jewellery")] {
            XCTAssertTrue(Grader.textMatches(user: a, key: b), a)
            XCTAssertFalse(Grader.textMatches(user: a, key: b, spellingVariants: false), a)
        }
        for (a, b) in [("surprize", "surprise"), ("exercize", "exercise"), ("advize", "advise"), ("sentense", "sentence"),
                       ("detor", "detour"), ("prise", "prize")] {
            XCTAssertFalse(Grader.textMatches(user: a, key: b), a)
        }
    }

    func testErrorTypes() {
        let cases: [(String, String, SpellError)] = [
            ("", "library", .blank), ("loose", "lose", .confusable), ("bike", "bikes", .plural),
            ("facility", "facilities", .plural), ("carpark", "car park", .spacing), ("recieve", "receive", .swap),
            ("acommodation", "accommodation", .doubled), ("begining", "beginning", .doubled),
            ("goverment", "government", .silent), ("enviroment", "environment", .silent), ("wensday", "Wednesday", .silent),
            ("plumer", "plumber", .silent), ("nife", "knife", .silent), ("independance", "independence", .suffix),
            ("seperate", "separate", .vowel), ("nunber", "number", .consonant), ("libary", "library", .missing),
            ("xyzqw", "library", .unrelated),
        ]
        for (typed, key, error) in cases {
            let r = SpellCheck.analyze(typed: typed, key: key)
            XCTAssertEqual(r.verdict, .wrong, typed)
            XCTAssertEqual(r.error, error, typed)
        }
        XCTAssertEqual(SpellCheck.analyze(typed: "independance", key: "independence").detail, "-ance / -ence")
        XCTAssertEqual(SpellCheck.analyze(typed: "color", key: "colour").verdict, .variant)
        XCTAssertEqual(SpellCheck.analyze(typed: "Library", key: "library").verdict, .exact)
        // 几种写法里取最接近的那个
        XCTAssertEqual(SpellCheck.analyze(typed: "carpak", key: "parking|car park").target, "car park")
        XCTAssertNil(SpellCheck.slip(user: "B", key: "A"))
        XCTAssertNil(SpellCheck.slip(user: "xyzqw", key: "library"))
        XCTAssertEqual(SpellCheck.slip(user: "bike", key: "bikes"), .plural)
    }

    func testMarksPointAtErrors() {
        let swap = SpellCheck.analyze(typed: "recieve", key: "receive").marks.map(\.kind)
        XCTAssertEqual(swap, [.same, .same, .same, .swapped, .swapped, .same, .same])
        let doubled = SpellCheck.analyze(typed: "begining", key: "beginning").marks
        XCTAssertEqual(doubled.filter { $0.kind == .missing }.map(\.expected), ["n"])
        XCTAssertEqual(doubled.compactMap(\.typed), Array("begining"))
        let reveal = String(SpellDiff.reveal(SpellCheck.analyze(typed: "wensday", key: "Wednesday")).characters)
        XCTAssertEqual(reveal, "Wednesday")
        let typed = String(SpellDiff.typed(SpellCheck.analyze(typed: "wensday", key: "Wednesday")).characters)
        XCTAssertEqual(typed, "we_n_sday")
    }

    func testExamSlipAddsCardAndCause() {
        let store = StudyStore(databasePath: ":memory:")
        store.setCause(unitId: "u", qNumber: "4", channel: "listening", cause: WrongCause.careless.rawValue)
        let outcomes = [
            QuestionOutcome(qNumber: "1", user: "acommodation", right: "accommodation", isCorrect: false, typeKey: "fill", typeName: "填空"),
            QuestionOutcome(qNumber: "2", user: "B", right: "A", isCorrect: false, typeKey: "single", typeName: "单选"),
            QuestionOutcome(qNumber: "3", user: "xyzqw", right: "library", isCorrect: false, typeKey: "fill", typeName: "填空"),
            QuestionOutcome(qNumber: "4", user: "bike", right: "bikes", isCorrect: false, typeKey: "fill", typeName: "填空"),
        ]
        store.saveAttempt(id: "a", unitId: "u", channel: "listening", title: "t", started: Date(), finished: Date(), outcomes: outcomes)
        let card = store.spellCard("u#1")
        XCTAssertEqual(card?.source, "mistake")
        XCTAssertEqual(card?.lastError, "doubled")
        XCTAssertNotNil(store.spellCard("u#4"))
        XCTAssertNil(store.spellCard("u#2"))
        XCTAssertNil(store.spellCard("u#3"))
        let causes = store.causes(unitId: "u")
        XCTAssertEqual(causes["1"], WrongCause.spelling.rawValue)
        XCTAssertNil(causes["2"])
        XCTAssertEqual(causes["4"], WrongCause.careless.rawValue)
        XCTAssertEqual(store.spellErrorCounts(since: .distantPast).map(\.error), [.doubled, .plural])
        XCTAssertEqual(store.spellDueCount(), 2)
        // 拼错过的卡片优先出
        let items = SpellPlan.compose(due: store.spellCards(dueOnly: true), vocab: [], fresh: [])
        XCTAssertEqual(Set(items.map(\.id)), ["card:u#1", "card:u#4"])
    }

    func testLessonAfterThreeErrorsOfOneType() {
        let store = StudyStore(databasePath: ":memory:")
        let now = Date()
        for i in 0..<3 { store.recordSpellError(key: "k\(i)", word: "w", typed: "x", error: .other, origin: "practice", at: now) }
        XCTAssertNil(store.pendingLesson(), "没有讲解的类型不推荐")
        store.recordSpellError(key: "a", word: "accommodation", typed: "acommodation", error: .doubled, origin: "exam", at: now - 200)
        store.recordSpellError(key: "b", word: "beginning", typed: "begining", error: .doubled, origin: "practice", at: now - 150)
        XCTAssertNil(store.pendingLesson())
        store.recordSpellError(key: "c", word: "committee", typed: "commitee", error: .doubled, origin: "practice", at: now - 120)
        XCTAssertEqual(store.pendingLesson()?.error, .doubled)
        XCTAssertEqual(store.pendingLesson()?.count, 3)
        store.markLesson(.doubled, at: now - 100)
        XCTAssertNil(store.pendingLesson())
        for i in 0..<3 { store.recordSpellError(key: "d\(i)", word: "address", typed: "adress", error: .doubled, origin: "practice", at: now) }
        XCTAssertEqual(store.pendingLesson()?.error, .doubled)
        XCTAssertEqual(store.spellErrorWords(.doubled, limit: 3), ["address", "committee", "beginning"])
    }

    private func vocab(_ word: String) -> VocabItem {
        VocabItem(key: word, word: word, phonetic: nil, brief: "释义", definition: nil, note: "", due: Date(timeIntervalSince1970: 0),
                  interval: 1, reps: 1, lapses: 0, mastered: false, createdAt: Date(), sourceCount: 1, channels: [], kinds: [])
    }

    private func card(_ key: String, source: String = "answer", lapses: Int = 0) -> SpellCard {
        SpellCard(key: key, unitId: "", qNumber: "", word: key, due: Date(timeIntervalSince1970: 0), interval: 0, reps: 0,
                  lapses: lapses, source: source)
    }

    func testTodayPlanOrderAndLimit() {
        let normal = (0..<20).map { card("n\($0)") }
        let due = [normal[0], card("m", source: "mistake"), normal[1], card("l", lapses: 1)] + normal.dropFirst(2)
        let words = (0..<6).map { vocab("word\($0)") }
        let fresh = [card("f0", source: "core"), card("f1", source: "core"), card("f2", source: "core"), card("f3", source: "core")]
        let items = SpellPlan.compose(due: due, vocab: words, fresh: fresh)
        XCTAssertEqual(items.count, SpellPlan.limit)
        XCTAssertEqual(items.prefix(2).map(\.id), ["card:m", "card:l"])
        XCTAssertEqual(items[2..<6].map(\.id), ["vocab:word0", "vocab:word1", "vocab:word2", "vocab:word3"])
        XCTAssertEqual(items.suffix(3).map(\.id), ["card:f0", "card:f1", "card:f2"])
        // 卡片不够时多练单词本
        let light = SpellPlan.compose(due: [card("n")], vocab: (0..<20).map { vocab("v\($0)") }, fresh: [])
        XCTAssertEqual(light.count, SpellPlan.limit)
        XCTAssertEqual(light.filter { if case .vocab = $0.source { true } else { false } }.count, 14)
        // 单词本只取复习过、到期、只含字母的条目
        var fresh0 = vocab("brand new"); fresh0.reps = 0
        var later = vocab("later"); later.due = Date().addingTimeInterval(3600)
        XCTAssertEqual(SpellPlan.vocabCandidates([vocab("owl"), fresh0, later, vocab("A4 paper"), vocab("ox")]).map(\.word), ["owl"])
    }

    func testCoreWordsAndIntroduction() {
        let rows: [(unit: String, q: String, answer: String)] = [
            ("u1", "1", "Library"), ("u2", "3", "library"), ("u3", "2", "car park|carpark"), ("u4", "1", "car park"),
            ("u5", "1", "A"), ("u6", "1", "bicycle"), ("u7", "1", "(the) museum"), ("u8", "2", "museum"),
        ]
        let words = SpellCore.count(rows)
        XCTAssertEqual(words.map { $0.word.lowercased() }, ["car park", "library", "museum"])
        XCTAssertEqual(words.map(\.units), [2, 2, 2])
        let store = StudyStore(databasePath: ":memory:")
        store.seedSpellCards([("u9", "1", "Library")])
        let added = store.introduceCore(words, limit: 3)
        XCTAssertEqual(added.map(\.key), ["core#car park", "core#museum"])
        XCTAssertEqual(store.coreIntroduced(since: Calendar.current.startOfDay(for: Date())), 2)
        XCTAssertTrue(store.introduceCore(words, limit: 3).isEmpty)
        XCTAssertEqual(store.spellCard("core#museum")?.source, "core")
    }

    func testLetterChecks() {
        func item(_ kind: LetterKind, _ answer: String) -> LetterItem { LetterItem(kind: kind, answer: answer, speech: "", plain: "") }
        let date = item(.date, "23 May")
        for t in ["23 May", "May 23", "23rd May", "may 23rd", "23/5", "23.05"] { XCTAssertTrue(LetterCheck.matches(date, typed: t), t) }
        for t in ["22 May", "23 March", "May", ""] { XCTAssertFalse(LetterCheck.matches(date, typed: t), t) }
        let price = item(.price, "£12.50")
        for t in ["12.50", "£12.5", "£12.50"] { XCTAssertTrue(LetterCheck.matches(price, typed: t), t) }
        XCTAssertFalse(LetterCheck.matches(price, typed: "12.05"))
        let time = item(.time, "7.45 pm")
        for t in ["7.45pm", "7:45 p.m.", "19:45", "19.45", "7.45"] { XCTAssertTrue(LetterCheck.matches(time, typed: t), t) }
        for t in ["7.45 am", "7.15 pm", "8.45"] { XCTAssertFalse(LetterCheck.matches(time, typed: t), t) }
        let morning = item(.time, "9.00 am")
        XCTAssertTrue(LetterCheck.matches(morning, typed: "9am"))
        XCTAssertTrue(LetterCheck.matches(morning, typed: "9 a.m."))
        XCTAssertFalse(LetterCheck.matches(morning, typed: "21:00"))
        XCTAssertTrue(LetterCheck.matches(item(.phone, "07912 334455"), typed: "07912334455"))
        XCTAssertFalse(LetterCheck.matches(item(.phone, "07912 334455"), typed: "07912 33445"))
        XCTAssertTrue(LetterCheck.matches(item(.postcode, "CB2 1TN"), typed: "cb21tn"))
        XCTAssertTrue(LetterCheck.matches(item(.name, "Bennett"), typed: "BENNETT"))
        XCTAssertFalse(LetterCheck.matches(item(.name, "Bennett"), typed: "Benett"))
        let pairs = LetterCheck.confusions(typed: "pennett", answer: "Bennett")
        XCTAssertEqual(pairs.map { String([$0.0, $0.1]) }, ["BP"])
        XCTAssertTrue(LetterCheck.confusions(typed: "x", answer: "Bennett").isEmpty, "没写完不算听混")
        XCTAssertTrue(LetterCheck.confusions(typed: "QWERTYU", answer: "Bennett").isEmpty, "完全不对不算听混")
    }

    func testSpokenFormsAndNumbers() {
        XCTAssertEqual(LetterGen.spellOut("Bennett").plain, "B, E, double N, E, double T")
        XCTAssertEqual(LetterGen.spellOut("07911").plain, "oh, seven, nine, double one")
        XCTAssertEqual(LetterGen.spellOut("AAA").plain, "triple A")
        XCTAssertTrue(LetterGen.spellOut("AB").ssml.contains(#"<say-as interpret-as="characters">A</say-as>"#))
        XCTAssertEqual(NumberWords.ordinal(23), "twenty-third")
        XCTAssertEqual(NumberWords.ordinal(30), "thirtieth")
        XCTAssertEqual(NumberWords.ordinal(12), "twelfth")
        XCTAssertEqual(NumberWords.cardinal(45), "forty-five")
        XCTAssertEqual(NumberWords.cardinal(105), "one hundred and five")
    }

    /// 生成的每一道题，按标准答案作答都要判对；朗读的 SSML 系统能解析
    func testGeneratedItemsAreConsistent() {
        var rng = SeededRandom(seed: 7)
        for kind in LetterKind.allCases {
            for _ in 0..<60 {
                let item = LetterGen.make(kind, focus: ["M", "N"], rng: &rng)
                XCTAssertTrue(LetterCheck.matches(item, typed: item.answer), "\(kind) \(item.answer)")
                XCTAssertNotNil(AVSpeechUtterance(ssmlRepresentation: SSML.document(item.speech, rate: 0.45)), item.speech)
            }
        }
    }

    func testDrillAndLetterPracticeCountToday() {
        let store = StudyStore(databasePath: ":memory:")
        store.logLetter(kind: .name, target: "Smith", answer: "Smith", correct: true, timed: false)
        store.logLetter(kind: .date, target: "3 May", answer: "4 May", correct: false, timed: true)
        store.logSpell(key: "drill#address", correct: true, answer: "address")
        let today = store.dailyActivity()
        XCTAssertEqual(today.spellCount, 3)
        XCTAssertEqual(today.streak, 1)
        XCTAssertEqual(store.letterStats(since: .distantPast).correct, 1)
        store.addConfusions([("M", "N"), ("M", "N"), ("B", "P")])
        XCTAssertEqual(store.letterConfusions(limit: 1).first, LetterConfusion(expected: "M", typed: "N", count: 2))
    }

    func testSceneReplyParsing() {
        let map = SpellScenes.parse("```json\n{\"Library\": \"学校课程\", \"bus\": \"火星\", \"x\": 3}\n```")
        XCTAssertEqual(map, ["library": "学校课程", "bus": "其他"])
        let list = SpellScenes.parse(#"[{"word":"Car park","scene":"交通出行"},{"word":"tent","scene":"运动休闲"},{"scene":"饮食"}]"#)
        XCTAssertEqual(list, ["car park": "交通出行", "tent": "运动休闲"])
    }

    func testCoachIncludesSpelling() throws {
        let store = StudyStore(databasePath: ":memory:")
        XCTAssertTrue(try CoachSnapshot.read(store: store, days: 30).isEmpty)
        store.recordSpellError(key: "a", word: "address", typed: "adress", error: .doubled, origin: "exam")
        store.logSpell(key: "drill#address", correct: false, answer: "adress")
        let snap = try CoachSnapshot.read(store: store, days: 30)
        XCTAssertFalse(snap.isEmpty)
        XCTAssertEqual(snap.spellLine, "拼写（本地自动归类）：双写字母 1；拼写练习第一次拼对 0/1")
        XCTAssertTrue(snap.summary.contains("双写字母 1"))
    }
}
