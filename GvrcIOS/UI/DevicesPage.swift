import SwiftUI
import UIKit

private let scanTimeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss"
    return f
}()

private let recentTimeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "MM-dd HH:mm"
    return f
}()

private func formatRecentTime(_ unix: Int64) -> String {
    if unix <= 0 { return "" }
    return recentTimeFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(unix)))
}

/// 设备详情页使用的统一目标模型（可来自在线发现，也可来自最近连接）。
struct DeviceTarget: Identifiable {
    let deviceId: String
    let name: String
    /// 0.8.24：设备默认名（未重命名时显示的名字），重命名留空时恢复用。
    var rawName: String = ""
    let ip: String?
    let controlPort: UInt16
    let mediaPort: UInt16
    let version: String
    let busy: Bool
    let online: Bool
    let discovered: DiscoveredDevice?

    var id: String { deviceId + "|" + (ip ?? "") + "|" + (online ? "1" : "0") }

    /// 重命名后生成新的目标快照（保留其它字段）。
    func renamed(_ n: String) -> DeviceTarget {
        DeviceTarget(deviceId: deviceId, name: n, rawName: rawName, ip: ip,
                     controlPort: controlPort, mediaPort: mediaPort, version: version,
                     busy: busy, online: online, discovered: discovered)
    }

    static func fromOnline(_ d: DiscoveredDevice) -> DeviceTarget {
        let raw = d.announce.name.isEmpty ? "未命名设备" : d.announce.name
        let shown = Prefs.alias(keys: [d.announce.deviceId]) ?? raw
        return DeviceTarget(
            deviceId: d.announce.deviceId,
            name: shown,
            rawName: raw,
            ip: d.address,
            controlPort: d.announce.controlPort,
            mediaPort: d.announce.mediaPort,
            version: d.announce.version,
            busy: d.announce.busy,
            online: true,
            discovered: d
        )
    }

    static func fromOffline(_ r: RecentDevice) -> DeviceTarget {
        var ip: String? = nil
        var port = Limits.defaultControlPort
        if DeviceIds.isIPv4Literal(r.deviceId) {
            ip = r.deviceId
        } else if let i = r.deviceId.firstIndex(of: ":") {
            let host = String(r.deviceId[..<i])
            let portStr = String(r.deviceId[r.deviceId.index(after: i)...])
            if DeviceIds.isIPv4Literal(host), let p = UInt16(portStr), p > 0 {
                ip = host
                port = p
            }
        }
        let rawOff = r.name.isEmpty ? r.deviceId : r.name
        let shownOff = Prefs.alias(keys: [r.deviceId]) ?? rawOff
        return DeviceTarget(
            deviceId: r.deviceId,
            name: shownOff,
            rawName: rawOff,
            ip: ip,
            controlPort: port,
            mediaPort: Limits.defaultMediaPort,
            version: "",
            busy: false,
            online: false,
            discovered: nil
        )
    }
}

// MARK: - 我的设备（UI v2：分组列表）

