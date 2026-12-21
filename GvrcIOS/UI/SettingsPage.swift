import SwiftUI
import UIKit

/// 「我」页面（UU 风格：本机卡片 + 远程画质 + 关于 + 帮助与反馈）。
struct MePage: View {
    @ObservedObject var model: AppModel

    private var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.4.2"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "4"
        return v + " (" + b + ")"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageTitle(title: "我")

                // 本机卡片
                WhiteCardBox {
                    HStack(spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(Theme.accent)
                                .frame(width: 52, height: 52)
                            Image(systemName: "person.fill")
                                .font(.system(size: 24, weight: .medium))
                                .foregroundColor(.white)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("本机")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundColor(Theme.ink)
                            Text("\(UIDevice.current.model) · 无限猫远程 iOS \(version)")
                                .font(.system(size: 12))
                                .foregroundColor(Theme.muted)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        HStack(spacing: 4) {
                            Circle().fill(Theme.green).frame(width: 6, height: 6)
                            Text("主控端")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(Theme.greenText)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Theme.greenSoft)
                        .clipShape(Capsule())
                    }
                    .padding(16)
                }

                // 远程画质
                Text("远程画质")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(Theme.muted)
                    .padding(.top, 18)
                    .padding(.bottom, 8)

                WhiteCardBox {
                    VStack(spacing: 0) {
                        ForEach(QualityPresets.all.indices, id: \.self) { index in
                            let preset = QualityPresets.all[index]
                            Button {
                                model.setQuality(preset.key)
                            } label: {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(preset.title)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundColor(Theme.ink)
                                        Text(preset.desc)
                                            .font(.system(size: 11))
                                            .foregroundColor(Theme.muted)
                                            .lineSpacing(3)
                                            .multilineTextAlignment(.leading)
                                    }
                                    Spacer(minLength: 4)
                                    if model.quality == preset.key {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundColor(Theme.accent)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PlainButtonStyle())

                            if index != QualityPresets.all.count - 1 {
                                Rectangle()
                                    .fill(Theme.border)
                                    .frame(height: 0.5)
                                    .padding(.horizontal, 16)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }

                // 局域网扫描
                Text("局域网扫描")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(Theme.muted)
                    .padding(.top, 18)
                    .padding(.bottom, 8)

                WhiteCardBox {
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            model.editScanSubnets()
                        } label: {
                            HStack(spacing: 6) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("扫描网段")
                                        .font(.system(size: 13))
                                        .foregroundColor(Theme.ink)
                                    let subs = Prefs.loadScanSubnets()
                                    Text(subs.isEmpty ? "自动（广播 + 本机网段 + 历史地址）" : subs.joined(separator: "，"))
                                        .font(.system(size: 11))
                                        .foregroundColor(Theme.muted)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                }
                                Spacer(minLength: 4)
                                Text("编辑")
                                    .font(.system(size: 12))
                                    .foregroundColor(Theme.accent)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(Theme.chevron)
                            }
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PlainButtonStyle())
                        Text("模拟器 NAT 模式收不到局域网广播，填写宿主机所在网段（如 192.168.0.0/24）后会自动逐 IP 单播扫描。")
                            .font(.system(size: 11))
                            .foregroundColor(Theme.muted)
                            .lineSpacing(3)
                            .padding(.bottom, 10)
                    }
                    .padding(.horizontal, 16)
                }

                // 关于
                Text("关于")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(Theme.muted)
                    .padding(.top, 18)
                    .padding(.bottom, 8)

                WhiteCardBox {
                    VStack(spacing: 0) {
                        MeRow(k: "应用名称", v: "无限猫远程（iOS）")
                        MeRow(k: "版本", v: version)
                        MeRow(k: "协议", v: "GVRC v1 · 局域网直连")
                        MeRow(k: "视频解码", v: "H.264 · VideoToolbox 硬件解码")
                        Button {
                            UpdateCenter.shared.check(manual: true)
                        } label: {
                            HStack(spacing: 4) {
                                Text("检查更新")
                                    .font(.system(size: 13))
                                    .foregroundColor(Theme.ink)
                                Spacer(minLength: 0)
                                Text("GitHub Releases")
                                    .font(.system(size: 12))
                                    .foregroundColor(Theme.muted)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(Theme.chevron)
                            }
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PlainButtonStyle())
                        Button {
                            model.showHelp()
                        } label: {
                            HStack(spacing: 4) {
                                Text("帮助与反馈")
                                    .font(.system(size: 13))
                                    .foregroundColor(Theme.ink)
                                Spacer(minLength: 0)
                                Text("查看连接说明")
                                    .font(.system(size: 12))
                                    .foregroundColor(Theme.muted)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(Theme.chevron)
                            }
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                }

                Text("无限猫远程（InfinityCat）：自研局域网远程桌面，独立协议与后端，不依赖任何第三方远控服务。当前 iOS 端为主控端（观看画面 + 触控鼠标 + 中文输入 + 文件传输 + 剪贴板同步），连接运行无限猫远程被控端的 Windows 电脑。控制与媒体通道为明文，请仅在可信网络中使用。")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.muted)
                    .lineSpacing(4)
                    .padding(.horizontal, 4)
                    .padding(.top, 12)
                    .padding(.bottom, 16)
            }
            .padding(.horizontal, 20)
        }
    }
}

private struct MeRow: View {
    let k: String
    let v: String

    var body: some View {
        HStack(spacing: 8) {
            Text(k)
                .font(.system(size: 13))
                .foregroundColor(Theme.ink)
            Spacer(minLength: 0)
            Text(v)
                .font(.system(size: 12))
                .foregroundColor(Theme.muted)
        }
        .padding(.vertical, 12)
    }
}
