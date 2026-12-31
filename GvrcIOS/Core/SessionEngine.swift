import Foundation
import Combine
import UIKit
import AVFoundation

struct SessionStats {
    var rxFps = 0
    var localSubmitMs: Int?
    var rxKbps: Float = 0
    var rttMs = 0
    var hostFps = 0
    var hostKbps: UInt32 = 0
    var lost: UInt64 = 0
    var mediaOk = false
    var videoW = 0
    var videoH = 0
    var hostName = ""
    var desktopState = 0
    var videoPaused = false
}

/// 只保留一条可独立解码的播放序列。队列本身由会话锁保护。
struct DecodeBacklog {
    private var queue: [(data: [UInt8], arrived: UInt64)] = []
    var oldestAt: UInt64? { queue.first?.arrived }
    private(set) var byteCount = 0
    var count: Int { queue.count }
    mutating func clear() {
        queue.removeAll(keepingCapacity: true)
        byteCount = 0
    }
    mutating func offer(_ data: [UInt8], keyframe: Bool, arrived: UInt64 = 0) -> Bool {
        if keyframe { clear() }
        guard !data.isEmpty, count < 8, data.count <= 12 * 1024 * 1024 - byteCount else {
            clear()
            return false
        }
        queue.append((data, arrived))
        byteCount += data.count
        return true
    }
    mutating func pop() -> [UInt8]? {
        guard !queue.isEmpty else { return nil }
        let data = queue.removeFirst().data
        byteCount -= data.count
        return data
    }
}

/// Times only the client queue and submission to AVFoundation. The layer
/// renders asynchronously, so these samples are not end-to-end input latency.
struct PictureMonitor {
    private(set) var submitted = false
    private(set) var lastMs: Int?
    private var overloaded = false

    mutating func record(start: UInt64, end: UInt64) -> Bool {
        let first = !submitted
        submitted = true
        let elapsed = end >= start ? end - start : 0
        lastMs = Int(min(15_000, elapsed))
        if elapsed >= 200 { overloaded = true }
        return first
    }

    mutating func lostSync() {
        submitted = false
        lastMs = nil
        overloaded = true
    }

    mutating func consumePressure(depth: Int) -> Bool {
        defer { overloaded = false }
        return overloaded || depth >= 5
    }
}

struct PictureStartup {
    enum Step { case waiting, ready, timedOut }

    static func check(authorizedAt: UInt64?, now: UInt64, requiresVideo: Bool,
                      paused: Bool, submitted: Bool, displayReady: Bool) -> Step {
        guard let start = authorizedAt else { return .waiting }
        if !requiresVideo || paused || (submitted && displayReady) { return .ready }
        return now >= start && now - start >= 12_000 ? .timedOut : .waiting
    }
}

/// 会话引擎：RemoteClient（网络）+ VideoDecoder（VideoToolbox）+ AU 队列 + 看门狗。
/// @Published 状态一律在主线程更新。
final class SessionEngine: ObservableObject {
    enum ConnState: Equatable {
        case connecting
        case connected
        case failed
    }

    @Published var state: ConnState = .connecting
    @Published var failReason: String?
    /// 0.8.3：切后台回来 / 断线重连时置 true，界面显示「正在重新加载…」。
    @Published var reloading = false
    /// 0.8.23：会话内「切电脑」目标设备名；连接中显示「正在切换到 xxx…」，连上或失败后清空。
    @Published var switchingTo: String?
    @Published var stats = SessionStats()
    @Published var videoW = 0
    @Published var videoH = 0

    private(set) var cfg: RemoteConfig
    @Published private(set) var qualityHint: Int?
    private var relayBudget = RelayVideoBudget()
    private var lastPongCount = 0
    private var lastLost: UInt64 = 0
    var reportedDeviceId: String { client?.snapshot().info?.deviceId ?? "" }
    let decoder = VideoDecoder()

