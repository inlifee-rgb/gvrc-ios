import Foundation
import AVFoundation
import Combine

/// 0.8.14：真声音通道（GVA1 48kHz/2ch/16bit 播放 + GVK1 16kHz/mono/16bit 采集）
/// 与 Windows Host 的 AudioStreamer / MicPlayer 直接对接，删除所有「音频通道未实现」假提示。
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
    private let queueLock = NSLock()
    private var queued = 0
    private let micLock = NSLock()
    private var micFrame: [UInt8] = []
    private var playerAttached = false
    private var micInstalled = false

    init(engine: SessionEngine) {
        self.engine = engine
        engine.onAudioPcm = { [weak self] pcm in self?.feedPcm(pcm) }
    }

    deinit {
        stopAll()
    }

    private func applyVolume() {
        player.volume = (speakerOn && !muted) ? volume : 0
    }

    // MARK: - 被控端声音 -> 本机扬声器（GVA1）

    func setSpeaker(_ on: Bool) {
        speakerOn = on
        engine?.setAudio(on)
        if on { startPlayback() } else { stopPlayback() }
    }

    private func startPlayback() {
        let sess = AVAudioSession.sharedInstance()
        do {
            try sess.setCategory(.playAndRecord, mode: .voiceChat,
                                 options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
            try sess.setActive(true)
            if !playerAttached {
                audioEngine.attach(player)
                audioEngine.connect(player, to: audioEngine.mainMixerNode, format: outFormat)
                playerAttached = true
            }
            if !audioEngine.isRunning { try audioEngine.start() }
            player.play()
            applyVolume()
        } catch {
            message = "声音通道启动失败：\(error.localizedDescription)"
            speakerOn = false
            engine?.setAudio(false)
        }
    }

    private func stopPlayback() {
        if playerAttached { player.stop() }
        // 0.8.18：AVAudioPlayerNode.stop() 不保证为每个已排队的 buffer 回调 completionHandler，
        // 不清零 queued 会导致下次开播时残留计数提前触发 120 包丢弃，声音静默
        queueLock.lock(); queued = 0; queueLock.unlock()
        applyVolume()
    }

    /// 0.8.18：会话重连后 Host 新会话 AudioOn/MicOn 复位为 false，
    /// 本地播放/采集节点照旧运行，但必须按当前 UI 开关状态无条件重发 Audio=31 / Mic=36。
    func resendToHost() {
        engine?.setAudio(speakerOn)
        engine?.setMic(micOn)
    }

    /// GVA1 解包后的 48kHz/2ch/16bit 交错 PCM（通常 960 字节 = 5ms）。
    func feedPcm(_ pcm: [UInt8]) {
        guard speakerOn, !muted, pcm.count >= 4 else { return }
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
        // 积压超过 120 包（600ms）时丢弃新包，避免声音延迟越积越大
        queueLock.lock()
        queued += 1
        let drop = queued > 120
        queueLock.unlock()
        if drop { return }
        player.scheduleBuffer(buf, at: nil, options: [], completionHandler: { [weak self] in
            guard let self = self else { return }
            self.queueLock.lock()
            self.queued = max(0, self.queued - 1)
            self.queueLock.unlock()
        })
        if !player.isPlaying { player.play() }
    }

    // MARK: - 本机麦克风 -> 被控端扬声器（GVK1）

    func setMic(_ on: Bool) {
        micOn = on
        engine?.setMic(on)
        if on { requestMic() } else { removeMicTap() }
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
        guard !micInstalled else { return }
        let input = audioEngine.inputNode
        let tapFormat = input.inputFormat(forBus: 0)
        guard let converter = AVAudioConverter(from: tapFormat, to: inFormat) else {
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

    func stopAll() {
        removeMicTap()
        stopPlayback()
        engine?.setAudio(false)
        engine?.setMic(false)
    }
}
