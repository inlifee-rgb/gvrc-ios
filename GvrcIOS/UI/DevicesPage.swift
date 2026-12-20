import SwiftUI

private let scanTimeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss"
    return f
}()

struct DevicesPage: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                PageHeader(title: "全部设备", subtitle: subtitle)
                    .padding(.bottom, 2)

                if model.devices.isEmpty {
                    EmptyCard(
                        title: model.scanning ? "正在查找设备…" : "没有发现设备",
                        desc: "请确认被控电脑已启动 GVRC 被控端，并且与本机连接在同一个局域网（同一 Wi-Fi）。",
                        actionText: "重新扫描"
                    ) {
                        model.scan()
                    }
                    Button("手动输入 IP 地址连接") {
                        model.openManualConnect()
                    }
                    .buttonStyle(OutlineButtonStyle())
                } else {
                    ForEach(model.devices) { d in
                        DeviceCard(device: d) {
                            model.askCode(
                                title: "连接到 \(d.announce.name.isEmpty ? "未命名设备" : d.announce.name)",
                                subtitle: "请输入被控电脑上「开始协助」页显示的 6 位验证码。"
                            ) { code in
                                model.connectByTarget(d.announce.deviceId, code: code, known: d)
                            }
                        }
                    }
                    if model.connecting {
                        HStack(spacing: 8) {
                            ProgressView().scaleEffect(0.7)
                            Text("正在查找设备…")
                                .font(.system(size: 12))
                                .foregroundColor(Theme.muted)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                    }
                    Button("找不到？手动输入 IP 地址连接") {
                        model.openManualConnect()
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Theme.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }

                Text("同一 Wi-Fi 下的设备会自动出现在这里；点击设备卡片后输入对方屏幕显示的 6 位验证码即可连接。")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.muted)
                    .lineSpacing(4)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
    }

    private var subtitle: String {
        if model.scanning { return "正在扫描局域网内的 GVRC 被控端…" }
        if let at = model.lastScanAt {
            return "局域网已发现 \(model.devices.count) 台设备 · 扫描于 \(scanTimeFormatter.string(from: at))"
        }
        return "准备扫描局域网…"
    }
}

private struct DeviceCard: View {
    let device: DiscoveredDevice
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                IconBox(systemName: "desktopcomputer", size: 44, iconSize: 22)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(device.announce.name.isEmpty ? "未命名设备" : device.announce.name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(Theme.ink)
                            .lineLimit(1)
                        if device.announce.busy {
                            Pill(text: "使用中", fg: Theme.amber, bg: Theme.amberSoft)
                        } else {
                            Pill(text: "在线", fg: Theme.green, bg: Theme.greenSoft)
                        }
                    }
                    Text("\(device.address):\(device.announce.controlPort) · 媒体 \(device.announce.mediaPort) · v\(device.announce.version.isEmpty ? "-" : device.announce.version)")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.muted)
                        .lineLimit(1)
                    Text("ID \(DeviceIds.format(device.announce.deviceId))")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.muted)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.chevron)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
        }
        .buttonStyle(PlainButtonStyle())
    }
}
