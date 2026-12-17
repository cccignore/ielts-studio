import XCTest
@testable import IELTSStudio

final class DailyPlanTests: XCTestCase {
    private func unit(_ id: String, channel: String = "reading", task: String? = nil) -> UnitSummary {
        .init(id: id, channel: channel, title: id, taskType: task, hasContent: true, hasAnswers: true)
    }

    func testPriorityThresholdAndBestAvailableMatch() {
        let skills: [CoachSnapshot.Skill] = [
            .init(channel: "listening", key: "few", name: "听力", total: 4, missed: 4),
            .init(channel: "reading", key: "good", name: "阅读", total: 10, missed: 2),
            .init(channel: "listening", key: "worst", name: "听力", total: 10, missed: 8),
            .init(channel: "listening", key: "other", name: "听力", total: 10, missed: 4),
            .init(channel: "reading", key: "weak", name: "阅读", total: 5, missed: 2, reviewMisses: 1),
        ]
        let sorted = DailyPlan.priorities(skills)
        XCTAssertEqual(sorted.map(\.key), ["worst", "weak", "other"])
        let picks: [DailyBank.Pick] = [
            .init(unit: unit("l", channel: "listening"), reason: "", skillID: "listening:other"),
            .init(unit: unit("r"), reason: "", skillID: "reading:weak")
        ]
        XCTAssertEqual(DailyPlan.focus(sorted, picks: picks)?.1.id, "r")
        XCTAssertNil(DailyPlan.focus(sorted, picks: []))
        XCTAssertNil(DailyPlan.focus([], picks: picks))
    }

    func testExcludeSeenAndReservedAndContinueDraft() {
        let choices = [unit("seen"), unit("open"), unit("fresh"), unit("fresh"), unit("other")]
        XCTAssertEqual(DailyPlan.candidates(choices, excluding: ["seen","open"]).map(\.id), ["fresh","other"])
        let essays = [unit("big", channel: "writing", task: "task2"),
                      unit("small", channel: "writing", task: "task1")]
        let draft = DailyPlan.essay(essays, drafts: ["missing","small","big"], done: [], on: Date())
        XCTAssertEqual(draft?.unit.id, "small")
        XCTAssertTrue(draft?.resume == true)
        XCTAssertEqual(DailyPlan.essay(essays, drafts: [], done: ["small"], on: Date())?.unit.id, "big")
        XCTAssertNil(DailyPlan.essay(essays, drafts: [], done: ["small","big"], on: Date()))
    }

    func testTemporaryGoalExpiresAtLocalMidnight() throws {
        let tomorrow = try XCTUnwrap(Calendar.current.dateInterval(of: .day, for: Date())).end
        let goals = DailyGoals(listening: 0, reading: 1, writing: false, speaking: true)
        let data = DayOverride(date: tomorrow.addingTimeInterval(-1), goals: goals).encoded
        XCTAssertEqual(DayOverride.goals(in: data, on: Date()), goals)
        XCTAssertNil(DayOverride.goals(in: data, on: tomorrow))
        XCTAssertNil(DayOverride.goals(in: Data(), on: Date()))
    }

    func testGoalCountsStayIndependentOfExtraWork() {
        let read = ["a","b"].map {
            AttemptRecord(id: $0, unitId: $0, channel: "reading", title: $0, startedAt: Date(), duration: 30, correct: 4, total: 5)
        }
        let day = DayProgress(attempts: read, writingCount: 2)
        let activity = DailyActivity(speakingCount: 2, wrongCount: 5, vocabCount: 10, retestCount: 3)
        let goals = DailyGoals(listening: 1, reading: 1, writing: false, speaking: true)
        XCTAssertEqual(goals.total, 3)
        XCTAssertEqual(goals.completed(day: day, activity: activity), 2)
        // 默认每天听 2、读 2、写 1、口语 1
        XCTAssertEqual(DailyGoals().total, 6)
        XCTAssertEqual(DailyGoals().completed(day: day, activity: activity), 4)
        XCTAssertEqual(DailyGoals(listening: 0, reading: 0, writing: false, speaking: false).completed(day: day, activity: activity), 0)
    }
}
