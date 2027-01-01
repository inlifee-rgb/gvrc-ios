import Foundation
import SwiftUI
import UIKit
import AVFoundation

/// 语音输入配置：由无限猫后台统一托管；安装包内置默认 Key，联网后自动同步后台配置，用户无需填写。
struct VoiceConfig {
    let enabled: Bool
    let configured: Bool
    let apiKey: String
    let apiBase: String
    let model: String
    let version: String
}

enum VoicePrefs {
    static let builtInApiKey = "pk-xrveegwvjalhmfpktjvbcwclbstonppwvtoeuhljqlvzstkd"
    static let builtInApiBase = "https://api.siliconflow.cn/v1"
    static let builtInModel = "FunAudioLLM/SenseVoiceSmall"
    private static let d = UserDefaults.standard
    private static let kSynced = "gvrc.voice.synced"
    private static let kEnabled = "gvrc.voice.enabled"
    private static let kConfigured = "gvrc.voice.configured"
    private static let kApiKey = "gvrc.voice.apiKey"
    private static let kApiBase = "gvrc.voice.apiBase"
    private static let kModel = "gvrc.voice.model"
    private static let kVersion = "gvrc.voice.configVersion"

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
    static var configVersion: String { d.string(forKey: kVersion) ?? "" }

    static func apply(_ cfg: VoiceConfig) {
        let key = cfg.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        d.set(true, forKey: kSynced)
        d.set(cfg.enabled, forKey: kEnabled)
        d.set(cfg.configured && !key.isEmpty, forKey: kConfigured)
        d.set(cfg.configured ? key : "", forKey: kApiKey)
        d.set(cfg.apiBase.isEmpty ? builtInApiBase : cfg.apiBase, forKey: kApiBase)
        d.set(cfg.model.isEmpty ? builtInModel : cfg.model, forKey: kModel)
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
                let cfg = VoiceConfig(
                    enabled: v["enabled"] as? Bool ?? true,
                    configured: v["configured"] as? Bool ?? false,
                    apiKey: (v["apiKey"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    apiBase: base.isEmpty ? VoicePrefs.builtInApiBase : base,
                    model: model.isEmpty ? VoicePrefs.builtInModel : model,
                    version: version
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
    case idle, recording, transcribing, editing, config
}

struct VoiceASRError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - 录音引擎（16kHz 单声道 PCM16 WAV；静音约 2 秒或满 60 秒自动停止）

private final class VoiceRecorderEngine {
    var onMeter: ((Int, Int, CGFloat) -> Void)?
    var onLimit: ((Int) -> Void)?
    var onFinished: ((Int, URL?) -> Void)?

    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private var token = 0
    private var elapsedMs = 0
    private var silentMs = 0
    private var speechStarted = false
    private var limitFired = false
    private var currentURL: URL?

    private let maxMs = 60000
    private let minMs = 800
    private let silenceMsLimit = 2000
    private let silenceThresholdDb: Float = -42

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
        if recorder != nil { return -1 }
        let session = AVAudioSession.sharedInstance()
        do {
            // 与 AudioChannel 的播放类别保持兼容，录音结束后不打断远端声音。
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
            try session.setActive(true)
            try? session.overrideOutputAudioPort(.speaker)
        } catch {
            return -1
        }
        cleanupOldFiles()
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let url = dir.appendingPathComponent("gvrc_voice_\(Int(Date().timeIntervalSince1970 * 1000)).wav")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: false
        ]
        guard let rec = try? AVAudioRecorder(url: url, settings: settings) else { return -1 }
        rec.isMeteringEnabled = true
        rec.prepareToRecord()
        guard rec.record() else { return -1 }
        token += 1
        let t = token
        recorder = rec
        currentURL = url
        elapsedMs = 0
        silentMs = 0
        speechStarted = false
        limitFired = false
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.tick(t)
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        return t
    }

    private func tick(_ t: Int) {
        guard t == token, let rec = recorder else { return }
        rec.updateMeters()
        let db = rec.averagePower(forChannel: 0)
        let normalized = max(CGFloat(0), min(CGFloat(1), (CGFloat(db) + 55) / 55))
        elapsedMs += 100
        if db > silenceThresholdDb {
            speechStarted = true
            silentMs = 0
        } else if speechStarted {
            silentMs += 100
        }
        onMeter?(t, elapsedMs / 1000, normalized)
        if elapsedMs >= maxMs {
            fireLimit(t)
        } else if speechStarted && silentMs >= silenceMsLimit && elapsedMs >= minMs {
            fireLimit(t)
        }
    }

    private func fireLimit(_ t: Int) {
        if limitFired { return }
        limitFired = true
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.token == t else { return }
            self.onLimit?(t)
        }
    }

    func stop() {
        guard let rec = recorder, let url = currentURL else { return }
        let t = token
        timer?.invalidate()
        timer = nil
        rec.stop()
        recorder = nil
        currentURL = nil
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        let valid = size >= 3200
        if !valid { try? FileManager.default.removeItem(at: url) }
        onFinished?(t, valid ? url : nil)
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        token += 1
        recorder?.stop()
        recorder = nil
        if let url = currentURL { try? FileManager.default.removeItem(at: url) }
        currentURL = nil
        elapsedMs = 0
        silentMs = 0
        speechStarted = false
        limitFired = false
    }

    private func cleanupOldFiles() {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: []
        ) else { return }
        let cutoff = Date().addingTimeInterval(-86400)
        for f in files where f.lastPathComponent.hasPrefix("gvrc_voice_") && f.pathExtension == "wav" {
            let date = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
            if date < cutoff { try? FileManager.default.removeItem(at: f) }
        }
    }