struct DevicesPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var account = AccountCenter.shared

    /// 0.8.42：手机当前 Wi-Fi 网段内可直达的云同步设备 ID。
    private var usableCloudIds: Set<String> {
        let ids = Set(account.cloudHosts.map { $0.hostId })
        return Set(model.devices.filter { ids.contains($0.announce.deviceId) && Discovery.isSameSubnetAsLocal($0.address) }
            .map { $0.announce.deviceId })
    }

    /// 0.8.42：只列真正只能走云端的设备；同一局域网已发现的设备并入下方局域网列表，避免「办公电脑」出现两台。
    private var cloudOnly: [CloudHost] {
        let local = usableCloudIds
        return account.cloudHosts.filter { !local.contains($0.hostId) }
    }

    /// 0.8.42：局域网列表；云同步设备若发现到的是跨网段/错误网卡 IP（如 192.168.31.13），不当作局域网设备展示。
    private var lanDevices: [DiscoveredDevice] {
        let ids = Set(account.cloudHosts.map { $0.hostId })
        return model.devices.filter { dev in
            if !ids.contains(dev.announce.deviceId) { return true }
            return Discovery.isSameSubnetAsLocal(dev.address)
        }
    }

    private var offline: [RecentDevice] {
        let onlineIds = Set(lanDevices.map { $0.announce.deviceId })
        let onlineAddrs = Set(lanDevices.map { $0.address })
        let cloudIds = Set(account.cloudHosts.map { $0.hostId })
        return Array(model.recent.filter { rec in
            if onlineIds.contains(rec.deviceId) || cloudIds.contains(rec.deviceId) { return false }
            // 同名或跨网段复用私网地址时保留原记录。仅合并本地已确认的端点。
            if !DeviceIds.isValid(rec.deviceId), let h = gvrcHostPart(rec.deviceId), onlineAddrs.contains(h) {
                if lanDevices.contains(where: {
                    $0.address == h && (rec.deviceId == h + ":" + String($0.announce.controlPort) ||
                        (rec.deviceId == h && $0.announce.controlPort == Limits.defaultControlPort))
                }) { return false }
            }
            return true
        }.prefix(5))
    }

    private var showCloud: Bool { account.snapshot.isBound }
    @State private var showAccount = false

    private var subtitle: String {
        if model.scanning { return "正在扫描局域网…" }
        if model.connecting { return "正在查找设备…" }
        if account.snapshot.isBound { return account.statusText }
        if let at = model.lastScanAt { return "局域网 · 上次扫描 " + scanTimeFormatter.string(from: at) }
        return "同一 Wi-Fi 下的电脑会自动出现"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                V2Header(title: "我的设备", subtitle: subtitle) {
                    HeaderIconButton(systemName: "arrow.clockwise") {
                        if !model.scanning { model.scan() }
                        account.refreshCloudHosts(manual: true)
                    }
                    HeaderIconButton(systemName: "plus", primary: true) {
                        model.openManualConnect()
                    }
                }

                if showCloud && (!cloudOnly.isEmpty || account.cloudHosts.isEmpty) { cloudSection }

                if lanDevices.isEmpty && !showCloud && offline.isEmpty {
                    EmptyDevicesView(model: model)
                } else {
                    lanSection
                    if !offline.isEmpty { offlineSection }
                    Text("同一 Wi-Fi 下的电脑会自动出现 · 长按可重命名或选择云端")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.faint)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 16)
                }
            }
            .padding(.horizontal, 16)
        }
        .sheet(isPresented: $showAccount) { AccountSheet() }
        .refreshable {
            model.scan()
            account.refreshCloudHosts(manual: true)
        }
    }

    @ViewBuilder private var cloudSection: some View {
        SectionLabel(text: account.cloudAvailable == true ? "云设备" : account.statusText, count: cloudOnly.count)
        GroupCard {
            if cloudOnly.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text(account.loginExpired ? "需要重新登录" : account.cloudAvailable == false ? account.statusText :
                        account.cloudAvailable == true ? "账号下还没有电脑" : "正在同步账号下的电脑…")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(Theme.ink)
                    if account.loginExpired {
                        Button("重新登录") { showAccount = true }.foregroundColor(Theme.accent)
                    }
                    Text(account.cloudAvailable == false ? "同一局域网仍可直连。" : "在 Windows 端登录同一个无限猫账号后，电脑会自动出现在这里。")
                        .font(.system(size: 11.5))
                        .foregroundColor(Theme.muted)
                        .lineSpacing(3)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(Array(cloudOnly.enumerated()), id: \.element.hostId) { i, h in
                    if i > 0 { RowDivider(leading: 96) }
                    DeviceListRow(
                        name: model.aliasName(keys: [h.hostId], fallback: h.name.isEmpty ? "我的电脑" : h.name),
                        image: account.cloudPreview(for: h),
                        state: h.online ? .online : .offline,
                        meta: account.cloudAvailable == false ? "云端暂不可用 · 点按重试" :
                            account.cloudStatus(h) + (h.appVersion.isEmpty ? "" : " · v" + h.appVersion),
                        seedId: h.hostId,
                        showTag: account.cloudAvailable != false,
                        cloud: true
                    ) {
                        if account.cloudAvailable == false {
                            account.refreshCloudHosts(manual: true)
                            model.showToast("正在重新同步设备…")
                        } else { model.connectCloud(h) }
                    }
                }
            }
        }
        Spacer().frame(height: 18)
    }

    @ViewBuilder private var lanSection: some View {
        SectionLabel(text: "局域网", count: lanDevices.count)
        GroupCard {
            if lanDevices.isEmpty {
                HStack(spacing: 8) {
                    if model.scanning { ProgressView().scaleEffect(0.7) }
                    Text(model.scanning ? "正在扫描同一 Wi-Fi 下的电脑…" : "同一 Wi-Fi 下暂未发现电脑")
                        .font(.system(size: 12.5))
                        .foregroundColor(Theme.muted)
                    Spacer(minLength: 0)
                    Button {
                        model.openManualConnect()
                    } label: {
                        Text("手动添加")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(Theme.accent)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
            } else {
                ForEach(Array(lanDevices.enumerated()), id: \.element.id) { i, dev in
                    if i > 0 { RowDivider(leading: 96) }
                    lanRow(dev)
                }
            }
        }
        Spacer().frame(height: 18)
    }

    private func lanRow(_ dev: DiscoveredDevice) -> some View {
        let raw = dev.announce.name.isEmpty ? "未命名设备" : dev.announce.name
        let shown = model.aliasName(keys: [dev.announce.deviceId], fallback: raw)
        // 0.8.42：同一台云同步设备在同一 Wi-Fi 下只显示这一行，并标明「局域网」区别于远端「云端」。
        let cloudHost = account.cloudHosts.first { $0.hostId == dev.announce.deviceId }
        return DeviceListRow(
            name: shown,
            image: model.previews[dev.announce.deviceId],
            state: dev.announce.busy ? .busy : .online,
            meta: cloudHost.map { "局域网直连 · " + account.cloudStatus($0) } ?? dev.address,
            seedId: dev.announce.deviceId,
            metaMono: cloudHost == nil,
            cloud: cloudHost != nil
        ) {
            model.openDevice(dev)
        }
        .contextMenu {
            if let h = cloudHost, h.online && account.cloudAvailable == true {
                Button { model.connectCloud(h, cloudOnly: true) } label: {
                    Label("通过云端连接", systemImage: "icloud")
                }
            }
            Button {
                model.renameDevice(keys: [dev.announce.deviceId], fallback: raw)
            } label: {
                Label("重命名设备", systemImage: "pencil")
            }
        }
    }

    @ViewBuilder private var offlineSection: some View {
        let list = offline
        SectionLabel(text: "最近离线", count: list.count)
        GroupCard {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, rec in
                if i > 0 { RowDivider(leading: 96) }
                offlineRow(rec)
            }
        }
        Spacer().frame(height: 18)
    }

    private func offlineRow(_ rec: RecentDevice) -> some View {
        let raw = rec.name.isEmpty ? rec.deviceId : rec.name
        let shown = model.aliasName(keys: [rec.deviceId], fallback: raw)
        let meta = rec.timeUnix > 0 ? "上次连接 " + formatRecentTime(rec.timeUnix) : "曾连接过"
        return DeviceListRow(
            name: shown,
            image: model.previews[rec.deviceId],
            state: .offline,
            meta: meta,
            seedId: rec.deviceId,
            showTag: false
        ) {
            model.openRecent(rec)
        }
        .contextMenu {
            Button {
                model.renameDevice(keys: [rec.deviceId], fallback: raw)
            } label: {
                Label("重命名设备", systemImage: "pencil")
            }
        }
    }
}

