import Foundation
import Combine
import UIKit

struct SessionRequest: Identifiable {
    let id = UUID()
    let cfg: RemoteConfig
    let displayName: String
    let deviceId: String
    var initialPanel: String = ""
    /// 0.8.39：云中继会话持有隧道，退出会话时关闭
    var relay: CloudRelayTunnel? = nil
    var recordRecent = true
}

struct DlgField: Identifiable {
    let id = UUID()
    let key: String
    let label: String
    let placeholder: String
    var initial: String = ""
    var numeric: Bool = false
}

struct InputDialogState: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String?
    let fields: [DlgField]
    let confirmText: String
    /// 返回 nil 表示校验通过（关闭弹窗），返回字符串表示错误提示。
    let onConfirm: ([String: String]) -> String?
}

struct ConfirmDialogState: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let confirmText: String
    let onConfirm: () -> Void
}

struct InfoDialogState: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

/// 主界面状态与动作（全部在主线程使用）。
final class AppModel: ObservableObject {
    @Published var page = "devices" {
        didSet { if page != oldValue { cancelLookup() } }
    }
    @Published var devices: [DiscoveredDevice] = []
    @Published var scanning = false
    @Published var lastScanAt: Date?
    @Published var connecting = false
    @Published var favorites: [FavoriteDevice] = []
    @Published var recent: [RecentDevice] = []
    /// 0.8.24：设备重命名（本机显示名），key = 设备 ID / IP 端点。
    @Published var aliases: [String: String] = [:]
    @Published var quality = "smooth"
    @Published var toast: String?
    @Published var session: SessionRequest?
    @Published var inputDialog: InputDialogState?
    @Published var confirmDialog: ConfirmDialogState?
    @Published var infoDialog: InfoDialogState?
    @Published var detail: DeviceTarget? {
        didSet { if session == nil { cancelLookup() } }
    }
    @Published var recentOpen = false
    // 连接面板属于单次请求。较晚返回的查找结果不得替换已选中的会话。
    private var lookupGeneration = 0
    private var waitingForHosts: AnyCancellable?

    private struct Lookup {
        let generation: Int
        let ownerID: String
        let ownerEmail: String
        let target: String
        let code: String
        let initialPanel: String
    }
    /// 设备桌面壁纸预览：key = 设备 ID（最近连接里的 IP 也使用同一 key），value = 清晰壁纸（真实壁纸缓存或内置兜底）。
    @Published var previews: [String: UIImage] = [:]

    private var toastWork: DispatchWorkItem?
    private var scanBusy = false
    private var pendingCloudTunnel: CloudRelayTunnel?

    init() {
        favorites = Prefs.loadFavorites()
        recent = Prefs.loadRecent()
        // 0.8.26：清理旧版同时写到 IP 键上的别名（改一台连累另一条 IP 记录一起改名的问题）
        let loadedAliases = Prefs.loadAliases()
        aliases = Prefs.cleanedAliases(loadedAliases)
        if aliases.count != loadedAliases.count { Prefs.saveAliases(aliases) }
        // 0.8.26：旧版误把别名写进了 IP 版历史记录的 name，这里把它抹掉，避免离线项和在线项重名
        let idAliasValues = Set(aliases.filter { DeviceIds.isValid($0.key) }.map { $0.value })
        if !idAliasValues.isEmpty {
            var fixedRecent = false
            for i in recent.indices {
                let r = recent[i]
                if !DeviceIds.isValid(r.deviceId), idAliasValues.contains(r.name) {
                    recent[i].name = ""
                    fixedRecent = true
                }
            }
            if fixedRecent { Prefs.saveRecent(recent) }
        }
        quality = Prefs.loadQuality()
        for rec in recent {
            if let img = PreviewStore.shared.wallpaper(rec.deviceId) {
                previews[rec.deviceId] = img
            }
        }
        AccountCenter.shared.startCloudSync()
    }

    /// 0.8.42：云同步主机在手机当前局域网内可直达的发现地址（必须同网段，排除 Windows 多网卡报错的 192.168.x.x）。
    func usableLanDevice(forCloud h: CloudHost) -> DiscoveredDevice? {
        return devices.first { d in
            d.announce.deviceId == h.hostId && Discovery.isSameSubnetAsLocal(d.address)
        }
    }

