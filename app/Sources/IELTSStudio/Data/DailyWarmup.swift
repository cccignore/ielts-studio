import Foundation

/// Seven original reading drills, rotated by local weekday independently of the synced bank.
struct DailyWarmup {
    enum Answer: String, CaseIterable, Codable {
        case yes = "TRUE", no = "FALSE", unknown = "NOT GIVEN"
    }

    struct Question {
        let statement: String
        let answer: Answer
        let explanation: String

        init(_ statement: String, _ answer: Answer, _ explanation: String) {
            self.statement = statement
            self.answer = answer
            self.explanation = explanation
        }
    }

    let title: String
    let passage: String
    let questions: [Question]

    static func forDay(_ date: Date) -> DailyWarmup {
        let weekday = Calendar.current.component(.weekday, from: date)
        return week[weekday - 1]
    }

    func score(_ answers: [Answer]) -> Int? {
        guard answers.count == questions.count else { return nil }
        return zip(questions, answers).filter { $0.0.answer == $0.1 }.count
    }

    private static let week: [DailyWarmup] = [
        .init(title: "A library of things", passage: """
        When Fenwick Library began lending tools, residents had to collect them from its main branch. In April the library introduced lockers at two railway stations. Borrowers can now collect a reserved drill at either station, but they must still return it to the main branch, where a technician checks each item. The fee for borrowing a drill has remained the same since the scheme began.
        """, questions: [
            .init("Borrowers can pick up a drill without visiting the main branch.", .yes,
                  "either station 表示两座车站都能取货。pick up 对应原文的 collect。"),
            .init("After using a drill, borrowers can return it to a station locker.", .no,
                  "取货和归还的规定不同。must still return it to the main branch 明确限定了归还地点。"),
            .init("Most borrowers prefer collecting tools at railway stations.", .unknown,
                  "原文介绍了新增的取货方式，没有比较借用者的偏好。注意 most 需要数量依据。")
        ]),
        .init(title: "The sound of a square", passage: """
        A council placed a small fountain in the centre of a busy square for six weeks. Sound meters recorded almost identical average noise levels before and during the trial. Yet in interviews, more than half of the regular visitors said the square felt quieter with the fountain running. The council has asked for estimates of the cost of a permanent installation.
        """, questions: [
            .init("The council has approved funding for a permanent fountain.", .unknown,
                  "asked for estimates 只表明市议会询了价。是否已批准拨款，文中没有交代。"),
            .init("The meters detected a substantial fall in average noise levels.", .no,
                  "almost identical 表示读数几乎相同，与 substantial fall 所说的大幅下降矛盾。"),
            .init("A majority of the regular visitors interviewed perceived a reduction in noise.", .yes,
                  "more than half 对应 a majority，felt quieter 对应 perceived a reduction。这里问的是感受。")
        ]),
        .init(title: "Night trains for fresh produce", passage: """
        Until last winter, fruit from the valley travelled to the capital entirely by road. Now lorries take the fruit to a nearby station, where it is loaded onto an overnight train. Although the rail journey takes longer than the equivalent trip by road, the train arrives before the morning market opens. Growers say the change has made delivery times more predictable.
        """, questions: [
            .init("Road vehicles are no longer used at any stage of the journey.", .no,
                  "lorries take the fruit to a nearby station 表明第一段仍靠卡车运输。any stage 把范围扩大了。"),
            .init("Growers find it easier to anticipate when their fruit will arrive.", .yes,
                  "more predictable 与 easier to anticipate 都表示更容易预计送达时间。"),
            .init("The new arrangement has reduced transport costs.", .unknown,
                  "原文比较了时长和准时性，没有提供运费信息。")
        ]),
        .init(title: "Recovering a lost colour", passage: """
        To recreate the blue on a faded theatre curtain, conservators examined a strip of fabric hidden inside a seam. Protected from light for over a century, this strip provided a better guide to the original shade than any surviving photograph. The team used the colour to produce a digital reconstruction. They left the original curtain untreated and displayed the image beside it.
        """, questions: [
            .init("A piece of the curtain offered a more reliable colour reference than the photographs.", .yes,
                  "a strip of fabric hidden inside a seam 来自幕布本身，比留存的所有照片都更有参考价值。"),
            .init("Visitors could compare the curtain with the digital reconstruction side by side.", .yes,
                  "displayed the image beside it 表明实物和复原图并排展示。it 指前面的 original curtain。"),
            .init("The team applied the reconstructed blue directly to the old curtain.", .no,
                  "left the original curtain untreated 明确表示实物未被处理。颜色复原用在数字图像中。")
        ]),
        .init(title: "A second life for climbing ropes", passage: """
        A workshop turns retired climbing ropes into bags. Staff wash every rope, then separate the outer cover from the core. The covers become handles, while the cores are sent to a nearby factory for use in floor mats. Last year the number of bags produced doubled while the same six employees continued to run the workshop.
        """, questions: [
            .init("The workshop uses the cores of the ropes to make handles.", .no,
                  "原文把 handles 与 covers 配对。绳芯 cores 送往工厂做地垫。"),
            .init("The workshop bought new machinery last year.", .unknown,
                  "产量翻倍且人数不变，但具体如何提高产量并未说明。"),
            .init("The number of employees stayed constant as output rose.", .yes,
                  "the same six employees 表示仍是原来的六个人，doubled 表示产量翻倍。")
        ]),
        .init(title: "An orchard on the map", passage: """
        A volunteer group invited residents to mark old fruit trees on a neighbourhood map. The first survey covered only public parks. A year later, the group added trees in private gardens with their owners’ permission. The expanded map records each tree’s location and variety, but deliberately omits the names of garden owners.
        """, questions: [
            .init("The volunteers received training in identifying different varieties of fruit.", .unknown,
                  "地图记录了品种，却没有说明志愿者怎样学会辨认品种。"),
            .init("All the garden owners approached by the group agreed to take part.", .unknown,
                  "with their owners’ permission 说明已收录的树都获得了许可，无法推断有没有人拒绝参加。"),
            .init("People using the map can read the garden owners’ names on it.", .no,
                  "deliberately omits 表示有意省略，直接否定了地图上列有人名的说法。")
        ]),
        .init(title: "A different kind of ticket", passage: """
        At a small concert hall, the first fifty tickets for each performance are sold at a fixed price. For the remaining seats, customers decide how much to pay. During the first season of this experiment, the hall sold more tickets than in the previous season, yet its total ticket revenue fell slightly. The manager has agreed to continue the scheme for another year.
        """, questions: [
            .init("Customers can choose how much to pay for every seat at a performance.", .no,
                  "every seat 包括前五十张票，而原文明确说这部分票按固定价格出售。"),
            .init("Most customers chose to pay less than the fixed price.", .unknown,
                  "总收入略降并不能推出多数人的选择。文中没有列出每档票价的购买人数。"),
            .init("The hall earned more from ticket sales during the trial season.", .no,
                  "yet 引出转折。售票量上升，但 total ticket revenue fell slightly 明确说明票款总收入下降。")
        ])
    ]
}

