import AVFoundation
import Foundation

/// 听力音频：优先播放本地缓存，没有缓存时边播边下载。
@Observable
final class AudioController {
    var isPlaying = false
    var currentTime: Double = 0
    var duration: Double = 0
    var rate: Float = 1.0
    var isReady = false
    var loopSentence = false
    var errorText: String?
    /// 本段录音已经播完（机考模式据此进入检查时间或下一个 Part）
    var finished = false
    /// 启动参数 -cdMute YES（截图和调试用）时静音
    var volume: Float = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["cdMute"] != nil ? 0 : 1 {
        didSet { player?.volume = volume }
    }
    var onEnded: (() -> Void)?

    private var player: AVPlayer?
    private var observer: Any?
    private var endObserver: NSObjectProtocol?
    private var stopAt: Double?
    private var loopRange: ClosedRange<Double>?

    deinit {
        if let observer { player?.removeTimeObserver(observer) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    func load(remote: URL, cacheKey: String) {
        stop()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        duration = 0
        currentTime = 0
        isReady = false
        finished = false
        stopAt = nil
        loopRange = nil
        let local = Self.localURL(cacheKey)
        let url: URL
        if FileManager.default.fileExists(atPath: local.path) {
            url = local
        } else {
            url = remote
            Self.download(remote, to: local)
        }
        let item = AVPlayerItem(url: url)
        let p = AVPlayer(playerItem: item)
        p.automaticallyWaitsToMinimizeStalling = true
        p.volume = volume
        player = p
        observer = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] t in
            guard let self else { return }
            self.currentTime = t.seconds
            if self.duration <= 0, let d = p.currentItem?.duration.seconds, d.isFinite { self.duration = d; self.isReady = true }
            if let range = self.loopRange, self.loopSentence, t.seconds >= range.upperBound {
                self.seek(to: range.lowerBound)
            } else if let s = self.stopAt, t.seconds >= s {
                self.stopAt = nil
                self.pause()
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            self?.isPlaying = false
            self?.finished = true
            self?.onEnded?()
        }
        Task { @MainActor in
            if let d = try? await item.asset.load(.duration), d.seconds.isFinite {
                self.duration = d.seconds
                self.isReady = true
            }
        }
    }

    static func localURL(_ cacheKey: String) -> URL {
        Paths.audioDir.appendingPathComponent("\(cacheKey).mp3")
    }

    static func isCached(_ cacheKey: String) -> Bool {
        FileManager.default.fileExists(atPath: localURL(cacheKey).path)
    }

    /// 先把音频完整下载到本地（机考模式开考前调用，避免中途卡顿）
    static func prefetch(_ remote: URL, cacheKey: String) async -> Bool {
        let local = localURL(cacheKey)
        if FileManager.default.fileExists(atPath: local.path) { return true }
        guard let (tmp, resp) = try? await URLSession.shared.download(from: remote),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return false }
        try? FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: local)
        return (try? FileManager.default.moveItem(at: tmp, to: local)) != nil
    }

    /// 等到音频可以播放（最多等 timeout 秒）
    func waitUntilReady(timeout: Double = 15) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !isReady && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return isReady
    }

    static func download(_ remote: URL, to local: URL) {
        URLSession.shared.downloadTask(with: remote) { tmp, resp, _ in
            guard let tmp, (resp as? HTTPURLResponse)?.statusCode == 200 else { return }
            try? FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: local)
            try? FileManager.default.moveItem(at: tmp, to: local)
        }.resume()
    }

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        guard let player else { return }
        player.playImmediately(atRate: rate)
        isPlaying = true
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func seek(to seconds: Double) {
        let t = max(0, min(seconds, duration > 0 ? duration : seconds))
        player?.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = t
    }

    func skip(_ delta: Double) { seek(to: currentTime + delta) }

    func setRate(_ r: Float) {
        rate = r
        if isPlaying { player?.rate = r }
    }

    /// 播放一句（或一段）后自动停下
    func play(from start: Double, to end: Double?) {
        seek(to: max(0, start - 0.15))
        stopAt = end.map { $0 + 0.25 }
        loopRange = end.map { max(0, start - 0.15)...($0 + 0.25) }
        play()
    }

    func stop() {
        pause()
        if let observer { player?.removeTimeObserver(observer) }
        observer = nil
        player = nil
    }
}

extension Double {
    var clock: String {
        guard isFinite, self >= 0 else { return "0:00" }
        let s = Int(self.rounded(.down))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
