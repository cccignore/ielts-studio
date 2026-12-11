import SwiftUI

/// 登录题库账号：邮箱验证码（没有账号时自动注册）或密码
struct LoginSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @AppStorage("jiufenLastEmail") private var email = ""
    @AppStorage("jiufenLoginMode") private var mode = "code"
    @State private var code = ""
    @State private var password = ""
    @State private var busy = false
    @State private var sending = false
    @State private var error: String?
    @State private var notice: String?
    @State private var cooldown = 0
    @FocusState private var focus: Field?

    private enum Field { case email, code, password }

    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var emailValid: Bool {
        trimmedEmail.range(of: "^[^@\\s\"\\\\]+@[^@\\s\"\\\\]+\\.[^@\\s\"\\\\]+$", options: .regularExpression) != nil
    }
    private var canLogin: Bool {
        guard emailValid, !busy else { return false }
        return mode == "code" ? code.range(of: "^\\d{6}$", options: .regularExpression) != nil : !password.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "person.crop.circle.badge.checkmark")
                    .font(.system(size: 30)).foregroundStyle(.indigo)
                VStack(alignment: .leading, spacing: 2) {
                    Text("登录题库账号").font(.title3.bold())
                    Text("同步答案和写作题需要登录").font(.callout).foregroundStyle(.secondary)
                }
            }

            Picker("登录方式", selection: $mode) {
                Text("邮箱验证码").tag("code")
                Text("密码").tag("password")
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 10) {
                TextField("邮箱", text: $email)
                    .textContentType(.emailAddress)
                    .focused($focus, equals: .email)
                if mode == "code" {
                    HStack(spacing: 8) {
                        TextField("6 位验证码", text: $code)
                            .textContentType(.oneTimeCode)
                            .focused($focus, equals: .code)
                            .onChange(of: code) { _, v in
                                let digits = String(v.filter(\.isNumber).prefix(6))
                                if digits != v { code = digits }
                            }
                        Button(cooldown > 0 ? "\(cooldown) 秒后重发" : (sending ? "发送中…" : "发送验证码")) { send() }
                            .disabled(!emailValid || cooldown > 0 || sending)
                            .monospacedDigit()
                            .frame(minWidth: 96)
                    }
                } else {
                    SecureField("密码", text: $password)
                        .textContentType(.password)
                        .focused($focus, equals: .password)
                }
            }
            .textFieldStyle(.roundedBorder)
            .controlSize(.large)

            if let error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red).font(.callout)
                    .transition(.opacity)
            } else if let notice {
                Label(notice, systemImage: "envelope.badge")
                    .foregroundStyle(.secondary).font(.callout)
                    .transition(.opacity)
            }

            Text(mode == "code"
                 ? "还没有账号时，用邮箱验证码登录会自动注册。登录凭证保存在本机钥匙串里，只用于同步题库。"
                 : "登录凭证保存在本机钥匙串里，只用于同步题库；App 不保存密码。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(busy ? "登录中…" : "登录") { login() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canLogin)
            }
            .controlSize(.large)
        }
        .padding(26)
        .frame(width: 440)
        .animation(.snappy(duration: 0.2), value: error)
        .animation(.snappy(duration: 0.2), value: notice)
        .onAppear { focus = emailValid ? (mode == "code" ? .code : .password) : .email }
        .onChange(of: mode) { error = nil; notice = nil }
    }

    private func send() {
        let addr = trimmedEmail
        sending = true
        error = nil
        Task {
            do {
                try await app.account.sendCode(email: addr)
                notice = "验证码已发到 \(addr)，几分钟内有效。没收到的话看看垃圾邮件。"
                focus = .code
                startCooldown()
            } catch {
                self.error = error.localizedDescription
            }
            sending = false
        }
    }

    private func startCooldown() {
        cooldown = 60
        Task {
            while cooldown > 0 {
                try? await Task.sleep(for: .seconds(1))
                cooldown -= 1
            }
        }
    }

    private func login() {
        let addr = trimmedEmail
        busy = true
        error = nil
        Task {
            do {
                if mode == "code" {
                    try await app.account.login(email: addr, code: code)
                } else {
                    try await app.account.login(email: addr, password: password)
                }
                password = ""
                // 第一次用：登录后直接开始同步题目和答案
                if app.sync.status.answers == 0 && !app.sync.isRunning && app.sync.status.runningSince == nil {
                    app.sync.run(["sync"])
                }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}

/// 题库同步页顶部的账号卡片
struct AccountCard: View {
    @Environment(AppModel.self) private var app
    @Binding var showLogin: Bool

    var body: some View {
        let account = app.account
        GlassCard(tint: account.signedIn ? .indigo : .orange) {
            HStack(spacing: 14) {
                Image(systemName: account.signedIn ? "person.crop.circle.fill.badge.checkmark" : "person.crop.circle.badge.questionmark")
                    .font(.system(size: 28))
                    .foregroundStyle(account.signedIn ? Color.indigo : .orange)
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title(account)).font(.headline)
                    Text(detail(account)).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        if account.signedIn {
                            Button("切换账号") { showLogin = true }.buttonStyle(.glass)
                            Button("退出登录") { account.logout() }.buttonStyle(.glass)
                        } else {
                            Button { showLogin = true } label: { Label("登录", systemImage: "person.badge.key") }
                                .buttonStyle(.glassProminent)
                        }
                    }
                }
            }
        }
        .animation(.snappy(duration: 0.25), value: account.signedIn)
    }

    private func title(_ a: AccountService) -> String {
        if a.signedIn {
            let who = [a.displayName, a.email].compactMap { $0 }.first { !$0.isEmpty } ?? "已登录"
            return "题库账号：\(who)"
        }
        return a.officialClientFound ? "正在使用桌面客户端的登录" : "还没有登录题库账号"
    }

    private func detail(_ a: AccountService) -> String {
        if a.signedIn {
            if let e = a.email, a.displayName != nil, a.displayName != e { return "\(e) · 答案和写作题用这个账号同步" }
            return "答案和写作题用这个账号同步，登录凭证保存在钥匙串里。"
        }
        return a.officialClientFound
            ? "在这里登录后，同步不再依赖客户端。"
            : "题目和目录不需要登录就能同步；答案和写作题需要登录。"
    }
}
