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
}

/// 更新清单（三端共用一份，客户端只取自己平台的条目）。
struct RemoteUpdateManifest: Decodable {
    let version: String?
    let build: Int?
    let force: Bool?
    let minVersion: String?
    let title: String?
    let notes: [String]?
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
}

/// 更新中心（单例）：启动自动检查 + 设置页手动检查。
/// 判定：远端 build > 当前 build（或 build 相同且版本号更大）才提示；
/// force=true 或当前版本 < minVersion 为强制更新，否则为可选更新。
final class UpdateCenter: ObservableObject {
    static let shared = UpdateCenter()
    static let manifestURL = URL(string: "https://github.com/inlifee-rgb/gvrc-releases/releases/latest/download/update.json")!

    @Published var pending: PendingUpdate?
    @Published var message: String?

    private var busy = false

    private init() {}

    var currentVersion: String {
        return Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    var currentBuild: Int {
        return Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0") ?? 0
    }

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

    /// 检查更新；manual=true 时对「已是最新 / 检查失败」通过 message 提示。
    func check(manual: Bool = false) {
        if busy {
            return
        }
        busy = true
        var req = URLRequest(url: Self.manifestURL)
        req.timeoutInterval = 8
        req.setValue("InfinityCat-iOS/" + currentVersion, forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { [weak self] data, _, error in
            DispatchQueue.main.async {
                self?.handle(data: data, error: error, manual: manual)
            }
        }.resume()
    }

    private func handle(data: Data?, error: Error?, manual: Bool) {
        defer { busy = false }
        guard let data = data,
              let manifest = try? JSONDecoder().decode(RemoteUpdateManifest.self, from: data),
              let target = manifest.platforms?["ios"] else {
            if manual {
                message = "无法连接更新服务器，请检查网络后重试"
            }
            return
        }
        let remoteVersion = target.version ?? manifest.version ?? ""
        let remoteBuild = target.build ?? manifest.build ?? 0
        if remoteVersion.isEmpty {
            if manual {
                message = "更新清单缺少版本号"
            }
            return
        }
        let newer = remoteBuild > currentBuild ||
            (remoteBuild == currentBuild && Self.compareVersions(remoteVersion, currentVersion) > 0)
        if !newer {
            if manual {
                message = "已是最新版本"
            }
            return
        }
        let forced = Self.isForced(
            currentVersion: currentVersion,
            force: manifest.force ?? false,
            minVersion: manifest.minVersion ?? ""
        )
        pending = PendingUpdate(
            forced: forced,
            version: remoteVersion,
            title: (manifest.title?.isEmpty == false) ? manifest.title! : "发现新版本",
            notes: manifest.notes ?? [],
            url: target.url.flatMap { URL(string: $0) },
            page: target.page.flatMap { URL(string: $0) }
        )
    }
}
