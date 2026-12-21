import SwiftUI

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
    let ip: String?
    let controlPort: UInt16
    let mediaPort: UInt16
    let version: String
    let busy: Bool
    let online: Bool
    let discovered: DiscoveredDevice?

    var id: String { deviceId + "|" + (ip ?? "") + "|" + (online ? "1" : "0") }

    static func fromOnline(_ d: DiscoveredDevice) -> DeviceTarget {
        DeviceTarget(
            deviceId: d.announce.deviceId,
            name: d.announce.name.isEmpty ? "未命名设备" : d.announce.name,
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
        let isIp = DeviceIds.isIPv4Literal(r.deviceId)
        return DeviceTarget(
            deviceId: r.deviceId,
            name: r.name.isEmpty ? r.deviceId : r.name,
            ip: isIp ? r.deviceId : nil,
            controlPort: Limits.defaultControlPort,
            mediaPort: Limits.defaultMediaPort,
            version: "",
            busy: false,
            online: false,
            discovered: nil
        )
    }
}

struct DevicesPage: View {
    @ObservedObject var model: AppModel

    private var offline: [RecentDevice] {
        let onlineIds = Set(model.devices.map { $0.announce.deviceId })
        return Array(model.recent.filter { !onlineIds.contains($0.deviceId) }.prefix(5))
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

                if model.devices.isEmpty {
                    SectionTitle(text: model.scanning ? "在线设备 0 · 正在扫描…" : "在线设备 0")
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
                            Text("请确认被控电脑已运行 GVRC 并与手机连接同一 Wi-Fi；也可以手动输入 IP 地址连接。")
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
                    SectionTitle(text: "在线设备 \(model.devices.count)" + (model.connecting ? " · 正在查找…" : ""))
                    ForEach(model.devices) { dev in
                        DeviceRow(device: dev) {
                            model.openDevice(dev)
                        }
                        Spacer().frame(height: 10)
                    }
                }

                if !offline.isEmpty {
                    Spacer().frame(height: 8)
                    SectionTitle(text: "离线设备 \(offline.count)")
                    ForEach(offline) { rec in
                        OfflineRow(rec: rec) {
                            model.openRecent(rec)
                        }
                        Spacer().frame(height: 10)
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
    }

    private var footerText: String {
        if model.scanning { return "同一 Wi-Fi 下的电脑会自动出现在这里" }
        if let at = model.lastScanAt {
            return "每 7 秒自动刷新局域网设备 · 最近扫描 \(scanTimeFormatter.string(from: at))"
        }
        return "同一 Wi-Fi 下的电脑会自动出现在这里"
    }
}

private struct DeviceRow: View {
    let device: DiscoveredDevice
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                ZStack(alignment: .topLeading) {
                    DeviceThumb()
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
                .frame(width: 106, height: 72)

                VStack(alignment: .leading, spacing: 7) {
                    Text(device.announce.name.isEmpty ? "未命名设备" : device.announce.name)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(Theme.ink)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        InfoChip(text: "电脑", icon: "desktopcomputer")
                        InfoChip(text: DeviceIds.format(device.announce.deviceId))
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.chevron)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card)
            .cornerRadius(16)
        }
        .buttonStyle(PlainButtonStyle())
    }
}

private struct OfflineRow: View {
    let rec: RecentDevice
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                ZStack(alignment: .topLeading) {
                    OfflineThumb()
                    HStack(spacing: 4) {
                        Circle().fill(Color(hex: 0xB8C0CC)).frame(width: 6, height: 6)
                        Text("离线")
                            .font(.system(size: 10))
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color(hex: 0x000000, alpha: 0.4))
                    .clipShape(Capsule())
                    .padding(6)
                }
                .frame(width: 106, height: 72)

