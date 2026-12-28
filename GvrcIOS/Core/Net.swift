import Foundation
import Darwin

/// 网络线程持有的读写完成之前，描述符不能被另一条连接复用。
/// 关闭只禁止新借用并唤醒 TCP 读写，绝不在 UI 线程等阻塞中的 I/O。
private final class SocketLifetime {
    private let lock = NSLock()
    private let fd: Int32
    private var active = 0
    private var closing = false

    init(_ fd: Int32) { self.fd = fd }

    var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closing
    }

    func acquire() -> Int32? {
        lock.lock()
        defer { lock.unlock() }
        guard !closing else { return nil }
        active += 1
        return fd
    }

    func release() {
        lock.lock()
        active -= 1
        let finish = closing && active == 0
        lock.unlock()
        if finish { _ = Darwin.close(fd) }
    }

    func close(stream: Bool) {
        lock.lock()
        guard !closing else { lock.unlock(); return }
        closing = true
        if stream { _ = Darwin.shutdown(fd, SHUT_RDWR) }
        let finish = active == 0
        lock.unlock()
        if finish { _ = Darwin.close(fd) }
    }

    deinit { close(stream: false) }
}

final class TcpConnection {
    private let handle: SocketLifetime
    private let writeLock = NSLock()
    var isClosed: Bool { handle.isClosed }

    init(host: String, port: UInt16, timeout: TimeInterval = 6.0) throws {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        if inet_pton(AF_INET, host, &addr.sin_addr) != 1 {
            throw GvrcError.connect("请输入有效的 IPv4 地址")
        }
        let s = socket(AF_INET, SOCK_STREAM, 0)
        if s < 0 {
            throw GvrcError.connect("无法创建网络连接，请稍后重试")
        }
        var one: Int32 = 1
        _ = setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        let flags = fcntl(s, F_GETFL, 0)
        guard flags >= 0, fcntl(s, F_SETFL, flags | O_NONBLOCK) >= 0 else {
            Darwin.close(s)
            throw GvrcError.connect("无法初始化网络连接")
        }
        let rc = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(s, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc != 0 {
            if errno != EINPROGRESS {
                Darwin.close(s)
                throw GvrcError.connect("电脑未接受连接，请确认网络和远程协助状态")
            }
            var pfd = pollfd(fd: s, events: Int16(POLLOUT), revents: 0)
            let pr = poll(&pfd, 1, Int32(timeout * 1000))
            if pr <= 0 {
                let reason = pr == 0 ? "连接超时，请检查电脑和网络后重试" : "连接中断，请重试"
                Darwin.close(s)
                throw GvrcError.connect(reason)
            }
            var soErr: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            if getsockopt(s, SOL_SOCKET, SO_ERROR, &soErr, &len) != 0 || soErr != 0 {
                Darwin.close(s)
                throw GvrcError.connect("电脑未接受连接，请确认网络和远程协助状态")
            }
        }
        var noDelay: Int32 = 1
        _ = setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &noDelay, socklen_t(MemoryLayout<Int32>.size))
        handle = SocketLifetime(s)
    }

    func write(_ data: Data) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard let f = handle.acquire() else { throw GvrcError.io("连接已关闭") }
        defer { handle.release() }
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let total = raw.count
            var off = 0
            while off < total {
                if isClosed { throw GvrcError.io("连接已关闭") }
                if ProcessInfo.processInfo.systemUptime >= deadline { throw GvrcError.io("控制通道发送超时") }
                let n = send(f, base + off, total - off, 0)
                if n < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK {
                        var pending = pollfd(fd: f, events: Int16(POLLOUT), revents: 0)
                        let result = poll(&pending, 1, 250)
                        if result < 0 && errno != EINTR { throw GvrcError.io("控制通道已断开") }
                        continue
                    }
                    throw GvrcError.io("发送失败，请检查网络后重试")
                }
                if n == 0 { throw GvrcError.io("发送失败：连接已关闭") }
                off += n
            }
        }
    }

    /// 读满 n 字节；对端关闭 / 超时 / 出错返回 nil。
    func readExact(_ n: Int, deadline: Date?) -> Data? {
        if n <= 0 { return Data() }
        guard let f = handle.acquire() else { return nil }
        defer { handle.release() }
        var out = Data(count: n)
        var off = 0
        while off < n {
            if isClosed { return nil }
            var timeoutMs: Int32 = 500
            if let d = deadline {
                let remain = d.timeIntervalSinceNow
                if remain <= 0 { return nil }
                timeoutMs = Int32(min(max(remain * 1000.0, 1.0), 500.0))
            }
            var pfd = pollfd(fd: f, events: Int16(POLLIN), revents: 0)
            let pr = poll(&pfd, 1, timeoutMs)
            if pr < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if pr == 0 { continue }
            let got: Int = out.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> Int in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return recv(f, base + off, n - off, 0)
            }
            if got > 0 {
                off += got
                continue
            }
            if got == 0 { return nil }
            if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
            return nil
        }
        return out
    }

    func close() { handle.close(stream: true) }
}

/// UDP 套接字：发现广播与媒体收发共用。
final class UdpSocket {
    private let handle: SocketLifetime
    var isClosed: Bool { handle.isClosed }

    init(broadcast: Bool = false) throws {
        let s = socket(AF_INET, SOCK_DGRAM, 0)
        if s < 0 {
            throw GvrcError.io("无法启动媒体传输，请稍后重试")
        }
        var one: Int32 = 1
        _ = setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        if broadcast {
            _ = setsockopt(s, SOL_SOCKET, SO_BROADCAST, &one, socklen_t(MemoryLayout<Int32>.size))
        }
        var reuse: Int32 = 1
        _ = setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        // 关键帧往往 100~300 个分片连发，默认接收缓冲（约几十 KB）在弱网/高码率下会直接丢包；
        // 放大到 4MB，与 Android 端一致（系统可能自动限幅，设置失败不影响连接）。
        var rcv: Int32 = 4 * 1024 * 1024
        _ = setsockopt(s, SOL_SOCKET, SO_RCVBUF, &rcv, socklen_t(MemoryLayout<Int32>.size))
        handle = SocketLifetime(s)
    }

    func send(_ bytes: [UInt8], to host: String, port: UInt16) {
        guard let f = handle.acquire() else { return }
        defer { handle.release() }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        if inet_pton(AF_INET, host, &addr.sin_addr) != 1 { return }
        bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            _ = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    sendto(f, base, bytes.count, MSG_DONTWAIT, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    /// 等待并读取一个数据报；超时 / 关闭返回 nil。
    func receive(timeoutMs: Int32) -> ([UInt8], String)? {
        guard let f = handle.acquire() else { return nil }
        defer { handle.release() }
        var pfd = pollfd(fd: f, events: Int16(POLLIN), revents: 0)
        let pr = poll(&pfd, 1, timeoutMs)
        if pr <= 0 || isClosed { return nil }
        var buf = [UInt8](repeating: 0, count: 2048)
        var addr = sockaddr_in()
        var alen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let n: Int = withUnsafeMutablePointer(to: &addr) { ap in
            ap.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                buf.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> Int in
                    guard let base = raw.baseAddress else { return -1 }
                    return recvfrom(f, base, 2048, MSG_DONTWAIT, sa, &alen)
                }
            }
        }
        if n <= 0 { return nil }
        var a = addr.sin_addr
        var hostBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        if inet_ntop(AF_INET, &a, &hostBuf, socklen_t(INET_ADDRSTRLEN)) == nil { return nil }
        return (Array(buf[0..<n]), String(cString: hostBuf))
    }

    func close() { handle.close(stream: false) }
}
