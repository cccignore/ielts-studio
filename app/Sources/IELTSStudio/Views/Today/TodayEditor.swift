import SwiftUI

struct TodayEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var goals: DailyGoals
    let defaults: DailyGoals
    let save: (DailyGoals?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("调整今天").font(.title2.bold())
            Text("只调整今天的目标。明天恢复默认安排，已完成的记录都会保留。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                Stepper("听力 \(goals.listening) 篇", value: $goals.listening, in: 0...8)
                Stepper("阅读 \(goals.reading) 篇", value: $goals.reading, in: 0...6)
                Toggle("写作 1 篇", isOn: $goals.writing)
                Toggle("口语 1 次", isOn: $goals.speaking)
            }.formStyle(.columns)
            HStack {
                Button("恢复默认") { save(nil); dismiss() }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(goals.total == 0 ? "今天不设目标" : "保存 \(goals.total) 项") {
                    save(goals == defaults ? nil : goals)
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 410)
    }
}
