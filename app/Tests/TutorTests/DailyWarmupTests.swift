import XCTest
@testable import IELTSStudio

final class DailyWarmupTests: XCTestCase {
    func testSevenLocalDaysAndRotation() throws {
        let cal = Calendar.current
        let start = cal.startOfDay(for: Date())
        let drills = try (0...7).map { day in
            DailyWarmup.forDay(try XCTUnwrap(cal.date(byAdding: .day, value: day, to: start)))
        }
        XCTAssertEqual(Set(drills.prefix(7).map(\.title)).count, 7)
        XCTAssertEqual(drills.first?.title, drills.last?.title)
        for drill in drills {
            XCTAssertEqual(drill.questions.count, 3)
            XCTAssertEqual(drill.score(drill.questions.map(\.answer)), 3)
            XCTAssertTrue(drill.questions.allSatisfy { !$0.explanation.isEmpty && !$0.statement.isEmpty })
        }
    }

    func testFirstSubmissionPersistsSeparately() throws {
        let store = StudyStore(databasePath: ":memory:")
        let cal = Calendar.current
        let start = cal.startOfDay(for: Date())
        let next = try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: start))
        let date = next.addingTimeInterval(-1)
        let correct = DailyWarmup.forDay(date).questions.map(\.answer)
        let wrong: [DailyWarmup.Answer] = correct.map { $0 == .no ? .yes : .no }
        XCTAssertThrowsError(try store.submitWarmup([.no], on: date))
        XCTAssertNil(store.warmupScore(on: date))
        XCTAssertEqual(try store.submitWarmup(wrong, on: start), wrong)
        XCTAssertEqual(try store.submitWarmup(correct, on: date), wrong)
        XCTAssertEqual(store.warmupScore(on: date), 0)
        XCTAssertEqual(try store.warmupAnswers(on: date), wrong)
        XCTAssertNil(store.warmupScore(on: next))
        var partial = DailyWarmup.forDay(next).questions.map(\.answer)
        partial[0] = partial[0] == .no ? .yes : .no
        XCTAssertEqual(try store.submitWarmup(partial, on: next), partial)
        XCTAssertEqual(store.warmupScore(on: next), 2)
        XCTAssertEqual(store.warmupScore(on: date), 0)
        XCTAssertEqual(store.dailyActivity(on: next).streak, 2)
        XCTAssertEqual(store.dayProgress(on: date).completed, 0)
        XCTAssertTrue(store.allCards().isEmpty)
        XCTAssertTrue(try CoachSnapshot.read(store: store, days: 0).isEmpty)
    }
}
