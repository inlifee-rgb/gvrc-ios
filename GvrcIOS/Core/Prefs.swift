import Foundation
import Security
import Combine
import UIKit
import ImageIO

// Input for computer and email codes. A pasted value must never be silently shortened to a usable code.
enum CodeEntry {
    static func compact(_ raw: String) -> String {
        String(raw.lazy.filter { !$0.isWhitespace }.prefix(64))
    }

    static func valid(_ code: String) -> Bool {
        code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) }
    }

    static func malformed(_ code: String) -> Bool {
        code.utf8.count > 6 || !code.utf8.allSatisfy { (48...57).contains($0) }
    }

    static func key(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return DeviceIds.isValid(text) ? DeviceIds.normalize(text) : text
    }

    static func afterTargetEdit(_ previous: String, _ current: String, _ code: String,
                                saved: (String) -> String?) -> String {
        let from = key(previous)
        let to = key(current)
        if from == to { return code }
        let keep = DeviceIds.isEndpoint(from) ? "" : code
        if DeviceIds.isEndpoint(to), let raw = saved(to) {
            let value = compact(raw)
            if valid(value) { return value }
        }
        return keep
    }

    static func emailValid(_ email: String) -> Bool {
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty,
              !email.contains(where: { $0.isWhitespace }),
              email.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        let labels = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        return labels.count >= 2 && !labels.contains(where: { $0.isEmpty })
    }
}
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
    static let defaultKey = "hd"
    static let all: [QualityPreset] = [
        QualityPreset(key: "smooth", title: "流畅", desc: "30 fps · 4 Mbps · 省流量，适合手机流量/弱网", fps: 30, kbps: 4000),
        QualityPreset(key: "balanced", title: "均衡", desc: "30 fps · 8 Mbps · 清晰度与流畅度平衡，外网更稳", fps: 30, kbps: 8000),
        QualityPreset(key: "hd", title: "高清", desc: "60 fps · 12 Mbps · 高帧率高码率，局域网清晰流畅", fps: 60, kbps: 12000),
        QualityPreset(key: "uhd", title: "超清 2K", desc: "60 fps · 20 Mbps · 2K/高分屏满血清晰度，局域网首选", fps: 60, kbps: 20000),
        QualityPreset(key: "esports", title: "电竞 90", desc: "90 fps · 12 Mbps · 高帧率低延迟（对齐 Windows 0.29）", fps: 90, kbps: 12000),
        QualityPreset(key: "pro", title: "极速 144", desc: "144 fps · 16 Mbps · 极致响应（源桌面需高刷）", fps: 144, kbps: 16000)
    ]

    static func byKey(_ key: String?) -> QualityPreset {
        if let match = all.first(where: { $0.key == key }) { return match }
        if let key = key {
            let parts = key.split(separator: ":", omittingEmptySubsequences: false)
            if parts.count == 3, parts[0] == "manual", let fps = Int(parts[1]), let rate = Int(parts[2]),
               (5...144).contains(fps), (300...30000).contains(rate) {
                return QualityPreset(key: key, title: "自定义", desc: "\(fps) fps · \(rate) kbps · 会话中设置", fps: fps, kbps: rate)
            }
        }
        return all.first(where: { $0.key == defaultKey }) ?? all[0]
    }

    static func keyFor(fps: Int, kbps: Int) -> String {
        all.first(where: { $0.fps == fps && $0.kbps == kbps })?.key ?? ["manual", String(fps), String(kbps)].joined(separator: ":")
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

    private static func favoriteRecords() -> [FavoriteDevice] {
        guard let data = UserDefaults.standard.data(forKey: kFav) else { return [] }
        return (try? JSONDecoder().decode([FavoriteDevice].self, from: data)) ?? []
    }

    // A favorite is metadata. Older versions duplicated codes here and could
    // keep offering an obsolete code after a successful re-pairing.
    private static func migrateFavorites(_ records: [FavoriteDevice]) -> Bool {
        guard records.contains(where: { !$0.password.isEmpty }) else { return true }
        for fav in records {
            let legacy = CodeEntry.compact(fav.password)
            guard CodeEntry.valid(legacy), let key = codeKeys([fav.deviceId]).first else { continue }
            let current = savedCode(keys: [key])
            if current == nil && LocalSecrets.contains("pair." + key) { return false }
            guard saveCode(current ?? legacy, keys: [key]) else { return false }
        }
        return writeFavorites(records)
    }

    static func loadFavorites() -> [FavoriteDevice] {
        let records = favoriteRecords()
        _ = migrateFavorites(records)
        return records.map { fav in
            FavoriteDevice(name: fav.name, deviceId: fav.deviceId, password: savedCode(keys: [fav.deviceId]) ?? "")
        }
    }

    private static func writeFavorites(_ list: [FavoriteDevice]) -> Bool {
        let records = list.map { FavoriteDevice(name: $0.name, deviceId: $0.deviceId) }
        guard let data = try? JSONEncoder().encode(records) else { return false }
        UserDefaults.standard.set(data, forKey: kFav)
        return true
    }

    @discardableResult
    static func saveFavorites(_ list: [FavoriteDevice]) -> Bool {
        guard migrateFavorites(favoriteRecords()) else { return false }
        return writeFavorites(list)
    }

    static func updateFavoriteCode(initial: FavoriteDevice?, id: String, code: String) -> Bool {
        guard migrateFavorites(favoriteRecords()) else { return false }
        if !code.isEmpty { return saveCode(code, keys: [id]) }
        guard let previous = initial, !previous.password.isEmpty,
              codeKeys([previous.deviceId]) == codeKeys([id]) else { return true }
        return clearCode(keys: [id])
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

    static func loadQuality() -> String {
        QualityPresets.byKey(UserDefaults.standard.string(forKey: kQuality)).key
    }

    static func saveQuality(_ key: String) {
        UserDefaults.standard.set(QualityPresets.byKey(key).key, forKey: kQuality)
    }

    static var qualityHints: Bool {
        get { UserDefaults.standard.object(forKey: "gvrc.qualityHints") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "gvrc.qualityHints") }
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
            if let c = LocalSecrets.get(slot), CodeEntry.valid(c) { return c }
            if LocalSecrets.contains(slot) { continue }
            guard let raw = old[k] else { continue }
            let c = CodeEntry.compact(raw)
            guard CodeEntry.valid(c) else { continue }
            if LocalSecrets.put(slot, c) {
                old.removeValue(forKey: k)
                old.removeValue(forKey: "127.0.0.1")
                UserDefaults.standard.set(old, forKey: kSavedCodes)
            }
            return c
        }
        return nil
    }

    @discardableResult
    static func saveCode(_ code: String, keys: [String]) -> Bool {
        let c = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CodeEntry.valid(c) else { return false }
        return storePair(c, keys: keys)
    }

    private static func storePair(_ code: String, keys: [String]) -> Bool {
        let targets = Set(codeKeys(keys))
        guard !targets.isEmpty else { return false }
        var old = codeMap()
        old.removeValue(forKey: "127.0.0.1")
        var success = true
        for k in targets {
            let slot = "pair." + k
            if (!code.isEmpty && LocalSecrets.get(slot) == code) || LocalSecrets.put(slot, code) {
                old.removeValue(forKey: k)
            } else {
                success = false
            }
        }
        UserDefaults.standard.set(old, forKey: kSavedCodes)
        return success
    }

    @discardableResult
    static func clearCode(keys: [String]) -> Bool {
        storePair("", keys: keys)
    }

    static func discardRejectedCode(id: String, rejected: String) {
        if savedCode(keys: [id]) == rejected { clearCode(keys: [id]) }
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
        get { d.object(forKey: "gvrc.s.autoHide") as? Int ?? 5 }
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
    static var showWheel: Bool {
        get { d.object(forKey: "gvrc.s.showWheel") as? Bool ?? true }
        set { d.set(newValue, forKey: "gvrc.s.showWheel") }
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

    // A transient failure is never permission to switch principals. When a
    // bound access token expires, only the same verified device can resume.
    func verified(_ data: [String: Any]) -> AccountSnapshot? {
        guard let account = data["account"] as? [String: Any],
              let id = account["id"] as? String, !id.isEmpty,
              let address = account["email"] as? String, !address.isEmpty,
              !isBound || (address.lowercased() == email.lowercased() && (accountId.isEmpty || accountId == id))
        else { return nil }
        var result = self
        result.accountId = id
        result.email = address
        if let devices = data["devices"] as? [[String: Any]] { result.deviceCount = max(1, devices.count) }
        return result
    }

    func withRegistration(_ data: [String: Any]) -> AccountSnapshot {
        if isBound && verified(data) == nil { return self }
        var s = self
        if !isBound && accessToken.isEmpty { s = verified(data) ?? s }
        s.deviceId = data["deviceId"] as? String ?? deviceId
        if let value = data["deviceToken"] as? String, !value.isEmpty { s.deviceToken = value }
        return s
    }
}

struct AccountError: Error {
    let message: String
    let status: Int
    init(_ message: String, status: Int = 0) { self.message = message; self.status = status }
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

    private static func request(_ path: String, method: String, token: String?, body: [String: Any]?, timeout: TimeInterval = 15,
                                completion: @escaping (Result<[String: Any], AccountError>) -> Void) {
        guard let url = URL(string: baseURL + path) else {
            completion(.failure(AccountError("账号服务地址无效")))
            return
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = token, !token.isEmpty {
            req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        if let body = body {
            req.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [])
        }
        let reply = completion
        URLSession.shared.dataTask(with: req) { data, resp, err in
            func completion(_ result: Result<[String: Any], AccountError>) {
                DispatchQueue.main.async { reply(result) }
            }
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
                let hint = http.statusCode == 429 ? "发送太频繁，请稍后再试" : "账号服务暂时不可用（\(http.statusCode)）"
                completion(.failure(AccountError((obj["message"] as? String) ?? hint, status: http.statusCode)))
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
                guard let arr = data["hosts"] as? [[String: Any]] else {
                    completion(.failure(AccountError("云设备列表格式异常")))
                    return
                }
                completion(.success(arr))
            case .failure(let err):
                completion(.failure(err))
            }
        }
    }

    /// 0.8.89：拉取无限猫后台托管的语音输入配置（Key 由后台统一管理）。
    static func fetchVoiceConfig(token: String, completion: @escaping (Result<[String: Any], AccountError>) -> Void) {
        request("/client-config", method: "GET", token: token, body: nil, completion: completion)
    }

    /// 0.8.90：把实时识别出的整段文字交给无限猫本地 AI 整理（去口头禅/改口/补标点）。
    static func polishVoice(token: String, text: String, completion: @escaping (Result<[String: Any], AccountError>) -> Void) {
        request("/voice/polish", method: "POST", token: token, body: ["text": text], timeout: 45, completion: completion)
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

    // Heartbeats change the response order. Keep existing positions and replace all values with fresh rows.
    static func forDisplay(_ incoming: [CloudHost], after previous: [CloudHost]) -> [CloudHost] {
        var slots: [String: Int] = [:]
        for (index, host) in previous.enumerated() { slots[host.hostId] = index }
        return incoming.sorted {
            let a = slots[$0.hostId] ?? Int.max
            let b = slots[$1.hostId] ?? Int.max
            return a == b ? $0.hostId < $1.hostId : a < b
        }
    }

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
    @Published private(set) var hostingBusy = false
    @Published private(set) var loginExpired = false
    @Published private(set) var accessDenied = false
    private var retryRequested = false
    private var recovering = false
    var statusText: String {
        if loginExpired { return "登录已失效，请重新登录" }
        if accessDenied { return "账号无权访问云设备" }
        if cloudAvailable == false { return "云端暂不可用" }
        if cloudAvailable == nil { return "正在同步云设备…" }
        return "云端在线 \(cloudHosts.filter { $0.online }.count) / \(cloudHosts.count) 台"
    }

    func cloudStatus(_ host: CloudHost) -> String {
        if loginExpired { return "云端待登录" }
        if accessDenied { return "云端无权限" }
        if cloudAvailable == false { return "云端未知" }
        return host.online ? "云端在线" : "云端离线"
    }
    private var previewLoading: Set<String> = []
    private var cloudGeneration = 0

    private func resetCloud() {
        cloudGeneration &+= 1
        recovering = false
        syncing = false
        cloudAvailable = nil
        hostingBusy = false
        retryRequested = false
        loginExpired = false
        accessDenied = false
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
        guard !syncing else { return }
        syncing = true
        let generation = cloudGeneration
        AccountAPI.register(installId: installId) { [weak self] result in
            guard let self = self, generation == self.cloudGeneration else { return }
            if case .success(let data) = result {
                self.persist(self.snapshot.withRegistration(data))
            }
            self.refreshMe()
        }
    }

    private func refreshMe() {
        let token = cloudToken
        guard !token.isEmpty else { syncing = false; return }
        let generation = cloudGeneration
        AccountAPI.me(token: token) { [weak self] result in
            guard let self = self, generation == self.cloudGeneration else { return }
            self.syncing = false
            switch result {
            case .success(let data):
                guard let verified = self.snapshot.verified(data) else {
                    if self.snapshot.isBound { self.markUnavailable(status: 401) }
                    return
                }
                self.persist(verified)
                self.refreshCloudHosts()
            case .failure(let error):
                if error.status == 401 {
                    self.recoverAccess(generation)
                } else if error.status == 403 {
                    self.markUnavailable(status: 403)
                } else if self.snapshot.isBound {
                    self.refreshCloudHosts()
                }
            }
        }
    }

    private func markUnavailable(status: Int) {
        cloudAvailable = false
        if status == 401 { loginExpired = true }
        if status == 403 { accessDenied = true }
        if status == 401 || status == 403 {
            cloudHosts.removeAll()
            cloudPreviews.removeAll()
        } else if cloudHosts.contains(where: { $0.online }) {
            cloudHosts = cloudHosts.map { var h = $0; h.online = false; return h }
        }
    }

    private func recoverAccess(_ generation: Int) {
        guard !loginExpired, !recovering else { return }
        guard snapshot.isBound, !snapshot.accessToken.isEmpty, !snapshot.deviceToken.isEmpty,
              !snapshot.accountId.isEmpty else {
            markUnavailable(status: 401)
            return
        }
        recovering = true
        AccountAPI.me(token: snapshot.deviceToken) { [weak self] result in
            guard let self = self, self.cloudGeneration == generation else { return }
            self.recovering = false
            switch result {
            case .success(let data):
                guard var verified = self.snapshot.verified(data) else {
                    self.markUnavailable(status: 401)
                    return
                }
                verified.accessToken = ""
                self.persist(verified)
                self.refreshCloudHosts()
            case .failure(let error):
                self.markUnavailable(status: error.status)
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
    func refreshCloudHosts(manual: Bool = false) {
        let token = cloudToken
        guard snapshot.isBound else { return }
        guard !token.isEmpty else { markUnavailable(status: 401); return }
        guard !loginExpired, !recovering else { return }
        guard !hostingBusy else { retryRequested = retryRequested || manual; return }
        let generation = cloudGeneration
        hostingBusy = true
        AccountAPI.listHosts(token: token) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.cloudGeneration == generation else { return }
                self.hostingBusy = false
                defer {
                    if self.retryRequested {
                        self.retryRequested = false
                        self.refreshCloudHosts()
                    }
                }
                guard case .success(let raw) = result else {
                    if case .failure(let error) = result {
                        if error.status == 401 { self.recoverAccess(generation) }
                        else { self.markUnavailable(status: error.status) }
                    }
                    return
                }
                guard !self.recovering, !self.loginExpired else { return }
                if self.cloudAvailable != true { self.cloudAvailable = true }
                if self.accessDenied { self.accessDenied = false }
                var seen = Set<String>()
                let rows = raw.map { CloudHost(dict: $0) }.filter {
                    DeviceIds.isValid($0.hostId) && seen.insert($0.hostId).inserted
                }
                let hosts = CloudHost.forDisplay(rows, after: self.cloudHosts)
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
        let generation = cloudGeneration
        AccountAPI.register(installId: installId) { [weak self] result in
            guard let self = self, self.cloudGeneration == generation else { completion(nil); return }
            switch result {
            case .success(let data):
                let s = self.snapshot.withRegistration(data)
                self.persist(s)
                completion(data["deviceToken"] as? String)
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
            let generation = self.cloudGeneration
            AccountAPI.bindEmail(email: cleanEmail, code: cleanCode, deviceToken: token) { result in
                guard generation == self.cloudGeneration else {
                    completion(.failure(AccountError("账号状态已更改，请重新登录")))
                    return
                }
                switch result {
                case .success(let data):
                    guard let access = data["accessToken"] as? String, !access.isEmpty,
                          let acc = data["account"] as? [String: Any],
                          let id = acc["id"] as? String, !id.isEmpty,
                          let bound = acc["email"] as? String, bound.lowercased() == cleanEmail else {
                        completion(.failure(AccountError("登录信息不完整，请重新登录")))
                        return
                    }
                    var s = self.snapshot
                    s.accountId = id
                    s.email = bound
                    s.accessToken = access
                    s.deviceToken = token
                    s.deviceCount = 1
                    self.resetCloud()
                    self.persist(s)
                    self.refreshMe()
                    completion(.success(()))
                case .failure(let msg):
                    completion(.failure(AccountError(msg.message)))
                }
            }
        }
    }
}
