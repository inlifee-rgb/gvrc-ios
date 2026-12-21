import SwiftUI

struct SettingsPage: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                PageHeader(title: "设置", subtitle: "远程画质与版本信息。")
                    .padding(.bottom, 2)

                Text("远程画质")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.ink)
                    .padding(.top, 6)

                VStack(spacing: 0) {
                    ForEach(QualityPresets.all.indices, id: \.self) { index in
                        let preset = QualityPresets.all[index]
                        Button {
                            model.setQuality(preset.key)
                        } label: {
                            HStack(spacing: 8) {
                                ZStack {
                                    Circle()
                                        .stroke(model.quality == preset.key ? Theme.accent : Theme.chevron, lineWidth: 2)
                                        .frame(width: 20, height: 20)
                                    if model.quality == preset.key {
                                        Circle().fill(Theme.accent).frame(width: 10, height: 10)
                                    }
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.title)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundColor(Theme.ink)
                                    Text(preset.desc)
                                        .font(.system(size: 11))
                                        .foregroundColor(Theme.muted)
                                        .lineSpacing(3)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PlainButtonStyle())
                        if index != QualityPresets.all.count - 1 {
                            Rectangle().fill(Theme.border).frame(height: 1).padding(.horizontal, 14)
                        }
                    }
                }
                .padding(.vertical, 4)
                .card()

                Text("关于")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.ink)
                    .padding(.top, 10)

                VStack(alignment: .leading, spacing: 0) {
                    InfoRow(key: "应用名称", value: "GVRC 远程（iOS）")
                    InfoRow(key: "版本", value: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.4.1") + " (" + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "3") + ")")
                    InfoRow(key: "协议", value: "GVRC v1 · 局域网直连")
                    InfoRow(key: "视频解码", value: "H.264 · VideoToolbox 硬件解码")
                    Text("自研局域网远程桌面：独立协议与后端，不依赖任何第三方远控服务。当前 iOS 端为主控端（观看画面 + 触控鼠标 + 软键盘输入），连接运行 GVRC 被控端的 Windows 电脑。同一局域网内自动发现；控制与媒体通道均为明文，请仅在可信网络中使用。")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.muted)
                        .lineSpacing(4)
                        .padding(.top, 8)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()

                Spacer(minLength: 20)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
    }
}

private struct InfoRow: View {
    let key: String
    let value: String

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(key)
                .font(.system(size: 13))
                .foregroundColor(Theme.muted)
                .frame(width: 84, alignment: .leading)
            Text(value)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Theme.ink)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
    }
}
