import SwiftUI
import Darwin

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

    private static var logURL: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("gvrc_crash.log")
    }

    static func install() {
        guard !installed else { return }
        installed = true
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