/// 空状态：一句说明 + 两个按钮 + 三步引导。
private struct EmptyDevicesView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 0) {
                ZStack {
                    RoundedRectangle(cornerRadius: 20).fill(Theme.accentSoft).frame(width: 64, height: 64)
                    if model.scanning {
                        ProgressView().progressViewStyle(CircularProgressViewStyle(tint: Theme.accent)).scaleEffect(1.2)
                    } else {
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 26, weight: .medium))
                            .foregroundColor(Theme.accent)
                    }
                }
                Text(model.scanning ? "正在查找电脑…" : "还没有发现电脑")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Theme.ink)
                    .padding(.top, 14)
                Text("确认电脑已运行无限猫远程，并和手机连在同一个 Wi-Fi。")
                    .font(.system(size: 12.5))
                    .foregroundColor(Theme.muted)
                    .multilineTextAlignment(.center)
                    .lineSpacing(4)
                    .padding(.top, 6)
                HStack(spacing: 10) {
                    SecondaryButtonV2(text: model.scanning ? "扫描中…" : "重新扫描") {
                        if !model.scanning { model.scan() }
                    }
                    PrimaryButton(text: "输入 IP 连接", enabled: true, height: 44) {
                        model.openManualConnect()
                    }
                }
                .padding(.top, 18)
            }
            .padding(.horizontal, 22)
            .padding(.top, 28)
            .padding(.bottom, 22)
            .frame(maxWidth: .infinity)
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 18))

            Spacer().frame(height: 20)
            SectionLabel(text: "怎么添加电脑")
            VStack(alignment: .leading, spacing: 12) {
                StepLine(n: 1, text: "在电脑上安装并打开无限猫远程")
                StepLine(n: 2, text: "电脑和手机登录同一个账号，电脑会出现在「云同步」里")
                StepLine(n: 3, text: "收不到广播（跨网段）？到「我 › 扫描网段」填写电脑所在网段")
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 16)
        }
    }
}

