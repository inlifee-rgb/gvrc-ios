import Foundation
import CryptoKit

struct RemoteConfig {
    let host: String
    var port: UInt16 = Limits.defaultControlPort
    var mediaPort: UInt16 = Limits.defaultMediaPort
    var password: String
    var clientName: String = "GVRC-iOS"
    var fps: Int = 30
    var kbps: Int = 4000
    var setVideo: Bool = true
    var prefer444: Bool = true
    var expectedDeviceId: String = ""
    var relayAuto = false
}

struct RelayVideoBudget {
    typealias Rate = (fps: Int, kbps: Int)
    private static let rates: [Rate] = [(15, 700), (20, 1050), (24, 1500)]
    static let initial = rates[2]
    private var level = 2
    private var floor = Int.max
    private var hot = 0
    private var starved = 0
    private var clean = 0
    private var cooldown = 0
    private var recoverAfter = 14

    init(currentKbps: Int = initial.kbps) {
        level = Self.rates.firstIndex { $0.kbps == currentKbps } ?? 2
    }

    // Called on each new one-second stats sample, never from the display timer.
    mutating func observe(rtt: Int, received: Int, hostFps: Int, paused: Bool, decoderBehind: Bool = false) -> Rate? {
        guard !paused, (1...15000).contains(rtt) else {
            hot = 0
            starved = 0
            clean = paused ? 0 : max(0, clean - 2)
            return nil
        }
        floor = min(floor, rtt)
        if cooldown > 0 { cooldown -= 1; return nil }
        let excess = rtt - floor
        let fps = Self.rates[level].fps
        let expected = hostFps > 0 ? min(fps, hostFps) : fps
        let slow = expected >= 10 && received * 10 < expected * 7
        // Compare delivered pictures with actual host output. Brief jitter and
        // a low capture rate must not lower a healthy connection's quality.
        starved = hostFps > 0 && received > 0 && slow ? min(4, starved + 1) : 0
        let over = decoderBehind || excess >= 130 || rtt >= 650 || (slow && (excess >= 60 || rtt >= 320))
        hot = over ? min(3, hot + 1) : 0
        let healthy = !decoderBehind && !slow && received > 0 && excess < 55 && rtt < 400
        if healthy { clean = min(60, clean + 1) }
        else if hot >= 2 || starved >= 2 || received <= 0 { clean = 0 }
        else { clean = max(0, clean - 2) }
        if (hot >= 2 || starved >= 4) && level > 0 {
            level -= 1; cooldown = 3
        } else if clean >= recoverAfter && level < 2 {
            level += 1; cooldown = 5
            recoverAfter = min(60, recoverAfter * 2)
        } else { return nil }
        hot = 0; starved = 0; clean = 0
        return Self.rates[level]
    }
}
extension RemoteClient {
    /// 0.8.51：iOS 上 H.264 High 4:4:4 真彩是否可用（失败一次后持久关闭，避免每次连接黑屏重试）。
    static var h264444Allowed: Bool {
        get { UserDefaults.standard.object(forKey: "gvrc.h264444.disabled") as? Bool != true }
        set {
            if newValue { UserDefaults.standard.removeObject(forKey: "gvrc.h264444.disabled") }
            else { UserDefaults.standard.set(true, forKey: "gvrc.h264444.disabled") }
        }
    }
}

/// 写入线程繁忙时只合并连续的纯移动。按下、松开、滚轮和其他命令必须保持原顺序。
private final class PendingControlWrites {
    final class Item {
        fileprivate var data: Data
        init(_ data: Data) { self.data = data }
    }

    enum Result {
        case queued(Item)
        case merged
        case full
    }

    private let lock = NSLock()
    private var count = 0
    private var bytes = 0
    private var tailMove: Item?
    private var lastButtons: UInt8 = 0

    func reserve(_ data: Data, buttons: UInt8? = nil, wheel: Int16 = 0) -> Result {
        lock.lock()
        defer { lock.unlock() }
        let moveOnly = buttons != nil && buttons == lastButtons && wheel == 0
        if let buttons = buttons { lastButtons = buttons }
        if moveOnly, let tail = tailMove, tail.data.count == data.count {
            tail.data = data
            return .merged
        }
        guard count < 512, bytes + data.count <= 4 * 1024 * 1024 else { return .full }
        let item = Item(data)
        tailMove = moveOnly ? item : nil
        count += 1
        bytes += data.count
        return .queued(item)
    }

