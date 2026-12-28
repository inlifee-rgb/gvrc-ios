import Foundation
import Combine
import UIKit

struct SessionStats {
    var rxFps = 0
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
    private var pendingCount = 0
    private let decodeQueue = DispatchQueue(label: "gvrc.decoder", qos: .userInitiated)
    private var watchdogTimer: DispatchSourceTimer?
    private var statsTimer: DispatchSourceTimer?
    private var started = false
    private var stopped = false
    private var connGen = 0
    private var decodeEpoch = 0
    private var lastMediaAt: UInt64 = 0
    private var retries = 0
    private var canRecover = false
    private var backgrounded = false
    private var recovery: DispatchWorkItem?
    var viewOnly = false

    private func isCurrent(_ gen: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !stopped && connGen == gen
    }

    private func invalidateConnection() {
        lock.lock()
        connGen += 1
        decodeEpoch += 1
        lock.unlock()
        recovery?.cancel()
        recovery = nil
        haltNetwork()
    }

    // 只由主线程决定是否重连。中继关闭本地 TCP 后由同一个断线入口处理。
    private func failed(_ reason: String, generation: Int) {
        guard isCurrent(generation) else { return }
        invalidateConnection()
        onSessionReset?()
        if reason.contains("鉴权失败") { canRecover = false }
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
        backgrounded = true
        recovery?.cancel()
    }

    func resumeConnection() {
        backgrounded = false
        if state == .connected {
            client?.requestKeyframe()
        } else if canRecover && (state == .failed || recovery != nil) {
            reconnect()
        }
    }