                VStack(alignment: .leading, spacing: 7) {
                    Text(rec.name.isEmpty ? rec.deviceId : rec.name)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(Theme.ink)
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        InfoChip(text: DeviceIds.isValid(rec.deviceId) ? DeviceIds.format(rec.deviceId) : rec.deviceId, icon: "clock.arrow.circlepath")
                        if rec.timeUnix > 0 {
                            Text(formatRecentTime(rec.timeUnix))
                                .font(.system(size: 11))
                                .foregroundColor(Theme.muted)
                        }
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.chevron)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card)
            .cornerRadius(16)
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
                // 顶部返回 + 状态胶囊 + 设备名
                HStack(spacing: 8) {
                    Button {
                        model.detail = nil
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(Theme.ink)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())

                    if !target.online {
                        StatusPill(text: "离线", dot: Theme.chevron, fg: Theme.muted, bg: Theme.field)
                    } else if target.busy {
                        StatusPill(text: "使用中", dot: Theme.amber, fg: Theme.amber, bg: Theme.amberSoft)
                    } else {
                        OnlineBadge()
                    }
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
                        ZStack(alignment: .bottomLeading) {
                            WallpaperPreview()
                                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                            if !target.online {
                                Color(hex: 0x000000, alpha: 0.4)
                            }
                            HStack(spacing: 2) {
                                Text(target.online ? "进入桌面" : "重新连接")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundColor(.white)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.white)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(hex: 0x000000, alpha: 0.35))
                            .clipShape(Capsule())
                            .padding(.leading, 16)
                            .padding(.bottom, 14)
                        }
                    }
                    .buttonStyle(PlainButtonStyle())

                    HStack(spacing: 0) {
                        DetailAction(icon: "folder", title: "文件传输") {
                            model.showToast("进入桌面后，点击底部「操作」→「发送文件」即可传输到被控端下载目录")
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

                // 快速启动
                HStack(alignment: .center, spacing: 8) {
                    Text("快速启动")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Theme.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    PillButton(text: "刷新状态", icon: "arrow.clockwise") {
                        model.scan()
                        model.showToast("已重新扫描局域网设备")
                    }
                }
                Spacer().frame(height: 14)
                HStack(alignment: .top, spacing: 0) {
                    QuickTile(label: "远程桌面", icon: "desktopcomputer", tint: Theme.accent) {
                        model.enterDesktop(target: target)
                    }
                    QuickTile(label: "发送文件", icon: "folder", tint: Color(hex: 0x22A06B)) {
                        model.showToast("进入桌面后，点击底部「操作」→「发送文件」")
                    }
                    QuickTile(label: "收藏设备", icon: "star.fill", tint: Color(hex: 0xF59E0B)) {
                        model.showToast("可在「远程协助」页的收藏设备里添加常用电脑")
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
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16)
                        .fill(tint)
                        .frame(width: 54, height: 54)
                    Image(systemName: icon)
                        .font(.system(size: 23, weight: .medium))
                        .foregroundColor(.white)
                }
                Text(label)
                    .font(.system(size: 12))
                    .foregroundColor(Theme.ink)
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

// MARK: - 云设备（占位，对照 UU 底部「云设备」tab）

struct CloudPage: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageTitle(title: "云设备")

                WhiteCardBox {
                    VStack(spacing: 0) {
                        ZStack {
                            Circle()
                                .fill(Theme.accentSoft)
                                .frame(width: 64, height: 64)
                            Image(systemName: "cloud")
                                .font(.system(size: 28, weight: .medium))
                                .foregroundColor(Theme.accent)
                        }
                        Text("云设备暂未开通")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(Theme.ink)
                            .padding(.top, 14)
                        Text("当前版本仅支持局域网直连：在「我的设备」里选择同一 Wi-Fi 下的被控电脑，或在「远程协助」中输入设备 ID 和验证码。")
                            .font(.system(size: 12))
                            .foregroundColor(Theme.muted)
                            .multilineTextAlignment(.center)
                            .lineSpacing(5)
                            .padding(.top, 8)
                    }
                    .padding(.vertical, 34)
                    .padding(.horizontal, 22)
                    .frame(maxWidth: .infinity)
                }

                Spacer().frame(height: 14)

                WhiteCardBox {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("即将支持")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(Theme.ink)
                        Text("· 云电脑与云硬盘\n· 多设备账号同步（我的设备列表）\n· 跨网络自动中转（不要求同一局域网）")
                            .font(.system(size: 13))
                            .foregroundColor(Theme.muted)
                            .lineSpacing(9)
                    }
                    .padding(16)
                }

                Spacer().frame(height: 16)
            }
            .padding(.horizontal, 20)
        }
    }
}