    /// 会话内事件回调（均在主线程触发，音频 PCM 回调在 UDP 线程触发）。
    var onClipboard: ((String) -> Void)?
    var onFileResult: ((UInt32, Bool, String) -> Void)?
    var onFileProgress: ((String) -> Void)?
    var onWindows: (([HostWindow]) -> Void)?
    var onDisplays: (([HostDisplay]) -> Void)?
    var onHostNotice: ((String) -> Void)?
    var onFileAccept: ((UInt32, UInt64) -> Void)?
    var onFileChunk: ((UInt32, UInt32, [UInt8]) -> Void)?
    var onFileFinish: ((UInt32) -> Void)?
    var onDirList: ((UInt32, Bool, String, String, [Msg.RemoteDirEntry]) -> Void)?
    /// 0.8.14：GVA1 解码后的 48kHz/2ch/16bit PCM，供 AudioChannel 抖动缓冲播放。
    var onAudioPcm: (([UInt8]) -> Void)?
    /// 0.8.18：旧会话断开/重连前通知 FileTransferManager 清理在途任务（Host 已清空 session.Files）。
    var onSessionReset: (() -> Void)?

    private var client: RemoteClient?
    private let lock = NSLock()
    private var awaitingKeyframe = true
    private var awaitingSince: UInt64 = SessionEngine.nowMs()
    private var lastKfRequest: UInt64 = 0
    private var pictures = DecodeBacklog()
    private var pictureMonitor = PictureMonitor()
    private var requirePicture: Bool
    private var authorizedAt: UInt64?
    var waitingForPicture: Bool { state == .connecting && authorizedAt != nil }
    private var drainScheduled = false
    private var hostPaused = false
    private let decodeQueue = DispatchQueue(label: "gvrc.decoder", qos: .userInitiated)
    private var watchdogTimer: DispatchSourceTimer?
    private var statsTimer: DispatchSourceTimer?
    private var started = false
    private var stopped = false
    private var connGen = 0
    var connectionGeneration: Int {
        lock.lock(); defer { lock.unlock() }
        return connGen
    }
    private var decodeEpoch = 0
    private var lastMediaAt: UInt64 = 0
    private var requestedPause = false
    var paused: Bool { requestedPause || stats.videoPaused }
    private var retries = 0
    private var canRecover = false
    private var backgrounded = false
    private var recovery: DispatchWorkItem?
    private var heldMouse: (Float, Float)?
    private var heldKeys: [UInt32: (UInt16, UInt16, UInt8)] = [:]
    var viewOnly = false {
        didSet { if viewOnly && !oldValue { releaseInputs() } }
    }

    // 只释放本会话还按住的键。换连接时丢弃本地状态，不能把松键事件发给下一台电脑。
    func releaseInputs() {
        if let (x, y) = heldMouse { client?.sendMouse(nx: x, ny: y, buttons: 0) }
        for (vk, scan, flags) in heldKeys.values { client?.sendKey(vk: vk, scan: scan, flags: flags) }
        heldMouse = nil
        heldKeys.removeAll()
    }

    private func isCurrent(_ gen: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !stopped && connGen == gen
    }

    private func invalidateConnection() {
        heldMouse = nil
        heldKeys.removeAll()
        lock.lock()
        connGen += 1
        decodeEpoch += 1
        lock.unlock()
        recovery?.cancel()
        recovery = nil
        authorizedAt = nil
        haltNetwork()
    }