    deinit {
        timer?.invalidate()
        recorder?.stop()
    }
}

// MARK: - 语音转文字（Key 由无限猫后台统一托管）

private enum VoiceASR {
    static func endpoint(for apiBase: String) -> URL {
        let base = apiBase.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: base + "/audio/transcriptions") ?? URL(string: "https://api.siliconflow.cn/v1/audio/transcriptions")!
    }

    static func transcribe(config: VoiceConfig, fileURL: URL, attempt: Int = 0,
                           completion: @escaping (Result<String, Error>) -> Void) {
        guard let audio = try? Data(contentsOf: fileURL) else {
            DispatchQueue.main.async { completion(.failure(VoiceASRError("读取录音文件失败，请重试"))) }
            return
        }
        let apiKey = config.apiKey
        let modelName = config.model
        let boundary = "----GvrcVoice\(Int(Date().timeIntervalSince1970 * 1000))"
        var req = URLRequest(url: endpoint(for: config.apiBase), timeoutInterval: 75)
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        func append(_ s: String) {
            if let d = s.data(using: .utf8) { body.append(d) }
        }
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\n\(modelName)\r\n")
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"voice.wav\"\r\nContent-Type: audio/wav\r\n\r\n")
        body.append(audio)
        append("\r\n--\(boundary)--\r\n")
        req.httpBody = body
        URLSession.shared.dataTask(with: req) { data, response, error in
            if let err = error {
                let ns = err as NSError
                DispatchQueue.main.async {
                    if ns.code == NSURLErrorTimedOut {
                        completion(.failure(VoiceASRError("识别超时，请检查网络后重试")))
                    } else {
                        completion(.failure(VoiceASRError("网络连接失败，请检查网络后重试")))
                    }
                }
                return
            }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (code == 429 || code >= 500) && attempt == 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                    VoiceASR.transcribe(config: config, fileURL: fileURL, attempt: 1, completion: completion)
                }
                return
            }
            let payload = data ?? Data()
            DispatchQueue.main.async {
                if code == 200 {
                    let obj = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any]
                    let text = ((obj?["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if text.isEmpty {
                        completion(.failure(VoiceASRError("没听清，请点「重录」再说一次")))
                    } else {
                        completion(.success(text))
                    }
                    return
                }
                var serverMsg = ""
                if let obj = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any],
                   let m = obj["message"] as? String {
                    serverMsg = m
                }
                let msg: String
                switch code {
                case 401, 403:
                    msg = "语音服务密钥无效或已过期，请联系管理员在无限猫后台更新"
                case 429:
                    msg = "请求太频繁，请稍后再试"
                case 500...599:
                    msg = "识别服务暂时不可用（\(code)），请稍后重试"
                case 0:
                    msg = "网络连接失败，请检查网络后重试"
                default:
                    let suffix = serverMsg.isEmpty ? "" : "：\(String(serverMsg.prefix(120)))"
                    msg = "识别失败（\(code)）\(suffix)"
                }
                completion(.failure(VoiceASRError(msg)))
            }
        }.resume()
    }
}

