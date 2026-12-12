import SwiftUI

/// 设置里的「AI 口语」：Gemini API key（存钥匙串）、模型和考官声音
struct SpeakingSettingsSection: View {
    @AppStorage("speakingLiveModel") private var liveModel = ""
    @AppStorage("speakingGraderModel") private var graderModel = ""
    @AppStorage("speakingVoice") private var voice = ""
    @AppStorage("speakingLiveModelAuto") private var liveAuto = ""
    @AppStorage("speakingGraderModelAuto") private var graderAuto = ""
    @State private var keyInput = ""
    @State private var hasKey: Bool?
    @State private var message: String?
    @State private var checking = false

    var body: some View {
        Section("AI 口语（Gemini）") {
            HStack {
                SecureField("API key", text: $keyInput, prompt: Text(hasKey == true ? "已保存在钥匙串里，粘贴新的可替换" : "粘贴 Google AI Studio 生成的 key"))
                Button("保存") { save() }
                    .disabled(keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if hasKey == true {
                    Button("删除", role: .destructive) { remove() }
                }
            }
            HStack {
                Text(message ?? (hasKey == true ? "已保存" : "未填写"))
                    .foregroundStyle(hasKey == true ? Color.correct : .secondary)
                    .lineLimit(2)
                Spacer()
                Button(checking ? "检查中…" : "检查") { check() }
                    .disabled(hasKey != true || checking)
            }
            TextField("实时对话模型", text: $liveModel, prompt: Text(liveAuto.isEmpty ? Gemini.defaultLiveModel : "\(liveAuto)（自动）"))
            TextField("批改模型", text: $graderModel, prompt: Text(graderAuto.isEmpty ? "检查后自动选择" : "\(graderAuto)（自动）"))
            TextField("考官声音", text: $voice, prompt: Text("默认"))
            Text("key 存在本机钥匙串里，只发给 Google 的 Gemini 接口。订阅了 Google AI Pro 或 Ultra 的话，先在 Google 开发者计划里领取每月附带的 Google Cloud 额度，再在 Google AI Studio 用关联了这份额度的项目生成 key。模型留空时自动选择；考官声音可以填 Gemini 的预设声音名，比如 Kore、Puck。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task { refresh() }
    }

    private func refresh() {
        DispatchQueue.global(qos: .userInitiated).async {
            let has = Keychain.gemini.exists()
            DispatchQueue.main.async { hasKey = has }
        }
    }

    private func save() {
        let k = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        keyInput = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = Keychain.gemini.save(account: "gemini-api-key", secret: k)
            DispatchQueue.main.async {
                hasKey = ok
                message = ok ? "已保存，正在检查…" : "没能写入钥匙串，请确认 key 里没有引号或换行"
                if ok { check() }
            }
        }
    }

    private func remove() {
        DispatchQueue.global(qos: .userInitiated).async {
            Keychain.gemini.delete()
            DispatchQueue.main.async { hasKey = false; message = "已删除" }
        }
    }

    private func check() {
        checking = true
        Task {
            guard let key = await Task.detached(operation: { Gemini.key() }).value else {
                checking = false
                message = "钥匙串里没有 key"
                return
            }
            do {
                message = try await SpeakingSettings.detect(key: key)
            } catch {
                message = error.localizedDescription
            }
            checking = false
        }
    }
}
