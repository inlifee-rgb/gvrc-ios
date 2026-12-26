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

/// 分组标题：在线设备 N ⌃（可点击折叠，对照 UU「可控设备」页）。
private struct GroupHeader: View {
    let text: String
    let open: Bool
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 3) {
                Text(text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Theme.muted)
                Image(systemName: open ? "chevron.up" : "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Theme.muted)
                Spacer(minLength: 0)
            }
            .padding(.top, 10)
            .padding(.bottom, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }
}

struct DevicesPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var account = AccountCenter.shared
    @State private var onlineOpen = true
    @State private var cloudOpen = true
    @State private var offlineOpen = true

    private var offline: [RecentDevice] {
        let onlineIds = Set(model.devices.map { $0.announce.deviceId })
        let onlineAddrs = Set(model.devices.map { $0.address })
        return Array(model.recent.filter { rec in
            if onlineIds.contains(rec.deviceId) { return false }
            // 0.8.26：历史记录按 IP 存的（以前用 IP / 中继地址连过），这台机器在线时不再重复显示成「离线设备」
            if !DeviceIds.isValid(rec.deviceId), let h = gvrcHostPart(rec.deviceId), onlineAddrs.contains(h) { return false }
            return true
        }.prefix(5))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 8) {
                    Text("可控设备")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundColor(Theme.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    PillButton(text: "全部设备", icon: "desktopcomputer") {
                        model.openManualConnect()
                    }
                }
                .padding(.top, 14)
                .padding(.bottom, 10)

                // 0.8.38：同账号云同步设备（Windows 上报 + 桌面壁纸预览）
                if account.snapshot.isBound || !account.cloudHosts.isEmpty {
                    GroupHeader(text: "云同步设备 \(account.cloudHosts.count)", open: cloudOpen) {
                        cloudOpen.toggle()
                    }
                    if cloudOpen {
                        if account.cloudHosts.isEmpty {
                            WhiteCardBox {
                                VStack(spacing: 6) {
                                    Text("正在同步账号下的电脑…")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundColor(Theme.ink)
                                    Text("在 Windows 端登录同一个无限猫账号后，电脑会自动出现在这里。")
                                        .font(.system(size: 11.5))
                                        .foregroundColor(Theme.muted)
                                        .multilineTextAlignment(.center)
                                }
                                .padding(.vertical, 18)
                                .frame(maxWidth: .infinity)
                            }
                        } else {
                            ForEach(account.cloudHosts) { h in
                                CloudRow(host: h, preview: account.cloudPreview(for: h)) {
                                    model.connectCloud(h)
                                }
                                Spacer().frame(height: 10)
                            }
                        }
                    }
                    Spacer().frame(height: 6)
                }

                if model.devices.isEmpty {
                    GroupHeader(text: model.scanning ? "在线设备 0 · 正在扫描…" : "在线设备 0", open: onlineOpen) {
                        onlineOpen.toggle()
                    }
                    if onlineOpen {
                        WhiteCardBox {
                            VStack(spacing: 0) {
                                ZStack {
                                    Circle()
                                        .fill(Theme.accentSoft)
                                        .frame(width: 56, height: 56)
                                    Image(systemName: "desktopcomputer")
                                        .font(.system(size: 24, weight: .medium))
                                        .foregroundColor(Theme.accent)
                                }
                                Text(model.scanning ? "正在查找同一 Wi-Fi 下的电脑…" : "还没有发现可控电脑")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(Theme.ink)
                                    .padding(.top, 12)
                                Text("请确认被控电脑已运行无限猫远程并与手机连接同一 Wi-Fi；也可以手动输入 IP 地址连接。")
                                    .font(.system(size: 12))
                                    .foregroundColor(Theme.muted)
                                    .multilineTextAlignment(.center)
                                    .lineSpacing(4)
                                    .padding(.top, 6)
                                HStack(spacing: 10) {
                                    PillButton(text: model.scanning ? "扫描中…" : "重新扫描", icon: "arrow.clockwise") {
                                        if !model.scanning { model.scan() }
                                    }
                                    PillButton(text: "手动添加", icon: "plus") {
                                        model.openManualConnect()
                                    }
                                }
                                .padding(.top, 14)
                            }
                            .padding(.vertical, 28)
                            .padding(.horizontal, 20)
                            .frame(maxWidth: .infinity)
                        }
                    }
                    if model.scanning {
                        HStack(spacing: 6) {
                            ProgressView().scaleEffect(0.6)
                            Text("扫描局域网中…")
                                .font(.system(size: 12))
                                .foregroundColor(Theme.muted)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 10)
                    }
                } else {
                    GroupHeader(text: "在线设备 \(model.devices.count)" + (model.connecting ? " · 正在查找…" : ""), open: onlineOpen) {
                        onlineOpen.toggle()
                    }
                    if onlineOpen {
                        ForEach(model.devices) { dev in
                            let raw = dev.announce.name.isEmpty ? "未命名设备" : dev.announce.name
                            let shown = model.aliasName(keys: [dev.announce.deviceId], fallback: raw)
                            DeviceRow(
                                device: dev,
                                preview: model.previews[dev.announce.deviceId],
                                displayName: shown
                            ) {
                                model.openDevice(dev)
                            }
                            .contextMenu {
                                Button {
                                    model.renameDevice(keys: [dev.announce.deviceId], fallback: raw)
                                } label: {
                                    Label("重命名设备", systemImage: "pencil")
                                }
                            }
                            Spacer().frame(height: 10)
                        }
                    }
                }

                if !offline.isEmpty {
                    Spacer().frame(height: 6)
                    GroupHeader(text: "离线设备 \(offline.count)", open: offlineOpen) {
                        offlineOpen.toggle()
                    }
                    if offlineOpen {
                        ForEach(offline) { rec in
                            let raw = rec.name.isEmpty ? rec.deviceId : rec.name
                            let shown = model.aliasName(keys: [rec.deviceId], fallback: raw)
                            OfflineRow(rec: rec, preview: model.previews[rec.deviceId], displayName: shown) {
                                model.openRecent(rec)
                            }
                            .contextMenu {
                                Button {
                                    model.renameDevice(keys: [rec.deviceId], fallback: raw)
                                } label: {
                                    Label("重命名设备", systemImage: "pencil")
                                }
                            }
                            Spacer().frame(height: 10)
                        }
                    }
                }

                Spacer().frame(height: 6)
                Text(footerText)
                    .font(.system(size: 11))
                    .foregroundColor(Theme.muted)
                    .lineSpacing(4)
                    .padding(.bottom, 16)
            }
            .padding(.horizontal, 20)
        }
        .refreshable {
            model.scan()
            account.refreshCloudHosts()
        }
    }

    private var footerText: String {
        if model.scanning { return "同一 Wi-Fi 下的电脑会自动出现在这里" }
        if let at = model.lastScanAt {
            return "每 7 秒自动刷新局域网设备 · 最近扫描 \(scanTimeFormatter.string(from: at))"
        }
        return "同一 Wi-Fi 下的电脑会自动出现在这里"
    }
}

