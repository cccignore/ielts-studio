import SwiftUI

struct SyncView: View {
    @Environment(AppModel.self) private var app
    @State private var events: [SyncEvent] = []
    @State private var fileLog: [String] = []
    @State private var showLogin = false
    @AppStorage(SyncInstaller.autoSyncKey) private var autoSync = true

    var body: some View {
        let s = app.sync.status
        let lr = (s.units["listening"] ?? 0) + (s.units["reading"] ?? 0)
        let all = lr + (s.units["writing"] ?? 0)
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionGap) {
                PageHeader(title: "题库同步", subtitle: subtitle(s), symbol: "arrow.down.circle", tint: .indigo) {
                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            Button { app.sync.run(["catalog"]) } label: { Label("只更新目录", systemImage: "list.bullet") }
                                .buttonStyle(.glass)
                            Button { app.sync.run(["sync"]) } label: {
                                Label(app.sync.isRunning ? "同步中…" : "立即同步", systemImage: "arrow.triangle.2.circlepath")
                                    .symbolEffect(.rotate, options: .repeating, isActive: app.sync.isRunning)
                            }
                            .buttonStyle(.glassProminent)
                        }
                    }
                    .disabled(app.sync.isRunning || s.runningSince != nil)
                    .controlSize(.large)
                }

                AccountCard(showLogin: $showLogin)

                if let at = s.authError, at > (app.account.lastLoginAt ?? "") {
                    GlassCard(tint: .orange) {
                        HStack(spacing: 12) {
                            Label("题库账号登录已失效（\(at)），答案和写作题暂停同步。重新登录后点「立即同步」。", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Spacer(minLength: 8)
                            Button("重新登录") { showLogin = true }.buttonStyle(.glass)
                        }
                    }
                }
                if !s.entitlementMissing.isEmpty {
                    GlassCard(tint: .yellow) {
                        Label("当前账号没有\(s.entitlementMissing.map { "「\(Self.entitlementName($0))」" }.joined(separator: "、"))权限，这部分内容暂时同步不了，其余题目不受影响。", systemImage: "lock.fill")
                            .foregroundStyle(.secondary)
                    }
                }
                if let e = app.sync.lastError {
                    GlassCard(tint: .red) { Label(e, systemImage: "xmark.octagon").foregroundStyle(.red) }
                }

                HStack(spacing: 14) {
                    tile("题目", "\(s.content)", "/ \(all)", value: Double(s.content), total: Double(all), color: .indigo)
                    tile("答案", "\(s.answers)", "/ \(lr)", value: Double(s.answers), total: Double(lr), color: .correct)
                    tile("今日取答案", "\(s.answersToday)", "/ 100", value: Double(s.answersToday), total: 100, color: .orange)
                }

                GlassCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("同步节奏", systemImage: "calendar.badge.clock").font(.headline).foregroundStyle(.primary)
                            Spacer()
                            Toggle("每天自动同步", isOn: $autoSync)
                                .toggleStyle(.switch)
                                .foregroundStyle(.primary)
                        }
                        Text("每天 06:30 完整同步：检查目录、专辑和热榜，拉取新题，并轮换复核 25 篇已有题目。18:30 补上当天没取完的答案；每月 1–7 日这一次改为再完整同步一次，赶上阅读月度换题。电脑那时在睡眠的话，醒来后补跑。")
                        Text("答案靠交空白答卷获取，每天最多 100 篇，每次间隔 5–10 秒。只有新题或题目内容变化时才重新获取。")
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }

                HStack(alignment: .top, spacing: 16) {
                    GlassCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("题库动态").font(.headline)
                            if events.isEmpty { Text("暂无").foregroundStyle(.secondary) }
                            ForEach(events) { e in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Image(systemName: icon(e.kind)).foregroundStyle(color(e.kind)).frame(width: 18)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(label(e)).font(.callout).lineLimit(2)
                                        Text(e.at).font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    GlassCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("同步日志").font(.headline)
                            ScrollView {
                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach(Array((fileLog + app.sync.log).suffix(120).enumerated()), id: \.offset) { _, l in
                                        Text(l).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                                .textSelection(.enabled)
                            }
                            .defaultScrollAnchor(.bottom)
                            .frame(height: 320)
                        }
                    }
                }
            }
            .pageContent()
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .pageChrome("题库同步", tint: .indigo)
        .sheet(isPresented: $showLogin) { LoginSheet().environment(app) }
        .onChange(of: autoSync) { _, on in
            DispatchQueue.global(qos: .utility).async {
                if on { SyncInstaller.installJob() } else { SyncInstaller.removeJob() }
            }
        }
        .onAppear { app.account.refresh() }
        .task(id: "\(app.bankRevision)-\(app.sync.isRunning)") {
            events = app.bank.events(limit: 40, kinds: ["new_unit", "album_changed", "content_changed", "unit_removed", "keyword_index_changed"])
            fileLog = app.sync.tailLogFile(lines: 60)
        }
    }

    static func entitlementName(_ code: String) -> String {
        switch code {
        case "MIXED_PRACTICE_ENTITLEMENT_REQUIRED": return "组卷练习"
        case "HIGH_FREQUENCY_MORE_ROWS_ENTITLEMENT_REQUIRED": return "高频榜完整列表"
        default: return code
        }
    }

    private func subtitle(_ s: BankStatus) -> String {
        if app.sync.isRunning || s.runningSince != nil { return "正在同步（开始于 \(s.runningSince ?? "刚才")）" }
        if let t = s.lastRunAt { return "上次同步 \(t) · \(s.lastRunStatus == "ok" ? "成功" : (s.lastRunStatus ?? ""))" }
        return "还没有同步过"
    }

    private func tile(_ title: String, _ value: String, _ suffix: String, value v: Double, total: Double, color: Color) -> some View {
        GlassCard(tint: color) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.callout).foregroundStyle(color)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(value).font(.system(size: 30, weight: .bold, design: .rounded)).contentTransition(.numericText())
                    Text(suffix).foregroundStyle(.secondary)
                }
                ProgressView(value: min(v, max(total, 1)), total: max(total, 1)).tint(color)
            }
        }
    }

    private func icon(_ k: String) -> String {
        switch k {
        case "new_unit": return "sparkles"
        case "album_changed": return "square.stack.3d.up"
        case "content_changed": return "pencil.line"
        case "unit_removed": return "minus.circle"
        default: return "info.circle"
        }
    }

    private func color(_ k: String) -> Color {
        switch k {
        case "new_unit": return .orange
        case "album_changed": return .indigo
        case "content_changed": return .teal
        case "unit_removed": return .red
        default: return .secondary
        }
    }

    private func label(_ e: SyncEvent) -> String {
        switch e.kind {
        case "new_unit": return "新题入库：\(e.detail ?? "")"
        case "album_changed": return "专辑更新：\(e.detail ?? "")"
        case "content_changed": return "题目内容有修改（\(e.detail ?? "")）"
        case "unit_removed": return "题目下线"
        case "keyword_index_changed": return "题库索引更新，加大当天复核量"
        default: return e.kind
        }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("examDate") private var examDate: Double = 0
    @AppStorage("dailyListening") private var dailyListening = 2
    @AppStorage("dailyReading") private var dailyReading = 2
    @AppStorage("dailyWriting") private var dailyWriting = true
    @AppStorage("dailySpeaking") private var dailySpeaking = false
    @AppStorage("dailyWordMinutes") private var dailyWordMinutes = 6
    @AppStorage("flexibleDailyPlan") private var flexible = true
    @AppStorage("passageFontSize") private var fontSize: Double = 17
    @AppStorage("examStyle") private var examStyle = "cd"
    @AppStorage("listeningStrict") private var strict = true
    @AppStorage("cdFullScreen") private var fullScreen = false
    @AppStorage("candidateID") private var candidateID = "0000 0000 0000"
    @AppStorage("cdTextSize") private var textSize = "m"
    @AppStorage("cdTheme") private var theme = "bw"
    @AppStorage("claudeCommand") private var claudeCommand = ""
    @AppStorage("claudeModel") private var claudeModel = "sonnet"
    @AppStorage("claudeEffort") private var claudeEffort = "low"
    @AppStorage("explanationProvider") private var explanationProvider = TutorProvider.claude
    @AppStorage("diagnosisProvider") private var diagnosisProvider = TutorProvider.claude
    @AppStorage("agyCommand") private var agyCommand = ""
    @AppStorage("agyModel") private var agyModel = ""
    @State private var agyStatus: ClaudeCLI.Status?
    @State private var checkingAgy = false
    @State private var claudeStatus: ClaudeCLI.Status?
    @State private var backups: [Backup.Item] = []
    @State private var backupMessage: String?
    @State private var backingUp = false

    var body: some View {
        Form {
            Section("考试") {
                if examDate > 0 {
                    DatePicker("考试日期", selection: Binding(get: { Date(timeIntervalSince1970: examDate) },
                                                           set: { examDate = $0.timeIntervalSince1970 }), displayedComponents: .date)
                    Button("清除考试日期") { examDate = 0 }
                } else {
                    Button("设置考试日期") { examDate = Date().timeIntervalSince1970 }
                }
            }
            Section("每日计划") {
                Toggle("科研优先", isOn: $flexible)
                Text("科研优先时，按每次空闲的 3–15 分钟安排练习，完成一项就达标。下方篇数保留为选做目标。")
                    .font(.caption).foregroundStyle(.secondary)
                Stepper("听力 \(dailyListening) 篇", value: $dailyListening, in: 0...8)
                Stepper("阅读 \(dailyReading) 篇", value: $dailyReading, in: 0...6)
                Toggle("写作 1 篇", isOn: $dailyWriting)
                Toggle("口语 1 次", isOn: $dailySpeaking)
                WordGoalToggle(minutes: $dailyWordMinutes)
                Text("完成一轮即达标，每天不限轮数。关闭后仍可从单词本自由练习。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("听读优先推荐近 30 天的薄弱题型。今天的临时调整到明天自动恢复为这里的目标。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("机考") {
                Picker("单篇练习的做题界面", selection: $examStyle) {
                    Text("机考仿真").tag("cd")
                    Text("经典（玻璃风格）").tag("classic")
                }
                Toggle("听力严格模式：录音只放一遍，不能暂停", isOn: $strict)
                Toggle("开考时进入全屏", isOn: $fullScreen)
                TextField("考生号（显示在顶栏）", text: $candidateID)
                Picker("机考字号", selection: $textSize) {
                    Text("标准").tag("m"); Text("大").tag("l"); Text("特大").tag("xl")
                }
                Picker("机考配色", selection: $theme) {
                    Text("白底黑字").tag("bw"); Text("黑底白字").tag("wb"); Text("黑底黄字").tag("yb")
                }
            }
            Section("AI 辅导") {
                LabeledContent("复盘讲题") { TutorPicker(selection: $explanationProvider) }
                LabeledContent("弱项提升") { TutorPicker(selection: $diagnosisProvider) }
                ExampleSourcePicker()
                Text("开启背词练习后，所选 CLI 会按批次生成例句，使用对应账号额度。仅发送内置词条、释义和搭配。选「仅本地」可停用。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("可分别选择服务。讲题会发送本篇材料与作答，弱项诊断只发送汇总。各自使用对应 CLI 账号额度。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Antigravity CLI") {
                TextField("命令路径", text: $agyCommand, prompt: Text("agy"))
                    .onChange(of: agyCommand) { agyStatus = nil }
                TextField("模型", text: $agyModel, prompt: Text("留空使用 agy 默认模型"))
                HStack {
                    Text(agyStatus?.detail ?? "首次使用请在终端运行 agy 登录")
                        .foregroundStyle(agyStatus?.loggedIn == true ? Color.correct : .secondary)
                    Spacer()
                    Button(checkingAgy ? "检查中…" : "检查") {
                        checkingAgy = true
                        Task {
                            agyStatus = await TutorProvider.agy.status()
                            checkingAgy = false
                        }
                    }.disabled(checkingAgy)
                }
            }
            Section("Claude CLI · 写作批改及 AI 辅导") {
                TextField("CLI 命令", text: $claudeCommand, prompt: Text(ClaudeCLI.defaultCommand))
                Picker("模型", selection: $claudeModel) {
                    Text("Sonnet").tag("sonnet"); Text("Opus").tag("opus"); Text("Haiku").tag("haiku")
                }
                Picker("思考强度", selection: $claudeEffort) {
                    Text("低（快、省额度）").tag("low"); Text("中").tag("medium"); Text("高").tag("high")
                }
                HStack {
                    Text(claudeStatus?.detail ?? "未检查").foregroundStyle(claudeStatus?.loggedIn == true ? Color.correct : .secondary)
                    Spacer()
                    Button("检查") { Task { claudeStatus = await ClaudeCLI.status() } }
                }
                Text("用本机 Claude CLI 的无头模式回答，不开工具、不加载 MCP 和全局 CLAUDE.md，走 CLI 账号的额度。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            SpeakingSettingsSection()
            Section("学习记录备份") {
                LabeledContent("位置", value: Backup.usesICloud ? "iCloud 云盘 › IELTS Studio 备份" : "文稿 › IELTS Studio 备份")
                LabeledContent("最近一次", value: Backup.lastAt?.formatted(.dateTime.month().day().hour().minute()) ?? "还没有")
                LabeledContent("已保留", value: "\(backups.count) 份（最多 \(Backup.keep) 份）")
                HStack {
                    Button(backingUp ? "备份中…" : "立即备份") {
                        backingUp = true
                        Backup.run { r in
                            backingUp = false
                            switch r {
                            case .success: backupMessage = "已备份"
                            case .failure(let e): backupMessage = "备份失败：\(e.localizedDescription)"
                            }
                            backups = Backup.items()
                        }
                    }
                    .disabled(backingUp)
                    Button("在 Finder 中显示") {
                        try? FileManager.default.createDirectory(at: Backup.folder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(Backup.folder)
                    }
                    if let backupMessage { Text(backupMessage).foregroundStyle(.secondary) }
                }
                Text("做题记录、错题、单词本、笔记、作文和批改都在一个数据库里。每天第一次打开 App 时自动备份，保留最近 \(Backup.keep) 份。恢复：退出 App，删掉数据文件夹里的 study.db、study.db-wal、study.db-shm，再把要恢复的备份改名为 study.db 放进去。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .task { backups = Backup.items() }
            Section("经典界面") {
                Slider(value: $fontSize, in: 13...26, step: 1) { Text("阅读原文字号 \(Int(fontSize))") }
            }
            Section("数据") {
                LabeledContent("数据文件夹", value: Paths.dataDir.path)
                Button("在 Finder 中显示") { NSWorkspace.shared.open(Paths.dataDir) }
                LabeledContent("同步引擎", value: app.sync.scriptInstalled ? "已安装" : "未安装")
                LabeledContent("每日定时同步", value: SyncInstaller.jobInstalled ? "已开启（06:30 / 18:30）" : "未开启")
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 720)
    }
}
