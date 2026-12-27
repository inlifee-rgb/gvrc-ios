import SwiftUI
import UIKit

// 0.8.43：检查更新 UI（设计稿 design/ui-v2-update.html）
//  · UpdateCheckCard：手动检查时的小卡片：检查中 → 已是最新 / 检查失败
//  · UpdateOverlay：发现新版本的紧凑卡片（紫色渐变头图 + 版本对比 + 编号更新内容）

private let heroPurple = LinearGradient(
    colors: [Color(hex: 0x6D45F0), Color(hex: 0x5530CE), Color(hex: 0x3B1FA0)],
    startPoint: .topLeading, endPoint: .bottomTrailing)
private let heroRed = LinearGradient(
    colors: [Color(hex: 0xF26B4A), Color(hex: 0xDC3B3B), Color(hex: 0xA3242B)],
    startPoint: .topLeading, endPoint: .bottomTrailing)

private func mb(_ bytes: Int64) -> String {
    String(format: "%.1f MB", Double(bytes) / 1048576.0)
}

private func shortDate(_ d: String) -> String {
    let c = Array(d)
    if c.count >= 10 && c[4] == "-" && c[7] == "-" { return String(c[5..<10]) }
    return d
}

/// 「全新界面：xxx」→ 冒号前加粗。
private func noteText(_ n: String) -> Text {
    if let i = n.firstIndex(where: { $0 == "：" || $0 == ":" }) {
        let k = n.distance(from: n.startIndex, to: i)
        if k >= 1 && k <= 12 {
            let head = String(n[...i])
            let tail = String(n[n.index(after: i)...]).trimmingCharacters(in: .whitespaces)
            return Text(head).fontWeight(.bold).foregroundColor(Theme.ink) + Text(tail)
        }
    }
    return Text(n)
}

// MARK: - 检查中 / 已是最新 / 检查失败

struct UpdateCheckCard: View {
    let state: UpdateCheckState
    let currentVersion: String
    let onDismiss: () -> Void
    let onRetry: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.18).ignoresSafeArea()
                .onTapGesture { onDismiss() }
            VStack(spacing: 0) {
                switch state {
                case .checking:
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: Theme.accent))
                        .scaleEffect(1.5)
                        .frame(width: 52, height: 52)
                    title("正在检查更新…")
                    Text("当前版本 v" + currentVersion)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(Theme.muted)
                        .padding(.top, 5)
                        .padding(.bottom, 6)
                case .upToDate(let v):
                    badge("checkmark", Theme.greenText, Theme.greenSoft)
                    title("已是最新版本")
                    Text("当前 v\(v) · 刚刚检查")
                        .font(.system(size: 12)).foregroundColor(Theme.muted).padding(.top, 5)
                    btn("好的", primary: false, action: onDismiss).padding(.top, 16)
                case .failed(let reason):
                    badge("exclamationmark.triangle", Theme.amberText, Theme.amberSoft)
                    title("暂时连不上更新服务器")
                    Text("请检查网络后重试")
                        .font(.system(size: 12)).foregroundColor(Theme.muted).padding(.top, 5)
                    Text(reason)
                        .font(.system(size: 11)).foregroundColor(Theme.faint)
                        .multilineTextAlignment(.center).lineLimit(2)
                    HStack(spacing: 8) {
                        btn("关闭", primary: false, action: onDismiss)
                        btn("重试", primary: true, action: onRetry)
                    }
                    .padding(.top, 16)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 22)
            .padding(.bottom, 16)
            .frame(width: 248)
            .background(Color.white)
            .cornerRadius(20)
            .shadow(color: Color(hex: 0x140A3C).opacity(0.25), radius: 20, x: 0, y: 10)
        }
        .onAppear(perform: scheduleAutoClose)
        .onChange(of: state) { _ in scheduleAutoClose() }
    }

    private func scheduleAutoClose() {
        if case .upToDate = state {
            let s = state
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                if UpdateCenter.shared.checkState == s { onDismiss() }
            }
        }
    }

    private func title(_ t: String) -> some View {
        Text(t).font(.system(size: 15.5, weight: .bold)).foregroundColor(Theme.ink).padding(.top, 12)
    }

    private func badge(_ icon: String, _ fg: Color, _ bg: Color) -> some View {
        Image(systemName: icon)
            .font(.system(size: 24, weight: .bold))
            .foregroundColor(fg)
            .frame(width: 52, height: 52)
            .background(Circle().fill(bg))
    }

    private func btn(_ t: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t)
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(primary ? .white : Theme.ink)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(primary ? Theme.accent : Theme.field)
                .cornerRadius(12)
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - 「我」页的检查更新行（检查中转圈 / 有新版本红色小标）

struct UpdateSettingRow: View {
    let version: String
    let action: () -> Void
    @ObservedObject private var updates = UpdateCenter.shared

    var body: some View {
        Button(action: { if !updates.isChecking { action() } }) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(Theme.accent)
                    .frame(width: 36, height: 36)
                    .background(RoundedRectangle(cornerRadius: 11).fill(Theme.accentSoft))
                Text("检查更新")
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundColor(Theme.ink)
                Spacer(minLength: 6)
                if updates.isChecking {
                    HStack(spacing: 6) {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: Theme.accent))
                            .scaleEffect(0.7)
                            .frame(width: 14, height: 14)
                        Text("检查中…")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Theme.accent)
                    }
                } else if updates.laterVersion != nil && updates.pending == nil {
                    Text("有新版本")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(Theme.red))
                } else {
                    Text(version)
                        .font(.system(size: 13))
                        .foregroundColor(Theme.muted)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.chevron)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - 发现新版本