private struct StepLine: View {
    let n: Int
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(String(n))
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(Theme.accent)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Theme.card))
                .overlay(Circle().stroke(Theme.accentLine, lineWidth: 1))
            Text(text)
                .font(.system(size: 12.5))
                .foregroundColor(Theme.ink2)
                .lineSpacing(3)
                .padding(.top, 1)
        }
    }
}

// MARK: - 设备详情（UI v2：预览 + 一个主按钮 + 三个操作 + 设备信息）

struct DeviceDetailPage: View {
    @ObservedObject var model: AppModel
    let target: DeviceTarget

    private var state: DevState {
        if !target.online { return .offline }
        return target.busy ? .busy : .online
    }

    private var isFavorite: Bool {
        model.favorites.contains { $0.deviceId == target.deviceId }
    }

    private var subline: String {
        if let r = model.recent.first(where: { $0.deviceId == target.deviceId }), r.timeUnix > 0 {
            return "上次连接 " + formatRecentTime(r.timeUnix)
        }
        if !target.version.isEmpty { return "无限猫远程 v" + target.version }
        return "长按设备列表也可以重命名"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    model.detail = nil
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 18, weight: .semibold))
                        Text("我的设备")
                            .font(.system(size: 16))
                    }
                    .foregroundColor(Theme.accent)
                    .padding(.vertical, 8)
                    .padding(.trailing, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 44)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    hero
                    titleRow
                    Text(subline)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.muted)
                        .padding(.leading, 4)
                        .padding(.bottom, 16)

                    PrimaryButton(text: target.online ? "进入桌面" : "重新连接", enabled: true, height: 52, icon: "desktopcomputer") {
                        model.enterDesktop(target: target)
                    }
                    actionRow
                        .padding(.top, 12)

                    Spacer().frame(height: 20)
                    SectionLabel(text: "设备信息")
                    infoCard
                    Spacer().frame(height: 24)
                }
                .padding(.horizontal, 16)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .onAppear {
            model.loadPreview(target)
        }
    }

    private var hero: some View {
        Button {
            model.enterDesktop(target: target)
        } label: {
            ZStack {
                Color.clear
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay(
                        Group {
                            if let img = model.previews[target.deviceId] {
                                Image(uiImage: img).resizable().scaledToFill()
                            } else {
                                WallpaperPreview(deviceId: target.deviceId)
                            }
                        }
                    )
                    .clipped()
                if !target.online { Color.black.opacity(0.35) }
            }
            .overlay(statusChip.padding(12), alignment: .topLeading)
            .overlay(refreshChip.padding(10), alignment: .bottomTrailing)
            .clipShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(PlainButtonStyle())
    }

    private var statusChip: some View {
        HStack(spacing: 5) {
            Circle().fill(state.dot).frame(width: 6, height: 6)
            Text(state == .online ? "在线 · 可连接" : (state == .busy ? "使用中" : "离线"))
                .font(.system(size: 11.5))
                .foregroundColor(.white)
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color(hex: 0x0F0E16, alpha: 0.55)))
    }

    private var refreshChip: some View {
        Button {
            model.refreshPreviews(forceRemote: true)
            model.showToast("正在刷新预览…")
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                Text("刷新预览")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundColor(Theme.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.white.opacity(0.92)))
        }
        .buttonStyle(PlainButtonStyle())
    }

    private var titleRow: some View {
        HStack(spacing: 8) {
            Text(target.name)
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(Theme.ink)
                .lineLimit(1)
            if target.online {
                V2Tag(text: "局域网")
            } else {
                V2Tag(text: "最近连接", bg: Theme.border, fg: Theme.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 4)
        .padding(.top, 16)
        .padding(.bottom, 4)
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            ActionTile(icon: "folder", title: "文件传输", tint: Theme.ink) {
                model.enterDesktop(target: target, initialPanel: "files")
            }
            ActionTile(icon: "pencil", title: "重命名", tint: Theme.ink) {
                // 9 位设备 ID 只写 ID 一个键；只有本来就是按 IP 添加的设备才用 IP 键
                var keys = [target.deviceId]
                if !DeviceIds.isValid(target.deviceId), let ip = target.ip, !ip.isEmpty { keys.append(ip) }
                model.renameDevice(keys: keys, fallback: target.rawName.isEmpty ? target.name : target.rawName)
            }
            ActionTile(icon: isFavorite ? "star.fill" : "star", title: isFavorite ? "已收藏" : "收藏",
                       tint: isFavorite ? Color(hex: 0xF5B301) : Theme.ink) {
                if isFavorite { model.openFavoritesTab() } else { model.addFavoriteFromDetail(target) }
            }
        }
    }

    private var infoCard: some View {
        GroupCard {
            InfoLine(k: "设备 ID",
                     v: DeviceIds.isValid(target.deviceId) ? DeviceIds.format(target.deviceId) : target.deviceId,
                     mono: true, strong: true) {
                UIPasteboard.general.string = target.deviceId
                model.showToast("已复制设备 ID")
            }
            RowDivider()
            InfoLine(k: "地址", v: target.ip ?? "—", mono: true)
            RowDivider()
            InfoLine(k: "端口", v: "控制 \(target.controlPort) · 媒体 \(target.mediaPort)", mono: true)
            RowDivider()
            InfoLine(k: "版本", v: target.version.isEmpty ? "—" : "v" + target.version)
        }
    }
}

private struct ActionTile: View {
    let icon: String
    let title: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundColor(tint)
                Text(title)
                    .font(.system(size: 12))
                    .foregroundColor(Theme.ink2)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 70)
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(PlainButtonStyle())
    }
}

private struct InfoLine: View {
    let k: String
    let v: String
    var mono: Bool = false
    var strong: Bool = false
    var onCopy: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            Text(k)
                .font(.system(size: 13.5))
                .foregroundColor(Theme.muted)
                .frame(width: 72, alignment: .leading)
            Spacer(minLength: 0)
            Text(v)
                .font(.system(size: strong ? 14.5 : 13.5, weight: strong ? .semibold : .regular, design: mono ? .monospaced : .default))
                .foregroundColor(Theme.ink)
                .lineLimit(1)
            if let copy = onCopy {
                Button(action: copy) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Theme.accent)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, onCopy == nil ? 13 : 9)
    }
}
