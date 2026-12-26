import Foundation
import AVFoundation
import Combine

/// 0.8.14：真声音通道（GVA1 48kHz/2ch/16bit 播放 + GVK1 16kHz/mono/16bit 采集）
/// 与 Windows Host 的 AudioStreamer / MicPlayer 直接对接，删除所有「音频通道未实现」假提示。
/// 0.8.22：修复第二次连接闪退——播放链路「先就绪再通知主机」+ feedPcm 加锁丢弃未就绪数据 +
/// stopAll 真正停掉 AVAudioEngine 并释放音频会话，杜绝未 attach 就 scheduleBuffer / 引擎运行中被释放。
final class AudioChannel: ObservableObject {
    @Published var speakerOn = false
    @Published var micOn = false
    @Published var volume: Float = 1.0 {
        didSet { applyVolume() }
    }
    @Published var muted = false {
        didSet { applyVolume() }
    }
    @Published var message = ""

    private weak var engine: SessionEngine?
    private let audioEngine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: false)!
    private let inFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    /// 0.8.22：用递归锁保护 queued / playbackReady / playerAttached，scheduleBuffer 的回调可能同步触发
    private let queueLock = NSRecursiveLock()
    /// 0.8.24：音频资源释放串行队列（不在主线程停 AVAudioEngine）
    private let teardownQueue = DispatchQueue(label: "gvrc.audio.teardown", qos: .userInitiated)
    private var teardownScheduled = false
    private var queued = 0
    private let micLock = NSLock()
    private var micFrame: [UInt8] = []
    private var playerAttached = false
    private var micInstalled = false
    /// 本机播放链路真正就绪（session active + player 已 attach/connect + engine 已 start + player 已 play）
    private var playbackReady = false
    private var tornDown = false

    init(engine: SessionEngine) {
        self.engine = engine
        engine.onAudioPcm = { [weak self] pcm in self?.feedPcm(pcm) }
    }

    deinit {
        // 0.8.24：资源释放已在 stopAll 的后台队列里做过；deinit 不再在主线程同步停引擎，避免死锁/卡死。
        queueLock.lock()
        tornDown = true
        playbackReady = false
        let done = teardownScheduled
        queueLock.unlock()
        if !done {
            if micInstalled {
                audioEngine.inputNode.removeTap(onBus: 0)
                micInstalled = false
            }
        }
    }

    private func applyVolume() {
        queueLock.lock()
        let v: Float = (speakerOn && !muted && playbackReady) ? volume : 0
        if playerAttached { player.volume = v }
        queueLock.unlock()
    }

    // MARK: - 被控端声音 -> 本机扬声器（GVA1）

    func setSpeaker(_ on: Bool) {
        if on {
            // 0.8.22：先把本机播放链路准备好，再通知主机 Audio=true。
            // 顺序反过来时，主机可能在我们 attach/start 之前就推来 GVA1，feedPcm 对未 attach 的 player 调
            // scheduleBuffer 会抛 AVFoundation 异常（NSException 无法 catch → 进程直接闪退）
            guard startPlayback() else { return }
            speakerOn = true
            engine?.setAudio(true)
        } else {
            speakerOn = false
            engine?.setAudio(false)
            stopPlayback()
        }
    }

    @discardableResult
    /// 0.8.30：按当前是否需要麦克风选择音频会话类别。
    /// 之前统一用 .playAndRecord + .voiceChat，会被系统当成「通话」占用音频通道，
    /// 导致其他 App 的音乐被挤到听筒（后台驻留时尤其明显）。
    /// 只听被控端声音时改用 .playback + .mixWithOthers：不抢通道、不影响其他 App 用扬声器放歌；
    /// 开麦时才用 .playAndRecord + .defaultToSpeaker，且不用 voiceChat 模式。
    private func configureSession() throws {
        let sess = AVAudioSession.sharedInstance()
        if micOn {
            try sess.setCategory(.playAndRecord, mode: .default,
                                 options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
            try sess.setActive(true)
            try? sess.overrideOutputAudioPort(.speaker)
        } else {
            try sess.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try sess.setActive(true)
            try? sess.overrideOutputAudioPort(.speaker)
        }
    }

    private func startPlayback() -> Bool {
        var failure: String?
        queueLock.lock()
        if playbackReady {
            queueLock.unlock()
            return true
        }
        do {
            try configureSession()
            if !playerAttached {
                audioEngine.attach(player)
                audioEngine.connect(player, to: audioEngine.mainMixerNode, format: outFormat)
                playerAttached = true
            }
            if !audioEngine.isRunning { try audioEngine.start() }
            player.volume = muted ? 0 : volume
            player.play()
            playbackReady = true
        } catch {
            failure = error.localizedDescription
        }
        queueLock.unlock()
        if let f = failure {
            message = "声音通道启动失败：\(f)"
            stopPlayback()
            speakerOn = false
            engine?.setAudio(false)
            return false
        }
        return true
    }

    private func stopPlayback() {
        queueLock.lock()
        playbackReady = false
        if playerAttached { player.stop() }
        // 0.8.18：AVAudioPlayerNode.stop() 不保证为每个已排队的 buffer 回调 completionHandler，
        // 不清零 queued 会导致下次开播时残留计数提前触发 120 包丢弃，声音静默
        queued = 0
        if playerAttached { player.volume = 0 }
        queueLock.unlock()
    }

    /// 0.8.18：会话重连后 Host 新会话 AudioOn/MicOn 复位为 false，
    /// 本地播放/采集节点照旧运行，但必须按当前 UI 开关状态无条件重发 Audio=31 / Mic=36。
    func resendToHost() {
        engine?.setAudio(speakerOn)
        engine?.setMic(micOn)
    }

    /// GVA1 解包后的 48kHz/2ch/16bit 交错 PCM（通常 960 字节 = 5ms）。
    func feedPcm(_ pcm: [UInt8]) {
        guard pcm.count >= 4 else { return }
        let frames = pcm.count / 4
        guard let buf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(frames)) else { return }
        buf.frameLength = AVAudioFrameCount(frames)
        guard let left = buf.floatChannelData?[0], let right = buf.floatChannelData?[1] else { return }
        pcm.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let s = base.assumingMemoryBound(to: Int16.self)
            for i in 0..<frames {
                left[i] = Float(s[i * 2]) / 32768.0
                right[i] = Float(s[i * 2 + 1]) / 32768.0
            }
        }
        // 0.8.22：就绪判断与 scheduleBuffer 在同一把锁内完成；未就绪直接丢包。
        // UDP 线程可能在任意时刻收到 GVA1（主机回包、重连重发），必须确保 player 已 attach 且 engine 在跑。
        queueLock.lock()
        if tornDown || !playbackReady || !speakerOn || muted || !playerAttached {
            queueLock.unlock()
            return
        }
        // 积压超过 120 包（600ms）时丢弃新包，避免声音延迟越积越大
        if queued >= 120 {
            queueLock.unlock()
            return
        }
        queued += 1
        player.scheduleBuffer(buf, at: nil, options: [], completionHandler: { [weak self] in
            guard let self = self else { return }
            self.queueLock.lock()
            self.queued = max(0, self.queued - 1)
            self.queueLock.unlock()
        })
        if !player.isPlaying { player.play() }
        queueLock.unlock()
    }

    // MARK: - 本机麦克风 -> 被控端扬声器（GVK1）

    func setMic(_ on: Bool) {
        micOn = on
        engine?.setMic(on)
        // 0.8.32：AVAudioEngine / AVAudioSession 的切换一律放到串行后台队列，禁止在主线程同步 start/pause/改类别，
        // 否则切前后台或开关麦时主线程会被音频 IO 卡住甚至闪退。之前 0.8.30 在这里同步调用导致卡顿回归。
        if on {
            if speakerOn {
                teardownQueue.async { [weak self] in
                    guard let self = self, !self.tornDown else { return }
                    do {
                        try self.configureSession()
                        if !self.audioEngine.isRunning { try self.audioEngine.start() }
                        DispatchQueue.main.async { self.requestMic() }
                    } catch {
                        DispatchQueue.main.async { self.message = "音频通道切换失败：\(error.localizedDescription)" }
                    }
                }
            } else {
                requestMic()
            }
        } else {
            teardownQueue.async { [weak self] in
                guard let self = self else { return }
                self.removeMicTap()
                guard self.speakerOn, !self.tornDown else { return }
                do {
                    try self.configureSession()
                    if !self.audioEngine.isRunning { try self.audioEngine.start() }
                } catch {
                    DispatchQueue.main.async { self.message = "音频通道切换失败：\(error.localizedDescription)" }
                }
            }
        }
    }

    /// 0.8.30：切到后台时释放音频会话，避免占着音频通道把其他 App 的歌声挤到听筒。
    /// 0.8.32：真正的 pause / setActive(false) 放到后台串行队列，主线程只改状态，避免切后台卡死。
    func suspendForBackground() {
        queueLock.lock()
        playbackReady = false
        queued = 0
        if playerAttached { player.stop(); player.volume = 0 }
        queueLock.unlock()
        teardownQueue.async { [weak self] in
            guard let self = self else { return }
            self.removeMicTap()
            self.queueLock.lock()
            if self.playerAttached { self.player.stop(); self.player.volume = 0 }
            let running = self.audioEngine.isRunning
            self.queueLock.unlock()
            if running { self.audioEngine.pause() }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// 0.8.30：回到前台恢复声音通道（与重连后的 resendToHost 配套）。
    /// 0.8.32：恢复操作同样放到后台队列执行，主线程不再直接操作 AVAudioEngine。
    func resumeAfterForeground() {
        guard speakerOn || micOn else { return }
        teardownQueue.async { [weak self] in
            guard let self = self, !self.tornDown else { return }
            do {
                try self.configureSession()
                self.queueLock.lock()
                let needRun = self.speakerOn || self.micInstalled
                if needRun && !self.audioEngine.isRunning { try self.audioEngine.start() }
                if self.speakerOn {
                    self.playbackReady = true
                    self.queued = 0
                    self.player.volume = self.muted ? 0 : self.volume
                }
                self.queueLock.unlock()
                if self.speakerOn && !self.player.isPlaying { self.player.play() }
                DispatchQueue.main.async {
                    if self.micOn && !self.micInstalled { self.requestMic() }
                    self.resendToHost()
                }
            } catch {
                DispatchQueue.main.async { self.message = "音频恢复失败：\(error.localizedDescription)" }
            }
        }
    }

    private func requestMic() {
        let sess = AVAudioSession.sharedInstance()
        if sess.recordPermission == .granted {
            installMicTap()
            return
        }
        sess.requestRecordPermission { [weak self] granted in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if !granted {
                    self.micOn = false
                    self.engine?.setMic(false)
                    self.message = "未授予麦克风权限，无法向被控端传声"
                } else {
                    self.installMicTap()
                }
            }
        }
    }

    private func installMicTap() {
        guard !micInstalled, !tornDown else { return }
        let input = audioEngine.inputNode
        let tapFormat = input.inputFormat(forBus: 0)
        guard tapFormat.sampleRate > 0, tapFormat.channelCount > 0,
              let converter = AVAudioConverter(from: tapFormat, to: inFormat) else {
            message = "麦克风格式转换不可用"
            micOn = false; engine?.setMic(false)
            return
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: tapFormat) { [weak self] buffer, _ in
            guard let self = self, self.micOn else { return }
            let cap = AVAudioFrameCount(1024)
            guard let out = AVAudioPCMBuffer(pcmFormat: self.inFormat, frameCapacity: cap) else { return }
            var err: NSError?
            converter.convert(to: out, error: &err) { _, status in
                status.pointee = AVAudioConverterInputStatus.haveData
                return buffer
            }
            if err != nil { return }
            guard let ch = out.int16ChannelData else { return }
            let count = Int(out.frameLength) * MemoryLayout<Int16>.size
            let bytes = Array(UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength)))
                .withUnsafeBytes { Array($0) }
            guard bytes.count == count else { return }
            self.micLock.lock()
            self.micFrame.append(contentsOf: bytes)
            var framesToSend: [[UInt8]] = []
            while self.micFrame.count >= 640 {
                framesToSend.append(Array(self.micFrame.prefix(640)))
                self.micFrame.removeFirst(640)
            }
            self.micLock.unlock()
            for f in framesToSend { self.engine?.sendMicPcm(f) }
        }
        do {
            if !audioEngine.isRunning { try audioEngine.start() }
            micInstalled = true
        } catch {
            message = "麦克风启动失败：\(error.localizedDescription)"
            micOn = false
            engine?.setMic(false)
        }
    }

    private func removeMicTap() {
        if micInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            micInstalled = false
        }
        micLock.lock(); micFrame.removeAll(); micLock.unlock()
    }

    /// 0.8.24：退出会话时调用（可重复调用）。只在本线程同步改状态，真正的 engine.stop / setActive(false)
    /// 放到后台串行队列执行——之前在 SwiftUI onDisappear 主线程同步停 AVAudioEngine，
    /// 若音频 IO 线程正卡在写包/锁上会把主线程一起卡死（点返回后整个界面冻住）。
    func stopAll() {
        engine?.setAudio(false)
        engine?.setMic(false)
        queueLock.lock()
        let first = !teardownScheduled
        teardownScheduled = true
        tornDown = true
        playbackReady = false
        queued = 0
        queueLock.unlock()
        guard first else { return }
        teardownQueue.async { [self] in
            removeMicTap()
            queueLock.lock()
            queued = 0
            if playerAttached { player.stop(); player.volume = 0 }
            let attached = playerAttached
            let running = audioEngine.isRunning
            playerAttached = false
            queueLock.unlock()
            if attached {
                audioEngine.disconnectNodeOutput(player)
                audioEngine.detach(player)
            }
            if running || attached {
                audioEngine.stop()
                audioEngine.reset()
            }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// 0.8.22：只清理本机音频资源，不回调 engine（deinit 里安全）。
    private func teardownLocalAudio() {
        queueLock.lock()
        tornDown = true
        playbackReady = false
        queued = 0
        player.stop()
        let attached = playerAttached
        let running = audioEngine.isRunning
        queueLock.unlock()
        if attached {
            audioEngine.disconnectNodeOutput(player)
            audioEngine.detach(player)
        }
        if running || attached {
            audioEngine.stop()
            audioEngine.reset()
        }
        queueLock.lock()
        playerAttached = false
        queueLock.unlock()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}