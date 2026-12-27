import Foundation
import Combine

/// 更新清单里的单平台条目（GitHub Releases 的 update.json）。
struct RemoteUpdateTarget: Decodable {
    let version: String?
    let build: Int?
    let url: String?
    let page: String?
    let size: Int64?
    let sha256: String?
    let title: String?
    let notes: [String]?
    let date: String?
}

/// 更新清单（三端共用一份，客户端只取自己平台的条目）。
struct RemoteUpdateManifest: Decodable {
    let version: String?
    let build: Int?
    let force: Bool?
    let minVersion: String?
    let title: String?
    let notes: [String]?
    let date: String?
    let platforms: [String: RemoteUpdateTarget]?
}

/// 待展示的更新（forced=true 强制更新不可跳过；false 可选择更新，可「稍后」）。
struct PendingUpdate: Identifiable {
    let id = UUID()
    let forced: Bool
    let version: String
    let title: String
    let notes: [String]
    let url: URL?
    let page: URL?
    var size: Int64 = 0
    var date: String = ""
}

/// 0.8.43：手动检查更新时的状态卡片（检查中 → 已是最新 / 检查失败）。
enum UpdateCheckState: Equatable {
    case checking
    case upToDate(String)
    case failed(String)
}

/// 更新中心（单例）：启动自动检查 + 设置页手动检查。
/// 判定：远端 build > 当前 build（或 build 相同且版本号更大）才提示；
/// force=true 或当前版本 < minVersion 为强制更新，否则为可选更新。
final class UpdateCenter: ObservableObject {
    static let shared = UpdateCenter()
    static let manifestURL = URL(string: "https://github.com/inlifee-rgb/gvrc-releases/releases/latest/download/update.json")!

    @Published var pending: PendingUpdate?
    @Published var message: String?
    /// 手动检查的状态卡片；nil 表示不显示
    @Published var checkState: UpdateCheckState?
    /// 点过「稍后 / 跳过」后，「检查更新」这一行挂红色小标「有新版本」
    @Published var laterVersion: String?

    private var busy = false
    private let skipKey = "gvrc.update.skip"

    private init() {}

    var currentVersion: String {
        return Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    var currentBuild: Int {
        return Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0") ?? 0
    }

    var isChecking: Bool { checkState == .checking }

    static func compareVersions(_ a: String, _ b: String) -> Int {
        func parts(_ v: String) -> [Int] {
            var s = v.trimmingCharacters(in: .whitespacesAndNewlines)
            while s.hasPrefix("v") || s.hasPrefix("V") {
                s.removeFirst()
            }
            let seps = CharacterSet(charactersIn: ".-+ ")
            return s.components(separatedBy: seps).filter { !$0.isEmpty }.map { comp in
                var n = 0
                for c in comp {
                    if let d = c.wholeNumberValue {
                        n = n * 10 + d
                    } else {
                        break
                    }
                }
                return n
            }
        }
        let pa = parts(a)
        let pb = parts(b)
        let count = max(pa.count, pb.count)
        for i in 0..<count {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y {
                return x < y ? -1 : 1
            }
        }
        return 0
    }

    /// 发布策略预留接口：force=true 或当前版本低于 minVersion 时强制更新，其余为可选更新。
    static func isForced(currentVersion: String, force: Bool, minVersion: String) -> Bool {
        if force {
            return true
        }
        if !minVersion.isEmpty && compareVersions(currentVersion, minVersion) < 0 {
            return true
        }
        return false
    }

    // MARK: - 稍后 / 跳过

    func later(_ u: PendingUpdate) {
        laterVersion = u.version
        pending = nil
    }

    func skip(_ u: PendingUpdate) {
        UserDefaults.standard.set(u.version, forKey: skipKey)
        laterVersion = u.version
        pending = nil
    }

    func dismissCheckCard() {
        if checkState != .checking {
            checkState = nil
        }
    }

    // MARK: - 检查

    /// 检查更新；manual=true 时显示「检查中」卡片，并对「已是最新 / 检查失败」给出结果卡片。
    func check(manual: Bool = false) {
        if busy {
            return
        }
        busy = true
        let started = Date()
        if manual {
            checkState = .checking
        }
        var req = URLRequest(url: Self.manifestURL)
        req.timeoutInterval = 10
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("InfinityCat-iOS/" + currentVersion, forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, error in
            // 手动检查时「检查中」至少显示 0.6 秒，避免一闪而过
            let elapsed = Date().timeIntervalSince(started)
            let wait = manual ? max(0, 0.6 - elapsed) : 0
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                self?.handle(data: data, resp: resp, error: error, manual: manual)
            }
        }.resume()
    }

    private func failReason(_ error: Error?, _ resp: URLResponse?) -> String {
        if let e = error as? URLError {
            switch e.code {
            case .timedOut: return "连接超时（10 秒）"
            case .notConnectedToInternet: return "没有网络连接"
            case .cannotFindHost, .dnsLookupFailed: return "无法解析更新服务器地址"
            default: return "网络错误（\(e.code.rawValue)）"
            }
        }
        if let h = resp as? HTTPURLResponse, h.statusCode != 200 {
            return "服务器返回 HTTP \(h.statusCode)"
        }
        return "更新清单无法解析"
    }

    private func handle(data: Data?, resp: URLResponse?, error: Error?, manual: Bool) {
        defer { busy = false }
        guard let data = data,
              let manifest = try? JSONDecoder().decode(RemoteUpdateManifest.self, from: data),
              let target = manifest.platforms?["ios"] else {
            if manual {
                checkState = .failed(failReason(error, resp))
            }
            return
        }
        let remoteVersion = target.version ?? manifest.version ?? ""
        let remoteBuild = target.build ?? manifest.build ?? 0
        if remoteVersion.isEmpty {
            if manual {
                checkState = .failed("更新清单缺少版本号")
            }
            return
        }
        let newer = remoteBuild > currentBuild ||
            (remoteBuild == currentBuild && Self.compareVersions(remoteVersion, currentVersion) > 0)
        if !newer {
            laterVersion = nil
            if manual {
                checkState = .upToDate(currentVersion)
            }
            return
        }
        let forced = Self.isForced(
            currentVersion: currentVersion,
            force: manifest.force ?? false,
            minVersion: manifest.minVersion ?? ""
        )
        let notes = (target.notes?.isEmpty == false ? target.notes : manifest.notes) ?? []
        let title = [target.title, manifest.title].compactMap { $0 }.first { !$0.isEmpty } ?? "发现新版本"
        var u = PendingUpdate(
            forced: forced,
            version: remoteVersion,
            title: title,
            notes: notes.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
            url: target.url.flatMap { URL(string: $0) },
            page: target.page.flatMap { URL(string: $0) }
        )
        u.size = target.size ?? 0
        u.date = target.date ?? manifest.date ?? ""
        checkState = nil
        // 自动检查时，跳过的版本不再弹，只挂小标（强制更新不受影响）
        if !manual && !forced && UserDefaults.standard.string(forKey: skipKey) == remoteVersion {
            laterVersion = remoteVersion
            return
        }
        pending = u
    }
}