    // 只由主线程决定是否重连。中继关闭本地 TCP 后由同一个断线入口处理。
    private func failed(_ reason: String, generation: Int) {
        guard isCurrent(generation) else { return }
        invalidateConnection()
        onSessionReset?()
        if reason.hasPrefix("鉴权失败") || reason == RemoteClient.pairingReplyLost || reason.contains("所选设备不一致") {
            canRecover = false
        }
        failReason = reason
        switchingTo = nil
        guard canRecover && retries < 3 && !backgrounded else {
            reloading = false
            state = .failed
            return
        }
        reloading = true
        state = .connecting
        let attempt = connGen
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.isCurrent(attempt), !self.backgrounded else { return }
            self.openConnection()
        }
        recovery = work
        let delay = 1 << retries
        retries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delay), execute: work)
    }

    func suspendRecovery() {
        releaseInputs()
        backgrounded = true
        recovery?.cancel()
    }

    func resumeConnection() {
        guard backgrounded, !isStopped else { return }
        backgrounded = false
        if waitingForPicture {
            authorizedAt = SessionEngine.nowMs()
            lock.lock()
            lastMediaAt = SessionEngine.nowMs()
            lastKfRequest = lastMediaAt
            lock.unlock()
            client?.requestKeyframe()
            enterIfReady(connGen)
            return
        }
        if state == .connected {
            // 被系统挂起的时间不计为无画面的时长，给恢复后的连接完整的收帧窗口。
            let now = SessionEngine.nowMs()
            lock.lock()
            lastMediaAt = now
            if awaitingKeyframe { awaitingSince = now }
            lastKfRequest = now
            lock.unlock()
            client?.requestKeyframe()
        } else if canRecover && (state == .failed || recovery != nil) {
            reconnect()
        }
    }

    init(cfg: RemoteConfig, requirePicture: Bool = false) {
        self.requirePicture = requirePicture
        self.cfg = cfg
    }

    func start() {
        if started { return }
        started = true

        openConnection()
    }

    /// 0.8.3：重新加载会话（切后台回来 / 断线 / 换验证码）。保留解码器图层，重建网络与定时器。
    /// 界面先展示「正在重新加载…」，连上后自动恢复画面。
    func reconnect(password: String? = nil) {
        guard started && !isStopped else { return }
        retries = 0
        if let p = password?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            cfg.password = p
        }
        reloading = true
        switchingTo = nil
        failReason = nil
        state = .connecting
        openConnection()
    }

    /// 0.8.23：会话内直接切到另一台电脑——不退出会话、不释放解码器/音频，
    /// 只重建网络连接（同 reconnect），换成新的目标主机配置（host/port/mediaPort/password）。
    func switchHost(to newCfg: RemoteConfig, name: String) {
        guard started && !isStopped else { return }
        canRecover = false
        retries = 0
        stats = SessionStats()
        videoW = 0
        videoH = 0
        requirePicture = true
        cfg = newCfg
        switchingTo = name
        reloading = false
        failReason = nil
        state = .connecting
        openConnection()
    }

    private func openConnection() {
        if client != nil { onSessionReset?() }
        invalidateConnection()
        let gen = connGen
        relayBudget = RelayVideoBudget(currentKbps: cfg.kbps)
        qualityHint = nil
        lastPongCount = 0
        lastLost = 0
        lock.lock()
        lastMediaAt = 0
        pictureMonitor = PictureMonitor()
        requestedPause = false
        hostPaused = false
        awaitingKeyframe = true
        awaitingSince = SessionEngine.nowMs()
        lastKfRequest = 0
        pictures.clear()
        drainScheduled = false
        lock.unlock()
        // 0.8.22：AVSampleBufferDisplayLayer 的 flush / enqueue 必须在同一串行队列上调用。
        // 以前在调用线程（主线程 / 网络线程）直接 flush，与解码队列的 feed 并发操作图层会在退出或二次连接时崩溃。
        decodeQueue.async { [weak self] in
            guard let self = self, self.isCurrent(gen) else { return }
            self.decoder.onNeedKeyframe = { [weak self] in
                guard let self = self, self.isCurrent(gen) else { return }
                self.decoderLostSync(generation: gen)
            }
            self.decoder.onCodecFallback = { [weak self] in
                DispatchQueue.main.async {
                    guard let self = self, self.isCurrent(gen) else { return }
                    self.fallbackFrom444()
                }
            }
            self.decoder.onVideoSize = { [weak self] w, h in
                DispatchQueue.main.async {
                    guard let self = self, self.isCurrent(gen) else { return }
                    self.videoW = w
                    self.videoH = h
                }
            }
            self.decoder.resetForReconnect()
        }

        let listener = RemoteClient.Listener(
            onConnected: { [weak self] info in
                guard let self = self, self.isCurrent(gen) else { return }
                self.decodeQueue.async { [weak self] in
                    guard let self = self, self.isCurrent(gen) else { return }
                    self.decoder.setFallbackSize(Int(info.videoW), Int(info.videoH))
                }
                DispatchQueue.main.async {
                    guard self.isCurrent(gen) else { return }
                    self.authorizedAt = SessionEngine.nowMs()
                    self.lock.lock()
                    self.lastMediaAt = SessionEngine.nowMs()
                    self.lastKfRequest = self.lastMediaAt
                    self.lock.unlock()
                    self.enterIfReady(gen)
                }
            },
            onGap: { [weak self] in
                if let self = self, self.isCurrent(gen) { self.awaitKeyframe() }
            },
            onVideoPause: { [weak self] paused in
                self?.pausePicture(paused, fromHost: true, generation: gen)
            },
            onAccessUnit: { [weak self] au, keyframe in
                self?.handleAccessUnit(au, keyframe: keyframe, generation: gen)
            },
            onDisconnected: { [weak self] reason in
                DispatchQueue.main.async { self?.failed(reason, generation: gen) }
            },
            onStatsChanged: { [weak self] in
                DispatchQueue.main.async {
                    guard let self = self, self.isCurrent(gen) else { return }
                    self.checkNetwork()
                }
            },
            onClipboard: { [weak self] text in
                DispatchQueue.main.async { if let self = self, self.isCurrent(gen), !self.viewOnly, !self.paused, Msg.clipboardFits(text) { self.onClipboard?(text) } }
            },
            onFileResult: { [weak self] id, ok, msg in
                guard let self = self, self.isCurrent(gen) else { return }
                self.onFileResult?(id, ok, msg)
            },
            onFileAccept: { [weak self] id, val in
                guard let self = self, self.isCurrent(gen) else { return }
                self.onFileAccept?(id, val)
            },
            onFileChunk: { [weak self] id, seq, data in
                guard let self = self, self.isCurrent(gen) else { return }
                self.onFileChunk?(id, seq, data)
            },
            onFileFinish: { [weak self] id in
                guard let self = self, self.isCurrent(gen) else { return }
                self.onFileFinish?(id)
            },
            onDirList: { [weak self] reqId, ok, msg, path, entries in
                DispatchQueue.main.async { if let self = self, self.isCurrent(gen) { self.onDirList?(reqId, ok, msg, path, entries) } }
            },
            onAudioPcm: { [weak self] pcm in
                guard let self = self, self.isCurrent(gen) else { return }
                self.onAudioPcm?(pcm)
            },
            onHostNotice: { [weak self] text in
                DispatchQueue.main.async { if let self = self, self.isCurrent(gen) { self.onHostNotice?(text) } }
            },
            onWindows: { [weak self] wins in
                DispatchQueue.main.async { if let self = self, self.isCurrent(gen) { self.onWindows?(wins) } }
            },
            onDisplays: { [weak self] list in
                DispatchQueue.main.async { if let self = self, self.isCurrent(gen) { self.onDisplays?(list) } }
            }
        )

        let c = RemoteClient(config: cfg, listener: listener)
        client = c
        startTimers(generation: gen)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try c.connect()
            } catch {
                c.close()
                let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                DispatchQueue.main.async { self?.failed(msg, generation: gen) }
            }
        }
    }

    // Main queue only. The decoder queue must first accept data from this
    // connection after resetForReconnect, even if the previous layer was ready.
    private func enterIfReady(_ generation: Int) {
        guard isCurrent(generation), state == .connecting, !backgrounded,
              authorizedAt != nil else { return }
        lock.lock()
        let submitted = pictureMonitor.submitted
        let hidden = hostPaused || requestedPause
        lock.unlock()
        let displayReady: Bool
        if #available(iOS 17.4, *) {
            displayReady = decoder.layer.isReadyForDisplay
        } else {
            displayReady = decoder.layer.status == .rendering
        }
        switch PictureStartup.check(authorizedAt: authorizedAt, now: SessionEngine.nowMs(),
                                    requiresVideo: requirePicture, paused: hidden,
                                    submitted: submitted, displayReady: displayReady) {
        case .waiting: return
        case .timedOut:
            failed("电脑已连接，但还没有可显示的画面，请重试或切回原电脑", generation: generation)
        case .ready:
            refreshStats()
            canRecover = true
            state = .connected
            reloading = false
            switchingTo = nil
            failReason = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
                if let self = self, self.isCurrent(generation) { self.retries = 0 }
            }
        }
    }

    func sendHorizontalWheel(_ x: Float, _ y: Float, delta: Int16) {
        if state == .connected && !viewOnly && !paused { client?.sendHorizontalWheel(x, y, delta: delta) }
    }

    func sendMouse(_ nx: Float, _ ny: Float, buttons: UInt8, wheel: Int16 = 0) {
        guard state == .connected && !viewOnly && !paused else { return }
        heldMouse = buttons & 7 == 0 ? nil : (nx, ny)
        client?.sendMouse(nx: nx, ny: ny, buttons: buttons, wheel: wheel)
    }

    func sendTextEdit(previous: String, current: String, generation: Int) -> Bool {
        guard generation == connectionGeneration, !viewOnly, !paused, !backgrounded,
              state == .connected, let active = client else { return false }
        guard let frames = Msg.textEdit(previous: previous, current: current) else {
            onHostNotice?("内容太长或格式不支持，请分段输入")
            return false
        }
        active.sendTextEdit(frames)
        return true
    }

    func sendKey(_ vk: UInt16, _ scan: UInt16, _ flags: UInt8) {
        guard state == .connected && !viewOnly && !paused else { return }
        let key = UInt32(vk) << 16 | UInt32(scan)
        if flags & Msg.keyDown != 0 {
            heldKeys[key] = (vk, scan, flags & ~Msg.keyDown)
        } else {
            heldKeys.removeValue(forKey: key)
        }
        client?.sendKey(vk: vk, scan: scan, flags: flags)
    }

    func requestKeyframe() {
        client?.requestKeyframe()
    }

    private func checkNetwork() {
        guard authorizedAt != nil, let snap = client?.snapshot() else { return }
        let fresh = snap.pongCount != lastPongCount
        lastPongCount = snap.pongCount
        lock.lock()
        let depth = pictures.count
        let behind = fresh && pictureMonitor.consumePressure(depth: depth)
        lock.unlock()
        let next = relayBudget.observe(rtt: fresh ? snap.rttMs : 0,
            received: snap.rxFps, hostFps: snap.hostFps, paused: backgrounded || paused || snap.videoPaused,
            decoderBehind: behind, lost: snap.auLost > lastLost)
        lastLost = snap.auLost
        if qualityHint != next { qualityHint = next }
    }

    func dismissQualityHint() {
        relayBudget.dismiss()
        qualityHint = nil
    }

    func setVideo(fps: Int, kbps: Int) {
        relayBudget = RelayVideoBudget(currentKbps: kbps)
        dismissQualityHint()
        guard cfg.fps != fps || cfg.kbps != kbps else { return }
        cfg.fps = fps
        cfg.kbps = kbps
        client?.sendVideo(fps: fps, kbps: kbps)
    }

    /// 发送本机剪贴板文本到被控端。
    func setClipboardSync(_ enabled: Bool) { client?.setClipboardSync(enabled && !viewOnly && !paused) }
    func sendClipboard(_ text: String) {
        guard !viewOnly && !paused else { return }
        client?.sendClipboard(text: text)
    }

    /// 请求被控端窗口列表。
    func requestWindows() {
        client?.requestWindows()
    }

    /// 切换到被控端指定窗口。
    func switchWindow(hwnd: UInt64) {
        guard !viewOnly && !paused else { return }
        client?.switchWindow(hwnd: hwnd)
    }

    /// 系统快捷操作（锁定桌面 / 重启 / 关机）。
    func systemAction(_ action: UInt8) {
        guard !viewOnly && !paused else { return }
        client?.sendSystemAction(action)
    }

    /// 主机设置同步。
    func hostConfig(key: UInt8, value: Bool) {
        guard !viewOnly || (!value && (key == Msg.cfgMute || key == Msg.cfgPrivacy)) else { return }
        if key == Msg.cfgPrivacy {
            if value { releaseInputs() }
            pausePicture(value, fromHost: false, generation: connectionGeneration)
        }
        client?.sendHostConfig(key: key, value: value)
    }

    /// 手动解锁被控端安全桌面（密码仅本机保存，用户主动触发才发送）。
    func sendAutoUnlock(_ password: String) {
        guard !viewOnly && !paused else { return }
        client?.sendAutoUnlock(password)
    }

    /// 请求被控端显示器列表。
    func requestDisplays() {
        client?.requestDisplays()
    }

    /// 切换被控端采集显示器。
    func setDisplay(index: Int) {
        guard !viewOnly && !paused else { return }
        releaseInputs()
        client?.setDisplay(index: index)
    }


    // MARK: - 0.8.14：双向文件传输 / 目录 / 声音通道转发

    // 任务保留发起时的连接。后台上传线程不能动态拿到另一台电脑的 client。
    func transferClient() -> RemoteClient? {
        guard !viewOnly, state == .connected, let client = client, client.snapshot().connected else { return nil }
        return client
    }

    func setAudio(_ enabled: Bool) { client?.setAudio(enabled) }
    func setMic(_ enabled: Bool) { client?.setMic(enabled && !viewOnly && !paused) }
    func sendMicPcm(_ pcm: [UInt8]) { if !viewOnly && !paused { client?.sendMicPcm(pcm) } }

    private func pausePicture(_ value: Bool, fromHost: Bool, generation: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped, connGen == generation else { return }
        let old = hostPaused || requestedPause
        if fromHost { hostPaused = value } else { requestedPause = value }
        let now = hostPaused || requestedPause
        guard old != now else { return }
        pictureMonitor = PictureMonitor()
        lastMediaAt = SessionEngine.nowMs()
        decodeEpoch += 1
        pictures.clear()
        drainScheduled = false
        awaitingKeyframe = true
        awaitingSince = lastMediaAt
        if now {
            decodeQueue.async { [weak self] in
                guard let self = self, self.isCurrent(generation) else { return }
                self.decoder.resetForReconnect()
            }
        } else {
            requestVideoRefresh(generation)
        }
    }

    private func requestVideoRefresh(_ generation: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isCurrent(generation) else { return }
            self.client?.requestKeyframe()
        }
    }

    private func decoderLostSync(generation: Int) {
        lock.lock()
        guard !stopped, connGen == generation else { lock.unlock(); return }
        pictures.clear()
        pictureMonitor.lostSync()
        awaitingKeyframe = true
        awaitingSince = SessionEngine.nowMs()
        lock.unlock()
        requestVideoRefresh(generation)
    }

    private func handleAccessUnit(_ au: [UInt8], keyframe: Bool, generation: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped, connGen == generation, !hostPaused, !requestedPause else { return }
        lastMediaAt = SessionEngine.nowMs()
        guard keyframe || !awaitingKeyframe else { return }
        guard pictures.offer(au, keyframe: keyframe, arrived: lastMediaAt) else {
            pictureMonitor.lostSync()
            awaitingKeyframe = true
            awaitingSince = lastMediaAt
            requestVideoRefresh(generation)
            return
        }
        awaitingKeyframe = false
        awaitingSince = 0
        guard !drainScheduled else { return }
        drainScheduled = true
        let epoch = decodeEpoch
        decodeQueue.async { [weak self] in
            guard let self = self else { return }
            while true {
                self.lock.lock()
                guard !self.stopped, self.connGen == generation, self.decodeEpoch == epoch else {
                    self.lock.unlock()
                    return
                }
                guard let arrival = self.pictures.oldestAt, let frame = self.pictures.pop() else {
                    self.drainScheduled = false
                    self.lock.unlock()
                    return
                }
                self.lock.unlock()
                autoreleasepool { self.decoder.feed(frame) }
                self.lock.lock()
                let accepted = !self.stopped && self.connGen == generation &&
                    self.decodeEpoch == epoch && !self.awaitingKeyframe
                let first = accepted && self.pictureMonitor.record(start: arrival, end: SessionEngine.nowMs())
                self.lock.unlock()
                if first {
                    DispatchQueue.main.async { [weak self] in self?.enterIfReady(generation) }
                }
            }
        }
    }

    private var isStopped: Bool {
        lock.lock()
        let s = stopped
        lock.unlock()
        return s
    }

    /// 0.8.51：当前设备解不了 H.264 High 4:4:4 时，记住结果并让主机立刻切回 4:2:0 真兼容流。
    private func fallbackFrom444() {
        RemoteClient.h264444Allowed = false
        print("GVRC 4:4:4 解码失败，自动切回 H.264 4:2:0")
        lock.lock()
        pictures.clear()
        pictureMonitor.lostSync()
        awaitingKeyframe = true
        awaitingSince = SessionEngine.nowMs()
        lock.unlock()
        client?.sendCodec(0)
        client?.requestKeyframe()
    }

    /// 进入（或保持）等关键帧状态；不立即请求关键帧，由看门狗统一节流请求。
    private func awaitKeyframe() {
        lock.lock()
        if !awaitingKeyframe {
            awaitingKeyframe = true
            awaitingSince = SessionEngine.nowMs()
        }
        lock.unlock()
    }

    private func startTimers(generation: Int) {
        // 看门狗：进入等关键帧状态后，若超过 3s 仍未收到自然关键帧（编码器 GOP=1s），
        // 才向主机请求一次关键帧（主机侧会重启编码器，代价高，需节流）。
        let wd = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
        wd.schedule(deadline: .now() + 0.2, repeating: .milliseconds(200))
        wd.setEventHandler { [weak self] in
            guard let self = self, self.isCurrent(generation), self.authorizedAt != nil, !self.backgrounded else { return }
            if self.state == .connecting { self.enterIfReady(generation) }
            guard self.isCurrent(generation) else { return }
            if self.paused {
                self.lock.lock()
                self.lastMediaAt = SessionEngine.nowMs()
                self.lastKfRequest = self.lastMediaAt
                self.lock.unlock()
                return
            }
            self.lock.lock()
            let awaiting = self.awaitingKeyframe
            let since = self.awaitingSince
            let lastReq = self.lastKfRequest
            let last = self.lastMediaAt
            self.lock.unlock()
            let now = SessionEngine.nowMs()
            let silence = last > 0 && now > last ? now - last : 0
            if silence > 12000 {
                self.failed("画面传输中断，请检查网络或电脑端的编码状态", generation: generation)
                return
            }
            if (silence >= 3000 || self.waitingForPicture || (awaiting && since > 0 && now &- since >= 3000)) && now &- lastReq >= 3000 {
                self.lock.lock()
                self.lastKfRequest = now
                self.lock.unlock()
                self.client?.requestKeyframe()
            }
        }
        wd.resume()
        watchdogTimer = wd

        let st = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
        st.schedule(deadline: .now() + 0.5, repeating: .milliseconds(500))
        st.setEventHandler { [weak self] in
            self?.refreshStats()
        }
        st.resume()
        statsTimer = st
    }

    private func refreshStats() {
        guard let c = client else { return }
        let snap = c.snapshot()
        var s = SessionStats()
        s.rxFps = snap.rxFps
        lock.lock()
        s.localSubmitMs = pictureMonitor.lastMs
        lock.unlock()
        s.rxKbps = snap.rxKbps
        s.rttMs = snap.rttMs
        s.hostFps = snap.hostFps
        s.hostKbps = snap.hostKbps
        s.lost = snap.auLost
        s.mediaOk = snap.mediaPathOk
        s.desktopState = snap.desktopState
        s.videoPaused = snap.videoPaused
        if let inf = snap.info {
            s.videoW = videoW > 0 ? videoW : Int(inf.videoW)
            s.videoH = videoH > 0 ? videoH : Int(inf.videoH)
            s.hostName = inf.hostName
        }
        stats = s
    }

    /// 停止网络收发与后台定时器（保留解码器，让断开画面定格在最后一帧）。
    private func haltNetwork() {
        watchdogTimer?.cancel()
        watchdogTimer = nil
        statsTimer?.cancel()
        statsTimer = nil
        client?.close()
        client = nil
        lock.lock()
        pictures.clear()
        drainScheduled = false
        lock.unlock()
    }

    /// 完全释放（退出会话页时调用，可重复调用）。
    /// 0.8.22：decoder.release() 改为排进解码串行队列执行——等在途 feed 全部跑完再 flush 图层，
    /// 不再在主线程与 decodeQueue 并发操作 AVSampleBufferDisplayLayer；同时置 stopped 让残留 AU 一律丢弃。
    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
        invalidateConnection()
        onSessionReset = nil
        onClipboard = nil
        onHostNotice = nil
        onDisplays = nil
        onFileResult = nil
        onFileAccept = nil
        onFileChunk = nil
        onFileFinish = nil
        onDirList = nil
        let dec = decoder
        decodeQueue.async {
            dec.release()
        }
    }

    static func nowMs() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds / 1_000_000
    }
}