    /// 私网 IP 和别名在不同网络中经常重复，显式 IP 必须按原地址和端口连接。
    private func cloudHost(for target: String) -> CloudHost? {
        return CloudHost.match(target, in: AccountCenter.shared.cloudHosts)
    }

    /// 0.8.42：点击云同步主机 → 同一 Wi-Fi 且地址确实同网段才走局域网直连，否则自动走云端中继（不再拿 192.168.x.x 硬连超时）。
    func connectCloud(_ h: CloudHost, cloudOnly: Bool = false) {
        guard h.online || (!cloudOnly && usableLanDevice(forCloud: h) != nil) else {
            showToast("电脑当前离线，请确认电脑端已打开新版无限猫并登录同一账号")
            return
        }
        let name = aliasName(keys: [h.hostId], fallback: h.name.isEmpty ? "我的电脑" : h.name)
        let codeKeys = [h.hostId]
        let useLan = !cloudOnly && usableLanDevice(forCloud: h) != nil
        let identity = AccountCenter.shared.snapshot.accountId
        if let saved = Prefs.savedCode(keys: codeKeys), !saved.isEmpty {
            connectCloudWithCode(h, name: name, code: saved, cloudOnly: cloudOnly)
            return
        }
        askCode(
            title: "连接到 \(name)",
            subtitle: useLan
                ? "请输入被控电脑上显示的 6 位验证码；同一 Wi-Fi 下将直接局域网连接，连接成功后会自动记住。"
                : "请输入被控电脑上显示的 6 位验证码；将通过云端中继连接，连接成功后会自动记住。"
        ) { [weak self] code in
            guard identity == AccountCenter.shared.snapshot.accountId else { return }
            self?.connectCloudWithCode(h, name: name, code: code, cloudOnly: cloudOnly)
        }
    }

    private func connectCloudWithCode(_ h: CloudHost, name: String, code: String, initialPanel: String = "", cloudOnly: Bool = false) {
        guard session == nil else { return }
        if !cloudOnly, let d = usableLanDevice(forCloud: h) {
            startSession(host: d.address, port: d.announce.controlPort, mediaPort: d.announce.mediaPort,
                         name: name, idForRecent: h.hostId, code: code, initialPanel: initialPanel)
            return
        }
        guard let current = cloudHost(for: h.hostId), current.online else {
            showToast("设备已离线，请刷新设备列表后重试")
            return
        }
        connectCloudRelay(current, name: name, code: code, initialPanel: initialPanel)
    }

    /// 0.8.39：建立云端中继隧道（本地回环端口 → WebSocket → 被控电脑），成功后启动会话。
    private func connectCloudRelay(_ h: CloudHost, name: String, code: String, initialPanel: String) {
        let token = AccountCenter.shared.cloudToken
        guard !token.isEmpty else {
            showToast("请先登录无限猫账号，再连接云同步设备")
            return
        }
        pendingCloudTunnel?.stop()
        waitingForHosts = nil
        lookupGeneration &+= 1
        connecting = true
        let tunnel = CloudRelayTunnel(hostId: h.hostId, token: token)
        pendingCloudTunnel = tunnel
        showToast("正在建立云端连接…")
        tunnel.start { [weak self, weak tunnel] result in
            guard let self = self, let tunnel = tunnel,
                  self.pendingCloudTunnel === tunnel, self.session == nil else {
                tunnel?.stop()
                return
            }
            self.pendingCloudTunnel = nil
            self.connecting = false
            guard token == AccountCenter.shared.cloudToken,
                  self.cloudHost(for: h.hostId)?.online == true else {
                tunnel.stop()
                self.showToast("云设备状态已变化，请刷新后重试")
                return
            }
            switch result {
            case .success(let eps):
                self.startSession(host: "127.0.0.1", port: eps.controlPort, mediaPort: eps.mediaPort,
                                  name: name, idForRecent: h.hostId, code: code, recordRecent: false, relay: tunnel, initialPanel: initialPanel)
            case .failure(let err):
                tunnel.stop()
                let msg = (err as? LocalizedError)?.errorDescription ?? "无法连接云端中继，请稍后重试"
                self.showToast(msg)
            }
        }
    }

