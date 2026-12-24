import AVFoundation
import Observation

/// 启停音频会话会阻塞线程，全部放在主线程之外。
private actor AudioCapture {
    private var recorder: AVAudioRecorder?

    #if DEBUG
    /// 界面测试用示例录音代替麦克风，模拟器不一定能录音。
    private let sample = UserDefaults.standard.bool(forKey: "voiceSample")
    private var sampleStart: Date?
    #endif

    func start(_ file: URL) throws {
        #if DEBUG
        if sample {
            let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000)!
            buffer.frameLength = 16_000
            try AVAudioFile(forWriting: file, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true).write(from: buffer)
            sampleStart = .now
            return
        }
        #endif
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)
        // 接口文档没有列出支持的格式，用最通用的 16 kHz 单声道 WAV；5 分钟约 10 MB。
        let r = try AVAudioRecorder(url: file, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ])
        r.isMeteringEnabled = true
        guard r.record() else { throw APIError.message("麦克风不可用") }
        recorder = r
    }

    /// 已录时长与音量；录音已停（如来电）时为 nil。
    func meter() -> (time: TimeInterval, level: Double)? {
        #if DEBUG
        if let sampleStart { return (Date.now.timeIntervalSince(sampleStart), 0.5) }
        #endif
        guard let r = recorder, r.isRecording else { return nil }
        r.updateMeters()
        return (r.currentTime, max(0, min(1, (Double(r.averagePower(forChannel: 0)) + 50) / 45)))
    }

    /// 只停对应的那次录音，迟到的停止不会影响新开始的录音。
    func stop(_ file: URL) {
        #if DEBUG
        if sample { sampleStart = nil; return }
        #endif
        guard recorder == nil || recorder?.url == file else { return }
        recorder?.stop()
        recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// 录音并转成文字。转写失败时保留录音，可以重试。
@MainActor @Observable
final class VoiceInput {
    enum Phase: Equatable { case idle, starting, recording, transcribing, failed(String) }
    static let limit: TimeInterval = 5 * 60

    private(set) var phase: Phase = .idle
    private(set) var elapsed: TimeInterval = 0
    /// 0...1 的音量。
    private(set) var level: Double = 0
    var isActive: Bool { phase != .idle }

    @ObservationIgnored private let capture = AudioCapture()
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var api: APIClient?
    @ObservationIgnored private var deliver: (String) -> Void = { _ in }
    @ObservationIgnored private var file = URL.temporaryDirectory

    /// 返回 nil 表示已开始（或被取消），否则是失败原因。
    func start(api: APIClient, deliver: @escaping (String) -> Void) async -> String? {
        guard phase == .idle else { return nil }
        phase = .starting
        let file = URL.temporaryDirectory.appending(path: "voice-\(UUID().uuidString).wav")
        self.file = file
        elapsed = 0
        level = 0
        guard await AVAudioApplication.requestRecordPermission() else {
            phase = .idle
            return "没有麦克风权限，请在系统设置的 QwenPaw 里打开“麦克风”"
        }
        guard phase == .starting, self.file == file else { return nil }
        do { try await capture.start(file) } catch {
            await capture.stop(file)
            if phase == .starting, self.file == file { phase = .idle }
            return "无法开始录音：" + error.userMessage
        }
        // 启动期间用户点了取消。
        guard phase == .starting, self.file == file else { await capture.stop(file); Self.remove(file); return nil }
        self.deliver = deliver
        self.api = api
        phase = .recording
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled, self.phase == .recording else { return }
                let now = await self.capture.meter()
                guard !Task.isCancelled, self.phase == .recording else { return }
                // 来电等情况会让系统停掉录音，已录的部分照常转写。
                guard let now, now.time < Self.limit else { self.finish(); return }
                (self.elapsed, self.level) = now
            }
        }
        return nil
    }

    func finish() {
        guard phase == .recording else { return }
        ticker?.cancel()
        if elapsed < 0.4 { cancel() } else { transcribe(stopping: true) }
    }

    func transcribe(stopping: Bool = false) {
        phase = .transcribing
        let file = file, model = Preferences.asrModel
        work = Task {
            if stopping { await capture.stop(file) } // 停止后文件才写完整。
            guard !Task.isCancelled else { return }
            do {
                let data = try await Task.detached { try Data(contentsOf: file) }.value
                let text: String
                if let key = Transcriber.key { text = try await Transcriber.transcribe(data, model: model, key: key) }
                else if let api { text = try await api.transcribe(data) }
                else { return }
                guard !Task.isCancelled else { return }
                deliver(text)
                reset()
            } catch {
                if !Task.isCancelled, !error.isCancellation { phase = .failed(error.userMessage) }
            }
        }
    }

    func cancel() {
        guard isActive else { return }
        let live = phase == .recording
        work?.cancel()
        ticker?.cancel()
        reset()
        if live { Task { [capture, file] in await capture.stop(file); Self.remove(file) } }
    }

    private func reset() {
        work = nil
        deliver = { _ in }
        phase = .idle
        Self.remove(file)
    }

    private nonisolated static func remove(_ file: URL) { try? FileManager.default.removeItem(at: file) }
}
