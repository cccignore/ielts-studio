import XCTest
@testable import IELTSStudio

final class DailyBankTests: XCTestCase {
    private var path: String = ""
    private var bank: SQLiteDB!

    override func setUpWithError() throws {
        path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        bank = try SQLiteDB(path: path)
        try bank.executeScript("""
            CREATE TABLE unit_content(unit_id TEXT PRIMARY KEY,json TEXT);
            CREATE TABLE answer_keys(unit_id TEXT,q_number TEXT,right_answer TEXT,PRIMARY KEY(unit_id,q_number));
            """)
    }

    override func tearDownWithError() throws {
        bank = nil
        try? FileManager.default.removeItem(atPath: path)
    }

    private func add(_ id: String, channel: String = "reading", subtype: String = "regular_single_choice",
                     material: Bool = true, answer: String = "B", memory: Bool = false) throws -> UnitSummary {
        let group: [String:Any] = ["type":"single-choice", "questionSubtype":subtype,
                                   "questions":[["qNumber":"1"],["qNumber":"2"]]]
        var part: [String:Any] = ["groups":[group]]
        if material {
            if channel == "reading" { part["articleJson"] = #"{"segments":[{"text":"Museum hours"}]}"# }
            else { part["audioUrl"] = "https://example.invalid/clip.mp3" }
        }
        let json = try JSONSerialization.data(withJSONObject: ["id":id, "channel":channel, "parts":[part]])
        try bank.execute("INSERT INTO unit_content VALUES(?,?)", [id, String(decoding:json,as:UTF8.self)])
        try bank.execute("INSERT INTO answer_keys VALUES(?,'1','A'),(?,'2',?)", [id,id,answer])
        return UnitSummary(id:id, channel:channel, title:id, hasContent:true, hasAnswers:true,
                           entryMode: memory ? "memory_link" : nil)
    }

    func testOneFocusSlotRespectsSkillPriorityAndOrder() async throws {
        let first = try add("first")
        let lower = try add("lower", subtype:"judgment_yes_no_not_given")
        let exact = try add("exact", subtype:"judgment_true_false_not_given")
        let weak = [
            CoachSnapshot.Skill(channel:"listening",key:"single-choice/regular_single_choice",name:"单选",total:6,missed:5),
            .init(channel:"reading",key:"single-choice/judgment_true_false_not_given",name:"判断题 TFNG",total:8,missed:5),
            .init(channel:"reading",key:"single-choice/judgment_yes_no_not_given",name:"判断题 YNNG",total:8,missed:3)
        ]
        let picks = await DailyBank.recommendations(channel:"reading", candidates:[first,first,lower,exact],
                                                   weak:weak, limit:2, path:path)
        XCTAssertEqual(picks.map(\.id),["exact","first"])
        XCTAssertEqual(picks.map(\.focus),[true,false])
        let firstReason = try XCTUnwrap(picks.first?.reason)
        XCTAssertTrue(firstReason.contains("判断题 TFNG"))
        XCTAssertTrue(firstReason.contains("3/8"))
    }

    func testNoHistoryAndInvalidEntries() async throws {
        let candidates = try [add("memory",memory:true),add("missing",material:false),add("partial",answer:" "),
                              add("audio",channel:"listening"),add("one"),add("two")]
        let picks = await DailyBank.recommendations(channel:"reading", candidates:candidates,
                                                   weak:[], limit:4, path:path)
        XCTAssertEqual(picks.map(\.id),["one","two"])
        XCTAssertFalse(picks.contains(where: \.focus))
    }

    func testListeningRequiresAudioAndNeverCreatesMissingBank() async throws {
        let candidates = try [add("silent",channel:"listening",material:false), add("sound",channel:"listening")]
        let picks = await DailyBank.recommendations(channel:"listening", candidates:candidates,
                                                   weak:[], limit:1, path:path)
        XCTAssertEqual(picks.map(\.id),["sound"])
        let missing = path + "-missing"
        let empty = await DailyBank.recommendations(channel:"listening", candidates:candidates,
                                                   weak:[], limit:1, path:missing)
        XCTAssertTrue(empty.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath:missing))
    }

    func testOfflineCatalogUsesAlbumOrderAndChecksWritingPrompts() async throws {
        try bank.executeScript("""
            CREATE TABLE albums(album_id TEXT,kind TEXT,channel TEXT,title TEXT,unit_count INTEGER,display_order INTEGER,active INTEGER);
            CREATE TABLE album_units(unit_id TEXT,album_id TEXT,position INTEGER,info TEXT);
            CREATE TABLE answers(unit_id TEXT,attempt_id TEXT);
            CREATE TABLE units(unit_id TEXT PRIMARY KEY,channel TEXT,title TEXT,title_zh TEXT,part_no TEXT,task_type TEXT,
                               entry_mode TEXT,entry_label TEXT,entry_url TEXT,removed INTEGER DEFAULT 0);
            INSERT INTO albums VALUES('a','album','reading','A',2,1,1);
            INSERT INTO album_units VALUES('a1','a',1,'{"sevenDayReportTotal":5}'),('a2','a',2,'{"sevenDayReportTotal":10}');
            INSERT INTO units(unit_id,channel,title) VALUES('a1','reading','One'),('a2','reading','Two'),('z','reading','Three'),
                ('w1','writing','Essay'),('w2','writing','No prompt');
            INSERT INTO unit_content VALUES('w1','{"parts":[{"groups":[{"supplementPrompt1":"Discuss."}]}]}'),('w2','{"parts":[]}');
            """)
        for id in ["a1","a2","z"] { _ = try add(id) }
        let catalog = await DailyBank.catalog(revision: 2, path: path)
        XCTAssertEqual(catalog?.revision, 2)
        XCTAssertEqual(catalog?.choices["reading"]?.map(\.id), ["a2","a1","z"])
        XCTAssertEqual(catalog?.choices["writing"]?.map(\.id), ["w1"])
        let empty = await DailyBank.catalog(revision: 3, path: path + "-missing")
        XCTAssertNil(empty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path + "-missing"))
    }
}