    func take(_ item: Item) -> Data {
        lock.lock()
        defer { lock.unlock() }
        if tailMove === item { tailMove = nil }
        count -= 1
        bytes -= item.data.count
        return item.data
    }
}

/// 与 Gvrc.Host 的完整会话：TCP 控制通道 + UDP 媒体通道。
/// 握手：Hello -> Challenge(16B nonce) -> Auth(HMAC-SHA256(password, nonce)) -> AuthResult(HostInfo)。
final class RemoteClient {
    // A lost reply does not invalidate a previously saved pairing.
    static let pairingReplyLost = "验证时连接中断"
    struct Listener {
        var onConnected: (HostInfo) -> Void = { _ in }
        var onGap: () -> Void = {}
        var onVideoPause: (Bool) -> Void = { _ in }
        var onAccessUnit: ([UInt8], Bool) -> Void = { _, _ in }
        var onDisconnected: (String) -> Void = { _ in }
        var onStatsChanged: () -> Void = {}
        var onClipboard: (String) -> Void = { _ in }
        var onFileResult: (UInt32, Bool, String) -> Void = { _, _, _ in }
        var onFileAccept: (UInt32, UInt64) -> Void = { _, _ in }
        var onFileChunk: (UInt32, UInt32, [UInt8]) -> Void = { _, _, _ in }
        var onFileFinish: (UInt32) -> Void = { _ in }
        var onDirList: (UInt32, Bool, String, String, [Msg.RemoteDirEntry]) -> Void = { _, _, _, _, _ in }
        var onAudioPcm: ([UInt8]) -> Void = { _ in }
        var onHostNotice: (String) -> Void = { _ in }
        var onWindows: ([HostWindow]) -> Void = { _ in }
        var onDisplays: ([HostDisplay]) -> Void = { _ in }
    }

    struct Snapshot {
        var info: HostInfo?
        var rttMs = 0
        var pongCount = 0
        var hostFps = 0
        var hostKbps: UInt32 = 0
        var hostViewers = 0
        var videoPaused = false
        var rxFps = 0
        var rxKbps: Float = 0
        var auCount: UInt64 = 0
        var auLost: UInt64 = 0
        var keyframeCount: UInt64 = 0
        var mediaPathOk = false
        var connected = false
        var desktopState = 0
    }

    private let cfg: RemoteConfig
    private let listener: Listener

    private let statsLock = NSLock()
    private var _info: HostInfo?
    private var _rttMs = 0
    private var _pongCount = 0
    private var _hostFps = 0
    private var _hostKbps: UInt32 = 0
    private var _hostViewers = 0
    private var _videoPaused = false
    private var _rxFps = 0
    private var _rxKbps: Float = 0
    private var _auCount: UInt64 = 0
    private var _auLost: UInt64 = 0
    private var _keyframeCount: UInt64 = 0
    private var _mediaPathOk = false
    private var _connected = false
    private var _desktopState = 0
    private var _nacksSent: UInt64 = 0
    private var _nackRounds: UInt64 = 0
    private var rxBytesTotal: UInt64 = 0

    private var tcp: TcpConnection?
    private var udp: UdpSocket?
    private var sessionId: UInt32 = 0
    private let writerQueue = DispatchQueue(label: "gvrc.writer", qos: .userInitiated)
    private let pending = PendingControlWrites()

    private let closedLock = NSLock()
    private var closedFlag = false

    private let notifyLock = NSLock()
    private var disconnectNotified = false

    private let kfLock = NSLock()
    private var lastKfRequest: UInt64 = 0

    init(config: RemoteConfig, listener: Listener) {
        self.cfg = config
        self.listener = listener
    }

    private var isClosed: Bool {
        closedLock.lock()
        defer { closedLock.unlock() }
        return closedFlag
    }

