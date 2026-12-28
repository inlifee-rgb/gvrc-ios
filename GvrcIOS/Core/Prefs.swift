import Foundation
import Security
import Combine
import UIKit
import ImageIO

struct FavoriteDevice: Codable, Identifiable {
    var name: String = ""
    var deviceId: String = ""
    var password: String = ""

    var id: String { deviceId + "|" + name }
}

struct RecentDevice: Codable, Identifiable {
    var name: String = ""
    var deviceId: String = ""
    var timeUnix: Int64 = 0

    var id: String { deviceId + "|" + String(timeUnix) }
}

struct QualityPreset: Identifiable {
    let key: String
    let title: String
    let desc: String
    let fps: Int
    let kbps: Int

    var id: String { key }
}

enum QualityPresets {
    // 0.8.36：手机默认改为 30fps/8Mbps（均衡）。之前默认 60fps/12Mbps 在 5G/外网/UDP 丢包下很容易堆积卡死。
    static let defaultKey = "balanced"
    static let all: [QualityPreset] = [
        QualityPreset(key: "smooth", title: "流畅", desc: "30 fps · 4 Mbps · 省流量，适合手机流量/弱网", fps: 30, kbps: 4000),
        QualityPreset(key: "balanced", title: "均衡（默认）", desc: "30 fps · 8 Mbps · 清晰度与流畅度平衡，外网更稳", fps: 30, kbps: 8000),
        QualityPreset(key: "hd", title: "高清", desc: "60 fps · 12 Mbps · 高帧率高码率，局域网清晰流畅", fps: 60, kbps: 12000),
        QualityPreset(key: "uhd", title: "超清 2K", desc: "60 fps · 20 Mbps · 2K/高分屏满血清晰度，局域网首选", fps: 60, kbps: 20000),
        QualityPreset(key: "esports", title: "电竞 90", desc: "90 fps · 12 Mbps · 高帧率低延迟（对齐 Windows 0.29）", fps: 90, kbps: 12000),
        QualityPreset(key: "pro", title: "极速 144", desc: "144 fps · 16 Mbps · 极致响应（源桌面需高刷）", fps: 144, kbps: 16000)
    ]

    static func byKey(_ key: String?) -> QualityPreset {
        all.first(where: { $0.key == key }) ?? all.first(where: { $0.key == defaultKey }) ?? all[0]
    }
}

enum Prefs {
    private static let kFav = "gvrc.favorites"
    private static let kRecent = "gvrc.recent"
    private static let kQuality = "gvrc.quality"
    private static let kKnownHosts = "gvrc.knownHosts"
    private static let kScanSubnets = "gvrc.scanSubnets"

    /// 曾经成功连接/手动填过的被控端 IP：NAT/AP 隔离下广播出不去，扫描时单播探测它们兜底。
    static func loadKnownHosts() -> [String] {
        (UserDefaults.standard.string(forKey: kKnownHosts) ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func addKnownHost(_ host: String) {
        let h = host.trimmingCharacters(in: .whitespaces)
        if h.isEmpty || !DeviceIds.isIPv4Literal(h) { return }
        var list = loadKnownHosts()
        list.removeAll(where: { $0 == h })
        list.insert(h, at: 0)
        while list.count > 16 { list.removeLast() }
        UserDefaults.standard.set(list.joined(separator: ","), forKey: kKnownHosts)
    }

    /// 用户配置的扫描网段/地址（逗号分隔，如 "192.168.0.0/24"）。
    static func loadScanSubnets() -> [String] {
        (UserDefaults.standard.string(forKey: kScanSubnets) ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func saveScanSubnets(_ list: [String]) {
        let clean = list.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        UserDefaults.standard.set(clean.joined(separator: ","), forKey: kScanSubnets)
    }

    static func loadFavorites() -> [FavoriteDevice] {
        guard let data = UserDefaults.standard.data(forKey: kFav) else { return [] }
        return (try? JSONDecoder().decode([FavoriteDevice].self, from: data)) ?? []
    }

    static func saveFavorites(_ list: [FavoriteDevice]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: kFav)
        }
    }

    static func loadRecent() -> [RecentDevice] {
        guard let data = UserDefaults.standard.data(forKey: kRecent) else { return [] }
        return (try? JSONDecoder().decode([RecentDevice].self, from: data)) ?? []
    }

    static func saveRecent(_ list: [RecentDevice]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: kRecent)
        }
    }

