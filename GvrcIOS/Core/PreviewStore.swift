import UIKit
import Darwin

/// 设备卡片预览（对齐 UU「可控设备」卡片 / 详情页的桌面壁纸预览屏）。
///
/// 0.8.12：
/// - 被控端 0.32.0+ 通过 TCP 21119 下发「本机桌面壁纸」清晰缩略图（960×540，无抓屏、无模糊）；
/// - 端上不再做任何模糊处理，直接展示清晰 JPEG；
/// - 如果连不上被控端或旧版被控端仍下发模糊图，按 deviceId 稳定选用内置高清风景壁纸兜底，
///   保证每台设备都有清晰、不同的预览图，绝不回落到模糊/实时界面；
/// - 一次性清理旧版本 .blur_v2 缓存的模糊快照。
final class PreviewStore {
    static let shared = PreviewStore()

    private let dir: URL
    private var mem: [String: UIImage] = [:]
    private var builtIn: [String: UIImage] = [:]
    private var fetching = Set<String>()
    private var lastFetch: [String: TimeInterval] = [:]
    private let queue = DispatchQueue(label: "gvrc.preview", qos: .utility)
    private let maxJpeg = 2_000_000
    private let refreshGap: TimeInterval = 4.0
    private let builtInNames = ["wallpaper-garden", "wallpaper-meadow", "wallpaper-coast", "wallpaper-forest"]

    private init() {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        dir = base.appendingPathComponent("previews", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        /// 0.8.29：清掉旧缓存（中继场景下 C 的壁纸曾被误取成 A 的并缓存到 C 名下）。
        let marker = dir.appendingPathComponent(".wallpaper_v4")
        if !FileManager.default.fileExists(atPath: marker.path) {
            if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for f in files where f.pathExtension.lowercased() == "jpg" {
                    try? FileManager.default.removeItem(at: f)
                }
            }
            try? Data("v4".utf8).write(to: marker)
        }
        for name in builtInNames {
            if let img = UIImage(named: name) { builtIn[name] = img }
        }
    }

    /// 按 deviceId 稳定分配一张内置高清壁纸（每台电脑不同、跨重启一致）。
    func builtIn(_ id: String) -> UIImage? {
        guard !builtInNames.isEmpty else { return nil }
        var h: UInt64 = 14695981039346656037
        for b in id.utf8 {
            h ^= UInt64(b)
            h = h &* 1099511628211
        }
        let name = builtInNames[Int(h % UInt64(builtInNames.count))]
        return builtIn[name]
    }

    /// 展示用：只返回被控端真实桌面壁纸缓存。
    /// 0.8.27：没有真实缓存时返回 nil，由界面按 deviceId 生成各自不同的占位预览；
    /// 不再拿 4 张内置风景图按哈希冒充多台电脑的壁纸（4 选 1 极易撞图，看起来就像两台电脑壁纸一样）。
    func wallpaper(_ id: String) -> UIImage? {
        cached(id)
    }

    /// 由 deviceId 稳定生成的 64 位散列（占位图配色用，同一设备跨重启颜色一致，不同设备颜色不同）。
    static func seed(_ id: String) -> UInt64 {
        var h: UInt64 = 14695981039346656037
        for b in id.utf8 {
            h ^= UInt64(b)
            h = h &* 1099511628211
        }
        // 再混一轮，避免相似 ID（纯数字相邻）落在相近色相
        h ^= h >> 33
        h = h &* 0xff51afd7ed558ccd
        h ^= h >> 33
        return h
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

    /// 异步拉取被控端桌面壁纸清晰缩略图；不模糊，写磁盘并回调。
    /// port：普通设备用 21119；走中继（控制端口非 21116）时用中继控制端口，中继按 GVP1 首包转发到 C 的 21119。
    func refresh(id: String, ip: String?, port: UInt16 = Limits.defaultPreviewPort, force: Bool = false, completion: @escaping (UIImage) -> Void = { _ in }) {
        guard let ip = ip, !ip.isEmpty, DeviceIds.isIPv4Literal(ip), !id.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        if !force && now - (lastFetch[id] ?? 0) < refreshGap { return }
        if fetching.contains(id) { return }
        let fetchPort = port == 0 ? Limits.defaultPreviewPort : port
        fetching.insert(id)
        lastFetch[id] = now
        queue.async { [weak self] in
            guard let self = self else { return }
            var raw = self.fetchJpeg(ip: ip, port: fetchPort)
            if (raw == nil || (raw?.count ?? 0) <= 100), force {
                Thread.sleep(forTimeInterval: 0.5)
                raw = self.fetchJpeg(ip: ip, port: fetchPort)
            }
            DispatchQueue.main.async {
                self.fetching.remove(id)
                guard let data = raw, data.count > 100, let img = UIImage(data: data), img.size.width >= 320 else { return }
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