/// 键盘事件发送：文本走 Unicode 通道，功能键走 VK+扫描码。
enum Keys {
    static let vkBack: UInt16 = 0x08
    static let vkTab: UInt16 = 0x09
    static let vkReturn: UInt16 = 0x0D
    static let vkEscape: UInt16 = 0x1B
    static let vkLeft: UInt16 = 0x25
    static let vkUp: UInt16 = 0x26
    static let vkRight: UInt16 = 0x27
    static let vkDown: UInt16 = 0x28
    static let vkDelete: UInt16 = 0x2E

    private static let scanEsc: UInt16 = 0x01
    private static let scanBack: UInt16 = 0x0E
    private static let scanTab: UInt16 = 0x0F
    private static let scanReturn: UInt16 = 0x1C

    /// 把一个 Character 拆成 UTF-16 码元（BMP 外字符拆代理对）。
    static func utf16Units(_ ch: Character) -> [UInt16] {
        var units: [UInt16] = []
        for scalar in ch.unicodeScalars {
            let v = scalar.value
            if v <= 0xFFFF {
                units.append(UInt16(v))
            } else {
                let u = v - 0x10000
                units.append(UInt16(0xD800 + (u >> 10)))
                units.append(UInt16(0xDC00 + (u & 0x3FF)))
            }
        }
        return units
    }