    /// 0.7.0 起默认高清 60fps·12Mbps；旧版默认 smooth / balanced 一次性迁移，避免继续默认糊。
    static func loadQuality() -> String {
        let d = UserDefaults.standard
        let migratedKey = "gvrc.qualityV2Migrated"
        var q = d.string(forKey: kQuality)
        if !d.bool(forKey: migratedKey) {
            if q == nil || q == "smooth" || q == "balanced" {
                q = QualityPresets.defaultKey
                d.set(q, forKey: kQuality)
            }
            d.set(true, forKey: migratedKey)
        }
        // 0.8.36：把老版本默认迁移出来的 60fps/12Mbps 一次性降到更稳的 30fps/8Mbps，之后用户手动改回高清不再覆盖
        let balancedKey = "gvrc.qualityV3BalancedMigrated"
        if !d.bool(forKey: balancedKey) {
            if q == "hd" {
                q = "balanced"
                d.set(q, forKey: kQuality)
            }
            d.set(true, forKey: balancedKey)
        }
        // 0.8.20：白名单直接从 QualityPresets.all 派生，避免新增 esports/pro 档位后重启被静默打回默认高清
        if let q = q, QualityPresets.all.contains(where: { $0.key == q }) { return q }
        return QualityPresets.defaultKey
    }

    static func saveQuality(_ key: String) {
        UserDefaults.standard.set(key, forKey: kQuality)
        UserDefaults.standard.set(true, forKey: "gvrc.qualityV2Migrated")
    }

    // MARK: - 记住验证码（0.8.3）
    // 连接成功后按「设备 ID / IP」记住验证码，下次点设备直接连，不再每次弹窗输入。
    private static let kSavedCodes = "gvrc.savedCodes"

    private static func codeMap() -> [String: String] {
        (UserDefaults.standard.dictionary(forKey: kSavedCodes) as? [String: String]) ?? [:]
    }

    // 只按设备记住验证码。中继回环地址由所有设备共用，局域网 IP 也可能被复用。
    static func codeKeys(_ keys: [String]) -> [String] {
        let usable = keys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter {
            !$0.isEmpty && !$0.hasPrefix("127.") && $0 != "::1" && $0.lowercased() != "localhost"
        }
        if let id = usable.first(where: { DeviceIds.isValid($0) }) {
            return [DeviceIds.normalize(id)]
        }
        return usable
    }

    static func savedCode(keys: [String]) -> String? {
        var old = codeMap()
        for k in codeKeys(keys) {
            let slot = "pair." + k
            if let c = LocalSecrets.get(slot) { return c }
            if let c = old[k], !c.isEmpty {
                if LocalSecrets.put(slot, c) {
                    old.removeValue(forKey: k)
                    old.removeValue(forKey: "127.0.0.1")
                    UserDefaults.standard.set(old, forKey: kSavedCodes)
                }
                return c
            }
        }
        return nil
    }

    static func saveCode(_ code: String, keys: [String]) {
        let c = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty else { return }
        var old = codeMap()
        old.removeValue(forKey: "127.0.0.1")
        for k in codeKeys(keys) {
            if LocalSecrets.get("pair." + k) == c || LocalSecrets.put("pair." + k, c) {
                old.removeValue(forKey: k)
            }
        }
        UserDefaults.standard.set(old, forKey: kSavedCodes)
    }

    static func clearCode(keys: [String]) {
        var old = codeMap()
        old.removeValue(forKey: "127.0.0.1")
        for k in codeKeys(keys) {
            LocalSecrets.put("pair." + k, "")
            old.removeValue(forKey: k)
        }
        UserDefaults.standard.set(old, forKey: kSavedCodes)
    }

    // MARK: - 设备重命名（0.8.24）
    // 手机端给电脑起的显示名（只改本机显示，不改被控电脑本身）。key = 9 位设备 ID / IP 端点原文。
    private static let kAliases = "gvrc.aliases"

