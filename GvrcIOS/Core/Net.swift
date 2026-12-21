import Foundation
import Darwin

/// 阻塞式 TCP 连接：非阻塞 connect + poll 超时，读写基于 poll 以便随时响应关闭。
final class TcpConnection {
    private var fd: Int32 = -1
    private let writeLock = NSLock()
    private let stateLock = NSLock()
    private var closedFlag = false

    var isClosed: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return closedFlag
    }

    init(host: String, port: UInt16, timeout: TimeInterval = 6.0) throws {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        if inet_pton(AF_INET, host, &addr.sin_addr) != 1 {
            throw GvrcError.connect("无效的 IPv4 地址：\(host)")
        }
        let s = socket(AF_INET, SOCK_STREAM, 0)
        if s < 0 {
            throw GvrcError.connect("创建套接字失败：\(String(cString: strerror(errno)))")
        }
        var one: Int32 = 1
        _ = setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        let flags = fcntl(s, F_GETFL, 0)
        _ = fcntl(s, F_SETFL, flags | O_NONBLOCK)
        let rc = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(s, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc != 0 {
            if errno != EINPROGRESS {
                let e = String(cString: strerror(errno))
                Darwin.close(s)
                throw GvrcError.connect("连接 \(host):\(port) 失败：\(e)")
            }
            var pfd = pollfd(fd: s, events: Int16(POLLOUT), revents: 0)
            let pr = poll(&pfd, 1, Int32(timeout * 1000))
            if pr <= 0 {
                let reason = pr == 0 ? "超时" : String(cString: strerror(errno))
                Darwin.close(s)
                throw GvrcError.connect("连接 \(host):\(port) 失败：\(reason)")
            }
            var soErr: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            _ = getsockopt(s, SOL_SOCKET, SO_ERROR, &soErr, &len)
            if soErr != 0 {
                let e = String(cString: strerror(soErr))
                Darwin.close(s)
                throw GvrcError.connect("连接 \(host):\(port) 失败：\(e)")
            }
        }
        _ = fcntl(s, F_SETFL, flags)
        var noDelay: Int32 = 1
        _ = setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &noDelay, socklen_t(MemoryLayout<Int32>.size))
        fd = s
    }

    func write(_ data: Data) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        let f = fd
        if f < 0 { throw GvrcError.io("连接已关闭") }
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let total = raw.count
            var off = 0
            while off < total {
                let n = send(f, base + off, total - off, 0)
                if n < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK {
                        usleep(1000)
                        continue
                    }
                    throw GvrcError.io("发送失败：\(String(cString: strerror(errno)))")
                }
                if n == 0 { throw GvrcError.io("发送失败：连接已关闭") }
                off += n
            }
        }
    }

    /// 读满 n 字节；对端关闭 / 超时 / 出错返回 nil。
    func readExact(_ n: Int, deadline: Date?) -> Data? {
        if n <= 0 { return Data() }
        var out = Data(count: n)
        var off = 0
        while off < n {
            if isClosed { return nil }
            let f = fd
            if f < 0 { return nil }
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

    func close() {
        stateLock.lock()
        if closedFlag {
            stateLock.unlock()
            return
        }
        closedFlag = true
        let f = fd
        fd = -1
        stateLock.unlock()
        if f >= 0 {
            _ = Darwin.shutdown(f, SHUT_RDWR)
            _ = Darwin.close(f)
        }
    }
}

/// UDP 套接字：发现广播与媒体收发共用。
final class UdpSocket {
    private var fd: Int32 = -1
    private let lock = NSLock()
    private var closedFlag = false

    var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closedFlag
    }

    init(broadcast: Bool = false) throws {
        let s = socket(AF_INET, SOCK_DGRAM, 0)
        if s < 0 {
            throw GvrcError.io("创建 UDP 套接字失败：\(String(cString: strerror(errno)))")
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
        fd = s
    }

    func send(_ bytes: [UInt8], to host: String, port: UInt16) {
        let f = fd
        if f < 0 { return }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        if inet_pton(AF_INET, host, &addr.sin_addr) != 1 { return }
        bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            _ = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    sendto(f, base, bytes.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    /// 等待并读取一个数据报；超时 / 关闭返回 nil。
    func receive(timeoutMs: Int32) -> ([UInt8], String)? {
        let f = fd
        if f < 0 || isClosed { return nil }
        var pfd = pollfd(fd: f, events: Int16(POLLIN), revents: 0)
        let pr = poll(&pfd, 1, timeoutMs)
        if pr <= 0 { return nil }
        var buf = [UInt8](repeating: 0, count: 2048)
        var addr = sockaddr_in()
        var alen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let n: Int = withUnsafeMutablePointer(to: &addr) { ap in
            ap.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                buf.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> Int in
                    guard let base = raw.baseAddress else { return -1 }
                    return recvfrom(f, base, 2048, 0, sa, &alen)
                }
            }
        }
        if n <= 0 { return nil }
        var a = addr.sin_addr
        var hostBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        if inet_ntop(AF_INET, &a, &hostBuf, socklen_t(INET_ADDRSTRLEN)) == nil { return nil }
        return (Array(buf[0..<n]), String(cString: hostBuf))
    }

    func close() {
        lock.lock()
        let f = fd
        fd = -1
        closedFlag = true
        lock.unlock()
        if f >= 0 { _ = Darwin.close(f) }
    }
}