extension StudyStore {
    func warmupScore(on date: Date) -> Int? {
        guard let db else { return nil }
        return db.scalar("SELECT score FROM daily_warmups WHERE day=?", [Calendar.current.startOfDay(for: date)])
    }

    func warmupAnswers(on date: Date) throws -> [DailyWarmup.Answer]? {
        guard let db else { throw SQLiteDB.DBError.open("无法读取学习记录") }
        let day = Calendar.current.startOfDay(for: date)
        guard let row = try db.query("SELECT answers FROM daily_warmups WHERE day=?", [day]).first,
              let json = row.string("answers") else { return nil }
        return try JSONDecoder().decode([DailyWarmup.Answer].self, from: Data(json.utf8))
    }

    /// Return the winning submission if another window submitted this day's drill first.
    func submitWarmup(_ answers: [DailyWarmup.Answer], on date: Date) throws -> [DailyWarmup.Answer] {
        guard let score = DailyWarmup.forDay(date).score(answers) else { throw SQLiteDB.DBError.step("请答完全部题目") }
        guard let db else { throw SQLiteDB.DBError.open("无法读取学习记录") }
        let json = String(decoding: try JSONEncoder().encode(answers), as: UTF8.self)
        try db.execute("INSERT OR IGNORE INTO daily_warmups(day,answers,score) VALUES(?,?,?)",
                       [Calendar.current.startOfDay(for: date), json, score])
        guard let stored = try warmupAnswers(on: date) else { throw SQLiteDB.DBError.step("未能保存热身成绩") }
        return stored
    }
}
