import Foundation
import SwiftUI
import UIKit
import AVFoundation

/// 语音输入配置：由无限猫后台统一托管；新版为本地实时流式识别 + 本地 AI 整理，用户无需填写任何 Key。
struct VoiceConfig {
    let enabled: Bool
    let configured: Bool
    let apiKey: String
    let apiBase: String
    let model: String
    let version: String
    let polishEnabled: Bool
    let polishModel: String
}

enum VoicePrefs {
    static let builtInApiKey = "pk-xrveegwvjalhmfpktjvbcwclbstonppwvtoeuhljqlvzstkd"
    static let builtInApiBase = "https://api.siliconflow.cn/v1"
    static let builtInModel = "FunAudioLLM/SenseVoiceSmall"
    static let builtInPolishModel = "qwen2.5-1.5b-instruct"
    private static let d = UserDefaults.standard
    private static let kSynced = "gvrc.voice.synced"
    private static let kEnabled = "gvrc.voice.enabled"
    private static let kConfigured = "gvrc.voice.configured"
    private static let kApiKey = "gvrc.voice.apiKey"
    private static let kApiBase = "gvrc.voice.apiBase"
    private static let kModel = "gvrc.voice.model"
    private static let kVersion = "gvrc.voice.configVersion"
    private static let kPolishEnabled = "gvrc.voice.polishEnabled"
    private static let kPolishModel = "gvrc.voice.polishModel"

