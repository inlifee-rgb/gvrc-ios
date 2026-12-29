import SwiftUI
import UIKit

// 0.8.23：「切电脑设备」面板 —— 会话里不用退回首页、不用重新输验证码，点另一台电脑直接切过去。
// 主入口：会话顶部设备名 ▾；副入口：操作面板顶部「切换电脑」行。

/// 切换面板中的一台候选电脑（由收藏 / 云设备 / 局域网 / 最近连接统一而来）。
struct SwitchCandidate: Identifiable {
    let id: String
    let name: String
    let detail: String
    let online: Bool
    let busy: Bool
    let host: String?
    let port: UInt16
    let mediaPort: UInt16
    /// 保存/读取验证码用的 key（9 位设备 ID 或 IP 端点原文）。
    let deviceKey: String
    /// 壁纸预览缓存 key。
    let previewKey: String
    /// 收藏里填写的验证码（优先于本机记住的验证码）。
    let favPassword: String
    let isCurrent: Bool
    var viaCloud = false
    var accountId: String? = nil
}

enum SwitchCandidateBuilder {
    private static func parseEndpoint(_ raw: String) -> (ip: String, port: UInt16?)? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if DeviceIds.isIPv4Literal(s) { return (s, nil) }
        if let i = s.firstIndex(of: ":") {
            let ip = String(s[..<i])
            let ps = String(s[s.index(after: i)...])
            if DeviceIds.isIPv4Literal(ip), let p = UInt16(ps), p > 0 { return (ip, p) }
        }
        return nil
    }

    static func build(model: AppModel, cfg: RemoteConfig, currentDeviceId: String,
                      cloudHosts: [CloudHost] = [], accountId: String = "")
        -> (favorites: [SwitchCandidate], cloud: [SwitchCandidate], online: [SwitchCandidate], recents: [SwitchCandidate]) {
        let cloudIds = Set(cloudHosts.map { $0.hostId })
        let devices = model.devices.filter { !cloudIds.contains($0.announce.deviceId) || Discovery.isSameSubnetAsLocal($0.address) }
        let curRaw = currentDeviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        let curId = DeviceIds.normalize(curRaw)

        func findOnline(key: String) -> DiscoveredDevice? {
            let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if DeviceIds.isValid(k) {
                let id = DeviceIds.normalize(k)
                return devices.first(where: { $0.announce.deviceId == id })
            }
            if let ep = parseEndpoint(k) {
                let port = ep.port ?? Limits.defaultControlPort
                return devices.first(where: { $0.address == ep.ip && $0.announce.controlPort == port })
            }
            return nil
        }

        func matchesCurrent(host: String?, port: UInt16, key: String) -> Bool {
            let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if DeviceIds.isValid(k), DeviceIds.normalize(k) == curId, curId.count == 9 { return true }
            if !curRaw.isEmpty, k == curRaw { return true }
            if let h = host, h == cfg.host, port == cfg.port { return true }
            return false
        }

        func fromOnline(_ d: DiscoveredDevice, nameOverride: String?, keyOverride: String?, favPwd: String) -> SwitchCandidate {
            let id = d.announce.deviceId
            let rawName = (nameOverride?.isEmpty == false ? nameOverride! : d.announce.name)
            let key = DeviceIds.isValid(id) ? id : keyOverride ?? id
            let cur = (DeviceIds.normalize(id) == curId) || matchesCurrent(host: d.address, port: d.announce.controlPort, key: key)
            // 0.8.24：优先用用户重命名的显示名
            let baseName = rawName.isEmpty ? id : rawName
            let shownName = Prefs.alias(keys: [id]) ?? baseName
            return SwitchCandidate(
                id: "on:" + id + "|" + d.address + ":" + String(d.announce.controlPort),
                name: shownName,
                detail: d.address,
                online: true,
                busy: d.announce.busy,
                host: d.address,
                port: d.announce.controlPort,
                mediaPort: d.announce.mediaPort,
                deviceKey: key,
                previewKey: id,
                favPassword: favPwd,
                isCurrent: cur
            )
        }

        func fromCloud(_ h: CloudHost, name: String = "", password: String = "") -> SwitchCandidate {
            let id = h.hostId
            return SwitchCandidate(id: "cloud:" + id,
                name: Prefs.alias(keys: [id]) ?? (name.isEmpty ? h.name : name),
                detail: "云端中继", online: h.online, busy: false,
                host: nil, port: Limits.defaultControlPort, mediaPort: Limits.defaultMediaPort,
                deviceKey: id, previewKey: id, favPassword: password,
                isCurrent: DeviceIds.isValid(curRaw) && id == curId, viaCloud: true, accountId: accountId)
        }

        var seenDevIds = Set<String>()
        var seenEndpoints = Set<String>()
        var favoritesOut: [SwitchCandidate] = []

        for fav in model.favorites {
            let raw = fav.deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty { continue }
            let saved = fav.password.isEmpty ? (Prefs.savedCode(keys: [raw]) ?? "") : fav.password
            if let d = findOnline(key: raw) {
                guard !seenDevIds.contains(d.announce.deviceId) else { continue }
                favoritesOut.append(fromOnline(d, nameOverride: fav.name, keyOverride: raw, favPwd: saved))
                seenDevIds.insert(d.announce.deviceId)
                seenEndpoints.insert("\(d.address):\(d.announce.controlPort)")
            } else if DeviceIds.isValid(raw), let h = CloudHost.match(raw, in: cloudHosts) {
                guard seenDevIds.insert(h.hostId).inserted else { continue }
                favoritesOut.append(fromCloud(h, name: fav.name, password: saved))
            } else {
                var host: String? = nil
                var port: UInt16 = Limits.defaultControlPort
                if let ep = parseEndpoint(raw) {
                    host = ep.ip
                    port = ep.port ?? Limits.defaultControlPort
                }
                if DeviceIds.isValid(raw) {
                    guard seenDevIds.insert(DeviceIds.normalize(raw)).inserted else { continue }
                } else if let ip = host {
                    guard seenEndpoints.insert(ip + ":" + String(port)).inserted else { continue }
                }
                favoritesOut.append(SwitchCandidate(
                    id: "fav:" + raw,
                    name: Prefs.alias(keys: [raw]) ?? (fav.name.isEmpty ? raw : fav.name),
                    detail: host ?? raw,
                    online: false,
                    busy: false,
                    host: host,
                    port: port,
                    mediaPort: Limits.defaultMediaPort,
                    deviceKey: raw,
                    previewKey: raw,
                    favPassword: saved,
                    isCurrent: matchesCurrent(host: host, port: port, key: raw)
                ))
            }
        }

        var onlineOut: [SwitchCandidate] = []
        for d in devices {
            let id = d.announce.deviceId
            let epKey = "\(d.address):\(d.announce.controlPort)"
            if seenDevIds.contains(id) || seenEndpoints.contains(epKey) { continue }
            onlineOut.append(fromOnline(d, nameOverride: nil, keyOverride: nil, favPwd: ""))
            seenDevIds.insert(id)
            seenEndpoints.insert(epKey)
        }

        var cloudOut = [SwitchCandidate]()
        for host in cloudHosts where DeviceIds.isValid(host.hostId) {
            guard seenDevIds.insert(host.hostId).inserted else { continue }
            cloudOut.append(fromCloud(host))
        }
        var recentsOut: [SwitchCandidate] = []
        for r in model.recent {
            let raw = r.deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty { continue }
            if DeviceIds.isValid(raw), seenDevIds.contains(DeviceIds.normalize(raw)) { continue }
            if let ep = parseEndpoint(raw),
               seenEndpoints.contains(ep.ip + ":" + String(ep.port ?? Limits.defaultControlPort)) { continue }
            if let d = findOnline(key: raw) {
                if seenDevIds.contains(d.announce.deviceId) { continue }
                recentsOut.append(fromOnline(d, nameOverride: r.name, keyOverride: raw, favPwd: ""))
                seenDevIds.insert(d.announce.deviceId)
                seenEndpoints.insert("\(d.address):\(d.announce.controlPort)")
            } else {
                var host: String? = nil
                var port: UInt16 = Limits.defaultControlPort
                if let ep = parseEndpoint(raw) {
                    host = ep.ip
                    port = ep.port ?? Limits.defaultControlPort
                }
                recentsOut.append(SwitchCandidate(
                    id: "rec:" + raw,
                    name: Prefs.alias(keys: [raw]) ?? (r.name.isEmpty ? raw : r.name),
                    detail: host ?? raw,
                    online: false,
                    busy: false,
                    host: host,
                    port: port,
                    mediaPort: Limits.defaultMediaPort,
                    deviceKey: raw,
                    previewKey: raw,
                    favPassword: "",
                    isCurrent: matchesCurrent(host: host, port: port, key: raw)
                ))
            }
        }
        return (favoritesOut, cloudOut, onlineOut, recentsOut)
    }
}

