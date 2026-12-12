import AVFoundation

/// 口语对话的声音：麦克风转成 16 kHz 单声道 16 位 PCM 发给模型，同时存一份 m4a 录音；
/// 模型返回的 24 kHz 16 位 PCM 排队播放。
/// 默认开启系统的回声消除，外放时考官的声音不会被当成你在说话，你也可以随时打断考官；
/// 开不了回声消除时，考官说话期间暂停上传。
final class SpeakingAudio {
    /// 约 100 毫秒一段，在音频线程上回调
    var onChunk: ((Data) -> Void)?
    /// 测试用：不碰麦克风，送入合成的安静底噪；同时把考官声音静音
    var fakeInput = false

    private(set) var echoCancel = false
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24000, channels: 1, interleaved: false)!
    private let sendFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    private var file: AVAudioFile?
    private var fakeTimer: DispatchSourceTimer?
    private let lock = NSLock()
    private var pending = 0
    private var lastPlayEnd = Date.distantPast
    private var inLevel: Float = 0
    private var outLevel: Float = 0
    private var running = false

    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    func start(recordTo url: URL?) throws {
        if !fakeInput {
            do {
                try engine.inputNode.setVoiceProcessingEnabled(true)
                echoCancel = true
            } catch {
                echoCancel = false
            }
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outFormat)
        if fakeInput { player.volume = 0 }
        if let url {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            file = try? AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000,
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
        }
        if !fakeInput {
            let input = engine.inputNode
            let inFormat = input.outputFormat(forBus: 0)
            guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else { throw Failure(message: "没有找到可用的麦克风。") }
            converter = AVAudioConverter(from: inFormat, to: sendFormat)
            converter?.downmix = true
            input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(inFormat.sampleRate / 10), format: inFormat) { [weak self] buf, _ in
                self?.convert(buf)
            }
        }
        engine.prepare()
        try engine.start()
        player.play()
        running = true
        if fakeInput { startFake() }
    }

    func stop() {
        guard running else { return }
        running = false
        fakeTimer?.cancel()
        fakeTimer = nil
        if !fakeInput { engine.inputNode.removeTap(onBus: 0) }
        player.stop()
        engine.stop()
        lock.lock()
        file?.close()
        file = nil
        lock.unlock()
    }

    // MARK: 采集

    private func convert(_ buf: AVAudioPCMBuffer) {
        guard let converter else { return }
        let cap = AVAudioFrameCount(Double(buf.frameLength) * sendFormat.sampleRate / buf.format.sampleRate + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: sendFormat, frameCapacity: cap) else { return }
        var given = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buf
        }
        if error == nil, out.frameLength > 0 { deliver(out) }
    }

    private func deliver(_ out: AVAudioPCMBuffer) {
        lock.lock()
        try? file?.write(from: out)
        lock.unlock()
        let n = Int(out.frameLength)
        guard n > 0, let p = out.floatChannelData?[0] else { return }
        var sum: Float = 0
        var data = Data(count: n * 2)
        data.withUnsafeMutableBytes { raw in
            let d = raw.bindMemory(to: Int16.self)
            for i in 0..<n {
                let v = max(-1, min(1, p[i]))
                sum += v * v
                d[i] = Int16(v * 32767).littleEndian
            }
        }
        lock.lock()
        inLevel = (sum / Float(n)).squareRoot()
        lock.unlock()
        if !echoCancel && !fakeInput && examinerSpeaking { return }
        onChunk?(data)
    }

    private func startFake() {
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "speaking.fakeMic"))
        var phase: Float = 0
        t.schedule(deadline: .now(), repeating: .milliseconds(100))
        t.setEventHandler { [weak self] in
            guard let self, let buf = AVAudioPCMBuffer(pcmFormat: self.sendFormat, frameCapacity: 1600) else { return }
            buf.frameLength = 1600
            let p = buf.floatChannelData![0]
            self.lock.lock()
            let speech = Array(self.fakeSpeech.prefix(1600))
            self.fakeSpeech.removeFirst(speech.count)
            self.lock.unlock()
            for i in 0..<1600 {
                phase += 2 * .pi * 220 / 16000
                p[i] = (i < speech.count ? speech[i] : 0) + 0.002 * sin(phase) + Float.random(in: -0.001...0.001)
            }
            self.deliver(buf)
        }
        t.resume()
        fakeTimer = t
    }

    /// 测试用：把一段录好的回答当作麦克风输入送出去（只在 fakeInput 时有效）
    private var fakeSpeech: [Float] = []

    var fakeSpeaking: Bool {
        lock.lock(); defer { lock.unlock() }
        return !fakeSpeech.isEmpty
    }

    func speakFake(contentsOf url: URL) {
        guard fakeInput, let f = try? AVAudioFile(forReading: url),
              let src = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
              (try? f.read(into: src)) != nil,
              let conv = AVAudioConverter(from: f.processingFormat, to: sendFormat) else { return }
        conv.downmix = true
        let cap = AVAudioFrameCount(Double(src.frameLength) * sendFormat.sampleRate / f.processingFormat.sampleRate + 1024)
        guard let out = AVAudioPCMBuffer(pcmFormat: sendFormat, frameCapacity: cap) else { return }
        var given = false
        conv.convert(to: out, error: nil) { _, status in
            if given { status.pointee = .endOfStream; return nil }
            given = true
            status.pointee = .haveData
            return src
        }
        let samples = Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
        lock.lock()
        fakeSpeech += samples + [Float](repeating: 0, count: 16000)   // 答完留 1 秒停顿
        lock.unlock()
    }

    // MARK: 播放

    /// 模型返回的一段 24 kHz 16 位小端 PCM
    func play(pcm16 data: Data) {
        let n = data.count / 2
        guard running, n > 0, let buf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(n)) else { return }
        buf.frameLength = AVAudioFrameCount(n)
        let dst = buf.floatChannelData![0]
        var sum: Float = 0
        data.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for i in 0..<n {
                let v = Float(Int16(littleEndian: s[i])) / 32768
                dst[i] = v
                sum += v * v
            }
        }
        lock.lock()
        pending += 1
        outLevel = (sum / Float(n)).squareRoot()
        lock.unlock()
        player.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            self.pending = max(0, self.pending - 1)
            if self.pending == 0 { self.lastPlayEnd = Date(); self.outLevel = 0 }
            self.lock.unlock()
        }
    }

    /// 被打断时清掉还没播的考官语音
    func flush() {
        guard running else { return }
        player.stop()
        lock.lock()
        pending = 0
        outLevel = 0
        lastPlayEnd = Date()
        lock.unlock()
        player.play()
    }

    /// 考官正在说话（含说完后的 0.3 秒）
    var examinerSpeaking: Bool {
        lock.lock(); defer { lock.unlock() }
        return pending > 0 || Date().timeIntervalSince(lastPlayEnd) < 0.3
    }

    var levels: (input: Float, output: Float) {
        lock.lock(); defer { lock.unlock() }
        return (inLevel, pending > 0 ? outLevel : 0)
    }
}