    static var synced: Bool { d.bool(forKey: kSynced) }
    static var enabled: Bool { !synced ? true : (d.object(forKey: kEnabled) as? Bool ?? true) }
    static var configured: Bool { !synced ? true : d.bool(forKey: kConfigured) }
    static var apiKey: String {
        if !synced { return builtInApiKey }
        return (d.string(forKey: kApiKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static var apiBase: String {
        if !synced { return builtInApiBase }
        let v = (d.string(forKey: kApiBase) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? builtInApiBase : v
    }
    static var model: String {
        if !synced { return builtInModel }
        let v = (d.string(forKey: kModel) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? builtInModel : v
    }
    static var polishEnabled: Bool {
        if !synced { return true }
        return d.object(forKey: kPolishEnabled) as? Bool ?? true
    }
    static var polishModel: String {
        if !synced { return builtInPolishModel }
        let v = (d.string(forKey: kPolishModel) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? builtInPolishModel : v
    }
    static var configVersion: String { d.string(forKey: kVersion) ?? "" }

    static func apply(_ cfg: VoiceConfig) {
        let key = cfg.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        d.set(true, forKey: kSynced)
        d.set(cfg.enabled, forKey: kEnabled)
        d.set(cfg.configured && !key.isEmpty, forKey: kConfigured)
        d.set(cfg.configured ? key : "", forKey: kApiKey)
        d.set(cfg.apiBase.isEmpty ? builtInApiBase : cfg.apiBase, forKey: kApiBase)
        d.set(cfg.model.isEmpty ? builtInModel : cfg.model, forKey: kModel)
        d.set(cfg.polishEnabled, forKey: kPolishEnabled)
        d.set(cfg.polishModel.isEmpty ? builtInPolishModel : cfg.polishModel, forKey: kPolishModel)
        d.set(cfg.version, forKey: kVersion)
    }
}

/// 向无限猫账号服务拉取最新语音配置；成功会写回本机缓存，失败返回 nil（调用方回退本机缓存/内置默认）。
private func refreshVoiceConfig(completion: @escaping (VoiceConfig?) -> Void) {
    let center = AccountCenter.shared
    let run: (String) -> Void = { token in
        guard !token.isEmpty else { DispatchQueue.main.async { completion(nil) }; return }
        AccountAPI.fetchVoiceConfig(token: token) { result in
            DispatchQueue.main.async {
                guard case .success(let data) = result, let v = data["voice"] as? [String: Any] else {
                    completion(nil)
                    return
                }
                let base = (v["apiBase"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let model = (v["model"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let version = (v["version"] as? String) ?? String(describing: v["version"] ?? "")
                let polishModel = (v["polishModel"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let cfg = VoiceConfig(
                    enabled: v["enabled"] as? Bool ?? true,
                    configured: v["configured"] as? Bool ?? false,
                    apiKey: (v["apiKey"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    apiBase: base.isEmpty ? VoicePrefs.builtInApiBase : base,
                    model: model.isEmpty ? VoicePrefs.builtInModel : model,
                    version: version,
                    polishEnabled: v["polishEnabled"] as? Bool ?? true,
                    polishModel: polishModel.isEmpty ? VoicePrefs.builtInPolishModel : polishModel
                )
                VoicePrefs.apply(cfg)
                completion(cfg)
            }
        }
    }
    if !center.cloudToken.isEmpty {
        run(center.cloudToken)
    } else {
        center.ensureDeviceToken { token in run(token ?? "") }
    }
}

enum VoicePhase: Equatable {
    case idle, connecting, recording, polishing, editing, config
}

struct VoiceASRError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - 实时语音 WebSocket（URLSessionWebSocketTask，wss://app.dorimi.cn:61625）

final class VoiceStreamSession {
    private let task: URLSessionWebSocketTask
    private let session: URLSession
    private let sendQueue = DispatchQueue(label: "gvrc.voice.ws.send")
    private let lock = NSLock()
    private var closed = false
    private var finished = false
    private var finalDelivered = false
    private var errorDelivered = false

    var onPartial: ((String) -> Void)?
    var onFinal: ((String) -> Void)?
    var onError: ((String) -> Void)?

    init?(token: String) {
        guard let url = URL(string: "wss://app.dorimi.cn:61625/api/v1/voice/stream") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 90
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 90
        config.timeoutIntervalForResource = 300
        let s = URLSession(configuration: config)
        session = s
        task = s.webSocketTask(with: req)
    }

    func connect() {
        task.resume()
        receiveLoop()
    }

    func sendAudio(_ data: Data) {
        lock.lock()
        if closed || finished { lock.unlock(); return }
        lock.unlock()
        sendQueue.async { [weak self] in
            guard let self = self else { return }
            self.task.send(.data(data)) { [weak self] err in
                if err != nil { self?.fail("语音连接中断，请重试") }
            }
        }
    }

    func finish() {
        lock.lock()
        if closed || finished { lock.unlock(); return }
        finished = true
        lock.unlock()
        sendQueue.async { [weak self] in
            guard let self = self else { return }
            self.task.send(.string("{\"type\":\"end\"}")) { [weak self] err in
                if err != nil { self?.fail("语音连接中断，请重试") }
            }
        }
    }

    func cancel() {
        lock.lock()
        if closed { lock.unlock(); return }
        closed = true
        lock.unlock()
        task.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }

    private func isClosed() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return closed
    }

    private func fail(_ message: String) {
        lock.lock()
        let shouldReport = !closed && !finalDelivered && !errorDelivered
        if shouldReport { errorDelivered = true }
        lock.unlock()
        guard shouldReport else { return }
        DispatchQueue.main.async { [weak self] in self?.onError?(message) }
        cancel()
    }

    private func receiveLoop() {
        if isClosed() { return }
        task.receive { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let message):
                if self.isClosed() { return }
                switch message {
                case .string(let text):
                    self.handleText(text)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) { self.handleText(text) }
                @unknown default:
                    break
                }
                if !self.isClosed() { self.receiveLoop() }
            case .failure:
                self.fail("语音连接中断，请重试")
            }
        }
    }

    private func handleText(_ text: String) {
        guard let data = text.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        let type = obj["type"] as? String ?? ""
        switch type {
        case "partial":
            let t = (obj["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async { [weak self] in
                guard let self = self, !self.isClosed() else { return }
                self.onPartial?(t)
            }
        case "final":
            lock.lock()
            let deliver = !closed && !finalDelivered
            if deliver { finalDelivered = true }
            lock.unlock()
            guard deliver else { return }
            let t = (obj["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async { [weak self] in self?.onFinal?(t) }
            cancel()
        case "error":
            fail((obj["message"] as? String ?? "").isEmpty ? "语音识别出错，请重试" : (obj["message"] as! String))
        default:
            break
        }
    }
}

// MARK: - 录音引擎（AVAudioEngine 16kHz 单声道 PCM16 实时回调；静音约 2 秒或满 60 秒自动停止）

private final class VoiceRecorderEngine {
    var onMeter: ((Int, Int, CGFloat) -> Void)?
    var onLimit: ((Int) -> Void)?
    var onChunk: ((Data) -> Void)?

    private let engine = AVAudioEngine()
    private var timer: Timer?
    private var token = 0
    private var elapsedMs = 0
    private var silentMs = 0
    private var speechMs = 0
    private var speechStarted = false
    private var limitFired = false
    private var running = false
    private var currentLevel: CGFloat = 0
    private let stateLock = NSLock()

    private let maxMs = 60000
    private let minMs = 800
    private let silenceMsLimit = 2000
    private let silenceRms: Double = 420

    static func requestPermission(_ completion: @escaping (Bool) -> Void) {
        let session = AVAudioSession.sharedInstance()
        func deliver(_ ok: Bool) {
            DispatchQueue.main.async { completion(ok) }
        }
        switch session.recordPermission {
        case .granted:
            deliver(true)
        case .denied:
            deliver(false)
        case .undetermined:
            session.requestRecordPermission { granted in deliver(granted) }
        @unknown default:
            deliver(false)
        }
    }

    func start() -> Int {
        if running { return -1 }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
            try session.setActive(true)
            try? session.overrideOutputAudioPort(.speaker)
        } catch {
            return -1
        }
        let input = engine.inputNode
        let inFormat = input.inputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: inFormat, to: target) else { return -1 }
        token += 1
        let t = token
        stateLock.lock()
        elapsedMs = 0
        silentMs = 0
        speechMs = 0
        speechStarted = false
        limitFired = false
        running = true
        currentLevel = 0
        stateLock.unlock()
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buffer, _ in
            guard let self = self else { return }
            self.stateLock.lock()
            let active = self.running && self.token == t
            self.stateLock.unlock()
            if !active { return }
            let ratio = 16000.0 / inFormat.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var err: NSError?
            var supplied = false
            let status = converter.convert(to: out, error: &err) { _, outStatus in
                if supplied {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                supplied = true
                outStatus.pointee = .haveData
                return buffer
            }
            if (status == .haveData || status == .inputRanDry), out.frameLength > 0,
               let ptr = out.int16ChannelData?[0] {
                let count = Int(out.frameLength)
                let data = Data(bytes: ptr, count: count * 2)
                self.processPCM(data, sampleCount: count, token: t)
            }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            stateLock.lock(); running = false; stateLock.unlock()
            return -1
        }
        let tm = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick(t) }
        RunLoop.main.add(tm, forMode: .common)
        timer = tm
        return t
    }

    private func processPCM(_ data: Data, sampleCount: Int, token t: Int) {
        onChunk?(data)
        var sum = 0.0
        data.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: Int16.self)
            for i in 0..<min(ptr.count, sampleCount) {
                let v = Double(Int16(littleEndian: ptr[i]))
                sum += v * v
            }
        }
        let rms = sqrt(sum / Double(max(1, sampleCount)))
        let chunkMs = Int(Double(sampleCount) * 1000.0 / 16000.0)
        stateLock.lock()
        guard running, self.token == t else { stateLock.unlock(); return }
        currentLevel = max(0, min(1, CGFloat((rms - 180.0) / 4200.0)))
        speechMs += chunkMs
        if rms > silenceRms {
            speechStarted = true
            silentMs = 0
        } else if speechStarted {
            silentMs += chunkMs
        }
        let timedOut = speechMs >= maxMs || (speechStarted && silentMs >= silenceMsLimit && speechMs >= minMs)
        let shouldFire = timedOut && !limitFired
        if shouldFire { limitFired = true }
        stateLock.unlock()
        if shouldFire { fireLimit(t) }
    }

    private func tick(_ t: Int) {
        stateLock.lock()
        guard running, token == t else { stateLock.unlock(); return }
        elapsedMs += 100
        let sec = elapsedMs / 1000
        let lvl = currentLevel
        let timedOut = elapsedMs >= maxMs && !limitFired
        if timedOut { limitFired = true }
        stateLock.unlock()
        onMeter?(t, sec, lvl)
        if timedOut { fireLimit(t) }
    }

    private func fireLimit(_ t: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.token == t else { return }
            self.onLimit?(t)
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        stateLock.lock()
        running = false
        stateLock.unlock()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        stateLock.lock()
        running = false
        token += 1
        limitFired = false
        elapsedMs = 0
        silentMs = 0
        speechMs = 0
        speechStarted = false
        currentLevel = 0
        stateLock.unlock()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    deinit {
        timer?.invalidate()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

// MARK: - 语音输入状态机

final class VoiceInputController: ObservableObject {
    @Published var phase: VoicePhase = .idle
    @Published var transcript: String = ""
    @Published var liveText: String = ""
    @Published var polishNote: String?
    @Published var errorText: String?
    @Published var elapsed: Int = 0
    @Published var level: CGFloat = 0
    @Published var configBack: VoicePhase = .idle
    @Published var statusText: String = ""
    @Published var statusReady: Bool = false
    @Published var statusChecking: Bool = false

    var onHideKeyboard: () -> Void = {}
    var onToast: (String) -> Void = { _ in }
    var onSend: (String) -> Bool = { _ in false }

    private let recorder = VoiceRecorderEngine()
    private var stream: VoiceStreamSession?
    private var recToken = 0
    private var flowID = 0
    private var finalHandledFor = 0

    init() {
        recorder.onMeter = { [weak self] token, seconds, level in
            guard let self = self, self.recToken == token, self.phase == .recording else { return }
            self.elapsed = seconds
            self.level = level
        }
        recorder.onLimit = { [weak self] token in
            guard let self = self, self.recToken == token, self.phase == .recording else { return }
            self.stopAndTranscribe()
        }
        recorder.onChunk = { [weak self] data in
            self?.stream?.sendAudio(data)
        }
    }

    deinit {
        recorder.cancel()
        stream?.cancel()
    }

    func prewarm() {
        refreshVoiceConfig { _ in }
    }

    private func localStatusReady() -> Bool { VoicePrefs.enabled }

    private func localStatusText() -> String {
        if !VoicePrefs.enabled { return "语音输入已在无限猫后台关闭，管理员开启后会自动恢复。" }
        return "已连接无限猫实时语音：说话时逐字显示，结束后自动 AI 整理。无需注册账号，也不需要填写 API Key。"
    }

    func startFlow(blockedHint: String?) {
        if let hint = blockedHint {
            onToast(hint)
            return
        }
        onHideKeyboard()
        if !VoicePrefs.enabled {
            openConfig(back: .idle)
            return
        }
        VoiceRecorderEngine.requestPermission { [weak self] granted in
            guard let self = self else { return }
            if granted {
                self.beginRecording()
            } else {
                self.onToast("需要麦克风权限才能使用语音输入，请在系统设置中允许无限猫远程访问麦克风")
            }
        }
    }

    private func resolveToken(_ completion: @escaping (String) -> Void) {
        let center = AccountCenter.shared
        if !center.cloudToken.isEmpty {
            completion(center.cloudToken)
        } else {
            center.ensureDeviceToken { token in completion(token ?? "") }
        }
    }

    private func beginRecording() {
        onHideKeyboard()
        errorText = nil
        transcript = ""
        liveText = ""
        polishNote = nil
        elapsed = 0
        level = 0
        finalHandledFor = 0
        flowID += 1
        let fid = flowID
        phase = .connecting

        refreshVoiceConfig { [weak self] remote in
            guard let self = self, self.flowID == fid, self.phase == .connecting else { return }
            if let cfg = remote, !cfg.enabled {
                self.errorText = "语音输入已在无限猫后台关闭，请联系管理员开启"
                self.phase = .editing
                return
            }
            self.resolveToken { [weak self] token in
                guard let self = self, self.flowID == fid, self.phase == .connecting else { return }
                guard !token.isEmpty else {
                    self.errorText = "设备尚未连接账号服务，请检查网络后重试"
                    self.phase = .editing
                    return
                }
                guard let session = VoiceStreamSession(token: token) else {
                    self.errorText = "实时语音服务地址无效"
                    self.phase = .editing
                    return
                }
                session.onPartial = { [weak self] text in
                    guard let self = self, self.flowID == fid,
                          self.phase == .recording || self.phase == .connecting else { return }
                    self.liveText = text
                }
                session.onFinal = { [weak self] text in
                    guard let self = self, self.flowID == fid else { return }
                    self.finalHandledFor = fid
                    let out = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.polishAndEdit(fid: fid, raw: out.isEmpty ? self.liveText : out)
                }
                session.onError = { [weak self] message in
                    self?.handleStreamError(fid: fid, message: message)
                }
                self.stream = session
                session.connect()
                let t = self.recorder.start()
                if t < 0 {
                    self.stream = nil
                    session.cancel()
                    self.transcript = ""
                    self.errorText = "无法开始录音，请确认麦克风可用后重试"
                    self.phase = .editing
                } else {
                    self.recToken = t
                    self.phase = .recording
                }
            }
        }
    }

    func finishRecording() {
        stopAndTranscribe()
    }

    private func stopAndTranscribe() {
        guard phase == .recording else { return }
        let fid = flowID
        phase = .polishing
        polishNote = nil
        recorder.stop()
        stream?.finish()
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self = self, self.flowID == fid, self.phase == .polishing,
                  self.finalHandledFor != fid else { return }
            self.finalHandledFor = fid
            self.stream?.cancel()
            self.stream = nil
            let fallback = self.liveText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !fallback.isEmpty {
                self.polishAndEdit(fid: fid, raw: fallback, note: "实时结果稍有延迟，已使用当前识别文字")
            } else {
                self.phase = .editing
                self.transcript = ""
                self.errorText = "识别超时，请点「重录」再试一次"
            }
        }
    }

    private func polishAndEdit(fid: Int, raw: String, note: String? = nil) {
        guard fid == flowID else { return }
        let cleaned = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000))
        if cleaned.isEmpty {
            transcript = ""
            polishNote = nil
            errorText = "没听清，请点「重录」再说一次"
            phase = .editing
            onHideKeyboard()
            return
        }
        transcript = cleaned
        liveText = cleaned
        errorText = nil
        polishNote = note
        if !VoicePrefs.polishEnabled {
            phase = .editing
            onHideKeyboard()
            return
        }
        phase = .polishing
        resolveToken { [weak self] token in
            guard let self = self, self.flowID == fid, self.phase == .polishing else { return }
            guard !token.isEmpty else {
                self.transcript = cleaned
                self.polishNote = "AI 整理暂时不可用，已保留识别原文"
                self.phase = .editing
                self.onHideKeyboard()
                return
            }
            AccountAPI.polishVoice(token: token, text: cleaned) { [weak self] result in
                guard let self = self, self.flowID == fid, self.phase == .polishing else { return }
                switch result {
                case .success(let data):
                    let out = (data["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !out.isEmpty {
                        self.transcript = String(out.prefix(2000))
                        let used = data["usedAI"] as? Bool ?? false
                        let msg = data["message"] as? String ?? ""
                        if used {
                            if note == nil { self.polishNote = nil }
                        } else if note == nil {
                            self.polishNote = msg.isEmpty ? "AI 整理未生效，已保留识别原文" : msg
                        }
                    } else {
                        self.transcript = cleaned
                        self.polishNote = note ?? "AI 整理没有返回结果，已保留识别原文"
                    }
                case .failure:
                    self.transcript = cleaned
                    self.polishNote = note ?? "AI 整理暂时不可用，已保留识别原文"
                }
                self.onHideKeyboard()
                self.phase = .editing
            }
        }
    }

    private func handleStreamError(fid: Int, message: String) {
        guard fid == flowID, finalHandledFor != fid else { return }
        let fallback = liveText.trimmingCharacters(in: .whitespacesAndNewlines)
        if phase == .recording {
            recToken = 0
            recorder.cancel()
        }
        stream?.cancel()
        stream = nil
        if !fallback.isEmpty {
            finalHandledFor = fid
            polishAndEdit(fid: fid, raw: fallback, note: "语音连接中断，已用识别到的内容")
        } else {
            phase = .editing
            transcript = ""
            errorText = message
        }
    }

    func cancelCurrent() {
        if phase == .connecting || phase == .recording || phase == .polishing {
            flowID += 1
            recToken = 0
            recorder.cancel()
            stream?.cancel()
            stream = nil
            elapsed = 0
            level = 0
            transcript = ""
            liveText = ""
            polishNote = nil
            errorText = nil
            phase = .idle
            onHideKeyboard()
        }
    }

    /// 浮层不可用（打开键盘面板/操作面板/切设备/暂停/仅观看）时立刻复位，不主动收系统键盘，避免干扰键盘面板。
    func discardIfUnavailable() {
        guard phase != .idle else { return }
        flowID += 1
        recToken = 0
        recorder.cancel()
        stream?.cancel()
        stream = nil
        elapsed = 0
        level = 0
        transcript = ""
        liveText = ""
        polishNote = nil
        errorText = nil
        statusChecking = false
        phase = .idle
    }

    func closeAll() {
        flowID += 1
        recToken = 0
        recorder.cancel()
        stream?.cancel()
        stream = nil
        elapsed = 0
        level = 0
        transcript = ""
        liveText = ""
        polishNote = nil
        errorText = nil
        statusChecking = false
        phase = .idle
        onHideKeyboard()
    }

    func openConfig(back: VoicePhase) {
        onHideKeyboard()
        configBack = back
        statusChecking = false
        statusReady = localStatusReady()
        statusText = localStatusText()
        phase = .config
        refreshStatusCard()
    }

    func cancelConfig() {
        onHideKeyboard()
        statusChecking = false
        phase = (configBack == .idle || configBack == .config) ? .idle : configBack
    }

    func refreshStatusCard() {
        guard !statusChecking else { return }
        statusChecking = true
        statusText = localStatusText()
        statusReady = localStatusReady()
        refreshVoiceConfig { [weak self] cfg in
            guard let self = self, self.phase == .config else { return }
            self.statusChecking = false
            self.statusReady = self.localStatusReady()
            guard let cfg = cfg else {
                self.statusText = self.localStatusText() + "（暂时连不上无限猫服务，已使用本机缓存）"
                return
            }
            if !cfg.enabled {
                self.statusText = "语音输入已在无限猫后台关闭，管理员开启后会自动恢复。"
            } else {
                let polish = cfg.polishEnabled ? "AI 整理（\(cfg.polishModel)）" : "不整理，直接输出识别原文"
                self.statusText = "已同步后台最新配置：本地实时识别 + \(polish)。手机端无需填写任何 Key。"
            }
        }
    }

    func sendCurrent() {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        onHideKeyboard()
        if onSend(text) {
            transcript = ""
            polishNote = nil
            errorText = nil
            elapsed = 0
            level = 0
            phase = .idle
        }
    }
}

// MARK: - 透明 UIKit 输入框（无默认白底、可控制占位与字数）

private struct VoiceTextView: UIViewRepresentable {
    @Binding var text: String
    let maxLength: Int

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.delegate = context.coordinator
        tv.backgroundColor = .clear
        tv.isScrollEnabled = true
        tv.textContainerInset = UIEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)
        tv.textContainer.lineFragmentPadding = 0
        tv.font = UIFont.systemFont(ofSize: 15)
        tv.textColor = .white
        tv.tintColor = UIColor(hex: 0x8AB4FF)
        tv.keyboardAppearance = .dark
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.text = text
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        if uiView.text != text { uiView.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: VoiceTextView
        init(_ parent: VoiceTextView) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            var t = textView.text ?? ""
            if t.count > parent.maxLength {
                t = String(t.prefix(parent.maxLength))
                textView.text = t
            }
            if parent.text != t { parent.text = t }
        }
    }
}

// MARK: - 远程会话语音输入浮层

enum VoiceDock {
    static let width: CGFloat = 64
    static let side: CGFloat = 48
    static let trailing = (width - side) / 2
    static let bottom = (62 - side) / 2
}

struct VoiceInputOverlay: View {
    let docked: Bool
    let onActivate: () -> Void
    let available: Bool
    let blockedHint: String?
    let onHideKeyboard: () -> Void
    let onToast: (String) -> Void
    let onSend: (String) -> Bool

    @StateObject private var ctrl = VoiceInputController()
    @StateObject private var keyboard = KeyboardObserver()
    @State private var pulse = false

    private let accentA = Color(hex: 0x6FA8FF)
    private let accentB = Color(hex: 0x7A5CFF)
    private let softText = Color(hex: 0xC9D0E0)
    private let dimText = Color(hex: 0x8C94A8)
    private let fieldBg = Color(hex: 0x2A2D3A)

    var body: some View {
        ZStack(alignment: .bottom) {
            if available {
                switch ctrl.phase {
                case .idle, .connecting, .recording:
                    HStack(alignment: .bottom, spacing: 8) {
                        Spacer(minLength: 0)
                        if ctrl.phase == .recording && !docked {
                            liveCaptionPill.padding(.bottom, 9)
                        } else if ctrl.phase == .connecting && !docked {
                            connectingPill.padding(.bottom, 9)
                        }
                        micButton(phase: ctrl.phase)
                            .padding(.trailing, docked ? VoiceDock.trailing : 16)
                    }
                    .padding(.bottom, docked ? VoiceDock.bottom : 76)
                    if ctrl.phase == .recording && docked {
                        liveCaptionPill
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.trailing, 12)
                            .padding(.bottom, 72)
                            .allowsHitTesting(false)
                    } else if ctrl.phase == .connecting && docked {
                        connectingPill
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.trailing, 12)
                            .padding(.bottom, 72)
                            .allowsHitTesting(false)
                    }
                case .polishing:
                    polishingCard
                        .frame(maxWidth: 520)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 76)
                case .editing:
                    editorCard
                        .frame(maxWidth: 520)
                        .padding(.horizontal, 12)
                        .padding(.bottom, max(76, keyboard.height + 12))
                case .config:
                    configCard
                        .frame(maxWidth: 520)
                        .padding(.horizontal, 12)
                        .padding(.bottom, max(76, keyboard.height + 12))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .onAppear {
            ctrl.onHideKeyboard = onHideKeyboard
            ctrl.onToast = onToast
            ctrl.onSend = onSend
            if available { ctrl.prewarm() }
        }
        .onChange(of: available) { ok in
            if !ok { ctrl.discardIfUnavailable() }
        }
        .onChange(of: ctrl.phase) { p in
            if p == .recording || p == .connecting {
                pulse = false
                withAnimation(.easeInOut(duration: 0.62).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            } else {
                pulse = false
            }
            if p == .editing || p == .config { onHideKeyboard() }
        }
        .onDisappear {
            ctrl.discardIfUnavailable()
        }
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Color(hex: 0x15171F, alpha: 0.96))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.white.opacity(0.18), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.35), radius: 14, x: 0, y: 6)
    }

    private func micButton(phase: VoicePhase) -> some View {
        let recording = phase == .recording
        let connecting = phase == .connecting
        return Button(action: {
            onActivate()
            if recording {
                ctrl.finishRecording()
            } else if connecting {
                ctrl.cancelCurrent()
            } else {
                ctrl.startFlow(blockedHint: blockedHint)
            }
        }) {
            ZStack {
                Circle()
                    .fill(LinearGradient(
                        colors: recording ? [Color(hex: 0xFF8A9B), Color(hex: 0xFF3D5A)]
                            : (connecting ? [Color(hex: 0x5ED8C8), Color(hex: 0x5B8CFF)] : [accentA, accentB]),
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                Circle()
                    .stroke(Color.white.opacity(0.38), lineWidth: 1)
                Image(systemName: recording ? "stop.fill" : "mic.fill")
                    .font(.system(size: docked ? 20 : (recording ? 20 : 23), weight: .semibold))
                    .foregroundColor(.white)
            }
            .frame(width: docked ? VoiceDock.side : 54, height: docked ? VoiceDock.side : 54)
            .contentShape(Circle())
            .shadow(color: (recording ? Color(hex: 0xFF4D67) : accentB).opacity(docked ? 0.2 : 0.55),
                    radius: docked ? 3 : 12, x: 0, y: docked ? 1 : 5)
            .scaleEffect(recording || connecting ? (pulse ? 1.05 : 0.97) : 1.0)
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityLabel(recording ? "停止录音并识别" : (connecting ? "取消连接实时语音" : "语音输入"))
    }

    private var connectingPill: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(Color(hex: 0x6FA8FF))
                .frame(width: 8, height: 8)
            Text("正在打开实时语音…")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Capsule().fill(Color(hex: 0x1A1C24, alpha: 0.94)))
        .overlay(Capsule().stroke(Color(hex: 0x74B3FF, alpha: 0.35), lineWidth: 1))
    }

    private var liveCaptionPill: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Circle()
                    .fill(Color(hex: 0xFF4D67))
                    .frame(width: 8, height: 8)
                Text(String(format: "%02d:%02d", ctrl.elapsed / 60, ctrl.elapsed % 60))
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(.white)
                HStack(alignment: .center, spacing: 2) {
                    ForEach(0..<5, id: \.self) { i in
                        Capsule()
                            .fill(Color(hex: 0xFF8DA1))
                            .frame(width: 2.5, height: waveHeight(i))
                    }
                }
                .frame(height: 18)
                Text("轻点停止")
                    .font(.system(size: 11))
                    .foregroundColor(softText)
            }
            Text(ctrl.liveText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                 ? "请开始说话，文字会实时显示…"
                 : ctrl.liveText)
                .font(.system(size: 14))
                .foregroundColor(ctrl.liveText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? dimText : .white)
                .lineSpacing(2)
                .lineLimit(4)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: 340, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(hex: 0x1A1C24, alpha: 0.94)))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color(hex: 0xFF6B81, alpha: 0.3), lineWidth: 1))
    }