    static func sendUnicode(_ engine: SessionEngine, _ ch: Character) {
        for unit in utf16Units(ch) {
            engine.sendKey(0, unit, Msg.keyUnicode | Msg.keyDown)
            engine.sendKey(0, unit, Msg.keyUnicode)
        }
    }

    static func sendVk(_ engine: SessionEngine, vk: UInt16, scan: UInt16, extended: Bool = false) {
        let base: UInt8 = extended ? Msg.keyExtended : 0
        engine.sendKey(vk, scan, base | Msg.keyDown)
        engine.sendKey(vk, scan, base)
    }

    static func enter(_ engine: SessionEngine) {
        sendVk(engine, vk: vkReturn, scan: scanReturn)
    }

    static func backspace(_ engine: SessionEngine) {
        sendVk(engine, vk: vkBack, scan: scanBack)
    }

    static func tab(_ engine: SessionEngine) {
        sendVk(engine, vk: vkTab, scan: scanTab)
    }

    static func escape(_ engine: SessionEngine) {
        sendVk(engine, vk: vkEscape, scan: scanEsc)
    }

    /// Ctrl + Shift + Esc：被控端任务管理器。
    static func sendCtrlShiftEsc(_ engine: SessionEngine) {
        engine.sendKey(0xA2, 0x1D, Msg.keyDown)
        engine.sendKey(0xA0, 0x2A, Msg.keyDown)
        engine.sendKey(0x1B, 0x01, Msg.keyDown)
        engine.sendKey(0x1B, 0x01, 0)
        engine.sendKey(0xA0, 0x2A, 0)
        engine.sendKey(0xA2, 0x1D, 0)
    }

