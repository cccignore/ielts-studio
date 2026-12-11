import Foundation

/// 同步引擎随 App 一起打包。启动时把它装到数据文件夹，并按设置装好每天的定时任务（launchd）。
enum SyncInstaller {
    static let label = "local.ieltsstudio.sync"
    static let autoSyncKey = "autoSyncEnabled"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var bundledScript: URL? { Bundle.main.url(forResource: "ieltsync", withExtension: "py") }

    static var autoSyncEnabled: Bool {
        UserDefaults.standard.object(forKey: autoSyncKey) as? Bool ?? true
    }

    static var jobInstalled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    /// 启动时在后台调用
    static func ensure() {
        installScriptIfNeeded()
        if autoSyncEnabled { installJob() }
    }

    /// App 自带的同步脚本比已装的新（内容不同）时覆盖
    static func installScriptIfNeeded() {
        guard let src = bundledScript, let new = try? Data(contentsOf: src) else { return }
        let dst = Paths.syncScript
        if (try? Data(contentsOf: dst)) == new { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.createDirectory(at: Paths.syncLog.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? new.write(to: dst, options: .atomic)
    }

    /// 与 scripts/install_sync.sh 生成的内容一致：每天 06:30 和 18:30 各跑一次 daily
    static func plistText() -> String {
        let data = Paths.dataDir.path
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Label</key><string>\(label)</string>
          <key>ProgramArguments</key>
          <array>
            <string>/usr/bin/python3</string>
            <string>-I</string>
            <string>\(data)/sync/ieltsync.py</string>
            <string>daily</string>
          </array>
          <key>StartCalendarInterval</key>
          <array>
            <dict><key>Hour</key><integer>6</integer><key>Minute</key><integer>30</integer></dict>
            <dict><key>Hour</key><integer>18</integer><key>Minute</key><integer>30</integer></dict>
          </array>
          <key>ProcessType</key><string>Background</string>
          <key>LowPriorityIO</key><true/>
          <key>Nice</key><integer>10</integer>
          <key>StandardOutPath</key><string>\(data)/logs/launchd.out.log</string>
          <key>StandardErrorPath</key><string>\(data)/logs/launchd.err.log</string>
        </dict>
        </plist>

        """
    }

    /// 定时任务不存在或内容过时才重装；内容相同时什么也不做，不会打断正在跑的同步
    @discardableResult
    static func installJob() -> Bool {
        let text = plistText()
        if (try? String(contentsOf: plistURL, encoding: .utf8)) == text { return true }
        let fm = FileManager.default
        try? fm.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.createDirectory(at: Paths.syncLog.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? text.write(to: plistURL, atomically: true, encoding: .utf8)) != nil else { return false }
        launchctl(["bootout", "gui/\(getuid())/\(label)"])
        return launchctl(["bootstrap", "gui/\(getuid())", plistURL.path]) == 0
    }

    static func removeJob() {
        launchctl(["bootout", "gui/\(getuid())/\(label)"])
        try? FileManager.default.removeItem(at: plistURL)
    }

    @discardableResult
    private static func launchctl(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}