    static func nowMs() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds / 1_000_000
    }

    func snapshot() -> Snapshot {
        statsLock.lock()
        defer { statsLock.unlock() }
        return Snapshot(
            info: _info,
            rttMs: _rttMs,
            pongCount: _pongCount,
            hostFps: _hostFps,
            hostKbps: _hostKbps,
            hostViewers: _hostViewers,
            videoPaused: _videoPaused,
            rxFps: _rxFps,
            rxKbps: _rxKbps,
            auCount: _auCount,
            auLost: _auLost,
            keyframeCount: _keyframeCount,
            mediaPathOk: _mediaPathOk,
            connected: _connected,
            desktopState: _desktopState
        )
    }

    /// 阻塞完成握手并启动收发线程；失败抛异常（消息可直接展示）。在后台线程调用。
    func connect() throws {
        try openConnection(allowEarlyRetry: true)
    }

    private func openConnection(allowEarlyRetry: Bool) throws {
        guard !isClosed else { return }
        let conn = try TcpConnection(host: cfg.host, port: cfg.port, timeout: 6.0)
        closedLock.lock()
        if closedFlag { closedLock.unlock(); conn.close(); return }
        tcp = conn
        closedLock.unlock()
        let deadline = Date().addingTimeInterval(10)
        let hello = Data(Wire.frameBytes(type: MsgType.hello.rawValue, body: Msg.hello(clientName: cfg.clientName)))
        let challenge: Frame?
        do {
            try conn.write(hello)
            challenge = try Wire.readFrame(conn, deadline: deadline)
        } catch GvrcError.io(_) {
            challenge = nil
        }
        guard let chal = challenge else {
            guard !isClosed else { return }
            if allowEarlyRetry && deadline.timeIntervalSinceNow > 7 {
                conn.close()
                Thread.sleep(forTimeInterval: 0.35)
                try openConnection(allowEarlyRetry: false)
                return
            }
            throw GvrcError.connect(deadline.timeIntervalSinceNow <= 0 ? "连接超时，请检查电脑和网络后重试" : "主机未响应握手")
        }
        guard chal.type == MsgType.challenge.rawValue, chal.body.count == Limits.nonceSize else {
            throw GvrcError.connect("握手协议错误")
        }
        let key = SymmetricKey(data: Data(cfg.password.utf8))
        let mac = Array(HMAC<SHA256>.authenticationCode(for: Data(chal.body), using: key))
        do {
            try conn.write(Data(Wire.frameBytes(type: MsgType.auth.rawValue, body: mac)))
        } catch GvrcError.io(_) {
            throw GvrcError.connect(Self.pairingReplyLost)
        }
        guard let res = try Wire.readFrame(conn, deadline: deadline) else {
            throw GvrcError.connect(Self.pairingReplyLost)
        }
        guard res.type == MsgType.authResult.rawValue else {
            throw GvrcError.connect("鉴权协议错误")
        }
        let ar = try Msg.parseAuthResult(res.body)
        guard ar.ok, let inf = ar.info else {
            throw GvrcError.auth("鉴权失败：\(ar.message)")
        }

        guard inf.matchesDevice(cfg.expectedDeviceId) else {
            throw GvrcError.connect("连接的电脑与所选设备不一致，请刷新列表再连接")
        }
        statsLock.lock()
        _info = inf
        statsLock.unlock()
        sessionId = inf.sessionId

        if inf.codecSupported && cfg.prefer444 && RemoteClient.h264444Allowed {
            // 0.8.51：先于 SetVideo 下发，主机在 300ms 启动延迟内切到 H.264 High 4:4:4 真彩；
            // 4:2:0 色度减半会在放大平移时让小图标/彩色文字出现鱼鳞状彩色闪烁。
            try conn.write(Data(Wire.frameBytes(type: MsgType.setCodec.rawValue, body: Msg.setCodec(2))))
        }
        if cfg.setVideo {
            try conn.write(Data(Wire.frameBytes(type: MsgType.setVideo.rawValue, body: Msg.setVideo(fps: cfg.fps, kbps: cfg.kbps))))
        }

        let media = try UdpSocket(broadcast: false)
        closedLock.lock()
        if closedFlag { closedLock.unlock(); media.close(); return }
        udp = media
        closedLock.unlock()
        let bind = MediaPacket.encodeBind(sessionId: inf.sessionId)
        for _ in 0..<3 {
            media.send(bind, to: cfg.host, port: cfg.mediaPort)
        }

        statsLock.lock()
        _connected = true
        statsLock.unlock()

        listener.onConnected(inf)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.controlLoop() }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.udpLoop() }
        DispatchQueue.global(qos: .utility).async { [weak self] in self?.statsLoop() }
    }

    private func controlLoop() {
        guard let conn = tcp else { return }
        while !isClosed {
            let frame: Frame?
            do {
                frame = try Wire.readFrame(conn, deadline: Date().addingTimeInterval(15))
            } catch {
                break
            }
            guard let f = frame else { break }
            switch f.type {
            case MsgType.pong.rawValue:
                let ts = (try? Msg.parsePingPong(f.body)) ?? 0
                let now = UInt32(truncatingIfNeeded: RemoteClient.nowMs())
                let diff = Int32(bitPattern: now &- ts)
                statsLock.lock()
                _rttMs = max(0, Int(diff))
                _pongCount &+= 1
                statsLock.unlock()
            case MsgType.hostStats.rawValue:
                if let st = try? Msg.parseHostStats(f.body) {
                    statsLock.lock()
                    _hostFps = Int(st.fps)
                    _hostKbps = st.kbps
                    _hostViewers = Int(st.viewers)
                    let changed = _videoPaused != st.videoPaused
                    _videoPaused = st.videoPaused
                    statsLock.unlock()
                    if changed { listener.onVideoPause(st.videoPaused) }
                }
            case MsgType.clipboard.rawValue:
                if let text = try? Msg.parseClipboard(f.body), text.count <= 1_000_000 {
                    listener.onClipboard(text)
                }
            case MsgType.fileReject.rawValue:
                if let r = try? Msg.parseFileReject(f.body) {
                    listener.onFileResult(r.0, false, "被控端拒绝：" + r.1)
                }
            case MsgType.fileAccept.rawValue:
                if let r = try? Msg.parseFileAccept(f.body) {
                    listener.onFileAccept(r.0, r.1)
                }
            case MsgType.fileChunk.rawValue:
                if let r = try? Msg.parseFileChunk(f.body) {
                    listener.onFileChunk(r.0, r.1, r.2)
                }
            case MsgType.fileFinish.rawValue:
                if let id = try? Msg.parseFileFinish(f.body) {
                    listener.onFileFinish(id)
                }
            case MsgType.fileDone.rawValue:
                if let r = try? Msg.parseFileDone(f.body) {
                    listener.onFileResult(r.0, r.1, r.2)
                }
            case MsgType.dirList.rawValue:
                if let r = try? Msg.parseDirList(f.body) {
                    listener.onDirList(r.0, r.1, r.2, r.3, r.4)
                }
            case MsgType.hostNotice.rawValue:
                var nr = BodyReader(f.body)
                if let s = try? nr.str(), !s.isEmpty {
                    listener.onHostNotice(s)
                }
            case MsgType.windowList.rawValue:
                if let wins = try? Msg.parseWindowList(f.body) {
                    listener.onWindows(wins)
                }
            case MsgType.displayList.rawValue:
                if let ds = try? Msg.parseDisplayList(f.body) {
                    listener.onDisplays(ds)
                }
            case MsgType.desktopState.rawValue:
                if let b = f.body.first {
                    statsLock.lock()
                    _desktopState = Int(b)
                    statsLock.unlock()
                }
            case MsgType.disconnect.rawValue:
                notifyDisconnected()
                return
            default:
                break
            }
        }
        if !isClosed {
            notifyDisconnected()
        }
    }

    private func udpLoop() {
        guard let media = udp else { return }
        let bind = MediaPacket.encodeBind(sessionId: sessionId)
        let rx = OrderedFrameReceiver()
        var nackBuf: [Msg.NackEntry] = []
        var lastBind = RemoteClient.nowMs()
        var lastNackAt: UInt64 = 0
        var lastAudioSeq: UInt16 = 0
        var audioSeqInit = false
        var recentAudioSeq = Set<UInt16>()
        while !isClosed {
            // 排空本轮到达的 UDP 包（音频 5ms/包，需及时取走避免缓冲堆积）
            for index in 0..<64 {
                guard let (data, _) = media.receive(timeoutMs: index == 0 ? 12 : 0), !data.isEmpty else { break }
                if MediaPacket.isBindAck(data) {
                    statsLock.lock()
                    _mediaPathOk = true
                    statsLock.unlock()
                    lastBind = RemoteClient.nowMs()
                } else if data.count >= MediaPacket.headerSize,
                          MediaPacket.le32(data, 0) == MediaPacket.magicMedia,
                          MediaPacket.le32(data, 4) == sessionId {
                    rx.add(data, now: RemoteClient.nowMs())
                } else if data.count >= MediaPacket.audioHeaderSize,
                          MediaPacket.le32(data, 0) == MediaPacket.magicAudio,
                          MediaPacket.le32(data, 4) == sessionId {
                    let seq = MediaPacket.le16(data, 8)
                    let n = Int(MediaPacket.le16(data, 10))
                    if n > 0 && MediaPacket.audioHeaderSize + n <= data.count {
                        let fresh: Bool
                        if !audioSeqInit {
                            fresh = true; audioSeqInit = true
                        } else {
                            let diff = Int16(bitPattern: seq &- lastAudioSeq)
                            if diff <= 0 { fresh = false }
                            else if diff > 16 {
                                // 跳号较大（刚开或丢包）：清理旧集合后接收
                                recentAudioSeq.removeAll()
                                fresh = true
                            } else {
                                fresh = !recentAudioSeq.contains(seq)
                            }
                        }
                        if fresh {
                            lastAudioSeq = seq
                            recentAudioSeq.insert(seq)
                            if recentAudioSeq.count > 32 {
                                recentAudioSeq.removeAll()
                                recentAudioSeq.insert(seq)
                            }
                            listener.onAudioPcm(Array(data[MediaPacket.audioHeaderSize..<(MediaPacket.audioHeaderSize + n)]))
                        }
                    }
                }
            }
            if isClosed { break }

            // 按 frameId 顺序取出已完整的帧；缺片的帧靠 NACK 重传补齐
            let now = RemoteClient.nowMs()
            while true {
                let p = rx.pump(now: now)
                if p.result == .none { break }
                if p.result == .gap {
                    statsLock.lock()
                    _auLost += 1
                    statsLock.unlock()
                    listener.onGap()
                    continue
                }
                guard let au = p.au else { continue }
                statsLock.lock()
                _auCount += 1
                rxBytesTotal += UInt64(au.count)
                if p.keyframe { _keyframeCount += 1 }
                statsLock.unlock()
                listener.onAccessUnit(au, p.keyframe)
            }

            // 每 12ms 一轮：收集缺片，经 TCP 控制通道请主机补发
            if now &- lastNackAt >= 12 {
                lastNackAt = now
                nackBuf.removeAll(keepingCapacity: true)
                statsLock.lock()
                let rtt = _rttMs
                statsLock.unlock()
                rx.collectNacks(now: now, into: &nackBuf, rttMs: rtt)
                if !nackBuf.isEmpty {
                    statsLock.lock()
                    _nackRounds += 1
                    _nacksSent += UInt64(nackBuf.count)
                    statsLock.unlock()
                    sendFrame(type: MsgType.nack.rawValue, body: Msg.nackBatch(nackBuf))
                }
            }

            // 统一由 SessionEngine 根据首帧、画面静默和前后台状态请求关键帧。
            if now &- lastBind > 2000 {
                lastBind = now
                media.send(bind, to: cfg.host, port: cfg.mediaPort)
            }
            // The next poll wakes on the first datagram. Never sleep between full batches.
        }
    }

    private func statsLoop() {
        var lastCount: UInt64 = 0
        var lastBytes: UInt64 = 0
        var lastTime = RemoteClient.nowMs()
        while !isClosed {
            usleep(1_000_000)
            if isClosed { break }
            let now = RemoteClient.nowMs()
            let dt = max(now &- lastTime, 1)
            statsLock.lock()
            let c = _auCount
            let b = rxBytesTotal
            _rxFps = Int((c &- lastCount) &* 1000 / dt)
            _rxKbps = Float(Double(b &- lastBytes) * 8.0 / Double(dt))
            statsLock.unlock()
            lastCount = c
            lastBytes = b
            lastTime = now
            sendFrame(type: MsgType.ping.rawValue, body: Msg.pingPong(ts: UInt32(truncatingIfNeeded: now)))
            listener.onStatsChanged()
        }
    }

    private func sendFrame(type: UInt8, body: [UInt8], buttons: UInt8? = nil, wheel: Int16 = 0) {
        if isClosed { return }
        enqueue(Data(Wire.frameBytes(type: type, body: body)), buttons: buttons, wheel: wheel)
    }

    func sendTextEdit(_ frames: Data) {
        guard !isClosed, !frames.isEmpty else { return }
        enqueue(frames)
    }

    private func enqueue(_ data: Data, buttons: UInt8? = nil, wheel: Int16 = 0) {
        switch pending.reserve(data, buttons: buttons, wheel: wheel) {
        case .merged:
            return
        case .full:
            // 无法保证松开事件送达时立即结束会话，让电脑释放本连接的按键。
            notifyDisconnected()
            close()
        case .queued(let item):
            writerQueue.async { [weak self] in
                guard let self = self else { return }
                let frame = self.pending.take(item)
                guard !self.isClosed, let conn = self.tcp else { return }
                do { try conn.write(frame) }
                catch { self.notifyDisconnected(); self.close() }
            }
        }
    }

    func sendHorizontalWheel(_ x: Float, _ y: Float, delta: Int16) {
        sendFrame(type: MsgType.mouseHWheel.rawValue, body: Msg.horizontalWheel(nx: x, ny: y, delta: delta))
    }

    func sendMouse(nx: Float, ny: Float, buttons: UInt8, wheel: Int16 = 0) {
        let x = min(max(nx, 0), 1)
        let y = min(max(ny, 0), 1)
        sendFrame(type: MsgType.mouse.rawValue, body: Msg.mouse(nx: x, ny: y, buttons: buttons & 7, wheel: wheel), buttons: buttons & 7, wheel: wheel)
    }

    func sendKey(vk: UInt16, scan: UInt16, flags: UInt8) {
        sendFrame(type: MsgType.key.rawValue, body: Msg.key(vk: vk, scan: scan, flags: flags))
    }

    func requestKeyframe() {
        let now = RemoteClient.nowMs()
        kfLock.lock()
        if now &- lastKfRequest < 500 {
            kfLock.unlock()
            return
        }
        lastKfRequest = now
        kfLock.unlock()
        sendFrame(type: MsgType.requestKeyframe.rawValue, body: [])
    }

    /// 会话中动态切换画质（主机收到 SetVideo 后重启编码器，输出新参数的关键帧）。
    func sendVideo(fps: Int, kbps: Int) {
        sendFrame(type: MsgType.setVideo.rawValue, body: Msg.setVideo(fps: fps, kbps: kbps))
    }

    /// 0.8.51：切换视频编码（0=H.264 4:2:0 2=H.264 High 4:4:4 真彩）。
    func sendCodec(_ codec: UInt8) {
        sendFrame(type: MsgType.setCodec.rawValue, body: Msg.setCodec(codec))
    }

    /// 把本机剪贴板文本发送到被控端。
    func setClipboardSync(_ enabled: Bool) {
        sendFrame(type: MsgType.clipboardSync.rawValue, body: Msg.clipboardSync(enabled))
    }

    func sendClipboard(text: String) {
        guard Msg.clipboardFits(text) else { return }
        sendFrame(type: MsgType.clipboard.rawValue, body: Msg.clipboard(text: text))
    }

    /// 请求被控端可见窗口列表（结果通过 onWindows 回调）。
    func requestWindows() {
        sendFrame(type: MsgType.requestWindows.rawValue, body: Msg.requestWindows())
    }

    /// 把被控端指定窗口切到前台。
    func switchWindow(hwnd: UInt64) {
        sendFrame(type: MsgType.switchWindow.rawValue, body: Msg.switchWindow(hwnd: hwnd))
    }

    /// 系统快捷操作（锁定桌面 / 重启 / 关机）。
    func sendSystemAction(_ action: UInt8) {
        sendFrame(type: MsgType.systemAction.rawValue, body: Msg.systemAction(action))
    }

    /// 主机设置同步（结束后锁屏 / 静音运行 / 防窥模式 / 自动解锁标记）。
    func sendHostConfig(key: UInt8, value: Bool) {
        sendFrame(type: MsgType.hostConfig.rawValue, body: Msg.hostConfig(key: key, value: value))
    }

    /// 手动解锁被控端安全桌面（仅在用户主动点击且被控端处于锁屏/登录界面时调用）。
    func sendAutoUnlock(_ password: String) {
        sendFrame(type: MsgType.autoUnlock.rawValue, body: Msg.autoUnlock(password))
    }

    /// 请求被控端显示器列表（结果通过 onDisplays 回调）。
    func requestDisplays() {
        sendFrame(type: MsgType.listDisplays.rawValue, body: Msg.listDisplays())
    }

    /// 切换被控端采集的显示器。
    func setDisplay(index: Int) {
        sendFrame(type: MsgType.setDisplay.rawValue, body: Msg.setDisplay(index: index))
    }

    /// 同步写入一帧（在后台线程用于文件分片发送，保证顺序与背压）。
    private func writeFrameSync(_ data: Data) -> Bool {
        guard !isClosed else { return false }
        return writerQueue.sync {
            guard !self.isClosed, let conn = self.tcp else { return false }
            do {
                try conn.write(data)
                return true
            } catch {
                self.notifyDisconnected()
                self.close()
                return false
            }
        }
    }

    // MARK: - 双向文件传输 / 远程目录 / 声音通道（0.8.14 全量接真）

    private let micSeqLock = NSLock()
    private var micSeq: UInt16 = 0

    func sendFileOffer(id: UInt32, size: UInt64, name: String, dir: String = "", policy: UInt8 = Msg.filePolicyRename) -> Bool {
        writeFrameSync(Data(Wire.frameBytes(type: MsgType.fileOffer.rawValue,
                                            body: Msg.fileOffer(id: id, size: size, name: name, dir: dir, policy: policy))))
    }

    func sendFileChunk(id: UInt32, seq: UInt32, data: [UInt8]) -> Bool {
        writeFrameSync(Data(Wire.frameBytes(type: MsgType.fileChunk.rawValue, body: Msg.fileChunk(id: id, seq: seq, data: data))))
    }

    func sendFileFinish(id: UInt32, prefix: [UInt8]) -> Bool {
        writeFrameSync(Data(Wire.frameBytes(type: MsgType.fileFinish.rawValue, body: Msg.fileFinish(id: id, prefix: prefix))))
    }

    func sendFileCancel(id: UInt32) {
        sendFrame(type: MsgType.fileCancel.rawValue, body: Msg.fileCancel(id: id))
    }

    func sendFilePause(id: UInt32, paused: Bool) {
        sendFrame(type: MsgType.filePause.rawValue, body: Msg.filePause(id: id, paused: paused))
    }

    func sendFileDone(id: UInt32, ok: Bool, message: String) {
        sendFrame(type: MsgType.fileDone.rawValue, body: Msg.fileDone(id: id, ok: ok, message: message))
    }

    func requestDirList(reqId: UInt32, path: String) {
        sendFrame(type: MsgType.dirListReq.rawValue, body: Msg.dirListReq(reqId: reqId, path: path))
    }

    func sendDirOp(reqId: UInt32, op: UInt8, path: String, newName: String = "") {
        sendFrame(type: MsgType.dirOp.rawValue, body: Msg.dirOp(reqId: reqId, op: op, path: path, newName: newName))
    }

    func requestDownload(id: UInt32, fromOffset: UInt64, path: String, prefix: [UInt8]) {
        sendFrame(type: MsgType.downloadReq.rawValue, body: Msg.downloadReq(id: id, fromOffset: fromOffset, path: path, prefix: prefix))
    }

    /// 声音转发开关（Host 用 WASAPI loopback 推 GVA1 包）。
    func setAudio(_ enabled: Bool) {
        sendFrame(type: MsgType.audio.rawValue, body: Msg.audio(enabled))
    }

    /// 麦克风转发开关（本机采 16kHz/mono/16bit 推 GVK1 包）。
    func setMic(_ enabled: Bool) {
        sendFrame(type: MsgType.mic.rawValue, body: Msg.mic(enabled))
    }

    /// 发送一帧麦克风 PCM（640 字节 = 20ms @16kHz/mono/16bit）。
    func sendMicPcm(_ pcm: [UInt8]) {
        guard let media = udp, !isClosed, !pcm.isEmpty else { return }
        micSeqLock.lock()
        micSeq = micSeq &+ 1
        let seq = micSeq
        micSeqLock.unlock()
        media.send(MediaPacket.encodeMic(sessionId: sessionId, seq: seq, pcm: pcm),
                   to: cfg.host, port: cfg.mediaPort)
    }

    private func notifyDisconnected() {
        notifyLock.lock()
        if disconnectNotified || isClosed {
            notifyLock.unlock()
            return
        }
        disconnectNotified = true
        notifyLock.unlock()
        statsLock.lock()
        _connected = false
        statsLock.unlock()
        listener.onDisconnected("与主机的连接已断开")
    }

    /// 主动关闭（不会触发 onDisconnected）。
    func close() {
        closedLock.lock()
        if closedFlag {
            closedLock.unlock()
            return
        }
        closedFlag = true
        closedLock.unlock()
        statsLock.lock()
        _connected = false
        statsLock.unlock()
        // TCP EOF 使 Host 清理会话。主线程不等待可能堵塞的写锁。
        tcp?.close()
        udp?.close()
    }
}
