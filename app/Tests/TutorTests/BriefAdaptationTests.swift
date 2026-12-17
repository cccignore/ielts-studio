import XCTest
@testable import IELTSStudio

final class BriefAdaptationTests: XCTestCase {
    private var store: StudyStore!
    private let now = Date()
    override func setUp() {
        super.setUp()
        store = StudyStore(databasePath: ":memory:")
    }

    private func submitted(_ subject: BriefSubject, _ index: Int, correct: Bool, seconds: Int = 0,
                           age: Int = 0) throws -> BriefRound {
        var round = try XCTUnwrap(BriefRound.make(subject, minutes: 3, offset: index))
        switch subject {
        case .reading:
            round.answer = correct ? round.current.key : (round.current.key == "TRUE" ? "FALSE" : "TRUE")
        case .listening:
            round.played = true
            round.answer = correct ? String(round.current.key.split(separator: "|")[0]) : "learnerConfidential"
        case .writing:
            round.answer = "I think that buses should cost less for students."
        case .speaking: round.spokenSeconds = 45
        }
        for _ in 0..<seconds { round.tick() }
        round.check()
        return try store.saveBrief(round, finish: true, at: now.addingTimeInterval(-Double(age)))
    }

    func testWrongAnswerChangesSubjectAndChoosesDifferentMatchingPrompt() throws {
        let answer = try submitted(.reading, 0, correct: false)
        let profile = try store.briefProfile(on: now)
        let plan = FlexiblePlan(activity: try store.breakActivity(on: now), profile: profile)
        let next = try XCTUnwrap(plan.steps(for: .six).first)
        XCTAssertEqual(next.task, .skill(.reading))
        XCTAssertTrue(next.reason.contains("证据定位"))
        XCTAssertTrue(next.reason.contains("错 1 道"))
        let drill = try store.currentBrief(.reading, minutes: 6, on: now)
        XCTAssertTrue(drill.prompts.allSatisfy { $0.focus == .evidence && $0.passage != answer.current.passage })
        let chosen = BriefRequest(plan: plan, subject: nil)
        XCTAssertEqual(chosen.choices, [.evidence])
        XCTAssertEqual(BriefRequest(plan: plan, subject: .listening).choices.count, 3)
        XCTAssertTrue(try store.updateBriefFeedback(answer, exclude: true).completed)
        XCTAssertThrowsError(try store.updateBriefFeedback(answer, exclude: true))
        XCTAssertTrue(try store.briefProfile(on: now).samples.isEmpty)
        XCTAssertEqual(try store.breakActivity(on: now).today[.skill(.reading)], 1)
    }

    func testNoCreditForDraftOrRepeatedPromptAndOldEventsExpire() throws {
        var draft = try store.currentBrief(.reading, minutes: 6)
        draft.answer = "FALSE"
        draft.check()
        draft = try store.saveBrief(draft, finish: false)
        XCTAssertTrue(try store.briefProfile().samples.isEmpty)
        draft = try store.updateBriefFeedback(draft, exclude: true)
        draft.advance()
        draft.answer = draft.current.key
        draft.check()
        try store.saveBrief(draft, finish: true, at: now)
        try _ = submitted(.reading, 1, correct: true, age: 1)
        try _ = submitted(.listening, 1, correct: false, age: 32 * 86400)
        let p = try store.briefProfile(on: now)
        XCTAssertNil(p.samples[.evidence])
        XCTAssertEqual(p.samples[.scope]?.count, 1)
        XCTAssertNil(p.samples[.figures])
        XCTAssertNil(store.skillEstimate().reading.band)
    }

    func testRepeatedMistakesLowerLevelAndSuccessRetiresFocus() throws {
        try _ = submitted(.listening, 3, correct: false, age: 8)
        try _ = submitted(.listening, 5, correct: false, age: 6)
        var p = try store.briefProfile(on: now)
        XCTAssertEqual(p.focus(.listening)?.level, .guided)
        XCTAssertLessThan(p.priority(.listening, base: 50), 50)
        try _ = submitted(.listening, 8, correct: true, age: 4)
        try _ = submitted(.listening, 11, correct: true, age: 2)
        try _ = submitted(.listening, 12, correct: true)
        p = try store.briefProfile(on: now)
        XCTAssertNotEqual(p.focus(.listening)?.focus, .details)
        XCTAssertEqual(p.targets.first { $0.focus == .details }?.level, .challenge)
        XCTAssertFalse(BriefRequest(plan: .init(activity: .init(), profile: p), subject: .listening).choices.contains(.details))
    }

    func testSlowCorrectAndUngradedWritingAndSpeaking() throws {
        try _ = submitted(.reading, 2, correct: true, seconds: 95)
        let slow = try XCTUnwrap(store.briefProfile(on: now).focus(.reading))
        XCTAssertEqual(slow.slow, 1)
        XCTAssertEqual(slow.misses, 0)
        for subject in [BriefSubject.writing, .speaking] {
            let done = try submitted(subject, 0, correct: false)
            let focus = try XCTUnwrap(done.current.focus)
            XCTAssertNil(try store.briefProfile(on: now).samples[focus])
            let rated = try store.updateBriefFeedback(done, rating: .difficult)
            let suggestion = try XCTUnwrap(store.briefProfile(on: now).focus(subject))
            XCTAssertTrue(suggestion.summary.contains("自评吃力"))
            XCTAssertEqual(suggestion.focus, focus)
            try _ = store.updateBriefFeedback(rated, rating: .smooth)
            XCTAssertEqual(try store.briefProfile(on: now).samples[focus]?.first?.result, .passed)
            XCTAssertEqual(try store.breakActivity(on: now).today[.skill(subject)], 1)
        }
    }

    func testTiedNeedsUseLatestFeedbackBeforeRotation() throws {
        _ = try submitted(.reading, 0, correct: false, age: 45)
        _ = try submitted(.reading, 1, correct: false, age: 30)
        let response = try submitted(.writing, 0, correct: false)
        _ = try store.updateBriefFeedback(response, rating: .difficult)
        let plan = FlexiblePlan(activity: try store.breakActivity(on: now), profile: try store.briefProfile(on: now))
        XCTAssertEqual(plan.profile.focus(.reading)?.focus, .scope)
        XCTAssertEqual(plan.steps(for: .three).first?.task, .skill(.writing))
        XCTAssertEqual(plan.steps(for: .twelve).map(\.task), [.skill(.writing), .skill(.reading)])
    }

    func testLegacyRoundDecodesAndStatisticsExcludeLearnerContent() throws {
        let done = try submitted(.listening, 1, correct: false)
        let question = done.current
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(done)) as? [String: Any])
        var items = try XCTUnwrap(json["prompts"] as? [[String:Any]])
        items[0].removeValue(forKey: "focus")
        json["prompts"] = items
        let data = try JSONSerialization.data(withJSONObject: json)
        let old = try JSONDecoder().decode(BriefRound.self, from: data)
        XCTAssertEqual(old.current.trainingFocus, .figures)
        let profile = try store.briefProfile(on: now)
        let config = BriefRequest(plan: .init(activity: .init(), profile: profile), subject: nil)
        let text = String(decoding: try JSONEncoder().encode(config), as: UTF8.self)
        XCTAssertFalse(text.contains("learnerConfidential"))
        XCTAssertFalse(text.contains(question.title))
        XCTAssertFalse(text.contains(question.passage))
        XCTAssertFalse(text.contains(question.key))
        XCTAssertFalse(text.contains(done.id))
        XCTAssertEqual(config.metrics.first { $0.focus == .figures }?.misses, 1)
    }
}
