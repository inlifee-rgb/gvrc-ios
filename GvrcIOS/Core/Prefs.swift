import Foundation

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
        QualityPreset(key: "balanced", title: "均衡", desc: "30 fps · 8 Mbps · 清晰度与流畅度平衡", fps: 30, kbps: 8000),
        QualityPreset(key: "hd", title: "高清（默认）", desc: "60 fps · 12 Mbps · 高帧率高码率，局域网清晰流畅", fps: 60, kbps: 12000),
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

    static func savedCode(keys: [String]) -> String? {
        let map = codeMap()
        for k in keys where !k.isEmpty {
            if let c = map[k], !c.isEmpty { return c }
        }
        return nil
    }

    static func saveCode(_ code: String, keys: [String]) {
        let c = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty else { return }
        var map = codeMap()
        for k in keys where !k.isEmpty { map[k] = c }
        UserDefaults.standard.set(map, forKey: kSavedCodes)
    }

    static func clearCode(keys: [String]) {
        var map = codeMap()
        for k in keys where !k.isEmpty { map.removeValue(forKey: k) }
        UserDefaults.standard.set(map, forKey: kSavedCodes)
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
    static var autoUnlock: Bool {
        get { d.bool(forKey: "gvrc.s.autoUnlock") }
        set { d.set(newValue, forKey: "gvrc.s.autoUnlock") }
    }
    /// 开机密码仅保存在本机 UserDefaults（简单混淆），不上传。
    static var autoUnlockPass: String {
        get {
            guard let raw = d.string(forKey: "gvrc.s.autoUnlockPass"), let data = Data(base64Encoded: raw) else { return "" }
            return String(decoding: data, as: UTF8.self)
        }
        set { d.set(Data(newValue.utf8).base64EncodedString(), forKey: "gvrc.s.autoUnlockPass") }
    }
    static var lockOnEnd: Bool {
        get { d.bool(forKey: "gvrc.s.lockOnEnd") }
        set { d.set(newValue, forKey: "gvrc.s.lockOnEnd") }
    }
    static var muteHost: Bool {
        get { d.bool(forKey: "gvrc.s.muteHost") }
        set { d.set(newValue, forKey: "gvrc.s.muteHost") }
    }
    static var privacy: Bool {
        get { d.bool(forKey: "gvrc.s.privacy") }
        set { d.set(newValue, forKey: "gvrc.s.privacy") }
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
    static var fps: Int {
        get { d.object(forKey: "gvrc.s.fps") == nil ? 60 : d.integer(forKey: "gvrc.s.fps") }
        set { d.set(newValue, forKey: "gvrc.s.fps") }
    }
    static var kbps: Int {
        get { d.object(forKey: "gvrc.s.kbps") == nil ? 12000 : d.integer(forKey: "gvrc.s.kbps") }
        set { d.set(newValue, forKey: "gvrc.s.kbps") }
    }
    static var customBitrate: Bool {
        get { d.bool(forKey: "gvrc.s.customBitrate") }
        set { d.set(newValue, forKey: "gvrc.s.customBitrate") }
    }
    static var qualityPreset: String {
        get { d.string(forKey: "gvrc.s.qualityPreset") ?? "auto" }
        set { d.set(newValue, forKey: "gvrc.s.qualityPreset") }
    }
    static var colorMode: Int {
        get { d.integer(forKey: "gvrc.s.colorMode") }
        set { d.set(newValue, forKey: "gvrc.s.colorMode") }
    }
}
