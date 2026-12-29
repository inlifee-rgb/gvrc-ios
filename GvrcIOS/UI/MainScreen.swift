import SwiftUI
import Combine

struct RootView: View {
    @StateObject private var model = AppModel()
    @ObservedObject private var updates = UpdateCenter.shared
    private let refreshTimer = Timer.publish(every: 7, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()

            if let target = model.detail {
                DeviceDetailPage(model: model, target: target)
            } else {
                VStack(spacing: 0) {
                    Group {
                        switch model.page {
                        case "devices":
                            DevicesPage(model: model)
                        case "assist":
                            AssistPage(model: model)
                        default:
                            MePage(model: model)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    UuBottomBar(page: model.page) { p in
                        model.page = p
                        if p == "devices" && model.devices.isEmpty && !model.scanning {
                            model.scan()
                        }
                    }
                }
            }

            if let toast = model.toast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 13))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color(hex: 0x1D2129, alpha: 0.92))
                        .cornerRadius(12)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 86)
                }
            }

            if let d = model.inputDialog {
                InputDialogView(state: d) { model.inputDialog = nil }
                    .id(d.id)
            }
            if let d = model.confirmDialog {
                ConfirmDialogView(state: d) { model.confirmDialog = nil }
                    .id(d.id)
            }
            if let d = model.infoDialog {
                InfoDialogView(state: d) { model.infoDialog = nil }
                    .id(d.id)
            }
            if model.recentOpen {
                RecentDialogView(model: model)
            }
            // 强制更新 / 可选更新覆盖层：启动自动检查后命中版本时盖住整个界面
            if let u = updates.pending {
                UpdateOverlay(update: u, onLater: {
                    updates.later(u)
                }, onSkip: {
                    updates.skip(u)
                })
                .id(u.id)
            }
            // 0.8.43：手动检查更新的状态卡片（检查中 / 已是最新 / 检查失败）
            if let st = updates.checkState, updates.pending == nil {
                UpdateCheckCard(
                    state: st,
                    currentVersion: updates.currentVersion,
                    onDismiss: { updates.dismissCheckCard() },
                    onRetry: {
                        updates.checkState = nil
                        updates.check(manual: true)
                    }
                )
            }
        }
        .preferredColorScheme(.light)
        .onAppear {
            model.scan()
            updates.check()
            AccountCenter.shared.bootstrap()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            model.cancelLookup()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            AccountCenter.shared.refreshCloudHosts()
            if model.session == nil { model.scan(silent: true) }
        }
        .onReceive(updates.$message.compactMap { $0 }) { msg in
            model.showToast(msg)
            updates.message = nil
        }
        .onReceive(refreshTimer) { _ in
            if model.page == "devices" && model.detail == nil {
                model.scan(silent: true)
            }
        }
        .fullScreenCover(item: $model.session) { req in
            SessionScreen(req: req, model: model) {
                req.relay?.stop()
                model.session = nil
                // 0.8.24：预览刷新推到下一轮主循环，别卡住退出动画
                DispatchQueue.main.async {
                    model.refreshPreviews(forceRemote: true)
                }
            }
        }
    }
}

/// 底部导航：我的设备 / 远程协助 / 我（仅保留真实可用页面，去掉云设备占位）。
private struct UuTabItem {
    let key: String
    let label: String
    let icon: String
}

private struct UuBottomBar: View {
    let page: String
    let onSelect: (String) -> Void

    private let items: [UuTabItem] = [
        UuTabItem(key: "devices", label: "我的设备", icon: "desktopcomputer"),
        UuTabItem(key: "assist", label: "远程协助", icon: "rectangle.on.rectangle"),
        UuTabItem(key: "me", label: "我", icon: "person")
    ]

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Theme.border)
                .frame(height: 0.5)
            HStack(spacing: 0) {
                ForEach(items, id: \.key) { item in
                    let selected = page == item.key
                    Button {
                        onSelect(item.key)
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: item.icon)
                                .font(.system(size: 18, weight: selected ? .semibold : .regular))
                                .foregroundColor(selected ? Theme.accent : Theme.tabIdle)
                                .frame(width: 54, height: 28)
                                .background(Capsule().fill(selected ? Theme.accentSoft : Color.clear))
                            Text(item.label)
                                .font(.system(size: 11, weight: selected ? .semibold : .regular))
                                .foregroundColor(selected ? Theme.accent : Theme.tabIdle)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 7)
                        .padding(.bottom, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
            .frame(height: 60)
        }
        .background(Theme.card.ignoresSafeArea(edges: .bottom))
    }
}