    static func loadAliases() -> [String: String] {
        (UserDefaults.standard.dictionary(forKey: kAliases) as? [String: String]) ?? [:]
    }

    static func alias(keys: [String], in map: [String: String]? = nil) -> String? {
        let m = map ?? loadAliases()
        for k in keys where !k.isEmpty {
            if let v = m[k], !v.isEmpty { return v }
        }
        return nil
    }

    static func setAlias(_ name: String, keys: [String]) {
        var m = loadAliases()
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        for k in keys where !k.isEmpty {
            if n.isEmpty { m.removeValue(forKey: k) } else { m[k] = n }
        }
        UserDefaults.standard.set(m, forKey: kAliases)
    }

    static func saveAliases(_ map: [String: String]) {
        UserDefaults.standard.set(map, forKey: kAliases)
    }

    /// 0.8.26：清理旧版「重命名时同时写进 IP 键」留下的别名。
    /// 早期 rename 会把别名写到 [9 位设备 ID, IP] 两个键上，结果同一台电脑的 IP 版历史记录（离线项）
    /// 也跟着改名，看起来像“改一个两个都变了”。这里把与某个设备 ID 同名的 IP 键别名删掉，只保留设备 ID 上的别名。
    static func cleanedAliases(_ map: [String: String]) -> [String: String] {
        let idValues = Set(map.filter { DeviceIds.isValid($0.key) }.map { $0.value })
        var out: [String: String] = [:]
        for (k, v) in map {
            if DeviceIds.isValid(k) {
                out[k] = v
            } else if idValues.contains(v) {
                continue
            } else {
                out[k] = v
            }
        }
        return out
    }
}

/// 0.8.26：从设备键里取 IP 主机部分（"192.168.0.101" 或 "192.168.0.101:21116" → "192.168.0.101"）；9 位设备 ID 返回 nil。
func gvrcHostPart(_ key: String) -> String? {
    let t = key.trimmingCharacters(in: .whitespaces)
    if DeviceIds.isIPv4Literal(t) { return t }
    if let i = t.firstIndex(of: ":") {
        let h = String(t[..<i])
        if DeviceIds.isIPv4Literal(h) { return h }
    }
    return nil
}

/// Pairing and prompted credentials stay on this device. Never fall back to plain defaults on a write failure.
enum LocalSecrets {
    private static func query(_ slot: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "gvrc") + ".local.v1",
            kSecAttrAccount as String: slot
        ]
    }

    static func contains(_ slot: String) -> Bool {
        SecItemCopyMatching(query(slot) as CFDictionary, nil) == errSecSuccess
    }

    static func get(_ slot: String) -> String? {
        var attrs = query(slot)
        attrs[kSecReturnData as String] = true
        attrs[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(attrs as CFDictionary, &item) == errSecSuccess,
              let bytes = item as? Data else { return nil }
        return String(data: bytes, encoding: .utf8)
    }

    @discardableResult
    static func put(_ slot: String, _ value: String) -> Bool {
        var attrs = query(slot)
        if value.isEmpty {
            let result = SecItemDelete(attrs as CFDictionary)
            return result == errSecSuccess || result == errSecItemNotFound
        }
        let update: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let result = SecItemUpdate(attrs as CFDictionary, update as CFDictionary)
        if result == errSecSuccess { return true }
        guard result == errSecItemNotFound else { return false }
        for (key, val) in update { attrs[key] = val }
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    }
}

/// 会话内设置（操作 / 更多 / 工具 / 安全 / 外设 / 屏幕 / 画质各页），UserDefaults 持久化。
/// 需要主机端配合的项同时通过 HostConfig / SetDisplay 下发。
enum SessionPrefs {
    private static let d = UserDefaults.standard

    // 更多
    static var autoHideToolbar: Int {
        get { d.integer(forKey: "gvrc.s.autoHide") }
        set { d.set(newValue, forKey: "gvrc.s.autoHide") }
    }
    static var smartMouse: Bool {
        get { d.object(forKey: "gvrc.s.smartMouse") == nil ? true : d.bool(forKey: "gvrc.s.smartMouse") }
        set { d.set(newValue, forKey: "gvrc.s.smartMouse") }
    }

