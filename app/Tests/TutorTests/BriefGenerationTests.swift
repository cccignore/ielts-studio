import XCTest
@testable import IELTSStudio

final class BriefGenerationTests: XCTestCase {
    private let config = BriefRequest(plan: .init(activity: .init()), subject: .reading)
    private let json = #"""
    {"focus":"scope","level":"standard","strategy":"先圈出限定时间或人群的词，再对照原文。",
     "items":[
       {"title":"海边图书室","passage":"The seaside library lends fishing guides to anyone with a local address. Only permanent residents, however, may take maps home, while visitors may consult them at the front desk.","question":"All visitors can borrow maps to take away.","key":"FALSE","note":"只有常住居民能把地图带回家。"},
       {"title":"夜间班车","passage":"A shuttle leaves the concert hall after every performance except for the early show on Saturday. Tickets are free for all musicians and members of the production team.","question":"The production team can use the shuttle without paying.","key":"TRUE","note":"制作团队的所有成员都可以免费乘坐。"}
     ]}
    """#
    private var prompts: [BriefPrompt] { BriefBatch.parse(json, request: config, provider: .claude) }

    func testAllSkillsValidateAndRejectSpoilersInvalidChoicesOrWrongFocus() throws {
        XCTAssertEqual(prompts.count, 2)
        XCTAssertEqual(prompts.first?.source, "claude")
        let other = BriefRequest(plan: .init(activity: .init()), subject: .speaking)
        XCTAssertTrue(BriefBatch.parse(json, request: other, provider: .agy).isEmpty)
        XCTAssertEqual(BriefBatch.parse(json.replacingOccurrences(of: "FALSE", with: "UNSURE"), request: config,
                                        provider: .agy).count, 1)
        XCTAssertTrue(BriefBatch.parse("not JSON", request: config, provider: .claude).isEmpty)
        XCTAssertTrue(BriefBatch.parse(json + String(repeating: "x", count: 24_000), request: config, provider: .claude).isEmpty)
        func item(_ subject: BriefSubject, _ idx: Int) throws -> BriefPrompt {
            var p = try XCTUnwrap(BriefPrompt.bank[subject]?[idx])
            p.level = .standard
            p.strategy = "仔细检查表达。"
            p.source = "agy"
            return p
        }
        let listen = try item(.listening, 0)
        XCTAssertTrue(listen.validGenerated)
        XCTAssertTrue(try item(.writing, 0).validGenerated)
        XCTAssertTrue(try item(.speaking, 0).validGenerated)
        for key in ["notpresent", "the", "gallery|room", "in the gallery"] {
            let bad = BriefPrompt(subject: .listening, title: listen.title, passage: listen.passage, question: listen.question,
                                  key: key, note: listen.note, focus: listen.focus, level: .standard, source: "agy",
                                  strategy: "先听关键信息。")
            XCTAssertFalse(bad.validGenerated)
        }
        let blind = BriefBatch.blindQuestions(prompts)
        XCTAssertEqual(blind.count, 2)
        XCTAssertTrue(blind.allSatisfy { Set($0.keys) == ["subject","passage","question"] })
        XCTAssertEqual(BriefBatch.verified(prompts, response: #"{"answers":["FALSE","INVALID"]}"#).count, 1)
        XCTAssertTrue(BriefBatch.verified(prompts, response: #"{"answers":["TRUE","FALSE"]}"#).isEmpty)
        XCTAssertTrue(BriefBatch.verified(prompts, response: #"{"answers":["FALSE"]}"#).isEmpty)
    }

    func testPersistentPoolIgnoresRepetitionAndReservesFirstSaveAtomically() throws {
        let store = StudyStore(databasePath: ":memory:")
        XCTAssertEqual(try store.cacheBriefs(prompts + prompts), 2)
        XCTAssertEqual(try store.cacheBriefs(prompts), 0)
        let near = BriefBatch.parse(json.replacingOccurrences(of: "seaside", with: "village"), request: config, provider: .agy)
        XCTAssertEqual(try store.cacheBriefs(near), 0)
        XCTAssertEqual(try store.briefProfile().advice[.reading]?.count, 2)
        var short = try store.currentBrief(.reading, minutes: 3)
        let longer = try store.currentBrief(.reading, minutes: 6)
        XCTAssertEqual(try store.readyBriefs(.reading).count, 2)
        XCTAssertEqual(short.current.source, "claude")
        XCTAssertNil(try store.currentBrief(.reading, minutes: 3, useAI: false).current.source)
        short.answer = "FALSE"
        short = try store.saveBrief(short, finish: false)
        XCTAssertThrowsError(try store.saveBrief(longer, finish: false))
        XCTAssertEqual(try store.breakActivity().drafts, [.reading:3])
        XCTAssertEqual(try store.readyBriefs(.reading).count, 1)
        XCTAssertEqual(try store.currentBrief(.reading, minutes: 3).id, short.id)
        short.check()
        try store.saveBrief(short, finish: true)
        let next = try store.currentBrief(.reading, minutes: 6)
        XCTAssertEqual(next.prompts.first?.source, "claude")
        XCTAssertNil(next.prompts.last?.source)
        XCTAssertNotEqual(short.current.passage, next.current.passage)
        XCTAssertEqual(try store.cacheBriefs(prompts), 0)
    }

    @MainActor
    func testBothCLIProtocolsVerifyBlindlyAndFailedRequestsDoNotReplaceDrafts() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cli = directory.appendingPathComponent("stub")
        let script = """
        #!/bin/sh
        cd '\(directory.path)' || exit 1
        if test -e first; then
          cat >second
          cat review
        else
          cat >first
          cat reply
        fi
        """
        try script.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        for provider in TutorProvider.allCases {
            let store = StudyStore(databasePath: ":memory:")
            let key = provider.id + "Command"
            let prefs = UserDefaults.standard
            let previous = prefs.object(forKey: key)
            defer { prefs.set(previous, forKey: key) }
            prefs.set(cli.path, forKey: key)
            func save(_ text: String, as file: String) throws {
                let data: [String:Any] = provider == .claude
                    ? ["type":"result", "is_error":false, "result":text]
                    : ["event":"result", "result":["status":"SUCCESS", "response":text]]
                try JSONSerialization.data(withJSONObject: data).write(to: directory.appendingPathComponent(file))
            }
            func settle(_ generator: BriefGenerator) async throws {
                for _ in 0..<200 where generator.running { try await Task.sleep(for: .milliseconds(20)) }
                XCTAssertFalse(generator.running)
            }
            let generator = BriefGenerator()
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("first").path))
            try save(json, as: "reply")
            try save(#"{"answers":["FALSE","TRUE"]}"#, as: "review")
            generator.generate(config, provider: provider, store: store)
            try await settle(generator)
            XCTAssertNil(generator.issue)
            XCTAssertEqual(generator.revision, 1)
            XCTAssertEqual(try store.readyBriefs(.reading).count, 2)
            let second = try String(contentsOf: directory.appendingPathComponent("second"), encoding: .utf8)
            XCTAssertTrue(second.contains("seaside library"))
            XCTAssertFalse(second.contains("只有常住居民"))
            XCTAssertFalse(second.contains("先圈出"))
            var draft = try store.currentBrief(.reading, minutes: 3)
            draft.answer = "FALSE"
            try store.saveBrief(draft, finish: false)
            try FileManager.default.removeItem(at: directory.appendingPathComponent("first"))
            try save("broken", as: "reply")
            generator.generate(config, provider: provider, store: store)
            try await settle(generator)
            XCTAssertNotNil(generator.issue)
            XCTAssertEqual(generator.revision, 1)
            XCTAssertEqual(try store.currentBrief(.reading, minutes: 3).id, draft.id)
            try FileManager.default.removeItem(at: directory.appendingPathComponent("first"))
        }
    }
}
