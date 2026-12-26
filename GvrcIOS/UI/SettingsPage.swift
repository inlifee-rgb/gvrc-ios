import SwiftUI
import UIKit
import Combine

/// 「我」页面（UU 风格：本机卡片 + 远程画质 + 关于 + 帮助与反馈）。
struct MePage: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var account = AccountCenter.shared
    @State private var showAccount = false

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

                // 账号与安全
                Text("账号与安全")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(Theme.muted)
                    .padding(.top, 18)
                    .padding(.bottom, 8)

                WhiteCardBox {
                    Button {
                        showAccount = true
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(account.snapshot.isBound ? Theme.greenSoft : Color(hex: 0xF2F3F5))
                                    .frame(width: 38, height: 38)
                                Image(systemName: account.snapshot.isBound ? "envelope.badge.fill" : "envelope")
                                    .font(.system(size: 17, weight: .medium))
                                    .foregroundColor(account.snapshot.isBound ? Theme.greenText : Theme.muted)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(account.snapshot.isBound ? "已绑定邮箱" : "绑定邮箱 / 邮箱登录")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(Theme.ink)
                                Text(account.snapshot.isBound ? account.snapshot.email : "免密码登录，换机可找回账号")
                                    .font(.system(size: 11))
                                    .foregroundColor(Theme.muted)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if account.snapshot.isBound {
                                Text("\(account.snapshot.deviceCount) 台设备")
                                    .font(.system(size: 11))
                                    .foregroundColor(Theme.muted)
                            }
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(Theme.chevron)
                        }
                        .padding(16)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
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
        .sheet(isPresented: $showAccount) {
            AccountSheet()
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

/// 邮箱验证码免密登录 / 绑定（0.8.34）
private struct AccountSheet: View {
    @ObservedObject private var account = AccountCenter.shared
    @Environment(\.presentationMode) private var presentationMode

    @State private var email = ""
    @State private var code = ""
    @State private var sending = false
    @State private var verifying = false
    @State private var cooldown = 0
    @State private var notice: String?
    @State private var error: String?

    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var cleanEmail: String {
        email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if account.snapshot.isBound {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.seal.fill")
                                .foregroundColor(Theme.greenText)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("当前已绑定邮箱")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(Theme.ink)
                                Text(account.snapshot.email)
                                    .font(.system(size: 12))
                                    .foregroundColor(Theme.muted)
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.greenSoft)
                        .cornerRadius(12)
                    }

                    Text("无需密码，输入邮箱收到的 6 位验证码即可登录并绑定这台设备。若邮箱已在其他设备使用，会自动合并为同一账号。")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.muted)
                        .lineSpacing(4)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("邮箱")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(Theme.ink)
                        TextField("name@qq.com", text: $email)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .font(.system(size: 15))
                            .foregroundColor(Theme.ink)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 12)
                            .background(Color.white)
                            .cornerRadius(10)
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 0.8))
                    }

                    Button(action: sendCode) {
                        HStack(spacing: 6) {
                            if sending {
                                ProgressView().scaleEffect(0.8)
                            }
                            Text(sending ? "发送中..." : (cooldown > 0 ? "\(cooldown)s 后可重发" : "获取验证码"))
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .foregroundColor((sending || cooldown > 0 || cleanEmail.isEmpty) ? Theme.muted : Theme.accent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background((sending || cooldown > 0 || cleanEmail.isEmpty) ? Color(hex: 0xF2F3F5) : Theme.accentSoft)
                        .cornerRadius(10)
                    }
                    .buttonStyle(PlainButtonStyle())
                    .disabled(sending || cooldown > 0 || cleanEmail.isEmpty)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("验证码")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(Theme.ink)
                        TextField("6 位数字验证码", text: $code)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .font(.system(size: 17, weight: .medium))
                            .foregroundColor(Theme.ink)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 12)
                            .background(Color.white)
                            .cornerRadius(10)
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 0.8))
                            .onChange(of: code) { v in
                                let digits = v.filter { $0.isNumber }
                                if digits.count > 6 { code = String(digits.prefix(6)) }
                                else if digits != v { code = digits }
                            }
                    }

                    if let notice = notice {
                        Text(notice)
                            .font(.system(size: 12))
                            .foregroundColor(Theme.greenText)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.greenSoft)
                            .cornerRadius(8)
                    }
                    if let error = error {
                        Text(error)
                            .font(.system(size: 12))
                            .foregroundColor(Color(hex: 0xDC2626))
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(hex: 0xFEF2F2))
                            .cornerRadius(8)
                    }

                    Button(action: verify) {
                        HStack(spacing: 6) {
                            if verifying {
                                ProgressView().scaleEffect(0.8)
                            }
                            Text(verifying ? "正在验证..." : "验证并登录")
                                .font(.system(size: 15, weight: .semibold))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background((verifying || cleanEmail.isEmpty || code.count != 6) ? Theme.accent.opacity(0.45) : Theme.accent)
                        .cornerRadius(11)
                    }
                    .buttonStyle(PlainButtonStyle())
                    .disabled(verifying || cleanEmail.isEmpty || code.count != 6)

                    Text("验证码 10 分钟内有效，请勿告诉他人。发送后若未收到，请检查垃圾邮件；60 秒后可重新发送。")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.muted)
                        .lineSpacing(3)
                }
                .padding(20)
            }
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("账号与安全")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { presentationMode.wrappedValue.dismiss() }
                        .foregroundColor(Theme.accent)
                }
            }
        }
        .preferredColorScheme(.light)
        .onAppear {
            if email.isEmpty { email = account.snapshot.email }
        }
        .onReceive(timer) { _ in
            if cooldown > 0 { cooldown -= 1 }
        }
    }

    private func sendCode() {
        error = nil
        notice = nil
        let e = cleanEmail
        guard e.contains("@") else {
            error = "请输入正确的邮箱地址"
            return
        }
        sending = true
        account.ensureDeviceToken { token in
            guard let token = token else {
                DispatchQueue.main.async {
                    sending = false
                    error = "设备尚未连接账号服务，请检查网络后重试"
                }
                return
            }
            AccountAPI.sendBindCode(email: e, deviceToken: token) { result in
                DispatchQueue.main.async {
                    sending = false
                    switch result {
                    case .success(let data):
                        cooldown = (data["cooldown"] as? Int) ?? 60
                        let mins = ((data["expiresIn"] as? Int) ?? 600) / 60
                        notice = "验证码已发送到 \(e)，\(mins) 分钟内有效"
                    case .failure(let err):
                        error = err.message
                    }
                }
            }
        }
    }

    private func verify() {
        error = nil
        notice = nil
        verifying = true
        account.bind(email: cleanEmail, code: code) { result in
            DispatchQueue.main.async {
                verifying = false
                switch result {
                case .success:
                    notice = "验证成功，已绑定邮箱 \(cleanEmail)"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                        presentationMode.wrappedValue.dismiss()
                    }
                case .failure(let err):
                    error = err.message
                }
            }
        }
    }
}