    // 安全
    // Old versions used one unscoped value for every computer. Never assign it to a peer.
    static var hasLegacyPassword: Bool { d.object(forKey: "gvrc.s.autoUnlockPass") != nil }
    static func forgetLegacyPassword() {
        d.removeObject(forKey: "gvrc.s.autoUnlockPass")
        d.removeObject(forKey: "gvrc.s.autoUnlock")
    }
    static var lockOnEnd: Bool {
        get { d.bool(forKey: "gvrc.s.lockOnEnd") }
        set { d.set(newValue, forKey: "gvrc.s.lockOnEnd") }
    }
    // 屏幕
    static var fastSwitchScreen: Bool {
        get { d.bool(forKey: "gvrc.s.fastSwitch") }
        set { d.set(newValue, forKey: "gvrc.s.fastSwitch") }
    }
    static var adaptiveSafe: Bool {
        get { d.bool(forKey: "gvrc.s.adaptiveSafe") }
        set { d.set(newValue, forKey: "gvrc.s.adaptiveSafe") }
    }
    static var displayIndex: Int {
        get { d.integer(forKey: "gvrc.s.displayIndex") }
        set { d.set(newValue, forKey: "gvrc.s.displayIndex") }
    }

    // 操作
    static var clipboardEnabled: Bool {
        get { d.object(forKey: "gvrc.s.clipboardEnabled") as? Bool ?? true }
        set { d.set(newValue, forKey: "gvrc.s.clipboardEnabled") }
    }

    static var viewOnly: Bool {
        get { d.bool(forKey: "gvrc.s.viewOnly") }
        set { d.set(newValue, forKey: "gvrc.s.viewOnly") }
    }
    static var tabletTouch: Bool {
        get { d.object(forKey: "gvrc.s.tabletTouch") == nil ? true : d.bool(forKey: "gvrc.s.tabletTouch") }
        set { d.set(newValue, forKey: "gvrc.s.tabletTouch") }
    }
    static var virtualMouse: Bool {
        get { d.bool(forKey: "gvrc.s.virtualMouse") }
        set { d.set(newValue, forKey: "gvrc.s.virtualMouse") }
    }
    static var showMouseButtons: Bool {
        get { d.bool(forKey: "gvrc.s.showMouseButtons") }
        set { d.set(newValue, forKey: "gvrc.s.showMouseButtons") }
    }
    static var keyMapping: Bool {
        get { d.bool(forKey: "gvrc.s.keyMapping") }
        set { d.set(newValue, forKey: "gvrc.s.keyMapping") }
    }

    // 外设
    static var micOn: Bool {
        get { d.bool(forKey: "gvrc.s.micOn") }
        set { d.set(newValue, forKey: "gvrc.s.micOn") }
    }
    static var micQuickBar: Bool {
        get { d.bool(forKey: "gvrc.s.micQuickBar") }
        set { d.set(newValue, forKey: "gvrc.s.micQuickBar") }
    }
    static var gamepadId: String {
        get { d.string(forKey: "gvrc.s.gamepad") ?? "" }
        set { d.set(newValue, forKey: "gvrc.s.gamepad") }
    }

    // 工具
    static var wowNotify: Bool {
        get { d.bool(forKey: "gvrc.s.wowNotify") }
        set { d.set(newValue, forKey: "gvrc.s.wowNotify") }
    }

    // 画质
    static var customBitrate: Bool {
        get { d.bool(forKey: "gvrc.s.customBitrate") }
        set { d.set(newValue, forKey: "gvrc.s.customBitrate") }
    }
    static var colorMode: Int {
        get { d.integer(forKey: "gvrc.s.colorMode") }
        set { d.set(newValue, forKey: "gvrc.s.colorMode") }
    }
}

// MARK: - 无限猫账号（0.8.34：静默设备身份 + 邮箱验证码免密登录 / 绑定）
struct AccountSnapshot: Codable {
    var accountId: String = ""
    var email: String = ""
    var accessToken: String = ""
    var deviceId: String = ""
    var deviceToken: String = ""
    var deviceCount: Int = 1
    var isBound: Bool { !email.isEmpty }
}

struct AccountError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