/// 0.8.38：云同步主机卡片（同账号 Windows 上报，带桌面壁纸预览）
private struct CloudRow: View {
    let host: CloudHost
    var preview: UIImage? = nil
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                ZStack(alignment: .topLeading) {
                    if let img = preview {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 148, height: 92)
                            .clipped()
                    } else {
                        DeviceThumb(id: host.hostId)
                            .frame(width: 148, height: 92)
                    }
                    HStack(spacing: 4) {
                        Circle().fill(host.online ? Theme.green : Theme.muted).frame(width: 6, height: 6)
                        Text(host.online ? "在线" : "离线")
                            .font(.system(size: 10))
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color(hex: 0x000000, alpha: 0.6))
                    .clipShape(Capsule())
                    .padding(6)
                }
                .frame(width: 148, height: 92)

                VStack(alignment: .leading, spacing: 7) {
                    Text(host.name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Theme.ink)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        InfoChip(text: "云同步", icon: "icloud")
                        // 0.8.39：云端设备走中继，不显示局域网 IP（192.168.x.x 在 5G 下既误导又连不上）
                        Text(host.online ? (host.appVersion.isEmpty ? "云端在线" : "云端在线 · v" + host.appVersion) : "电脑端离线")
                            .font(.system(size: 11))
                            .foregroundColor(Theme.muted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.chevron)
                    .padding(.trailing, 14)
                    .layoutPriority(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 92)
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(PlainButtonStyle())
    }
}

