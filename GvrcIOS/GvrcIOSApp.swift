import SwiftUI
import Darwin
import UIKit

@main
struct GvrcIOSApp: App {
    init() {
        CrashLogger.install()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

/// 0.8.22：兜底崩溃落盘。App 闪退时把未捕获异常（名称 / 原因 / 堆栈）或致命信号写入
/// 「文件」App → 无限猫远程 → gvrc_crash.log，用于定位拿不到调试器时的线上闪退。
enum CrashLogger {
    private static var installed = false
    private static let beatLock = NSLock()
    private static var lastBeat = Date()

    private static var logURL: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("gvrc_crash.log")
    }

    private static var hangURL: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("gvrc_hang.log")
    }

    static func install() {
        guard !installed else { return }
        installed = true
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        append("\n===== \(stamp()) APP LAUNCH v\(ver)(\(build)) =====\n")
        // 0.8.33：启动时把上次崩溃/卡顿日志自动上传到局域网日志接收服务（A 机 18093），不用手动发文件。
        upload(kind: "crash", url: logURL)
        upload(kind: "hang", url: hangURL)
        startHangWatchdog()
        // 超过 7 天的旧日志自动清理
        if let u = logURL, let attrs = try? FileManager.default.attributesOfItem(atPath: u.path),
           let date = attrs[.modificationDate] as? Date, Date().timeIntervalSince(date) > 7 * 86400 {
            try? FileManager.default.removeItem(at: u)
        }
        NSSetUncaughtExceptionHandler { ex in
            let stack = ex.callStackSymbols.prefix(48).joined(separator: "\n")
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
            let text = "\n===== \(fmt.string(from: Date())) NSException =====\n\(ex.name.rawValue): \(ex.reason ?? "")\n\(stack)\n"
            CrashLogger.append(text)
        }
        let signals: [Int32] = [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP]
        for s in signals {
            signal(s) { sig in
                CrashLogger.appendSignal(sig)
                // 恢复默认处理并重新抛出，保留系统崩溃报告的行为
                signal(sig, SIG_DFL)
                raise(sig)
            }
        }
    }

    private static func append(_ text: String) {
        guard let u = logURL else { return }
        let data = Data(text.utf8)
        if let h = try? FileHandle(forWritingTo: u) {
            defer { try? h.close() }
            h.seekToEndOfFile()
            h.write(data)
        } else {
            try? data.write(to: u)
        }
    }

    /// 信号处理器里只用 POSIX 调用 + 栈上缓冲区，避免堆分配 / 锁。
    private static func stamp() -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return fmt.string(from: Date())
    }

    private static func append(_ text: String, to url: URL?) {
        guard let u = url else { return }
        let data = Data(text.utf8)
        if let h = try? FileHandle(forWritingTo: u) {
            defer { try? h.close() }
            h.seekToEndOfFile()
            h.write(data)
        } else {
            try? data.write(to: u)
        }
    }

    /// 0.8.32：主线程卡顿看门狗。主线程每 0.5s 打一次心跳；后台线程发现超过 3s 没心跳就写一条
    /// gvrc_hang.log（含版本与时长），用于定位「卡住后被杀 / 闪退」这种拿不到崩溃栈的场景。
    private static func startHangWatchdog() {
        markBeat()
        let q = DispatchQueue(label: "gvrc.hang.watchdog", qos: .utility)
        q.async {
            var lastLog = Date.distantPast
            while true {
                Thread.sleep(forTimeInterval: 1.0)
                beatLock.lock()
                let t = lastBeat
                beatLock.unlock()
                let gap = Date().timeIntervalSince(t)
                if gap > 3.0, Date().timeIntervalSince(lastLog) > 5.0 {
                    lastLog = Date()
                    let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
                    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
                    append("\n===== \(stamp()) HANG main-thread blocked \(String(format: "%.1f", gap))s v\(ver)(\(build)) =====\n", to: hangURL)
                    upload(kind: "hang", url: hangURL)
                }
            }
        }
    }

    private static func markBeat() {
        beatLock.lock()
        lastBeat = Date()
        beatLock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            markBeat()
        }
    }

    // MARK: - 0.8.33 日志自动上传（局域网 A 机日志接收服务，端口 18093）

    private static let receiverToken = "gvrc-log-828811"
    private static let receiverHosts = ["192.168.31.13", "192.168.0.104"]

    static func upload(kind: String, url: URL?, attempt: Int = 0) {
        guard attempt < receiverHosts.count else { return }
        guard let u = url, let data = try? Data(contentsOf: u), !data.isEmpty else { return }
        let dev = UIDevice.current.identifierForVendor?.uuidString ?? "ios-device"
        let ver = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") + "(" + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?") + ")"
        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = receiverHosts[attempt]
        comps.port = 18093
        comps.path = "/gvrc-log"
        comps.queryItems = [
            URLQueryItem(name: "token", value: receiverToken),
            URLQueryItem(name: "device", value: dev),
            URLQueryItem(name: "kind", value: kind),
            URLQueryItem(name: "version", value: ver)
        ]
        guard let endpoint = comps.url else { return }
        var req = URLRequest(url: endpoint, timeoutInterval: 3)
        req.httpMethod = "POST"
        req.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        URLSession.shared.dataTask(with: req) { _, resp, err in
            if let http = resp as? HTTPURLResponse, http.statusCode == 200, err == nil { return }
            upload(kind: kind, url: url, attempt: attempt + 1)
        }.resume()
    }

    private static func appendSignal(_ sig: Int32) {
        guard let path = logURL?.path else { return }
        let fd = path.withCString { open($0, O_WRONLY | O_CREAT | O_APPEND, 0o644) }
        if fd < 0 { return }
        var buf: [UInt8] = Array("\n===== gvrc_crash signal=".utf8)
        var n = sig < 0 ? -sig : sig
        if n == 0 {
            buf.append(48)
        } else {
            var digits: [UInt8] = []
            while n > 0 {
                digits.append(UInt8(48 + n % 10))
                n /= 10
            }
            buf.append(contentsOf: digits.reversed())
        }
        buf.append(10)
        _ = buf.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        close(fd)
    }
}