// Only the configured HTTPS origin receives account headers. A preview response
// may not redirect an authenticated request or grow beyond the wallpaper limit.
private final class PreviewDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let limit = 2_000_000
    private var bytes = Data()
    private let complete: (Data?) -> Void
    init(_ completion: @escaping (Data?) -> Void) { self.complete = completion }

    func start(_ request: URLRequest) {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForResource = 15
        // A serial delegate queue owns all mutation of bytes.
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        session.dataTask(with: request).resume()
        session.finishTasksAndInvalidate()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              response.expectedContentLength <= Int64(Self.limit) else { completionHandler(.cancel); return }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if data.count > Self.limit - bytes.count { dataTask.cancel(); return }
        bytes.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        complete(error == nil && bytes.count > 100 ? bytes : nil)
    }
}

enum AccountAPI {
    /// 只走用户购买的 ipfrp，HTTPS 经 app.dorimi.cn:61625 加密，不再经过阿里云
    static let origin = "https://app.dorimi.cn:61625"
    static let baseURL = origin + "/api/v1"

    private static func request(_ path: String, method: String, token: String?, body: [String: Any]?, completion: @escaping (Result<[String: Any], AccountError>) -> Void) {
        guard let url = URL(string: baseURL + path) else {
            completion(.failure(AccountError("账号服务地址无效")))
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = token, !token.isEmpty {
            req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        if let body = body {
            req.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [])
        }
        URLSession.shared.dataTask(with: req) { data, resp, err in
            if let err = err {
                let ns = err as NSError
                if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorNotConnectedToInternet {
                    completion(.failure(AccountError("当前没有网络，请连接网络后重试")))
                } else if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorTimedOut {
                    completion(.failure(AccountError("连接账号服务超时，请稍后重试")))
                } else {
                    completion(.failure(AccountError("无法连接账号服务，请检查网络后重试")))
                }
                return
            }
            guard let http = resp as? HTTPURLResponse else {
                completion(.failure(AccountError("账号服务响应异常")))
                return
            }
            let obj = (try? JSONSerialization.jsonObject(with: data ?? Data())) as? [String: Any] ?? [:]
            if (200..<300).contains(http.statusCode) && (obj["success"] as? Bool == true) {
                completion(.success(obj["data"] as? [String: Any] ?? [:]))
            } else {
                if http.statusCode == 429 {
                    completion(.failure(AccountError((obj["message"] as? String) ?? "发送太频繁，请稍后再试")))
                } else {
                    completion(.failure(AccountError((obj["message"] as? String) ?? "账号服务暂时不可用（\(http.statusCode)）")))
                }
            }
        }.resume()
    }

    static func register(installId: String, completion: @escaping (Result<[String: Any], AccountError>) -> Void) {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        request("/devices/register", method: "POST", token: nil, body: [
            "installId": installId,
            "platform": "ios",
            "model": UIDevice.current.model,
            "appVersion": v.isEmpty ? b : v + "(" + b + ")"
        ], completion: completion)
    }

    static func me(token: String, completion: @escaping (Result<[String: Any], AccountError>) -> Void) {
        request("/me", method: "GET", token: token, body: nil, completion: completion)
    }

    static func sendBindCode(email: String, deviceToken: String, completion: @escaping (Result<[String: Any], AccountError>) -> Void) {
        request("/auth/email-code", method: "POST", token: deviceToken, body: [
            "email": email,
            "purpose": "bind"
        ], completion: completion)
    }

    static func bindEmail(email: String, code: String, deviceToken: String, completion: @escaping (Result<[String: Any], AccountError>) -> Void) {
        request("/auth/bind-email", method: "POST", token: deviceToken, body: [
            "email": email,
            "code": code
        ], completion: completion)
    }

    /// 0.8.38：同账号云同步主机列表。
    static func listHosts(token: String, completion: @escaping (Result<[[String: Any]], AccountError>) -> Void) {
        request("/hosts", method: "GET", token: token, body: nil) { result in
            switch result {
            case .success(let data):
                let arr = data["hosts"] as? [[String: Any]] ?? []
                completion(.success(arr))
            case .failure(let err):
                completion(.failure(err))
            }
        }
    }

    static func previewEndpoint(_ path: String, origin: String) -> URL? {
        guard !path.isEmpty, !path.hasPrefix("//"), !path.contains("\\"),
              let base = URL(string: origin), base.scheme == "https",
              let url = URL(string: path.hasPrefix("/") ? origin + path : path),
              url.scheme?.lowercased() == "https", url.host?.lowercased() == base.host?.lowercased(),
              (url.port ?? 443) == (base.port ?? 443), url.user == nil, url.password == nil, url.fragment == nil,
              url.path.hasPrefix("/api/v1/hosts/"), url.path.hasSuffix("/preview") else { return nil }
        return url
    }

    static func fetchPreview(path: String, token: String, completion: @escaping (Data?) -> Void) {
        guard !token.isEmpty, let url = previewEndpoint(path, origin: origin) else { completion(nil); return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        PreviewDownload(completion).start(request)
    }

    static func thumbnail(_ data: Data) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 960,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

// MARK: - 云同步主机（0.8.38：同账号下 Windows 主机列表 + 桌面壁纸预览）
struct CloudHost: Identifiable, Equatable {
    var id: String = ""
    var hostId: String = ""
    var name: String = "我的电脑"
    var platform: String = "windows"
    var appVersion: String = ""
    var lanIp: String = ""
    var controlPort: Int = 21116
    var mediaPort: Int = 21117
    var online: Bool = false
    var lastSeenAt: Int64 = 0
    var previewUrl: String = ""

    init(dict: [String: Any]) {
        hostId = DeviceIds.normalize(dict["hostId"] as? String)
        id = (dict["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? hostId
        name = (dict["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "我的电脑"
        platform = dict["platform"] as? String ?? "windows"
        appVersion = dict["appVersion"] as? String ?? ""
        lanIp = dict["lanIp"] as? String ?? ""
        controlPort = (dict["controlPort"] as? Int) ?? Int((dict["controlPort"] as? Double) ?? 21116)
        mediaPort = (dict["mediaPort"] as? Int) ?? Int((dict["mediaPort"] as? Double) ?? 21117)
        online = dict["online"] as? Bool ?? false
        lastSeenAt = Int64((dict["lastSeenAt"] as? Int64) ?? Int64((dict["lastSeenAt"] as? Double) ?? 0))
        previewUrl = dict["previewUrl"] as? String ?? ""
    }

    var urlKey: String { id + "|" + hostId + "|" + previewUrl }

    static func match(_ target: String, in hosts: [CloudHost]) -> CloudHost? {
        let key = DeviceIds.normalize(target)
        guard key.count == 9 else { return nil }
        return hosts.first(where: { $0.hostId == key })
    }

    static func == (a: CloudHost, b: CloudHost) -> Bool {
        return a.id == b.id && a.hostId == b.hostId && a.name == b.name && a.online == b.online
            && a.lanIp == b.lanIp && a.controlPort == b.controlPort && a.mediaPort == b.mediaPort
            && a.previewUrl == b.previewUrl && a.appVersion == b.appVersion
    }
}

final class AccountCenter: ObservableObject {
    static let shared = AccountCenter()

    @Published private(set) var snapshot: AccountSnapshot
    @Published private(set) var syncing = false
    /// 0.8.38：账号云同步主机与桌面壁纸预览
    @Published var cloudHosts: [CloudHost] = []
    @Published private(set) var cloudAvailable: Bool?
    @Published var cloudPreviews: [String: UIImage] = [:]
    private var cloudTimer: Timer?
    private var hostingBusy = false
    private var previewLoading: Set<String> = []
    private var cloudGeneration = 0

    private func resetCloud() {
        cloudGeneration &+= 1
        cloudAvailable = nil
        hostingBusy = false
        previewLoading.removeAll()
        if !cloudHosts.isEmpty { cloudHosts = [] }
        if !cloudPreviews.isEmpty { cloudPreviews.removeAll() }
    }

    private let d = UserDefaults.standard
    private let kInstall = "gvrc.account.installId"
    private let kAccountId = "gvrc.account.accountId"
    private let kEmail = "gvrc.account.email"
    private let kAccess = "gvrc.account.accessToken"
    private let kDeviceId = "gvrc.account.deviceId"
    private let kDeviceToken = "gvrc.account.deviceToken"
    private let kDeviceCount = "gvrc.account.deviceCount"

    private init() {
        snapshot = AccountSnapshot(
            accountId: d.string(forKey: kAccountId) ?? "",
            email: d.string(forKey: kEmail) ?? "",
            accessToken: d.string(forKey: kAccess) ?? "",
            deviceId: d.string(forKey: kDeviceId) ?? "",
            deviceToken: d.string(forKey: kDeviceToken) ?? "",
            deviceCount: max(1, d.integer(forKey: kDeviceCount))
        )
    }

    private var installId: String {
        if let v = d.string(forKey: kInstall), v.count >= 8 { return v }
        let v = UUID().uuidString
        d.set(v, forKey: kInstall)
        return v
    }

    private func persist(_ s: AccountSnapshot) {
        d.set(s.accountId, forKey: kAccountId)
        d.set(s.email, forKey: kEmail)
        d.set(s.accessToken, forKey: kAccess)
        d.set(s.deviceId, forKey: kDeviceId)
        d.set(s.deviceToken, forKey: kDeviceToken)
        d.set(s.deviceCount, forKey: kDeviceCount)
        let apply = {
            if self.snapshot.accountId != s.accountId || self.snapshot.email != s.email ||
                self.snapshot.accessToken != s.accessToken || self.snapshot.deviceToken != s.deviceToken {
                self.resetCloud()
            }
            self.snapshot = s
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    /// App 启动时静默注册匿名设备身份；不弹窗、不阻塞主流程。
    func bootstrap() {
        if syncing { return }
        syncing = true
        AccountAPI.register(installId: installId) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let data):
                var s = self.snapshot
                if let acc = data["account"] as? [String: Any] {
                    s.accountId = acc["id"] as? String ?? s.accountId
                    s.email = acc["email"] as? String ?? ""
                }
                s.deviceId = data["deviceId"] as? String ?? s.deviceId
                s.deviceToken = data["deviceToken"] as? String ?? s.deviceToken
                self.persist(s)
                DispatchQueue.main.async { self.refreshMe(preferAccess: true) }
            case .failure:
                DispatchQueue.main.async { self.syncing = false }
            }
        }
    }

    /// 刷新账号信息与已关联设备数；accessToken 失效时回退到设备令牌。
    private func refreshMe(preferAccess: Bool) {
        let token = preferAccess && !snapshot.accessToken.isEmpty ? snapshot.accessToken : snapshot.deviceToken
        guard !token.isEmpty else {
            syncing = false
            return
        }
        AccountAPI.me(token: token) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let data):
                DispatchQueue.main.async {
                    var s = self.snapshot
                    if let acc = data["account"] as? [String: Any] {
                        s.accountId = acc["id"] as? String ?? s.accountId
                        s.email = acc["email"] as? String ?? s.email
                    }
                    if let devs = data["devices"] as? [[String: Any]] {
                        s.deviceCount = max(1, devs.count)
                    }
                    self.persist(s)
                    self.syncing = false
                    self.refreshCloudHosts()
                }
            case .failure:
                if preferAccess && !self.snapshot.accessToken.isEmpty {
                    self.refreshMe(preferAccess: false)
                } else {
                    DispatchQueue.main.async { self.syncing = false }
                }
            }
        }
    }

    /// 0.8.38：登录/绑定成功后启动云主机轮询（15s），未绑定邮箱时不请求。
    func startCloudSync() {
        refreshCloudHosts()
        if cloudTimer != nil { return }
        cloudTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            self?.refreshCloudHosts()
        }
        if let t = cloudTimer { RunLoop.main.add(t, forMode: .common) }
    }

    var cloudToken: String {
        if !snapshot.accessToken.isEmpty { return snapshot.accessToken }
        return snapshot.deviceToken
    }

    /// 0.8.38：拉取 /hosts 并下载每台主机的壁纸预览（带 Bearer）。
    func refreshCloudHosts() {
        let token = cloudToken
        guard !snapshot.email.isEmpty else { resetCloud(); return }
        guard !token.isEmpty else { resetCloud(); cloudAvailable = false; return }
        guard !hostingBusy else { return }
        let generation = cloudGeneration
        hostingBusy = true
        AccountAPI.listHosts(token: token) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.cloudGeneration == generation else { return }
                self.hostingBusy = false
                guard case .success(let raw) = result else {
                    self.cloudAvailable = false
                    // Keep the list across temporary outages without showing stale cloud reachability.
                    if self.cloudHosts.contains(where: { $0.online }) {
                        self.cloudHosts = self.cloudHosts.map { var h = $0; h.online = false; return h }
                    }
                    return
                }
                if self.cloudAvailable != true { self.cloudAvailable = true }
                var seen = Set<String>()
                let hosts = raw.map { CloudHost(dict: $0) }.filter {
                    DeviceIds.isValid($0.hostId) && seen.insert($0.hostId).inserted
                }
                if hosts != self.cloudHosts { self.cloudHosts = hosts }
                let live = Set(hosts.map { $0.urlKey })
                for key in Array(self.cloudPreviews.keys) where !live.contains(key) {
                    self.cloudPreviews.removeValue(forKey: key)
                }
                for h in hosts where !h.previewUrl.isEmpty {
                    let key = h.urlKey
                    if self.cloudPreviews[key] != nil || !self.previewLoading.insert(key).inserted { continue }
                    AccountAPI.fetchPreview(path: h.previewUrl, token: token) { [weak self] data in
                        let image = data.flatMap { AccountAPI.thumbnail($0) }
                        DispatchQueue.main.async {
                            guard let self = self, self.cloudGeneration == generation else { return }
                            self.previewLoading.remove(key)
                            guard let image = image, self.cloudHosts.contains(where: { $0.urlKey == key }) else { return }
                            self.cloudPreviews[key] = image
                        }
                    }
                }
            }
        }
    }