    // MARK: - Toast

    func showToast(_ text: String) {
        toast = text
        toastWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.toast = nil
        }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: work)
    }

    // MARK: - 设备重命名（0.8.24）

    /// 取设备显示名：优先用户改过的名字，否则用默认名。
    func aliasName(keys: [String], fallback: String) -> String {
        if let a = Prefs.alias(keys: keys, in: aliases), !a.isEmpty { return a }
        return fallback
    }

    func renameDevice(keys: [String], fallback: String) {
        let cur = aliasName(keys: keys, fallback: fallback)
        let defName = fallback.isEmpty ? "未命名设备" : fallback
        inputDialog = InputDialogState(
            title: "重命名设备",
            subtitle: "只改手机里显示的名字，不影响电脑本身；留空恢复默认名称「\(defName)」。",
            fields: [
                DlgField(key: "name", label: "设备名称", placeholder: defName, initial: cur == defName ? "" : cur)
            ],
            confirmText: "保存"
        ) { [weak self] vals in
            guard let self = self else { return nil }
            let name = (vals["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if name.count > 24 { return "设备名称最多 24 个字" }
            Prefs.setAlias(name, keys: keys)
            self.aliases = Prefs.loadAliases()
            let finalName = name.isEmpty ? defName : name
            var favChanged = false
            for i in self.favorites.indices where keys.contains(self.favorites[i].deviceId) {
                self.favorites[i].name = finalName; favChanged = true
            }
            if favChanged { Prefs.saveFavorites(self.favorites) }
            for i in self.recent.indices where keys.contains(self.recent[i].deviceId) {
                self.recent[i].name = finalName
            }
            Prefs.saveRecent(self.recent)
            if let d = self.detail, keys.contains(d.deviceId) || (d.ip != nil && keys.contains(d.ip!)) {
                self.detail = d.renamed(finalName)
            }
            self.showToast(name.isEmpty ? "已恢复默认名称「\(defName)」" : "已重命名为「\(name)」")
            return nil
        }
    }

    // MARK: - 扫描

    /// 扫描单播候选：用户配置的网段 + 本机网段（自动）+ 历史成功连接过的 IP + 模拟器 NAT 宿主机别名。
    func scanUnicastTargets() -> [String] {
        var specs = Prefs.loadScanSubnets()
        specs.append(contentsOf: Discovery.localSubnetSpecs())
        specs.append(contentsOf: Prefs.loadKnownHosts())
        return Discovery.unicastTargets(specs)
    }

    /// 扫描局域网设备。silent=true 为后台定时刷新：不显示「正在扫描 / 扫描中」文案，避免每 7 秒界面跳动。
    func scan(silent: Bool = false) {
        if scanBusy { return }
        scanBusy = true
        if !silent { scanning = true }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let unicast = self?.scanUnicastTargets() ?? []
            let list = Discovery.scan(windowMs: 1200, unicast: unicast)
            for d in list {
                Prefs.addKnownHost(d.address)
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.devices = list
                self.lastScanAt = Date()
                self.scanBusy = false
                self.scanning = false
                self.refreshPreviews()
            }
        }
    }

    /// 编辑「扫描网段」设置（「我」页面）。留空 = 自动（广播 + 本机网段 + 历史地址）。
    func editScanSubnets() {
        let cur = Prefs.loadScanSubnets()
        inputDialog = InputDialogState(
            title: "扫描网段",
            subtitle: "多个用逗号分隔：支持 192.168.0.0/24、192.168.0. 或 192.168.0；留空则只扫本机网段与历史连接过的地址。模拟器 NAT 模式收不到局域网广播，填写宿主机所在网段后会自动逐 IP 单播扫描。",
            fields: [
                DlgField(key: "subnets", label: "网段", placeholder: "192.168.0.0/24", initial: cur.joined(separator: ","))
            ],
            confirmText: "保存"
        ) { [weak self] vals in
            let raw = (vals["subnets"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let list = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if let bad = list.first(where: { Discovery.expandSpec($0).isEmpty }) {
                return "无法识别：\(bad)（示例 192.168.0.0/24）"
            }
            Prefs.saveScanSubnets(list)
            self?.showToast(list.isEmpty ? "已恢复自动扫描" : "已保存扫描网段")
            return nil
        }
    }

    /// 刷新设备壁纸预览：先用本地缓存或内置高清壁纸占满卡片；在线设备再异步向被控端取真实桌面壁纸
    /// （不实时抓屏、不模糊）。forceRemote=true 用于退出会话返回首页时强制刷新（绕过 4 秒节流）。
    func refreshPreviews(forceRemote: Bool = false) {
        for rec in recent where previews[rec.deviceId] == nil {
            if let img = PreviewStore.shared.wallpaper(rec.deviceId) {
                previews[rec.deviceId] = img
            }
        }
        for d in devices {
            let id = d.announce.deviceId
            if previews[id] == nil, let img = PreviewStore.shared.wallpaper(id) {
                previews[id] = img
            }
            let hasRemote = PreviewStore.shared.cached(id) != nil
            if forceRemote || !hasRemote {
                // 0.8.29：中继设备（控制端口非 21116）壁纸预览也走中继端口，由中继按 GVP1 转发到真实被控端，
                // 否则 22116 设备会去连中继机 A 的 21119，把 C 的壁纸取成 A 的桌面（两台壁纸一样）。
                let pport: UInt16 = d.announce.controlPort != Limits.defaultControlPort ? d.announce.controlPort : Limits.defaultPreviewPort
                PreviewStore.shared.refresh(id: id, ip: d.address, port: pport, force: forceRemote) { [weak self] img in
                    self?.previews[id] = img
                }
            }
        }
    }

    /// 详情页 / 打开设备时加载壁纸预览（先本地缓存或内置高清壁纸，再异步向被控端拉真实壁纸）。
    func loadPreview(_ target: DeviceTarget) {
        let id = target.deviceId
        if previews[id] == nil, let img = PreviewStore.shared.wallpaper(id) {
            previews[id] = img
        }
        if PreviewStore.shared.cached(id) == nil {
            let pport: UInt16 = target.controlPort != Limits.defaultControlPort ? target.controlPort : Limits.defaultPreviewPort
            PreviewStore.shared.refresh(id: id, ip: target.ip, port: pport) { [weak self] img in
                self?.previews[id] = img
            }
        }
    }

    // MARK: - 设备详情

    func openDevice(_ d: DiscoveredDevice) {
        let target = DeviceTarget.fromOnline(d)
        detail = target
        loadPreview(target)
    }

    func openRecent(_ rec: RecentDevice) {
        let target = DeviceTarget.fromOffline(rec)
        detail = target
        loadPreview(target)
    }

    /// 设备详情页点击「进入桌面 / 重新连接」。
    func enterDesktop(target: DeviceTarget, initialPanel: String = "") {
        let saved = Prefs.savedCode(keys: [target.deviceId])
        let code: String
        if let s = saved, !s.isEmpty {
            // 已记住验证码：直接连接，不再每次输入
            code = s
        } else {
            if target.online, let d = target.discovered {
                askCode(
                    title: "连接到 \(target.name)",
                    subtitle: "请输入被控电脑上显示的 6 位验证码；连接成功后会记住，下次无需再输。"
                ) { [weak self] code in
                    self?.connectByTarget(d.announce.deviceId, code: code, known: d, initialPanel: initialPanel)
                }
            } else {
                askCode(
                    title: "连接到 \(target.name)",
                    subtitle: "请输入对方被控端当前显示的 6 位验证码；连接成功后会记住，下次无需再输。"
                ) { [weak self] code in
                    self?.connectByTarget(target.deviceId, code: code, initialPanel: initialPanel)
                }
            }
            return
        }
        if target.online, let d = target.discovered {
            connectByTarget(d.announce.deviceId, code: code, known: d, initialPanel: initialPanel)
        } else {
            connectByTarget(target.deviceId, code: code, initialPanel: initialPanel)
        }
    }

    // MARK: - 连接

    private func parseEndpoint(_ s: String) -> (String?, UInt16) {
        if DeviceIds.isValid(s) { return (nil, Limits.defaultControlPort) }
        if DeviceIds.isIPv4Literal(s) { return (s, Limits.defaultControlPort) }
        if let i = s.firstIndex(of: ":") {
            let ip = String(s[..<i])
            let pStr = String(s[s.index(after: i)...])
            if DeviceIds.isIPv4Literal(ip), let p = UInt16(pStr), p > 0 {
                return (ip, p)
            }
        }
        return (nil, Limits.defaultControlPort)
    }

    func startSession(host: String, port: UInt16, mediaPort: UInt16, name: String, idForRecent: String, code: String,
                      recordRecent: Bool = true, relay: CloudRelayTunnel? = nil, initialPanel: String = "") {
        guard session == nil else { relay?.stop(); return }
        lookupGeneration &+= 1
        waitingForHosts = nil
        connecting = false
        pendingCloudTunnel?.stop()
        pendingCloudTunnel = nil
        let preset = QualityPresets.byKey(quality)
        let cfg = RemoteConfig(
            host: host,
            port: port,
            mediaPort: mediaPort,
            password: code,
            clientName: "GVRC-iOS-" + UIDevice.current.model.replacingOccurrences(of: " ", with: "") + "-v" + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"),
            fps: relay == nil ? preset.fps : RelayVideoBudget.initial.fps,
            kbps: relay == nil ? preset.kbps : RelayVideoBudget.initial.kbps,
            expectedDeviceId: idForRecent,
            relayAuto: relay != nil
        )
        detail = nil
        session = SessionRequest(cfg: cfg, displayName: name.isEmpty ? idForRecent : name,
                                 deviceId: idForRecent, initialPanel: initialPanel, relay: relay, recordRecent: recordRecent)
    }

    func connectByTarget(_ targetRaw: String, code: String, known: DiscoveredDevice? = nil, initialPanel: String = "") {
        guard session == nil else { return }
        let target = targetRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        let pwd = CodeEntry.compact(code)
        if !CodeEntry.valid(pwd) {
            showToast("请输入电脑上的 6 位数字验证码")
            return
        }
        // 只对设备 ID 使用云端路由，手动输入的 IP 不被同名设备代替。
        if let h = cloudHost(for: target), h.online || usableLanDevice(forCloud: h) != nil {
            let nm = aliasName(keys: [h.hostId], fallback: h.name.isEmpty ? "我的电脑" : h.name)
            connectCloudWithCode(h, name: nm, code: pwd, initialPanel: initialPanel)
            return
        }
        let (ip, port) = parseEndpoint(target)
        if let ip = ip {
            // 0.8.26：如果这台 IP 正是已发现的设备，直接用 9 位设备 ID 记账，不再生成一条 IP 版历史记录
            if let d = devices.first(where: { $0.address == ip && port == $0.announce.controlPort }) {
                let did = d.announce.deviceId
                startSession(
                    host: d.address,
                    port: d.announce.controlPort,
                    mediaPort: d.announce.mediaPort,
                    name: aliasName(keys: [did], fallback: d.announce.name.isEmpty ? did : d.announce.name),
                    idForRecent: did,
                    code: pwd, initialPanel: initialPanel
                )
                return
            }
            startSession(host: ip, port: port, mediaPort: port == 22116 ? 22117 : Limits.defaultMediaPort,
                         name: aliasName(keys: [target, ip], fallback: ip), idForRecent: target, code: pwd, initialPanel: initialPanel)
            return
        }
        let id = DeviceIds.normalize(target)
        if id.count != 9 {
            showToast("设备 ID 应为 9 位数字，或填写被控端 IP 地址")
            return
        }
        if let d = (known?.announce.deviceId == id ? known : nil) ?? devices.first(where: { $0.announce.deviceId == id }) {
            startSession(
                host: d.address,
                port: d.announce.controlPort,
                mediaPort: d.announce.mediaPort,
                name: aliasName(keys: [id], fallback: d.announce.name.isEmpty ? id : d.announce.name),
                idForRecent: id,
                code: pwd, initialPanel: initialPanel
            )
            return
        }
        cancelLookup()
        lookupGeneration &+= 1
        connecting = true
        let account = AccountCenter.shared
        let owner = account.snapshot
        let request = Lookup(generation: lookupGeneration, ownerID: owner.accountId, ownerEmail: owner.email,
                             target: id, code: pwd, initialPanel: initialPanel)
        showToast(owner.isBound ? "正在查找局域网和云设备…" : "正在局域网内查找设备…")
        // A newly opened app may still be loading its first device list.
        if owner.isBound { account.refreshCloudHosts() }
        scanForTarget(request, pass: 1)
    }

    func cancelLookup() {
        guard session == nil, connecting || pendingCloudTunnel != nil else { return }
        lookupGeneration &+= 1
        connecting = false
        waitingForHosts = nil
        pendingCloudTunnel?.stop()
        pendingCloudTunnel = nil
        toastWork?.cancel()
        toast = nil
    }

    private func scanForTarget(_ request: Lookup, pass: Int) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let unicast = self?.scanUnicastTargets() else { return }
            let found = Discovery.resolve(deviceId: request.target, windowMs: 1200, attempts: 1, unicast: unicast)
            DispatchQueue.main.async {
                self?.finishLookup(request, found: found, pass: pass)
            }
        }
    }

    private func finishLookup(_ request: Lookup, found: DiscoveredDevice?, pass: Int) {
        guard request.generation == lookupGeneration, session == nil, connecting else { return }
        waitingForHosts = nil
        let account = AccountCenter.shared
        let owner = account.snapshot
        guard owner.email == request.ownerEmail, !owner.isBound || owner.accountId == request.ownerID else {
            connecting = false
            showToast("账号状态已更改，请重新连接")
            return
        }
        let id = request.target
        let direct = found?.announce.deviceId == id ? found : devices.first(where: { $0.announce.deviceId == id })
        if let device = direct {
            let name = aliasName(keys: [id], fallback: device.announce.name.isEmpty ? id : device.announce.name)
            startSession(host: device.address, port: device.announce.controlPort, mediaPort: device.announce.mediaPort,
                         name: name, idForRecent: id, code: request.code, initialPanel: request.initialPanel)
            return
        }
        if owner.isBound, account.cloudAvailable == true, let host = cloudHost(for: id), host.online {
            connecting = false
            let name = aliasName(keys: [id], fallback: host.name.isEmpty ? "我的电脑" : host.name)
            connectCloudWithCode(host, name: name, code: request.code, initialPanel: request.initialPanel)
            return
        }
        if pass == 1 {
            scanForTarget(request, pass: 2)
            return
        }
        if pass == 2, owner.isBound, account.hostingBusy {
            // Observe the existing request once. A timeout never auto-connects later.
            let timeout = Just(false).delay(for: .milliseconds(2400), scheduler: DispatchQueue.main)
            waitingForHosts = account.$hostingBusy.filter { !$0 }.merge(with: timeout)
                .first().receive(on: DispatchQueue.main).sink { [weak self] _ in
                    self?.finishLookup(request, found: nil, pass: 3)
                }
            return
        }
        connecting = false
        if !owner.isBound {
            showToast("局域网未找到设备，跨网连接请先登录同一账号")
        } else if account.loginExpired || account.accessDenied {
            showToast(account.statusText)
        } else if account.hostingBusy {
            showToast("云设备仍在同步，请稍后重试")
        } else if account.cloudAvailable != true {
            showToast("云端暂不可用，局域网也未找到设备")
        } else if cloudHost(for: id) != nil {
            showToast("电脑当前离线，请确认已启动并允许协助")
        } else {
            showToast("未找到设备，请核对设备 ID 和电脑端登录的账号")
        }
    }

    func askCode(title: String, subtitle: String?, onSubmit: @escaping (String) -> Void) {
        inputDialog = InputDialogState(
            title: title,
            subtitle: subtitle,
            fields: [DlgField(key: "code", label: "电脑验证码", placeholder: "6 位数字", numeric: true)],
            confirmText: "连接"
        ) { [weak self] vals in
            let code = CodeEntry.compact(vals["code"] ?? "")
            if !CodeEntry.valid(code) { return "请输入电脑上的 6 位数字验证码" }
            onSubmit(code)
            return nil
        }
    }

    func openManualConnect() {
        inputDialog = InputDialogState(
            title: "手动连接电脑",
            subtitle: "同一网络下可直接输入电脑的局域网 IPv4 地址。自定义端口时，在地址后加英文冒号和端口号。",
            fields: [
                DlgField(key: "ip", label: "IP 地址", placeholder: "IPv4 地址或 IP:端口"),
                DlgField(key: "code", label: "电脑验证码", placeholder: "6 位数字", numeric: true)
            ],
            confirmText: "连接"
        ) { [weak self] vals in
            let ip = (vals["ip"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let code = CodeEntry.compact(vals["code"] ?? "")
            let endpointOk: Bool = {
                if DeviceIds.isIPv4Literal(ip) { return true }
                guard let i = ip.firstIndex(of: ":") else { return false }
                let host = String(ip[..<i])
                let portStr = String(ip[ip.index(after: i)...])
                return DeviceIds.isIPv4Literal(host) && (UInt16(portStr) ?? 0) > 0
            }()
            if !endpointOk { return "请输入正确的 IPv4 地址（可加 :端口）" }
            if !CodeEntry.valid(code) { return "请输入电脑上的 6 位数字验证码" }
            self?.connectByTarget(ip, code: code)
            return nil
        }
    }

    // MARK: - 最近连接

    func pushRecent(name: String, id: String, host: String? = nil, port: UInt16 = Limits.defaultControlPort) {
        recent.removeAll(where: { $0.deviceId == id })
        // 0.8.26：连的是 9 位设备 ID 时，顺手清掉同一台机器按 IP 存下的旧历史记录（避免列表里出现重名/离线的幽灵项）
        if let h = host, DeviceIds.isValid(id) {
            recent.removeAll(where: { rec in
                guard !DeviceIds.isValid(rec.deviceId), let rh = gvrcHostPart(rec.deviceId) else { return false }
                return rh == h && (rec.deviceId == h + ":" + String(port) || (rec.deviceId == h && port == Limits.defaultControlPort))
            })
        }
        let rec = RecentDevice(name: name, deviceId: id, timeUnix: Int64(Date().timeIntervalSince1970))
        recent.insert(rec, at: 0)
        while recent.count > 8 {
            recent.removeLast()
        }
        Prefs.saveRecent(recent)
    }

    func clearRecent() {
        recent.removeAll()
        Prefs.saveRecent(recent)
    }

    func pickRecent(_ rec: RecentDevice) {
        recentOpen = false
        if let saved = Prefs.savedCode(keys: [rec.deviceId]), !saved.isEmpty {
            connectByTarget(rec.deviceId, code: saved)
            return
        }
        askCode(
            title: "连接到 \(rec.name.isEmpty ? rec.deviceId : rec.name)",
            subtitle: "请输入对方被控端当前显示的 6 位验证码。"
        ) { [weak self] code in
            self?.connectByTarget(rec.deviceId, code: code)
        }
    }

    // MARK: - 收藏

    func editFavorite(index: Int, initial: FavoriteDevice?) {
        let isAdd = index < 0
        inputDialog = InputDialogState(
            title: isAdd ? "添加收藏设备" : "编辑收藏设备",
            subtitle: isAdd ? "验证码可留空，已连接的电脑会使用自己的保存码。" : "改设备会清空输入框。清空本机保存码后，下次连接需重新输入。",
            fields: [
                DlgField(key: "name", label: "备注名称", placeholder: "例如 书房电脑", initial: initial?.name ?? ""),
                DlgField(key: "id", label: "设备 ID / IP 地址", placeholder: "9 位设备 ID 或 IP（可加 :端口）", initial: initial?.deviceId ?? ""),
                DlgField(key: "password", label: "电脑验证码（可选）", placeholder: "6 位数字", initial: initial?.password ?? "", numeric: true)
            ],
            confirmText: "保存"
        ) { [weak self] vals in
            guard let self = self else { return nil }
            let name = (vals["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rawId = (vals["id"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let pwd = CodeEntry.compact(vals["password"] ?? "")
            if !pwd.isEmpty && !CodeEntry.valid(pwd) { return "请输入 6 位数字验证码，或留空" }
            if name.isEmpty { return "请填写备注名称" }
            let id: String
            if DeviceIds.isValid(rawId) {
                id = DeviceIds.normalize(rawId)
            } else if DeviceIds.isEndpoint(rawId) {
                id = rawId
            } else {
                return "设备 ID 应为 9 位数字，或局域网 IP（可加 :端口）"
            }
            if self.favorites.enumerated().contains(where: { $0.offset != index && CodeEntry.key($0.element.deviceId) == CodeEntry.key(id) }) {
                return "这台电脑已收藏，请编辑原记录"
            }
            guard isAdd || self.favorites.indices.contains(index) else { return "收藏已变化，请重新打开" }
            guard Prefs.updateFavoriteCode(initial: initial, id: id, code: pwd) else {
                return "无法安全保存验证码，请检查设备是否已解锁"
            }
            let fav = FavoriteDevice(name: name, deviceId: id, password: Prefs.savedCode(keys: [id]) ?? "")
            var updated = self.favorites
            if isAdd { updated.append(fav) } else { updated[index] = fav }
            guard Prefs.saveFavorites(updated) else { return "收藏保存失败，请稍后重试" }
            self.favorites = updated
            self.showToast(isAdd ? "已收藏设备：\(name)" : "已保存修改")
            return nil
        }
    }

    /// 设备详情「收藏设备」快捷项：回到「远程协助」页查看已收藏设备。
    func openFavoritesTab() {
        detail = nil
        page = "assist"
    }

    func addFavoriteFromDetail(_ target: DeviceTarget) {
        if favorites.contains(where: { $0.deviceId == target.deviceId }) {
            showToast("该设备已在收藏设备中")
            return
        }
        let name = target.name.isEmpty ? target.deviceId : target.name
        let entry = FavoriteDevice(name: name, deviceId: target.deviceId,
                                   password: Prefs.savedCode(keys: [target.deviceId]) ?? "")
        guard Prefs.saveFavorites(favorites + [entry]) else {
            showToast("无法安全保存收藏，请解锁设备后重试")
            return
        }
        favorites.append(entry)
        showToast("已收藏设备：\(name)")
    }

    func confirmDeleteFavorite(index: Int) {
        guard index >= 0 && index < favorites.count else { return }
        let fav = favorites[index]
        confirmDialog = ConfirmDialogState(
            title: "删除收藏设备",
            message: "确定删除「\(fav.name)」吗？最近连接和这台电脑的保存码将保留。",
            confirmText: "删除"
        ) { [weak self] in
            guard let self = self else { return }
            guard self.favorites.indices.contains(index), self.favorites[index].id == fav.id else { return }
            var updated = self.favorites
            updated.remove(at: index)
            guard Prefs.saveFavorites(updated) else {
                self.showToast("暂时无法更新收藏，请解锁设备后重试")
                return
            }
            self.favorites = updated
            self.showToast("已删除收藏")
        }
    }

    func refreshFavoriteCode(_ id: String) {
        let key = CodeEntry.key(id)
        for index in favorites.indices where CodeEntry.key(favorites[index].deviceId) == key {
            let current = Prefs.savedCode(keys: [id]) ?? ""
            if favorites[index].password != current { favorites[index].password = current }
        }
    }

    func connectFavorite(_ fav: FavoriteDevice) {
        let pwd = Prefs.savedCode(keys: [fav.deviceId]) ?? ""
        if !pwd.isEmpty {
            connectByTarget(fav.deviceId, code: pwd)
        } else {
            askCode(title: "连接到 \(fav.name)", subtitle: "该收藏未保存验证码，请输入对方当前显示的 6 位验证码。") { [weak self] code in
                self?.connectByTarget(fav.deviceId, code: code)
            }
        }
    }

    // MARK: - 画质 / 帮助

    func setQuality(_ key: String) {
        quality = key
        Prefs.saveQuality(key)
    }

    func showHelp() {
        infoDialog = InfoDialogState(
            title: "如何获取 ID 和验证码？",
            message: "1. 在电脑上打开无限猫远程，进入「开始协助」，确认已允许协助。点「显示」查看 6 位电脑验证码。只把验证码提供给可信任的人。\n\n2. 在手机「远程协助」输入电脑的 9 位设备 ID 和电脑验证码，点「开始远控」。在同一网络下也能填写局域网 IP。\n\n3. 在外面时，两端登录同一账号，从「我的设备」选择云端在线的电脑。邮箱验证码仅用于登录。"
        )
    }
}
