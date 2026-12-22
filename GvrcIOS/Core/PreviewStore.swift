import UIKit
import Darwin

/// 设备桌面预览缓存（对照 UU「可控设备」卡片 / 详情页的预览屏）。
///
/// 隐私策略（0.7.1）：
/// - 被控端只在会话退出那一刻拍快照并强模糊后才下发；GET 不再实时抓屏。
/// - 端上再做一次本地模糊兜底（兼容尚未升级的旧版被控端，避免旧端返回的清晰实时画面直接展示），
///   并一次性清理旧版本残留在本机的清晰截图（.blur_v2 标记）。
/// - 会话期间不再轮询预览；会话退出回到首页后才拉取最新「退出快照」。
final class PreviewStore {
    static let shared = PreviewStore()

    private let dir: URL
    private var mem: [String: UIImage] = [:]
    private var fetching = Set<String>()
    private var lastFetch: [String: TimeInterval] = [:]
    private let queue = DispatchQueue(label: "gvrc.preview", qos: .utility)
    private let maxJpeg = 2_000_000
    private let refreshGap: TimeInterval = 4.0
    private let blurWidth: CGFloat = 64

    private init() {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        dir = base.appendingPathComponent("previews", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let marker = dir.appendingPathComponent(".blur_v2")
        if !FileManager.default.fileExists(atPath: marker.path) {
            if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for f in files where f.pathExtension.lowercased() == "jpg" {
                    try? FileManager.default.removeItem(at: f)
                }
            }
            try? Data("v2".utf8).write(to: marker)
        }
    }

    /// 本地强模糊兜底：缩到 64px 宽再放大回原尺寸，任何输入都变成不可辨认的虚化图。
    private func blurJpeg(_ data: Data) -> Data? {
        guard let img = UIImage(data: data) else { return nil }
        let w = img.size.width, h = img.size.height
        guard w >= 8, h >= 8 else { return nil }
        let bw = min(blurWidth, w)
        let bh = max(1, (bw * h / w).rounded())
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        let small = UIGraphicsImageRenderer(size: CGSize(width: bw, height: bh), format: fmt).image { _ in
            img.draw(in: CGRect(x: 0, y: 0, width: bw, height: bh))
        }
        let big = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: fmt).image { _ in
            small.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return big.jpegData(compressionQuality: 0.68)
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

    /// 异步拉取被控端最近一次「会话退出快照」（模糊图）；本地再虚化一次兜底后写磁盘并回调。
    func refresh(id: String, ip: String?, force: Bool = false, completion: @escaping (UIImage) -> Void = { _ in }) {
        guard let ip = ip, !ip.isEmpty, DeviceIds.isIPv4Literal(ip), !id.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        if !force && now - (lastFetch[id] ?? 0) < refreshGap { return }
        if fetching.contains(id) { return }
        fetching.insert(id)
        lastFetch[id] = now
        queue.async { [weak self] in
            guard let self = self else { return }
            var raw = self.fetchJpeg(ip: ip, port: Limits.defaultPreviewPort)
            if (raw == nil || (raw?.count ?? 0) <= 100), force {
                // 刚退出会话时被控端可能还在拍退出快照（抓屏+模糊需几十毫秒），稍等重试一次
                Thread.sleep(forTimeInterval: 0.5)
                raw = self.fetchJpeg(ip: ip, port: Limits.defaultPreviewPort)
            }
            // 被控端 0.7.1+ 下发的是强模糊快照；旧版被控端可能回清晰实时图，这里本地再虚化兜底
            let data: Data? = raw.map { self.blurJpeg($0) ?? $0 }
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