    func cloudPreview(for host: CloudHost) -> UIImage? {
        return cloudPreviews[host.urlKey]
    }

    func ensureDeviceToken(_ completion: @escaping (String?) -> Void) {
        if !snapshot.deviceToken.isEmpty {
            completion(snapshot.deviceToken)
            return
        }
        AccountAPI.register(installId: installId) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let data):
                var s = self.snapshot
                if let acc = data["account"] as? [String: Any] {
                    s.accountId = acc["id"] as? String ?? s.accountId
                    s.email = acc["email"] as? String ?? ""
                }
                s.deviceId = data["deviceId"] as? String ?? s.deviceId
                s.deviceToken = data["deviceToken"] as? String ?? s.deviceToken
                self.persist(s)
                completion(s.deviceToken)
            case .failure:
                completion(nil)
            }
        }
    }

    /// 绑定邮箱即完成免密登录；若该邮箱已在其他设备存在，服务端会合并到同一账号。
    func bind(email: String, code: String, completion: @escaping (Result<Void, AccountError>) -> Void) {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanEmail.isEmpty, cleanEmail.contains("@") else {
            completion(.failure(AccountError("请输入正确的邮箱地址")))
            return
        }
        guard cleanCode.count == 6 else {
            completion(.failure(AccountError("请输入 6 位验证码")))
            return
        }
        ensureDeviceToken { [weak self] token in
            guard let self = self, let token = token else {
                completion(.failure(AccountError("设备尚未连接账号服务，请检查网络后重试")))
                return
            }
            AccountAPI.bindEmail(email: cleanEmail, code: cleanCode, deviceToken: token) { result in
                switch result {
                case .success(let data):
                    var s = self.snapshot
                    if let acc = data["account"] as? [String: Any] {
                        s.accountId = acc["id"] as? String ?? s.accountId
                        s.email = acc["email"] as? String ?? cleanEmail
                    } else {
                        s.email = cleanEmail
                    }
                    s.accessToken = data["accessToken"] as? String ?? s.accessToken
                    self.persist(s)
                    self.refreshMe(preferAccess: true)
                    DispatchQueue.main.async { self.startCloudSync() }
                    completion(.success(()))
                case .failure(let msg):
                    completion(.failure(AccountError(msg.message)))
                }
            }
        }
    }
}
