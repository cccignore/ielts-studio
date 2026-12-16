import SwiftUI

struct RetestView: View {
    let spec: RetestSpec
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var session: ExamSession?
    @State private var error: String?
    @State private var generation = 0

    var body: some View {
        Group {
            if let session {
                ExamView(session: session)
                    .id(session.unit.id)
                    .onDisappear { app.openRetestUnits.remove(session.unit.id) }
                    .safeAreaBar(edge: .top) {
                        HStack(spacing: 12) {
                            Label(spec.name, systemImage: "scope").font(.headline)
                            Text(session.retest?.baseline ?? spec.baseline).foregroundStyle(.secondary)
                            Spacer()
                            if session.phase == .review {
                                Text("\(session.repeated ? "重练" : "新题") \(session.correctCount)/\(session.total)").bold()
                                Button("换一篇新题") { next() }.buttonStyle(.glassProminent).tint(.indigo)
                            } else {
                                Text(session.isListening ? "保留整段录音，仅答所列题号" : "仅答所列题号，保留原文和原题号")
                            }
                        }
                        .padding(.horizontal, 20).padding(.vertical, 10)
                    }
            } else if let error {
                VStack(spacing: 16) {
                    Image(systemName: "tray").font(.largeTitle).foregroundStyle(.secondary)
                    Text(spec.name + " · 暂无可用新题").font(.title2.bold())
                    Text(error).foregroundStyle(.secondary)
                    HStack {
                        Button("返回") { dismiss() }
                        Button("重新查找") { next() }
                    }
                }
            } else {
                ProgressView("正在查找没做过的\(spec.name)…")
            }
        }
        .task(id: generation) { await load() }
    }

    private func next() {
        session = nil
        error = nil
        generation += 1
    }

    private func load() async {
        guard session == nil else { return }
        let spec = spec
        let excluded = app.study.attemptedUnits().union(app.openRetestUnits)
        let search = Task.detached(priority: .userInitiated) { () throws -> RetestSpec.Material? in
            guard FileManager.default.fileExists(atPath: Paths.bankDB.path) else { return nil }
            let db = try SQLiteDB(path: Paths.bankDB.path, readOnly: true)
            return try spec.select(db: db, excluding: excluded)
        }
        do {
            let material = try await withTaskCancellationHandler(operation: { try await search.value }, onCancel: { search.cancel() })
            try Task.checkCancellation()
            guard let material else {
                error = "本机没有未作答、材料可用且答案齐全的同题型篇目。可以先回到弱项提升练错题。"
                return
            }
            let id = material.unit.id
            guard !app.openRetestUnits.contains(id), !app.study.attemptedUnits().contains(id) else {
                generation += 1
                return
            }
            let current = try CoachSnapshot.read(store: app.study, days: spec.days)
            let skill = current.skills.first { $0.channel == spec.channel && $0.key == spec.key }
            let baseline = skill.map { RetestSpec(skill: $0, days: spec.days) } ?? spec
            session = ExamSession(unit: material.unit, summary: app.bank.unit(id), keys: material.keys, retest: baseline)
            app.openRetestUnits.insert(id)
        } catch is CancellationError {
        } catch { self.error = "无法读取本机题库，请检查题库同步状态。" }
    }
}
