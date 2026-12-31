import SwiftUI
import UIKit
import Combine

/// 「我」页面（UI v2：账号卡 + 远程画质 + 网络 + 关于）。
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
                V2Header(title: "我")
                accountCard

                Spacer().frame(height: 18)
                SectionLabel(text: "远程画质")
                qualityCard

                Spacer().frame(height: 18)
                SectionLabel(text: "网络")
                GroupCard {
                    let subs = Prefs.loadScanSubnets()
                    SettingRow(icon: "wifi", neutral: true, title: "扫描网段",
                               value: subs.isEmpty ? "自动" : subs.joined(separator: "，")) {
                        model.editScanSubnets()
                    }
                }
                Text("跨网段收不到广播时，填写电脑所在网段（如 192.168.0.0/24），会自动逐个 IP 扫描。")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.faint)
                    .lineSpacing(3)
                    .padding(.horizontal, 4)
                    .padding(.top, 7)

                Spacer().frame(height: 18)
                SectionLabel(text: "关于")
                GroupCard {
                    UpdateSettingRow(version: "v" + version) {
                        UpdateCenter.shared.check(manual: true)
                    }
                    RowDivider(leading: 62)
                    SettingRow(icon: "questionmark.circle", neutral: true, title: "帮助与反馈") {
                        model.showHelp()
                    }
                }

                Text("无限猫远程 iOS · 局域网直连 · 请仅在可信网络中使用")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.faint)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 16)
                    .padding(.bottom, 18)
            }
            .padding(.horizontal, 16)
        }
        .sheet(isPresented: $showAccount) {
            AccountSheet()
        }
    }

    /// 账号卡：已登录显示邮箱与同步台数，未登录引导登录。
    private var accountCard: some View {
        Button {
            showAccount = true
        } label: {
            HStack(spacing: 13) {
                Image(systemName: account.snapshot.isBound ? "person.fill" : "envelope.fill")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundColor(.white)
                    .frame(width: 52, height: 52)
                    .background(
                        RoundedRectangle(cornerRadius: 15)
                            .fill(LinearGradient(gradient: Gradient(colors: [Color(hex: 0x8A6BE6), Theme.accent]),
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                    )
                VStack(alignment: .leading, spacing: 3) {
                    Text(account.snapshot.isBound ? account.snapshot.email : "登录 / 绑定邮箱")
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundColor(Theme.ink)
                        .lineLimit(1)
                    Text(account.snapshot.isBound
                          ? account.statusText + " · 本机 " + UIDevice.current.model
                         : "免密码登录，自动同步账号下的电脑")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.chevron)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }

    private var qualityCard: some View {
        let options = (model.quality.hasPrefix("manual:") ? [QualityPresets.byKey(model.quality)] : []) + QualityPresets.all
        return GroupCard {
            ForEach(options.indices, id: \.self) { index in
                let preset = options[index]
                if index > 0 { RowDivider() }
                Button {
                    model.setQuality(preset.key)
                } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(preset.title)
                                    .font(.system(size: 14.5, weight: .medium))
                                    .foregroundColor(Theme.ink)
                                if preset.key == "hd" { V2Tag(text: "推荐") }
                            }
                            Text(preset.desc)
                                .font(.system(size: 11.5))
                                .foregroundColor(Theme.muted)
                                .lineSpacing(2)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 4)
                        RadioDot(on: model.quality == preset.key)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
    }
}


/// 邮箱验证码免密登录 / 绑定（0.8.34）
struct AccountSheet: View {
    @ObservedObject private var account = AccountCenter.shared
    @Environment(\.presentationMode) private var presentationMode

    @State private var email = ""
    @State private var changingAccount = false
    @State private var code = ""
    @State private var sending = false
    @State private var verifying = false
    @State private var cooldown = 0
    @State private var notice: String?
    @State private var error: String?
    @FocusState private var loginFocus: String?
    private var idle: Bool { !sending && !verifying }
    private var canSend: Bool { idle && cooldown <= 0 && !cleanEmail.isEmpty }
    private var canVerify: Bool { idle && !cleanEmail.isEmpty && CodeEntry.valid(code) }

    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var cleanEmail: String {
        email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if account.snapshot.isBound && !account.loginExpired {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.seal.fill")
                                .foregroundColor(Theme.greenText)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("已登录")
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

                    if account.snapshot.isBound && !account.loginExpired && !changingAccount {
                        VStack(alignment: .leading, spacing: 12) {
                            Label(account.statusText, systemImage: account.cloudAvailable == false ? "icloud.slash" : "icloud")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(Theme.ink)
                            Text("用同一账号登录 Windows 端，即可在设备页查看已绑定的电脑。连接时按需输入电脑上的验证码。")
                                .font(.system(size: 12.5))
                                .foregroundColor(Theme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                            Button {
                                account.refreshCloudHosts(manual: true)
                            } label: {
                                Text(account.hostingBusy ? "正在同步…" : "刷新云设备")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(Theme.accent)
                                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                                    .background(Theme.accentSoft).cornerRadius(10)
                            }
                            .disabled(account.hostingBusy)
                        }
                        .padding(16)
                        .background(Color.white).cornerRadius(14)
                        Button("切换账号") {
                            code = ""; email = ""; error = nil; notice = nil
                            changingAccount = true
                            loginFocus = "email"
                        }
                        .foregroundColor(Theme.accent)
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                    } else {
                        if account.loginExpired {
                            Text("登录已失效，请验证邮箱后重新登录。")
                                .font(.system(size: 14, weight: .medium)).foregroundColor(Theme.ink)
                        } else if changingAccount {
                            Button("取消切换") {
                                loginFocus = nil
                                changingAccount = false
                                email = account.snapshot.email; code = ""; error = nil; notice = nil
                            }.disabled(verifying || sending)
                        }
                        signInForm
                    }
                }
                .padding(20)
            }
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("账号与安全")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") {
                        loginFocus = nil
                        presentationMode.wrappedValue.dismiss()
                    }
                        .foregroundColor(Theme.accent)
                        .disabled(verifying)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Button("收起") { loginFocus = nil }
                    Spacer()
                    if loginFocus == "email" {
                        Button("下一项") { loginFocus = "code" }.disabled(!idle)
                    } else if loginFocus == "code" {
                        Button("验证并登录", action: verify).disabled(!canVerify)
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.light)
        .interactiveDismissDisabled(verifying)
        .onAppear {
            if email.isEmpty { email = account.snapshot.email }
        }
        .onReceive(timer) { _ in
            if cooldown > 0 { cooldown -= 1 }
        }
    }

    @ViewBuilder private var signInForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("无需密码，输入邮箱收到的 6 位验证码即可登录并绑定这台设备。若邮箱已在其他设备使用，会自动合并为同一账号。")
                .font(.system(size: 13))
                .foregroundColor(Theme.muted)
                .lineSpacing(4)

            VStack(alignment: .leading, spacing: 6) {
                Text("邮箱")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Theme.ink)
                TextField(loginFocus == "email" ? "" : "name@qq.com", text: $email)
                    .keyboardType(.emailAddress)
                    .focused($loginFocus, equals: "email")
                    .accessibilityLabel("邮箱")
                    .tint(Theme.accent)
                    .disabled(!idle)
                    .onChange(of: email) { _ in
                        code = ""
                        error = nil
                        notice = nil
                    }
                    .submitLabel(.next)
                    .onSubmit { loginFocus = "code" }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .font(.system(size: 15))
                    .foregroundColor(Theme.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                    .background(Color.white)
                    .cornerRadius(10)
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .stroke(loginFocus == "email" ? Theme.accent : Theme.border, lineWidth: loginFocus == "email" ? 1.5 : 0.8)
                        .allowsHitTesting(false))
                    .contentShape(Rectangle())
                    .onTapGesture { if idle { loginFocus = "email" } }
            }

            Button(action: sendCode) {
                HStack(spacing: 6) {
                    if sending {
                        ProgressView().scaleEffect(0.8)
                    }
                    Text(sending ? "发送中..." : (cooldown > 0 ? "\(cooldown)s 后可重发" : "获取邮箱验证码"))
                        .font(.system(size: 14, weight: .semibold))
                }
                .foregroundColor((!canSend) ? Theme.muted : Theme.accent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background((!canSend) ? Color(hex: 0xF2F3F5) : Theme.accentSoft)
                .cornerRadius(10)
            }
            .buttonStyle(PlainButtonStyle())
            .disabled(!canSend)

            VStack(alignment: .leading, spacing: 6) {
                Text(CodeEntry.malformed(code) ? "邮箱验证码只能是 6 位数字" : "邮箱验证码")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(CodeEntry.malformed(code) ? Theme.red : Theme.ink)
                TextField(loginFocus == "code" ? "" : "6 位数字验证码", text: Binding(get: { code }, set: {
                    code = CodeEntry.compact($0)
                    error = nil
                }))
                    .keyboardType(.numberPad)
                    .focused($loginFocus, equals: "code")
                    .accessibilityLabel("邮箱验证码")
                    .tint(Theme.accent)
                    .disabled(verifying)
                    .onSubmit { verify() }
                    .textContentType(.oneTimeCode)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(Theme.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                    .background(Color.white)
                    .cornerRadius(10)
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .stroke(loginFocus == "code" ? Theme.accent : Theme.border, lineWidth: loginFocus == "code" ? 1.5 : 0.8)
                        .allowsHitTesting(false))
                    .contentShape(Rectangle())
                    .onTapGesture { if !verifying { loginFocus = "code" } }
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
                .background((!canVerify) ? Theme.accent.opacity(0.45) : Theme.accent)
                .cornerRadius(11)
            }
            .buttonStyle(PlainButtonStyle())
            .disabled(!canVerify)

            Text("验证码 10 分钟内有效，请勿告诉他人。发送后若未收到，请检查垃圾邮件；60 秒后可重新发送。")
                .font(.system(size: 11))
                .foregroundColor(Theme.muted)
                .lineSpacing(3)
        }
    }

    private func sendCode() {
        guard canSend else { return }
        error = nil
        notice = nil
        let e = cleanEmail
        guard CodeEntry.emailValid(e) else {
            loginFocus = "email"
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
                    notice = "邮箱验证码已发送，\(mins) 分钟内有效"
                    loginFocus = "code"
                    case .failure(let err):
                        error = err.message
                    }
                }
            }
        }
    }

    private func verify() {
        guard idle else { return }
        guard CodeEntry.emailValid(cleanEmail) else {
            error = "请输入正确的邮箱地址"; loginFocus = "email"; return
        }
        guard CodeEntry.valid(code) else {
            error = "请输入 6 位数字邮箱验证码"; loginFocus = "code"; return
        }
        loginFocus = nil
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
