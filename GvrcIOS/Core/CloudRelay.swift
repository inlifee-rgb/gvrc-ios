import Foundation
import Darwin

/// 0.8.39 云端中继（主控端 / iOS）：
/// 通过 HTTPS 域名的 WebSocket 连接 gvrc-api 中继，把手机上的 RemoteClient
/// 到 127.0.0.1 本地端口的 TCP 控制流和 UDP 媒体包桥接到被控电脑。
/// 这样手机在 5G / 外网也能连，不需要也不应该去连电脑的 192.168.x.x 内网 IP。
final class CloudRelayTunnel: NSObject, URLSessionWebSocketDelegate, URLSessionTaskDelegate {
    struct Endpoints {
        let controlPort: UInt16
        let mediaPort: UInt16
    }

    // 0.8.46：中继只走用户购买的 ipfrp，WSS 经 app.dorimi.cn:61625 加密，不经过阿里云
    private static let relayBase = "wss://app.dorimi.cn:61625/api/v1/relay/client"

    private let hostId: String
    private let token: String
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var listenFd: Int32 = -1
    private var udpFd: Int32 = -1
    private var clientFd: Int32 = -1
    private var udpPeer: sockaddr_in?
    private var stopped = false
    private var opened = false
    private var wsOpen = false
    private var controlPort: UInt16 = 0
    private var mediaPort: UInt16 = 0
    private var startCompletion: ((Result<Endpoints, Error>) -> Void)?
    private var startTimer: DispatchWorkItem?
    private var reconnectWork: DispatchWorkItem?
    private var pingTimer: DispatchSourceTimer?
    private let sendQueue = DispatchQueue(label: "gvrc.cloudrelay.ws.send")

    init(hostId: String, token: String) {
        self.hostId = hostId
        self.token = token
        super.init()
    }

    deinit {
        stop()
    }

    /// 启动本地中继代理并等待云端 WebSocket 打开。completion 始终在主线程回调。
    func start(completion: @escaping (Result<Endpoints, Error>) -> Void) {
        do {
            let tcp = try Self.bindLoopbackTCP()
            let udp: (fd: Int32, port: UInt16)
            do { udp = try Self.bindLoopbackUDP() }
            catch { Darwin.close(tcp.fd); throw error }
            lock.lock()
            if stopped {
                lock.unlock()
                Darwin.close(tcp.fd)
                Darwin.close(udp.fd)
                DispatchQueue.main.async { completion(.failure(TunnelError("已取消连接"))) }
                return
            }
            listenFd = tcp.fd
            controlPort = tcp.port
            udpFd = udp.fd
            mediaPort = udp.port
            startCompletion = completion
            lock.unlock()
        } catch {
            DispatchQueue.main.async { completion(.failure(error)) }
            return
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        // 0.8.52：绝不能设 60 秒！之前 timeoutIntervalForResource=60 会在用满 60 秒时强杀 WebSocket，
        // 控制 TCP 随之断开 → 手机端弹出「连接已断开 / 重试」。会话需要长时间常驻。
        cfg.timeoutIntervalForResource = 7 * 24 * 3600
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        lock.lock()
        if stopped { lock.unlock(); s.invalidateAndCancel(); return }
        session = s
        lock.unlock()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.acceptLoop() }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.udpLoop() }
        openWebSocket()