/// 设备卡片：左侧 148pt 宽清晰壁纸预览（占卡宽约 41%，对齐 UU）+ 在线胶囊 + 名称 / 「电脑」chip + 箭头。
private struct DeviceRow: View {
    let device: DiscoveredDevice
    var preview: UIImage? = nil
    /// 0.8.24：显示名（可能是用户重命名后的名字）
    var displayName: String = ""
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                ZStack(alignment: .topLeading) {
                    if let img = preview {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 148, height: 92)
                            .clipped()
                    } else {
                        DeviceThumb(id: device.announce.deviceId)
                            .frame(width: 148, height: 92)
                    }
                    if device.announce.busy {
                        HStack(spacing: 4) {
                            Circle().fill(Theme.amber).frame(width: 6, height: 6)
                            Text("使用中")
                                .font(.system(size: 10))
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color(hex: 0x000000, alpha: 0.6))
                        .clipShape(Capsule())
                        .padding(6)
                    } else {
                        OnlineBadge(onThumb: true).padding(6)
                    }
                }
                .frame(width: 148, height: 92)

                VStack(alignment: .leading, spacing: 7) {
                    Text(!displayName.isEmpty ? displayName : (device.announce.name.isEmpty ? "未命名设备" : device.announce.name))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Theme.ink)
                        .lineLimit(1)
                    InfoChip(text: "电脑", icon: "desktopcomputer")
                }
                Spacer(minLength: 4)
                // 0.8.22：箭头离卡片右缘留出 14pt（原来 2pt 贴在圆角边上，看起来被裁/挤住）
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.chevron)
                    .padding(.trailing, 14)
                    .layoutPriority(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 92)
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(PlainButtonStyle())
    }
}

private struct OfflineRow: View {
    let rec: RecentDevice
    var preview: UIImage? = nil
    /// 0.8.24：显示名（可能是用户重命名后的名字）
    var displayName: String = ""
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                if let img = preview {
                    // 连过的设备：展示上次连接时的桌面预览屏（与 UU「离线设备」卡片一致）
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 148, height: 92)
                        .clipped()
                } else {
                    OfflineThumb(id: rec.deviceId)
                        .frame(width: 148, height: 92)
                }

                VStack(alignment: .leading, spacing: 7) {
                    Text(!displayName.isEmpty ? displayName : (rec.name.isEmpty ? rec.deviceId : rec.name))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Theme.ink)
                        .lineLimit(1)
                    InfoChip(text: "电脑", icon: "desktopcomputer")
                }
                Spacer(minLength: 4)
                // 0.8.22：同 DeviceRow，箭头右移留白，不再贴圆角
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.chevron)
                    .padding(.trailing, 14)
                    .layoutPriority(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 92)
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - 设备详情（UU：预览卡 + 进入桌面 + 文件传输/更多 + 快速启动 + 设备信息）

struct DeviceDetailPage: View {
    @ObservedObject var model: AppModel
    let target: DeviceTarget

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // 顶部返回 + 深色状态胶囊 + 设备名
                HStack(spacing: 8) {
                    Button {
                        model.detail = nil
                    } label: {
                        ZStack {
                            Circle().fill(Color(hex: 0x000000, alpha: 0.45))
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.white)
                        }
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                    }
                    .buttonStyle(PlainButtonStyle())