    init(cfg: RemoteConfig) {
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
        lock.lock()
        lastMediaAt = 0
        awaitingKeyframe = true
        awaitingSince = SessionEngine.nowMs()
        lastKfRequest = 0
        pendingCount = 0
        lock.unlock()
        // 0.8.22：AVSampleBufferDisplayLayer 的 flush / enqueue 必须在同一串行队列上调用。
        // 以前在调用线程（主线程 / 网络线程）直接 flush，与解码队列的 feed 并发操作图层会在退出或二次连接时崩溃。
        decodeQueue.async { [weak self] in
            guard let self = self, self.isCurrent(gen) else { return }
            self.decoder.onNeedKeyframe = { [weak self] in
                guard let self = self, self.isCurrent(gen) else { return }
                self.awaitKeyframe()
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
                    self.canRecover = true
                    self.lock.lock()
                    self.lastMediaAt = SessionEngine.nowMs()
                    self.lock.unlock()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
                        if let self = self, self.isCurrent(gen) { self.retries = 0 }
                    }
                    self.state = .connected
                    self.reloading = false
                    self.switchingTo = nil
                    self.failReason = nil
                }
            },
            onGap: { [weak self] in
                if let self = self, self.isCurrent(gen) { self.awaitKeyframe() }
            },
            onAccessUnit: { [weak self] au, keyframe in
                self?.handleAccessUnit(au, keyframe: keyframe, generation: gen)
            },
            onDisconnected: { [weak self] reason in
                DispatchQueue.main.async { self?.failed(reason, generation: gen) }
            },
            onStatsChanged: {},
            onClipboard: { [weak self] text in
                DispatchQueue.main.async { if let self = self, self.isCurrent(gen) { self.onClipboard?(text) } }
            },
            onFileResult: { [weak self] id, ok, msg in
                DispatchQueue.main.async { if let self = self, self.isCurrent(gen) { self.onFileResult?(id, ok, msg) } }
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

    func sendHorizontalWheel(_ x: Float, _ y: Float, delta: Int16) {
        if !viewOnly { client?.sendHorizontalWheel(x, y, delta: delta) }
    }

    func sendMouse(_ nx: Float, _ ny: Float, buttons: UInt8, wheel: Int16 = 0) {
        guard !viewOnly else { return }
        client?.sendMouse(nx: nx, ny: ny, buttons: buttons, wheel: wheel)
    }

    func sendKey(_ vk: UInt16, _ scan: UInt16, _ flags: UInt8) {
        guard !viewOnly else { return }
        client?.sendKey(vk: vk, scan: scan, flags: flags)
    }

    func requestKeyframe() {
        client?.requestKeyframe()
    }

    /// 会话中切换画质。
    func setVideo(fps: Int, kbps: Int) {
        client?.sendVideo(fps: fps, kbps: kbps)
    }

    /// 0.8.20：每次连上（含重连）按本地持久化的会话档位对齐主机，避免 UI 显示 30 帧而主机仍按全局预设 60 帧编码。
    /// 与握手参数一致时不重复下发，避免无谓重启 ffmpeg。
    func syncVideo(fps: Int, kbps: Int) {
        guard cfg.fps != fps || cfg.kbps != kbps else { return }
        setVideo(fps: fps, kbps: kbps)
    }

    /// 发送本机剪贴板文本到被控端。
    func sendClipboard(_ text: String) {
        guard !viewOnly else { return }
        client?.sendClipboard(text: text)
    }

    /// 请求被控端窗口列表。
    func requestWindows() {
        client?.requestWindows()
    }

    /// 切换到被控端指定窗口。
    func switchWindow(hwnd: UInt64) {
        guard !viewOnly else { return }
        client?.switchWindow(hwnd: hwnd)
    }

    /// 系统快捷操作（锁定桌面 / 重启 / 关机）。
    func systemAction(_ action: UInt8) {
        guard !viewOnly else { return }
        client?.sendSystemAction(action)
    }

    /// 主机设置同步。
    func hostConfig(key: UInt8, value: Bool) {
        guard !viewOnly else { return }
        client?.sendHostConfig(key: key, value: value)
    }

    /// 手动解锁被控端安全桌面（密码仅本机保存，用户主动触发才发送）。
    func sendAutoUnlock(_ password: String) {
        guard !viewOnly else { return }
        client?.sendAutoUnlock(password)
    }

    /// 请求被控端显示器列表。
    func requestDisplays() {
        client?.requestDisplays()
    }

    /// 切换被控端采集显示器。
    func setDisplay(index: Int) {
        client?.setDisplay(index: index)
    }


    // MARK: - 0.8.14：双向文件传输 / 目录 / 声音通道转发

    func sendFileOffer(id: UInt32, size: UInt64, name: String, dir: String = "", policy: UInt8 = Msg.filePolicyRename) {
        client?.sendFileOffer(id: id, size: size, name: name, dir: dir, policy: policy)
    }
    func sendFileChunk(id: UInt32, seq: UInt32, data: [UInt8]) {
        client?.sendFileChunk(id: id, seq: seq, data: data)
    }
    func sendFileFinish(id: UInt32) { client?.sendFileFinish(id: id) }
    func sendFileCancel(id: UInt32) { client?.sendFileCancel(id: id) }
    func sendFilePause(id: UInt32, paused: Bool) { client?.sendFilePause(id: id, paused: paused) }
    func sendFileDone(id: UInt32, ok: Bool, message: String) {
        client?.sendFileDone(id: id, ok: ok, message: message)
    }
    func requestDirList(reqId: UInt32, path: String) { client?.requestDirList(reqId: reqId, path: path) }
    func sendDirOp(reqId: UInt32, op: UInt8, path: String, newName: String = "") {
        client?.sendDirOp(reqId: reqId, op: op, path: path, newName: newName)
    }
    func requestDownload(id: UInt32, fromOffset: UInt64, path: String) {
        client?.requestDownload(id: id, fromOffset: fromOffset, path: path)
    }
    func setAudio(_ enabled: Bool) { client?.setAudio(enabled) }
    func setMic(_ enabled: Bool) { client?.setMic(enabled) }
    func sendMicPcm(_ pcm: [UInt8]) { client?.sendMicPcm(pcm) }

    private func handleAccessUnit(_ au: [UInt8], keyframe: Bool, generation: Int) {
        lock.lock()
        guard !stopped && connGen == generation else { lock.unlock(); return }
        lastMediaAt = SessionEngine.nowMs()
        if pendingCount >= 12 {
            decodeEpoch += 1
            pendingCount = 0
            awaitingKeyframe = true
            awaitingSince = lastMediaAt
        }
        if awaitingKeyframe {
            if !keyframe {
                lock.unlock()
                return
            }
            awaitingKeyframe = false
            awaitingSince = 0
        }
        pendingCount += 1
        let epoch = decodeEpoch
        lock.unlock()

        decodeQueue.async { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            let valid = !self.stopped && self.decodeEpoch == epoch
            self.lock.unlock()
            guard valid else { return }
            self.decoder.feed(au)
            self.lock.lock()
            if self.decodeEpoch == epoch { self.pendingCount = max(0, self.pendingCount - 1) }
            self.lock.unlock()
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
            guard let self = self, self.isCurrent(generation), self.state == .connected, !self.backgrounded else { return }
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
            if (silence >= 3000 || (awaiting && since > 0 && now &- since >= 3000)) && now &- lastReq >= 3000 {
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
        s.rxKbps = snap.rxKbps
        s.rttMs = snap.rttMs
        s.hostFps = snap.hostFps
        s.hostKbps = snap.hostKbps
        s.lost = snap.auLost
        s.mediaOk = snap.mediaPathOk
        s.desktopState = snap.desktopState
        if let inf = snap.info {
            s.videoW = Int(inf.videoW)
            s.videoH = Int(inf.videoH)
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
        pendingCount = 0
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