    /// Win + Ctrl + ←/→：切换被控端虚拟桌面。
    static func ctrlWinArrow(_ engine: SessionEngine, right: Bool) {
        let arrow: UInt16 = right ? 0x27 : 0x25
        let scan: UInt16 = right ? 0x4D : 0x4B
        engine.sendKey(0xA2, 0x1D, Msg.keyDown)
        engine.sendKey(0x5B, 0x5B, Msg.keyExtended | Msg.keyDown)
        engine.sendKey(arrow, scan, Msg.keyExtended | Msg.keyDown)
        engine.sendKey(arrow, scan, Msg.keyExtended)
        engine.sendKey(0x5B, 0x5B, Msg.keyExtended)
        engine.sendKey(0xA2, 0x1D, 0)
    }

    /// Win + Ctrl + D：新建虚拟桌面。
    static func ctrlWinD(_ engine: SessionEngine) {
        engine.sendKey(0xA2, 0x1D, Msg.keyDown)
        engine.sendKey(0x5B, 0x5B, Msg.keyExtended | Msg.keyDown)
        engine.sendKey(0x44, 0x20, Msg.keyDown)
        engine.sendKey(0x44, 0x20, 0)
        engine.sendKey(0x5B, 0x5B, Msg.keyExtended)
        engine.sendKey(0xA2, 0x1D, 0)
    }

    /// Win + D：显示桌面（最小化所有窗口 / 再按恢复）。
    static func winD(_ engine: SessionEngine) {
        engine.sendKey(0x5B, 0x5B, Msg.keyExtended | Msg.keyDown)
        engine.sendKey(0x44, 0x20, Msg.keyDown)
        engine.sendKey(0x44, 0x20, 0)
        engine.sendKey(0x5B, 0x5B, Msg.keyExtended)
    }

    /// Win + Tab：任务视图（「展示所有窗口」，与 Windows 快捷键一致）。
    static func winTab(_ engine: SessionEngine) {
        engine.sendKey(0x5B, 0x5B, Msg.keyExtended | Msg.keyDown)
        engine.sendKey(0x09, 0x0F, Msg.keyDown)
        engine.sendKey(0x09, 0x0F, 0)
        engine.sendKey(0x5B, 0x5B, Msg.keyExtended)
    }
}
