import SwiftUI
import UIKit

@main
struct GvrcIOSApp: App {
    @Environment(\.scenePhase) private var phase

    init() {
        CrashLogger.install()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .onAppear { CrashLogger.setForeground(phase == .active) }
                .onChange(of: phase) { CrashLogger.setForeground($0 == .active) }
        }
    }
}

// 本地诊断只保留时间、构建、异常类型和调用栈，不收集输入内容或设备标识。
// 日志放入本机缓存。致命信号由系统处理，避免在信号处理器中分配内存或加锁。
enum CrashLogger {
    private static let fileLock = NSLock()
    private static let worker = DispatchQueue(label: "gvrc.hang.watchdog", qos: .utility)
    private static var timer: DispatchSourceTimer?
    private static var generation = 0
    private static var pendingSince: UInt64?
    private static var reported = false
    static let byteLimit = 96 * 1024

    static func install() {
        NSSetUncaughtExceptionHandler { ex in
            let stack = ex.callStackSymbols.prefix(32).map { String($0.prefix(200)) }
            CrashLogger.record("crash", ex.name.rawValue + "\n" + stack.joined(separator: "\n"))
        }
    }

    private static func record(_ kind: String, _ detail: String) {
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let text = "\n\(Date().timeIntervalSince1970) v\(version)(\(build)) \(kind)\n\(detail)\n"
        appendBounded(Data(text.utf8), to: dir.appendingPathComponent("gvrc_\(kind).log"))
    }

    static func appendBounded(_ data: Data, to url: URL) {
        guard data.count <= byteLimit, fileLock.try() else { return }
        defer { fileLock.unlock() }
        do {
            if !FileManager.default.fileExists(atPath: url.path) {
                try data.write(to: url, options: .atomic)
                return
            }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            let size = try handle.seekToEnd()
            if size > UInt64(byteLimit - data.count) {
                try handle.truncate(atOffset: 0)
                try handle.seek(toOffset: 0)
            }
            try handle.write(contentsOf: data)
        } catch {
            // 缓存可能已由系统释放，不影响当前会话。
        }
    }

    // All watchdog state is confined to worker. One outstanding probe is enough
    // even if the main thread is blocked for a long time.
    static func setForeground(_ active: Bool) {
        worker.async {
            guard active != (timer != nil) else { return }
            generation &+= 1
            pendingSince = nil
            reported = false
            timer?.cancel()
            timer = nil
            guard active else { return }
            let id = generation
            let clock = DispatchSource.makeTimerSource(queue: worker)
            clock.setEventHandler { tick(id) }
            timer = clock
            clock.schedule(deadline: .now(), repeating: .seconds(1), leeway: .milliseconds(100))
            clock.resume()
        }
    }

    private static func tick(_ id: Int) {
        guard generation == id else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        if let since = pendingSince {
            let elapsed = (now - since) / 1_000_000
            if elapsed >= 3000 && !reported {
                reported = true
                record("hang", "main thread stalled for \(elapsed)ms")
            }
            return
        }
        pendingSince = now
        DispatchQueue.main.async {
            worker.async {
                guard generation == id else { return }
                pendingSince = nil
                reported = false
            }
        }
    }
}