/// 底部浮层：切换电脑（标题 + 收藏 / 云设备 / 局域网 / 最近连接；当前设备打勾；离线置灰；
/// 没存验证码的就地面板内输入；有文件在传时先确认）。
struct SwitchDeviceSheet: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var account = AccountCenter.shared
    @ObservedObject var transfer: FileTransferManager
    let cfg: RemoteConfig
    let currentDeviceId: String
    let currentName: String
    /// 选定目标后回调（host、控制端口、媒体端口、显示名、设备 key、验证码）。
    let onPick: (SwitchCandidate, String) -> Void
    let onClose: () -> Void

    @State private var codeTarget: SwitchCandidate?
    @State private var codeInput: String = ""
    @State private var codeError: String = ""
    @State private var confirmTarget: SwitchCandidate?
    @State private var confirmCode: String = ""
    @FocusState private var codeFocused: Bool
    @State private var keyboardTop: CGFloat = .greatestFiniteMagnitude

    private var activeTransferCount: Int {
        transfer.records.filter { $0.state == .waiting || $0.state == .running || $0.state == .paused }.count
    }

    var body: some View {
        GeometryReader { pg in
            let compact = pg.size.height < 500
            let bottom = pg.frame(in: .global).maxY
            let overlap = max(0, min(pg.size.height, bottom - keyboardTop))
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                if let target = codeTarget {
                    codeEntry(target)
                        .background(Glass.bg)
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                        .padding(.bottom, overlap)
                } else {
                    VStack(spacing: 0) {
                        header(compact: compact)
                        listContent(compact: compact)
                        footer
                    }
                    .frame(width: pg.size.width, height: pg.size.height * (compact ? 0.94 : 0.66))
                    .background(Glass.bg)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                }
            }
            .frame(width: pg.size.width, height: pg.size.height, alignment: .bottom)
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            keyboardTop = frame.minY
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardTop = .greatestFiniteMagnitude
        }
        .onAppear {
            // 打开面板时补一次静默扫描（会话期间首页自动扫描会停）
            model.scan(silent: true)
            account.refreshCloudHosts(manual: true)
        }
        .alert("正在传输文件", isPresented: Binding(
            get: { confirmTarget != nil },
            set: { if !$0 { confirmTarget = nil } }
        )) {
            Button("继续切换", role: .destructive) {
                if let t = confirmTarget {
                    let c = confirmCode
                    confirmTarget = nil
                    commit(t, c)
                }
            }
            Button("取消", role: .cancel) { confirmTarget = nil }
        } message: {
            Text("有 \(activeTransferCount) 个文件正在传输，切换会中断传输，继续？")
        }
    }

    private func header(compact: Bool) -> some View {
        HStack {
            Text("切换电脑")
                .font(.system(size: 17, weight: .bold))
                .foregroundColor(Glass.ink)
            Spacer()
            if codeTarget == nil {
                Button {
                    model.scan(silent: true)
                    account.refreshCloudHosts(manual: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Glass.ink)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("刷新云端和局域网设备")
                .disabled(account.hostingBusy)
            }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Glass.ink)
                    .frame(width: 32, height: 32)
                    .background(Glass.field)
                    .clipShape(Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .accessibilityLabel("关闭切换电脑")
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, compact ? 2 : 12)
    }

    private var footer: some View {
        Text(account.snapshot.isBound ? account.statusText : "登录同一账号后，可跨网络切换电脑")
            .font(.system(size: 11))
            .foregroundColor(Glass.muted)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
    }

    private func listContent(compact: Bool) -> some View {
        let lists = SwitchCandidateBuilder.build(model: model, cfg: cfg, currentDeviceId: currentDeviceId,
            cloudHosts: account.cloudHosts, accountId: account.snapshot.accountId)
        let groups = [lists.favorites, lists.cloud, lists.online, lists.recents]
        let rows = compact ? groups.map { $0.filter { $0.online && !$0.isCurrent } } : groups
        let remaining = compact ? groups.flatMap { $0 }.filter { !$0.online || $0.isCurrent } : []
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                section("收藏", rows[0])
                section("云设备", rows[1])
                section("局域网直连", rows[2])
                section("最近连接", rows[3])
                section("其他电脑", remaining)
                if lists.favorites.isEmpty && lists.cloud.isEmpty && lists.online.isEmpty && lists.recents.isEmpty {
                    Text(account.snapshot.isBound ? "暂无可切换的电脑，请确认电脑端已登录同一账号" : "未找到电脑，请先登录账号或连接同一局域网")
                        .font(.system(size: 13))
                        .foregroundColor(Glass.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 30)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [SwitchCandidate]) -> some View {
        if !items.isEmpty {
            Text(title)
                .font(.system(size: 12))
                .foregroundColor(Glass.muted)
                .padding(.top, 6)
                .padding(.leading, 4)
            ForEach(items) { c in
                row(c)
            }
        }
    }

    private func row(_ c: SwitchCandidate) -> some View {
        let remote = CloudHost.match(c.deviceKey, in: account.cloudHosts)
        let thumb = c.viaCloud ? remote.flatMap { account.cloudPreview(for: $0) } : model.previews[c.previewKey]
        let visible = c.online || c.isCurrent
        let missing = account.cloudAvailable == false ? "状态未知" : "未发现"
        let route: String
        if c.isCurrent && !c.online {
            route = "已连接"
        } else if c.viaCloud {
            route = remote.map { account.cloudStatus($0) } ?? "云端未知"
        } else {
            route = !c.online ? missing : (c.busy ? "局域网使用中" : "局域网直连") +
                (remote.map { " · " + account.cloudStatus($0) } ?? "")
        }
        return HStack(spacing: 0) {
            Button {
                tap(c)
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        if let img = thumb {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Glass.accentSoft
                            Image(systemName: "desktopcomputer")
                                .font(.system(size: 20, weight: .medium))
                                .foregroundColor(Glass.accent)
                        }
                    }
                    .frame(width: 96, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                    VStack(alignment: .leading, spacing: 4) {
                        Text(c.name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(visible ? Glass.ink : Glass.muted)
                            .lineLimit(1)
                        HStack(spacing: 4) {
                            Circle()
                                .fill(visible ? (c.busy ? opsOrange : Glass.green) : Glass.chevron)
                                .frame(width: 6, height: 6)
                            Text(route)
                                .font(.system(size: 11))
                                .foregroundColor(Glass.muted)
                                .lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                    Spacer(minLength: 4)
                    if c.isCurrent {
                        HStack(spacing: 3) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .bold))
                            Text("当前")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundColor(Glass.accent)
                    } else if c.online {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Glass.chevron)
                            .padding(.trailing, 6)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
            .disabled(!c.online || c.isCurrent)
            if !c.viaCloud && !c.isCurrent, let remote = remote, remote.online, account.cloudAvailable == true {
                Button {
                    var cloud = c
                    cloud.viaCloud = true
                    cloud.accountId = account.snapshot.accountId
                    tap(cloud)
                } label: {
                    Text("走云端")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Glass.accent)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())
                .accessibilityLabel("通过云端连接" + c.name)
            }
        }
        .background(Glass.card)
        .cornerRadius(12)
        .opacity(visible ? 1.0 : 0.68)
    }

    private func codeEntry(_ t: SwitchCandidate) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text(codeError.isEmpty ? "连接到 " + t.name : codeError)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(codeError.isEmpty ? Glass.ink : Glass.red)
                    .lineLimit(1)
                Spacer()
                Button("取消") {
                    codeTarget = nil
                    codeInput = ""
                    codeError = ""
                    hideKeyboard()
                }
                .foregroundColor(Glass.accent)
                .frame(minWidth: 48, minHeight: 44)
            }
            HStack(spacing: 10) {
                TextField("6 位电脑验证码", text: Binding(get: { codeInput }, set: {
                    codeInput = CodeEntry.compact($0)
                    codeError = CodeEntry.malformed(codeInput) ? "电脑验证码只能是 6 位数字" : ""
                }))
                    .keyboardType(.numberPad)
                    .tint(Glass.accent)
                    .focused($codeFocused)
                    .font(.system(size: 18, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .foregroundColor(.white)
                    .colorScheme(.dark)
                    .frame(height: 46)
                    .background(Glass.field)
                    .cornerRadius(10)
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .stroke(codeFocused ? Glass.accent : Glass.border, lineWidth: codeFocused ? 1.5 : 1)
                        .allowsHitTesting(false))
                    .contentShape(Rectangle())
                    .onTapGesture { codeFocused = true }
                    .onSubmit { verify(t) }
                Button { verify(t) } label: {
                    Text("切换")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Glass.bg)
                        .frame(width: 82, height: 46)
                        .background(Glass.accent)
                        .cornerRadius(10)
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .onAppear { codeFocused = true }
    }

    private func verify(_ target: SwitchCandidate) {
        guard CodeEntry.valid(codeInput) else {
            codeError = "请输入 6 位电脑验证码"
            return
        }
        let code = codeInput
        codeError = ""
        hideKeyboard()
        proceed(target, code)
    }

    private func tap(_ c: SwitchCandidate) {
        guard c.online, !c.isCurrent else { return }
        let saved = Prefs.savedCode(keys: c.viaCloud ? [c.deviceKey] : [c.deviceKey, c.host ?? ""]) ?? ""
        let code = c.favPassword.isEmpty ? saved : c.favPassword
        if code.isEmpty {
            codeError = ""
            codeInput = ""
            codeTarget = c
            return
        }
        proceed(c, code)
    }

    private func proceed(_ c: SwitchCandidate, _ code: String) {
        if activeTransferCount > 0 {
            confirmCode = code
            confirmTarget = c
            return
        }
        commit(c, code)
    }

    private func commit(_ c: SwitchCandidate, _ code: String) {
        guard c.viaCloud || c.host?.isEmpty == false else { return }
        hideKeyboard()
        onPick(c, code)
    }

    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}