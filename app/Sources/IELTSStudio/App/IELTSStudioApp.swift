import AppKit
import SwiftUI

@main
struct IELTSStudioApp: App {
    @State private var model = AppModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("IELTS Studio", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 1040, minHeight: 680)
        }
        .defaultSize(width: 1320, height: 860)
        .commands {
            CommandMenu("题库") {
                Button("立即同步") { model.sync.run(["sync"]) }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(model.sync.isRunning)
                Divider()
                Button("在 Finder 中显示数据文件夹") { NSWorkspace.shared.open(Paths.dataDir) }
            }
            CommandGroup(after: .sidebar) {
                ForEach(Array(SidebarItem.allCases.prefix(9).enumerated()), id: \.element) { i, item in
                    Button(item.title) { model.selection = item }
                        .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                }
            }
        }

        WindowGroup("做题", id: "exam", for: String.self) { $value in
            if let value {
                TestContainer(value: value)
                    .environment(model)
                    .frame(minWidth: 980, minHeight: 640)
            }
        }
        // 做到一半的题不跨启动恢复（计时和作答都不保存），下次从题库重新打开
        .restorationBehavior(.disabled)
        .defaultSize(width: 1400, height: 900)
        .windowToolbarStyle(.unified)

        WindowGroup("新题复测", id: "retest", for: RetestSpec.self) { $spec in
            if let spec {
                RetestView(spec: spec).environment(model).frame(minWidth: 980, minHeight: 640)
            }
        }
        .restorationBehavior(.disabled)
        .defaultSize(width: 1320, height: 860)
        .windowToolbarStyle(.unified)

        WindowGroup("写作", id: "writing", for: String.self) { $value in
            if let value {
                WritingTestView(value: value)
                    .environment(model)
                    .frame(minWidth: 960, minHeight: 640)
            }
        }
        .restorationBehavior(.disabled)
        .defaultSize(width: 1320, height: 880)
        .windowToolbarStyle(.unified)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
