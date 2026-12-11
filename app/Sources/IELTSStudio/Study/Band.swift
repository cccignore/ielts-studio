import Foundation

/// 听力和学术类阅读的原始分（满分 40）换算成分数段。
/// 换算表采用官方公布的常用对照；题数不是 40 时按比例折算。
enum Band {
    private static let listening: [(Int, Double)] = [
        (39, 9), (37, 8.5), (35, 8), (32, 7.5), (30, 7), (26, 6.5), (23, 6), (18, 5.5),
        (16, 5), (13, 4.5), (10, 4), (8, 3.5), (6, 3), (4, 2.5), (2, 2), (1, 1),
    ]
    private static let academicReading: [(Int, Double)] = [
        (39, 9), (37, 8.5), (35, 8), (33, 7.5), (30, 7), (27, 6.5), (23, 6), (19, 5.5),
        (15, 5), (13, 4.5), (10, 4), (8, 3.5), (6, 3), (4, 2.5), (2, 2), (1, 1),
    ]

    static func score(channel: String, correct: Int, total: Int) -> Double {
        guard total > 0 else { return 0 }
        let raw = Int((Double(correct) * 40 / Double(total)).rounded())
        let table = channel == "listening" ? listening : academicReading
        return table.first { raw >= $0.0 }?.1 ?? 0
    }

    static func text(_ b: Double) -> String { String(format: "%.1f", b) }
}