// MARK: - 语音输入状态机

final class VoiceInputController: ObservableObject {
    @Published var phase: VoicePhase = .idle
    @Published var transcript: String = ""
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
    private var recToken = 0
    private var uploadID = 0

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
        recorder.onFinished = { [weak self] token, url in
            self?.handleFinished(token: token, url: url)
        }
    }

    deinit {
        recorder.cancel()
    }

    func prewarm() {
        refreshVoiceConfig { _ in }
    }

    private func localStatusReady() -> Bool { VoicePrefs.enabled && VoicePrefs.configured }

    private func localStatusText() -> String {
        if !VoicePrefs.enabled { return "语音输入已在无限猫后台关闭，管理员开启后会自动恢复。" }
        if !VoicePrefs.configured { return "语音服务暂时不可用：后台尚未配置 API Key，请联系管理员在无限猫网页后台填写。" }
        return "已连接无限猫语音服务，模型 \(VoicePrefs.model)。Key 由后台统一托管，手机端无需填写。"
    }

    func startFlow(blockedHint: String?) {
        if let hint = blockedHint {
            onToast(hint)
            return
        }
        onHideKeyboard()
        if !VoicePrefs.enabled || !VoicePrefs.configured {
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

    private func beginRecording() {
        onHideKeyboard()
        errorText = nil
        transcript = ""
        elapsed = 0
        level = 0
        let t = recorder.start()
        if t < 0 {
            errorText = "无法开始录音，请确认麦克风可用后重试"
            phase = .editing
            return
        }
        recToken = t
        phase = .recording
    }

    func finishRecording() {
        stopAndTranscribe()
    }

    private func stopAndTranscribe() {
        guard phase == .recording else { return }
        phase = .transcribing
        recorder.stop()
    }

    func cancelCurrent() {
        if phase == .recording {
            recToken = 0
            recorder.cancel()
            elapsed = 0
            level = 0
            phase = .idle
        } else if phase == .transcribing {
            recToken = 0
            uploadID += 1
            phase = .idle
        }
        onHideKeyboard()
    }

    /// 浮层不可用（打开键盘面板/操作面板/切设备/暂停/仅观看）时立刻复位，不主动收系统键盘，避免干扰键盘面板。
    func discardIfUnavailable() {
        guard phase != .idle else { return }
        recToken = 0
        uploadID += 1
        recorder.cancel()
        elapsed = 0
        level = 0
        transcript = ""
        errorText = nil
        statusChecking = false
        phase = .idle
    }

    func closeAll() {
        recToken = 0
        uploadID += 1
        recorder.cancel()
        elapsed = 0
        level = 0
        transcript = ""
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
            } else if !cfg.configured || cfg.apiKey.isEmpty {
                self.statusText = "语音服务暂时不可用：后台尚未配置 API Key，请联系管理员在无限猫网页后台填写。"
            } else {
                self.statusText = "已同步后台最新配置 · 模型 \(cfg.model)。Key 由后台统一托管，手机端无需填写。"
            }
        }
    }

    func sendCurrent() {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        onHideKeyboard()
        if onSend(text) {
            transcript = ""
            errorText = nil
            elapsed = 0
            level = 0
            phase = .idle
        }
    }

    private func handleFinished(token: Int, url: URL?) {
        guard token == recToken else {
            if let u = url { try? FileManager.default.removeItem(at: u) }
            return
        }
        if phase == .idle {
            if let u = url { try? FileManager.default.removeItem(at: u) }
            return
        }
        guard let fileURL = url else {
            errorText = "说话时间太短，请点「重录」再说一次"
            phase = .editing
            return
        }
        phase = .transcribing
        uploadID += 1
        let currentUpload = uploadID
        let currentToken = token
        refreshVoiceConfig { [weak self] remote in
            guard let self = self, self.recToken == currentToken,
                  self.uploadID == currentUpload, self.phase == .transcribing else {
                try? FileManager.default.removeItem(at: fileURL)
                return
            }
            let enabled = remote?.enabled ?? VoicePrefs.enabled
            let configured = remote?.configured ?? VoicePrefs.configured
            let key = ((remote != nil && remote!.configured) ? remote!.apiKey : VoicePrefs.apiKey)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !enabled {
                try? FileManager.default.removeItem(at: fileURL)
                self.transcript = ""
                self.errorText = "语音输入已在无限猫后台关闭，请联系管理员开启"
                self.phase = .editing
                return
            }
            if !configured || key.isEmpty {
                try? FileManager.default.removeItem(at: fileURL)
                self.transcript = ""
                self.errorText = "语音服务暂未配置，请联系管理员在无限猫后台填写 API Key"
                self.phase = .editing
                return
            }
            let cfg = VoiceConfig(
                enabled: true,
                configured: true,
                apiKey: key,
                apiBase: (remote?.apiBase.isEmpty == false ? remote!.apiBase : VoicePrefs.apiBase),
                model: (remote?.model.isEmpty == false ? remote!.model : VoicePrefs.model),
                version: remote?.version ?? VoicePrefs.configVersion
            )
            VoiceASR.transcribe(config: cfg, fileURL: fileURL) { [weak self] result in
                try? FileManager.default.removeItem(at: fileURL)
                guard let self = self, self.recToken == currentToken,
                      self.uploadID == currentUpload, self.phase == .transcribing else { return }
                switch result {
                case .success(let text):
                    self.transcript = text
                    self.errorText = nil
                    self.phase = .editing
                    self.onHideKeyboard()
                case .failure(let error):
                    let msg = (error as? VoiceASRError)?.message ?? error.localizedDescription
                    self.transcript = ""
                    self.errorText = msg
                    self.phase = .editing
                }
            }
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
                case .idle, .recording:
                    HStack(alignment: .bottom, spacing: 8) {
                        Spacer(minLength: 0)
                        if ctrl.phase == .recording && !docked {
                            recordingPill.padding(.bottom, 9)
                        }
                        micButton(recording: ctrl.phase == .recording)
                            .padding(.trailing, docked ? VoiceDock.trailing : 16)
                    }
                    .padding(.bottom, docked ? VoiceDock.bottom : 76)
                    if ctrl.phase == .recording && docked {
                        recordingPill
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.trailing, 12)
                            .padding(.bottom, 72)
                            .allowsHitTesting(false)
                    }
                case .transcribing:
                    transcribingCard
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
            if p == .recording {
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

    private func micButton(recording: Bool) -> some View {
        Button(action: {
            onActivate()
            if recording {
                ctrl.finishRecording()
            } else {
                ctrl.startFlow(blockedHint: blockedHint)
            }
        }) {
            ZStack {
                Circle()
                    .fill(LinearGradient(
                        colors: recording ? [Color(hex: 0xFF8A9B), Color(hex: 0xFF3D5A)] : [accentA, accentB],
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
            .scaleEffect(recording ? (pulse ? 1.05 : 0.97) : 1.0)
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityLabel(recording ? "停止录音并识别" : "语音输入")
    }

    private var recordingPill: some View {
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
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Capsule().fill(Color(hex: 0x1A1C24, alpha: 0.94)))
        .overlay(Capsule().stroke(Color(hex: 0xFF6B81, alpha: 0.3), lineWidth: 1))
    }

    private func waveHeight(_ index: Int) -> CGFloat {
        let factors: [CGFloat] = [0.45, 0.72, 1.0, 0.72, 0.45]
        return 4 + ctrl.level * factors[index] * 14
    }

    private var transcribingCard: some View {
        HStack(spacing: 10) {
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: accentA))
                .scaleEffect(0.85)
            Text("正在识别语音…")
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
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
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
                Text("语音识别")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                Text("可先修改再发送")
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
                    Text("识别结果会显示在这里，可以先改好再发送")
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
                Text("无限猫语音服务")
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

            Text("语音识别由无限猫统一提供，不需要注册账号，也不需要填写 API Key。管理员可在无限猫网页后台随时更换。")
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
