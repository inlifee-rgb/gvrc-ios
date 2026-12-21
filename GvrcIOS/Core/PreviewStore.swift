import UIKit
import Darwin

/// 设备桌面预览缓存（对照 UU「可控设备」卡片 / 详情页的预览屏）。
///
/// - 在线设备：向被控端 TCP 21119 拉取当前桌面缩略图（发 "GVP1"，回 "GVP1" + [u32 BE len] + JPEG），
///   显示在列表卡片与详情页预览区，并写入 Documents/previews，下次离线仍能看到上次画面。
/// - 离线设备：读本地缓存的最后一次缩略图；没有缓存时 UI 回退到渐变占位图。
/// - 会话期间会话页也会每 5 秒刷新一次，断开后「最近连接」设备保留最后画面。
final class PreviewStore {
    static let shared = PreviewStore()

    private let dir: URL
    private var mem: [String: UIImage] = [:]
    private var fetching = Set<String>()
    private var lastFetch: [String: TimeInterval] = [:]
    private let queue = DispatchQueue(label: "gvrc.preview", qos: .utility)
    private let maxJpeg = 2_000_000
    private let refreshGap: TimeInterval = 4.0

    private init() {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        dir = base.appendingPathComponent("previews", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func fileName(_ id: String) -> String {
        var s = ""
        for ch in id {
            if ch.isLetter || ch.isNumber || ch == "." || ch == "_" || ch == "-" {
                s.append(ch)
            } else {
                s.append("_")
            }
        }
        return s + ".jpg"
    }

    private func fileURL(_ id: String) -> URL {
        dir.appendingPathComponent(fileName(id))
    }

    /// 先查内存，再读磁盘（读一次后缓存到内存）。
    func cached(_ id: String) -> UIImage? {
        if let img = mem[id] { return img }
        guard let data = try? Data(contentsOf: fileURL(id)), let img = UIImage(data: data) else { return nil }
        mem[id] = img
        return img
    }

    /// 异步拉取被控端当前桌面缩略图（同设备 4 秒内不重复请求），成功后写磁盘并在主线程回调。
    func refresh(id: String, ip: String?, completion: @escaping (UIImage) -> Void = { _ in }) {
        guard let ip = ip, !ip.isEmpty, DeviceIds.isIPv4Literal(ip), !id.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        if now - (lastFetch[id] ?? 0) < refreshGap { return }
        if fetching.contains(id) { return }
        fetching.insert(id)
        lastFetch[id] = now
        queue.async { [weak self] in
            guard let self = self else { return }
            let data = self.fetchJpeg(ip: ip, port: Limits.defaultPreviewPort)
            DispatchQueue.main.async {
                self.fetching.remove(id)
                guard let data = data, data.count > 100, let img = UIImage(data: data) else { return }
                DispatchQueue.global(qos: .utility).async {
                    try? data.write(to: self.fileURL(id), options: .atomic)
                }
                self.mem[id] = img
                completion(img)
            }
        }
    }

    // MARK: - TCP 21119（GVP1 协议）

    private func fetchJpeg(ip: String, port: UInt16) -> Data? {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        let ok = ip.withCString { inet_pton(AF_INET, $0, &addr.sin_addr) }
        if ok != 1 { return nil }

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        if fd < 0 { return nil }
        defer { Darwin.close(fd) }

        var tv = timeval(tv_sec: 2, tv_usec: 0)
        let tvSize = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, tvSize)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, tvSize)
        var noSig: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSig, socklen_t(MemoryLayout<Int32>.size))

        let rc = withUnsafePointer(to: &addr) { p -> Int32 in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc != 0 { return nil }

        let req: [UInt8] = [0x47, 0x56, 0x50, 0x31] // "GVP1"
        let sent = req.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, 4, 0) }
        if sent != 4 { return nil }

        var hdr = [UInt8](repeating: 0, count: 8)
        if !readN(fd, &hdr, 8) { return nil }
        if hdr[0] != 0x47 || hdr[1] != 0x56 || hdr[2] != 0x50 || hdr[3] != 0x31 { return nil }
        let len = (Int(hdr[4]) << 24) | (Int(hdr[5]) << 16) | (Int(hdr[6]) << 8) | Int(hdr[7])
        if len <= 0 || len > maxJpeg { return nil }
        var body = [UInt8](repeating: 0, count: len)
        if !readN(fd, &body, len) { return nil }
        return Data(body)
    }

    private func readN(_ fd: Int32, _ buf: inout [UInt8], _ n: Int) -> Bool {
        var off = 0
        while off < n {
            let r = buf.withUnsafeMutableBytes { p -> Int in
                guard let base = p.baseAddress else { return -1 }
                return Darwin.recv(fd, base + off, n - off, 0)
            }
            if r <= 0 { return false }
            off += r
        }
        return true
    }
}