        let timeout = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            let already = self.opened
            self.lock.unlock()
            if !already {
                self.finishStart(.failure(TunnelError("连接云端中继超时，请确认电脑端已升级到最新版并保持在线")))
            }
        }
        lock.lock()
        startTimer = timeout
        lock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + 9.0, execute: timeout)
    }

    /// 结束会话时调用：关闭所有本地套接字与 WebSocket，不再自动重连。
    func stop() {
        lock.lock()
        if stopped { lock.unlock(); return }
        stopped = true
        startTimer?.cancel(); startTimer = nil
        reconnectWork?.cancel(); reconnectWork = nil
        pingTimer?.cancel(); pingTimer = nil
        let lf = listenFd; listenFd = -1
        let uf = udpFd; udpFd = -1
        // 读循环独占 close，其他线程只 shutdown 唤醒它，避免重复关闭被系统复用的描述符。
        if clientFd >= 0 { _ = Darwin.shutdown(clientFd, SHUT_RDWR); clientFd = -1 }
        udpPeer = nil
        let t = task; task = nil
        let s = session; session = nil
        let sc = startCompletion; startCompletion = nil
        wsOpen = false
        lock.unlock()
        if lf >= 0 { Darwin.close(lf) }
        if uf >= 0 { Darwin.close(uf) }
        t?.cancel(with: .goingAway, reason: nil)
        s?.invalidateAndCancel()
        if let sc = sc {
            DispatchQueue.main.async { sc(.failure(TunnelError("已取消连接"))) }
        }
    }

    private func finishStart(_ result: Result<Endpoints, Error>) {
        lock.lock()
        let sc = startCompletion
        startCompletion = nil
        let timer = startTimer
        startTimer = nil
        lock.unlock()
        timer?.cancel()
        if let sc = sc {
            DispatchQueue.main.async { sc(result) }
        }
    }

    private struct TunnelError: LocalizedError {
        let message: String
        init(_ m: String) { message = m }
        var errorDescription: String? { message }
    }

    // MARK: - WebSocket

    private func openWebSocket() {
        lock.lock()
        if stopped { lock.unlock(); return }
        let s = session
        lock.unlock()
        guard let s = s else { return }
        var comps = URLComponents(string: Self.relayBase)
        comps?.queryItems = [URLQueryItem(name: "hostId", value: hostId)]
        guard let url = comps?.url else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let t = s.webSocketTask(with: req)
        lock.lock()
        if stopped || task != nil { lock.unlock(); t.cancel(with: .goingAway, reason: nil); return }
        task = t
        wsOpen = false
        lock.unlock()
        t.resume()
        receiveNext(t)
        startPing(t)
    }

    /// 0.8.52：每 15 秒发一次 WebSocket Ping，既保活运营商 NAT / ipfrp，也能尽快发现死连接。
    private func startPing(_ t: URLSessionWebSocketTask) {
        lock.lock()
        guard !stopped, task === t else { lock.unlock(); return }
        pingTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 15, repeating: .seconds(15))
        pingTimer = timer
        lock.unlock()
        timer.setEventHandler { [weak self, weak t] in
            guard let self = self, let t = t else { return }
            self.lock.lock()
            let current = (self.task === t && !self.stopped && self.wsOpen)
            self.lock.unlock()
            if !current { return }
            t.sendPing { err in
                if let err = err {
                    self.handleSocketDown(t, error: err)
                }
            }
        }
        timer.resume()
    }

    private func receiveNext(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let message):
                self.lock.lock()
                let current = (self.task === t)
                self.lock.unlock()
                if !current { return }
                switch message {
                case .data(let d):
                    self.handleIncoming(d, from: t)
                case .string:
                    break
                @unknown default:
                    break
                }
                self.receiveNext(t)
            case .failure(let err):
                self.handleSocketDown(t, error: err)
            }
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocolName: String?) {
        lock.lock()
        if stopped || task !== webSocketTask { lock.unlock(); return }
        wsOpen = true
        opened = true
        let eps = Endpoints(controlPort: controlPort, mediaPort: mediaPort)
        let sc = startCompletion
        startCompletion = nil
        let timer = startTimer
        startTimer = nil
        lock.unlock()
        timer?.cancel()
        if let sc = sc {
            DispatchQueue.main.async { sc(.success(eps)) }
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        handleSocketDown(webSocketTask, error: TunnelError("云端中继连接已断开"))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let ws = task as? URLSessionWebSocketTask {
            handleSocketDown(ws, error: error ?? TunnelError("云端中继连接失败"))
        }
    }

    private func handleSocketDown(_ t: URLSessionWebSocketTask, error: Error?) {
        lock.lock()
        if task !== t { lock.unlock(); return }
        pingTimer?.cancel(); pingTimer = nil
        task = nil
        wsOpen = false
        // 读循环独占 close，其他线程只 shutdown 唤醒它，避免重复关闭被系统复用的描述符。
        if clientFd >= 0 { _ = Darwin.shutdown(clientFd, SHUT_RDWR); clientFd = -1 }
        udpPeer = nil
        let wasOpened = opened
        let isStopped = stopped
        let sc = startCompletion
        let timer = startTimer
        if sc != nil {
            startCompletion = nil
            startTimer = nil
        }
        lock.unlock()
        timer?.cancel()
        t.cancel(with: .goingAway, reason: nil)
        if let sc = sc {
            let msg = Self.friendlyError(error)
            DispatchQueue.main.async { sc(.failure(TunnelError(msg))) }
            return
        }
        if !wasOpened || isStopped { return }
        scheduleReconnect()
        // TCP 的 EOF 统一交给 SessionEngine 处理，避免两条回调同时重连。
    }

    private func scheduleReconnect() {
        lock.lock()
        if stopped { lock.unlock(); return }
        reconnectWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            let isStopped = self.stopped
            let hasTask = (self.task != nil)
            self.lock.unlock()
            if isStopped || hasTask { return }
            self.openWebSocket()
        }
        reconnectWork = work
        lock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private static func friendlyError(_ error: Error?) -> String {
        guard let err = error as NSError? else {
            return "电脑端云通道未连接，请确认电脑端已升级到最新版并保持在线"
        }
        if err.domain == NSURLErrorDomain {
            if err.code == NSURLErrorNotConnectedToInternet { return "当前没有网络，请连接网络后重试" }
            if err.code == NSURLErrorTimedOut { return "连接云端中继超时，请稍后重试" }
            return "电脑端云通道未连接，请确认电脑端已升级到最新版并保持在线"
        }
        return (error as? LocalizedError)?.errorDescription ?? "连接云端中继失败，请稍后重试"
    }

    // MARK: - 数据转发

    private func handleIncoming(_ data: Data, from source: URLSessionWebSocketTask) {
        guard data.count >= 2 else { return }
        let channel = data[data.startIndex]
        let body = data[data.startIndex + 1..<data.endIndex]
        if channel == 0x01 {
            lock.lock()
            let fd = task === source && clientFd >= 0 ? Darwin.dup(clientFd) : -1
            lock.unlock()
            guard fd >= 0 else { return }
            defer { Darwin.close(fd) }
            writeAll(fd, Data(body))
        } else if channel == 0x02 {
            lock.lock()
            let fd = udpFd
            let peer = task === source ? udpPeer : nil
            lock.unlock()
            guard fd >= 0, var p = peer else { return }
            let bytes = Data(body)
            bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                guard let base = raw.baseAddress, raw.count > 0 else { return }
                withUnsafePointer(to: &p) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        _ = sendto(fd, base, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
    }

    private func sendWs(_ t: URLSessionWebSocketTask, _ data: Data) {
        sendQueue.async { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            let current = self.task === t && self.wsOpen && !self.stopped
            self.lock.unlock()
            if !current { return }
            t.send(.data(data)) { [weak self] error in
                if let error = error { self?.handleSocketDown(t, error: error) }
            }
        }
    }

    private func acceptLoop() {
        while true {
            lock.lock()
            let stop = stopped
            let fd = listenFd
            let open = wsOpen
            lock.unlock()
            if stop || fd < 0 { break }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pr = poll(&pfd, 1, 200)
            if pr <= 0 { continue }
            if (Int32(pfd.revents) & Int32(POLLIN)) == 0 { continue }
            if !open {
                usleep(10_000)
                continue
            }
            var addr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let cfd = withUnsafeMutablePointer(to: &addr) { p -> Int32 in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    accept(fd, sa, &len)
                }
            }
            if cfd < 0 { continue }
            var one: Int32 = 1
            _ = setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            _ = setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
            lock.lock()
            guard !stopped, wsOpen, let current = task else {
                lock.unlock()
                closeSocket(cfd)
                continue
            }
            clientFd = cfd
            lock.unlock()
            // 当前代理只有一个控制客户端，下一轮 accept 等旧会话完全退出。
            tcpReadLoop(cfd, over: current)
        }
    }

    private func tcpReadLoop(_ fd: Int32, over connection: URLSessionWebSocketTask) {
        var buf = [UInt8](repeating: 0, count: 16384)
        while true {
            lock.lock()
            let stop = stopped
            let same = (clientFd == fd)
            let open = wsOpen
            let t = task
            lock.unlock()
            if stop || !same || !open || t !== connection { break }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pr = poll(&pfd, 1, 300)
            if pr <= 0 { continue }
            if (Int32(pfd.revents) & (Int32(POLLIN) | Int32(POLLHUP) | Int32(POLLERR))) == 0 { continue }
            let n = recv(fd, &buf, buf.count, 0)
            if n > 0 {
                var packet = Data(capacity: n + 1)
                packet.append(0x01)
                packet.append(contentsOf: buf[0..<n])
                sendWs(connection, packet)
            } else if n == 0 {
                break
            } else {
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                break
            }
        }
        lock.lock()
        let rotate = clientFd == fd && task === connection && !stopped
        if clientFd == fd { clientFd = -1 }
        lock.unlock()
        closeSocket(fd)
        if rotate { handleSocketDown(connection, error: nil) }
    }

    private func udpLoop() {
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            lock.lock()
            let stop = stopped
            let fd = udpFd
            lock.unlock()
            if stop || fd < 0 { break }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pr = poll(&pfd, 1, 300)
            if pr <= 0 { continue }
            var addr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &addr) { p -> Int in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    recvfrom(fd, &buf, buf.count, 0, sa, &len)
                }
            }
            if n <= 0 { continue }
            lock.lock()
            udpPeer = addr
            let open = wsOpen
            let t = task
            lock.unlock()
            guard open, let t = t else { continue }
            var packet = Data(capacity: n + 1)
            packet.append(0x02)
            packet.append(contentsOf: buf[0..<n])
            sendWs(t, packet)
        }
    }

    private func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            var off = 0
            let total = raw.count
            while off < total {
                let n = send(fd, base + off, total - off, 0)
                if n > 0 { off += n; continue }
                if n < 0 && errno == EINTR { continue }
                if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                    usleep(1000)
                    continue
                }
                break
            }
        }
    }

    private func closeSocket(_ fd: Int32) {
        _ = Darwin.shutdown(fd, SHUT_RDWR)
        _ = Darwin.close(fd)
    }

    // MARK: - 本地回环套接字

    private static func bindLoopbackTCP() throws -> (fd: Int32, port: UInt16) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        if fd < 0 { throw TunnelError("创建本地代理失败") }
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let brc = withUnsafePointer(to: &addr) { p -> Int32 in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if brc != 0 || listen(fd, 4) != 0 {
            Darwin.close(fd)
            throw TunnelError("创建本地代理监听失败")
        }
        var out = sockaddr_in()
        var olen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let grc = withUnsafeMutablePointer(to: &out) { p -> Int32 in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(fd, sa, &olen)
            }
        }
        if grc != 0 { Darwin.close(fd); throw TunnelError("创建本地代理监听失败") }
        return (fd, UInt16(bigEndian: out.sin_port))
    }

    private static func bindLoopbackUDP() throws -> (fd: Int32, port: UInt16) {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        if fd < 0 { throw TunnelError("创建本地 UDP 代理失败") }
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let brc = withUnsafePointer(to: &addr) { p -> Int32 in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if brc != 0 { Darwin.close(fd); throw TunnelError("创建本地 UDP 代理失败") }
        var out = sockaddr_in()
        var olen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let grc = withUnsafeMutablePointer(to: &out) { p -> Int32 in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(fd, sa, &olen)
            }
        }
        if grc != 0 { Darwin.close(fd); throw TunnelError("创建本地 UDP 代理失败") }
        return (fd, UInt16(bigEndian: out.sin_port))
    }
}