    private func waveHeight(_ index: Int) -> CGFloat {
        let factors: [CGFloat] = [0.45, 0.72, 1.0, 0.72, 0.45]
        return 4 + ctrl.level * factors[index] * 14
    }

    private var polishingCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: accentA))
                    .scaleEffect(0.85)
                Text(ctrl.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "正在识别语音…" : "AI 正在整理文字…")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white)
                Spacer(minLength: 8)
                Button("取消") { ctrl.cancelCurrent() }
                    .font(.system(size: 13))
                    .foregroundColor(softText)
                    .buttonStyle(PlainButtonStyle())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }
            let preview = ctrl.liveText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !preview.isEmpty {
                Text(preview)
                    .font(.system(size: 13))
                    .foregroundColor(softText)
                    .lineSpacing(2)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var editorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(LinearGradient(colors: [accentA, accentB], startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: "waveform")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                }
                .frame(width: 26, height: 26)
                Text("语音输入")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                Text(ctrl.polishNote == nil ? "AI 已整理 · 可编辑" : "可编辑")
                    .font(.system(size: 11))
                    .foregroundColor(dimText)
                Spacer(minLength: 4)
                iconButton("xmark", label: "关闭语音输入") {
                    ctrl.closeAll()
                }
            }

            if let err = ctrl.errorText, !err.isEmpty {
                Text(err)
                    .font(.system(size: 12))
                    .foregroundColor(Color(hex: 0xFF9AA8))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(hex: 0xFF4D67, alpha: 0.14)))
            }

            ZStack(alignment: .topLeading) {
                if ctrl.transcript.isEmpty {
                    Text("语音结果会放在这里，可以先改好再发送")
                        .font(.system(size: 15))
                        .foregroundColor(Color(hex: 0x767E92))
                        .padding(.top, 2)
                        .padding(.leading, 1)
                        .allowsHitTesting(false)
                }
                VoiceTextView(text: $ctrl.transcript, maxLength: 2000)
                    .frame(height: 78)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(fieldBg))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.18), lineWidth: 1))

            if let note = ctrl.polishNote, !note.isEmpty {
                Text(note)
                    .font(.system(size: 11.5))
                    .foregroundColor(Color(hex: 0xFFC078))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Text("\(ctrl.transcript.count)/2000")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundColor(dimText)
                Spacer(minLength: 4)
                pillButton("重录", icon: "arrow.counterclockwise", primary: false, enabled: true) {
                    ctrl.startFlow(blockedHint: blockedHint)
                }
                pillButton("发送", icon: "paperplane.fill", primary: true,
                           enabled: !ctrl.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                    ctrl.sendCurrent()
                }
            }
        }
        .padding(14)
        .background(cardBackground)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var configCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(LinearGradient(colors: [accentA, accentB], startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: "waveform.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                }
                .frame(width: 26, height: 26)
                Text("无限猫实时语音")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                Spacer(minLength: 4)
                iconButton("xmark", label: "关闭语音服务状态") {
                    ctrl.cancelConfig()
                }
            }

            Text(ctrl.statusText)
                .font(.system(size: 13))
                .foregroundColor(softText)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(fieldBg))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.18), lineWidth: 1))

            Text("实时识别和 AI 整理都由无限猫统一提供，不需要注册账号，也不需要填写 API Key。管理员可在无限猫网页后台随时更换模型。")
                .font(.system(size: 12))
                .foregroundColor(dimText)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                if ctrl.statusChecking {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: accentA))
                        .scaleEffect(0.65)
                    Text("正在同步…")
                        .font(.system(size: 11))
                        .foregroundColor(dimText)
                }
                Spacer(minLength: 0)
                pillButton("关闭", icon: "xmark", primary: false, enabled: true) {
                    ctrl.cancelConfig()
                }
                pillButton(ctrl.statusReady && !ctrl.statusChecking ? "开始说话" : "重新检测",
                           icon: "arrow.clockwise", primary: true,
                           enabled: !ctrl.statusChecking) {
                    if ctrl.statusReady {
                        ctrl.cancelConfig()
                        ctrl.startFlow(blockedHint: blockedHint)
                    } else {
                        ctrl.refreshStatusCard()
                    }
                }
            }
        }
        .padding(14)
        .background(cardBackground)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func iconButton(_ system: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(softText)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.white.opacity(0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityLabel(label)
    }

    private func pillButton(_ title: String, icon: String, primary: Bool, enabled: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.system(size: 13, weight: primary ? .semibold : .medium))
            }
            .foregroundColor(primary ? Color.white.opacity(enabled ? 1 : 0.55) : (enabled ? softText : dimText))
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(buttonBg(primary: primary, enabled: enabled))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(!enabled)
    }

    @ViewBuilder
    private func buttonBg(primary: Bool, enabled: Bool) -> some View {
        if primary {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(LinearGradient(
                    colors: enabled ? [accentA, accentB] : [Color(hex: 0x3B4050), Color(hex: 0x3B4050)],
                    startPoint: .leading,
                    endPoint: .trailing
                ))
        } else {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.10))
        }
    }
}