struct UpdateOverlay: View {
    let update: PendingUpdate
    let onLater: () -> Void
    var onSkip: (() -> Void)? = nil

    private var downloadURL: URL? { update.page ?? update.url }
    private var currentVersion: String { UpdateCenter.shared.currentVersion }
    private var tint: Color { update.forced ? Theme.red : Theme.accent }

    var body: some View {
        ZStack {
            Color.black.opacity(update.forced ? 0.62 : 0.48).ignoresSafeArea()
                .onTapGesture { if !update.forced { onLater() } }
            VStack(alignment: .leading, spacing: 0) {
                hero
                if update.forced {
                    HStack(alignment: .top, spacing: 6) {
                        Text("⚠")
                        Text("当前版本已停止支持，更新后才能继续连接设备。")
                    }
                    .font(.system(size: 11))
                    .foregroundColor(Theme.red)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.redSoft))
                    .padding(.horizontal, 16).padding(.top, 10)
                }
                HStack(spacing: 5) {
                    if update.size > 0 { chip("安装包", mb(update.size)) }
                    if !update.date.isEmpty { chip("发布于", shortDate(update.date)) }
                }
                .padding(.horizontal, 16).padding(.top, 10)
                if !update.notes.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(Array(update.notes.enumerated()), id: \.offset) { i, n in
                                HStack(alignment: .top, spacing: 8) {
                                    Text("\(i + 1)")
                                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                                        .foregroundColor(tint)
                                        .frame(width: 17, height: 17)
                                        .background(RoundedRectangle(cornerRadius: 6).fill(update.forced ? Theme.redSoft : Theme.accentSoft))
                                        .padding(.top, 1)
                                    noteText(n)
                                        .font(.system(size: 12))
                                        .foregroundColor(Theme.ink.opacity(0.86))
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 132)
                    .padding(.horizontal, 16).padding(.top, 10)
                }
                VStack(spacing: 0) {
                    Button(action: openDownload) {
                        Text("前往下载")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                            .background(tint)
                            .cornerRadius(12)
                            .shadow(color: tint.opacity(0.26), radius: 7, x: 0, y: 5)
                    }
                    .buttonStyle(PlainButtonStyle())
                    if !update.forced {
                        HStack(spacing: 6) {
                            link("稍后提醒", onLater)
                            Text("|").font(.system(size: 11.5)).foregroundColor(Theme.border)
                            link("跳过此版本", onSkip ?? onLater)
                        }
                        .padding(.top, 9)
                    }
                    Text("iOS 安装包未签名：下载后请用 AltStore / SideStore 等工具签名安装。")
                        .font(.system(size: 10))
                        .foregroundColor(Theme.muted)
                        .multilineTextAlignment(.center)
                        .padding(.top, 8)
                }
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 14)
            }
            .frame(maxWidth: 340)
            .background(Color.white)
            .cornerRadius(22)
            .shadow(color: Color(hex: 0x140A3C).opacity(0.32), radius: 22, x: 0, y: 12)
            .padding(.horizontal, 26)
        }
    }

    private var hero: some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(update.forced ? heroRed : heroPurple)
            GeometryReader { g in
                Circle().stroke(Color.white.opacity(0.14), lineWidth: 1.5)
                    .frame(width: 150, height: 150)
                    .position(x: g.size.width - 31, y: 19)
                Circle().fill(Color.white.opacity(0.06))
                    .frame(width: 92, height: 92)
                    .position(x: g.size.width - 34, y: 24)
                Image(systemName: update.forced ? "shield.lefthalf.filled" : "paperplane.fill")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 46, height: 46)
                    .background(RoundedRectangle(cornerRadius: 13).fill(Color.white.opacity(0.18)))
                    .position(x: g.size.width - 39, y: g.size.height / 2)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(update.forced ? "必须更新" : "发现新版本")
                    .font(.system(size: 9.5, weight: .bold))
                    .kerning(0.5)
                    .foregroundColor(.white)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(Capsule().fill(Color.white.opacity(0.2)))
                Text(update.title)
                    .font(.system(size: 17, weight: .heavy))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .padding(.top, 6)
                HStack(spacing: 0) {
                    Text("v" + currentVersion)
                        .strikethrough()
                        .foregroundColor(Color.white.opacity(0.65))
                    Text("  →  ").foregroundColor(.white)
                    Text("v" + update.version)
                        .fontWeight(.heavy)
                        .foregroundColor(tint)
                        .padding(.horizontal, 7).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white))
                }
                .font(.system(size: 11.5, design: .monospaced))
                .padding(.top, 6)
            }
            .padding(.leading, 16).padding(.top, 14).padding(.trailing, 76)
        }
        .frame(height: 100)
        .clipped()
    }

    private func chip(_ k: String, _ v: String) -> some View {
        HStack(spacing: 3) {
            Text(k).font(.system(size: 10.5))
            Text(v).font(.system(size: 10.5, weight: .semibold, design: .monospaced))
        }
        .foregroundColor(Theme.ink2)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.field))
    }

    private func link(_ t: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(Theme.muted)
                .padding(.horizontal, 4).padding(.vertical, 3)
        }
        .buttonStyle(PlainButtonStyle())
    }

    private func openDownload() {
        if let u = downloadURL {
            UIApplication.shared.open(u, options: [:], completionHandler: nil)
        }
    }
}