                    HStack(spacing: 5) {
                        Circle()
                            .fill(!target.online ? Color(hex: 0x9AA1AD) : (target.busy ? Theme.amber : Theme.green))
                            .frame(width: 6, height: 6)
                        Text(!target.online ? "离线" : (target.busy ? "使用中" : "在线"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color(hex: 0x1A1D24, alpha: 0.94))
                    .clipShape(Capsule())

                    Text(target.name)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(Theme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.top, 6)
                .padding(.bottom, 10)

                // 预览卡 + 底部两个操作（文件传输 / 更多）
                VStack(spacing: 0) {
                    Button {
                        model.enterDesktop(target: target)
                    } label: {
                        ZStack {
                            if let img = model.previews[target.deviceId] {
                                Color.clear
                                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                                    .overlay(
                                        Image(uiImage: img)
                                            .resizable()
                                            .scaledToFill()
                                    )
                                    .clipped()
                            } else {
                                WallpaperPreview(deviceId: target.deviceId)
                                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                            }
                            if !target.online {
                                Color(hex: 0x000000, alpha: 0.4)
                            }
                            HStack(spacing: 2) {
                                Text(target.online ? "进入桌面" : "重新连接")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundColor(.white)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(.white)
                            }
                        }
                    }
                    .buttonStyle(PlainButtonStyle())

                    HStack(spacing: 0) {
                        DetailAction(icon: "folder", title: "文件传输") {
                            model.enterDesktop(target: target, initialPanel: "files")
                        }
                        Rectangle()
                            .fill(Theme.border)
                            .frame(width: 1, height: 30)
                        // 0.8.24：重命名设备（本机显示名）
                        DetailAction(icon: "pencil", title: "重命名") {
                            // 0.8.26：9 位设备 ID 只写 ID 一个键；只有本来就是按 IP 添加的设备才用 IP 键
                            var keys = [target.deviceId]
                            if !DeviceIds.isValid(target.deviceId), let ip = target.ip, !ip.isEmpty { keys.append(ip) }
                            model.renameDevice(keys: keys, fallback: target.rawName.isEmpty ? target.name : target.rawName)
                        }
                        Rectangle()
                            .fill(Theme.border)
                            .frame(width: 1, height: 30)
                        DetailAction(icon: "ellipsis", title: "更多") {
                            let idText = DeviceIds.isValid(target.deviceId) ? DeviceIds.format(target.deviceId) : target.deviceId
                            model.showToast("设备 ID \(idText) · \(target.ip ?? "-"):\(target.controlPort) · v\(target.version.isEmpty ? "-" : target.version)")
                        }
                    }
                    .frame(height: 64)
                }
                .frame(maxWidth: .infinity)
                .background(Theme.card)
                .cornerRadius(20)
                .clipShape(RoundedRectangle(cornerRadius: 20))

                Spacer().frame(height: 18)

                // 快速启动（四列：远程桌面 / 发送文件 / 收藏设备 / 添加收藏）
                HStack(alignment: .center, spacing: 8) {
                    Text("快速启动")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Theme.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    PillButton(text: "刷新状态", icon: "arrow.clockwise") {
                        model.scan(silent: true)
                        model.showToast("已重新扫描局域网设备")
                    }
                }
                Spacer().frame(height: 14)
                HStack(alignment: .top, spacing: 0) {
                    QuickTile(label: "远程桌面", icon: "desktopcomputer", tint: Theme.accent) {
                        model.enterDesktop(target: target)
                    }
                    QuickTile(label: "发送文件", icon: "folder", tint: Color(hex: 0x22A06B)) {
                        model.enterDesktop(target: target, initialPanel: "files")
                    }
                    QuickTile(label: "收藏设备", icon: "star.fill", tint: Color(hex: 0xF59E0B)) {
                        model.openFavoritesTab()
                    }
                    QuickTile(label: "添加收藏", icon: "plus", tint: Theme.field, iconTint: Theme.muted, round: true) {
                        model.addFavoriteFromDetail(target)
                    }
                }
                .frame(maxWidth: .infinity)

                Spacer().frame(height: 18)
                Text("设备信息")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Theme.ink)
                Spacer().frame(height: 10)

                WhiteCardBox {
                    VStack(spacing: 0) {
                        DetailRow(k: "设备 ID", v: DeviceIds.isValid(target.deviceId) ? DeviceIds.format(target.deviceId) : target.deviceId)
                        DetailRow(k: "IP 地址", v: target.ip ?? "-")
                        DetailRow(k: "控制端口", v: String(target.controlPort))
                        DetailRow(k: "媒体端口", v: String(target.mediaPort))
                        DetailRow(k: "版本", v: "v" + (target.version.isEmpty ? "-" : target.version))
                        DetailRow(k: "状态", v: !target.online ? "离线" : (target.busy ? "使用中" : "在线"))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }

                Spacer().frame(height: 10)
                PrimaryButton(text: target.online ? "进入桌面" : "重新连接", enabled: true) {
                    model.enterDesktop(target: target)
                }
                Spacer().frame(height: 20)
            }
            .padding(.horizontal, 20)
        }
        .onAppear {
            model.loadPreview(target)
        }
    }
}

private struct DetailAction: View {
    let icon: String
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundColor(Theme.ink)
                Text(title)
                    .font(.system(size: 12))
                    .foregroundColor(Theme.ink)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }
}

private struct QuickTile: View {
    let label: String
    let icon: String
    let tint: Color
    var iconTint: Color = .white
    var round: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                ZStack {
                    if round {
                        Circle()
                            .fill(tint)
                            .frame(width: 56, height: 56)
                    } else {
                        RoundedRectangle(cornerRadius: 16)
                            .fill(tint)
                            .frame(width: 56, height: 56)
                    }
                    Image(systemName: icon)
                        .font(.system(size: 24, weight: .medium))
                        .foregroundColor(iconTint)
                }
                Text(label)
                    .font(.system(size: 12))
                    .foregroundColor(Theme.ink)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }
}

private struct DetailRow: View {
    let k: String
    let v: String

    var body: some View {
        HStack(spacing: 0) {
            Text(k)
                .font(.system(size: 13))
                .foregroundColor(Theme.muted)
                .frame(width: 84, alignment: .leading)
            Text(v)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Theme.ink)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 11)
    }
}

