import SwiftUI
import Combine

struct RootView: View {
    @StateObject private var model = AppModel()
    private let refreshTimer = Timer.publish(every: 7, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                TopBar(scanning: model.scanning) {
                    model.scan()
                }
                Group {
                    switch model.page {
                    case "devices":
                        DevicesPage(model: model)
                    case "assist":
                        AssistPage(model: model)
                    case "favorites":
                        FavoritesPage(model: model)
                    default:
                        SettingsPage(model: model)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                BottomBar(page: model.page) { p in
                    model.page = p
                    if p == "devices" && model.devices.isEmpty && !model.scanning {
                        model.scan()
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
                        .background(Color(hex: 0x1D2129).opacity(0.9))
                        .cornerRadius(12)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 86)
                }
                .transition(.opacity)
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
        }
        .preferredColorScheme(.light)
        .onAppear {
            model.scan()
        }
        .onReceive(refreshTimer) { _ in
            if model.page == "devices" && !model.scanning {
                model.scan()
            }
        }
        .fullScreenCover(item: $model.session) { req in
            SessionScreen(req: req) {
                model.session = nil
            }
        }
    }
}

private struct TopBar: View {
    let scanning: Bool
    let onRefresh: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(Theme.accent).frame(width: 30, height: 30)
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
            }
            Text("GVRC 远程")
                .font(.system(size: 19, weight: .bold))
                .foregroundColor(Theme.ink)
            Pill(text: "LAN", fg: Theme.accent, bg: Theme.accentSoft)
            Spacer()
            Button(action: onRefresh) {
                Group {
                    if scanning {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: Theme.accent))
                            .scaleEffect(0.8)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundColor(Theme.muted)
                    }
                }
                .frame(width: 40, height: 40)
            }
            .disabled(scanning)
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
        .background(Theme.card)
        .overlay(Rectangle().fill(Theme.border).frame(height: 0.5), alignment: .bottom)
    }
}

private struct TabItem {
    let key: String
    let label: String
    let icon: String
    let iconOn: String
}

private struct BottomBar: View {
    let page: String
    let onSelect: (String) -> Void

    private let items: [TabItem] = [
        TabItem(key: "devices", label: "设备", icon: "desktopcomputer", iconOn: "desktopcomputer"),
        TabItem(key: "assist", label: "远程协助", icon: "rectangle.on.rectangle", iconOn: "rectangle.on.rectangle"),
        TabItem(key: "favorites", label: "收藏", icon: "star", iconOn: "star.fill"),
        TabItem(key: "settings", label: "设置", icon: "gearshape", iconOn: "gearshape.fill")
    ]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.key) { item in
                let selected = page == item.key
                Button {
                    onSelect(item.key)
                } label: {
                    VStack(spacing: 3) {
                        ZStack {
                            if selected {
                                Capsule().fill(Theme.accentSoft).frame(width: 52, height: 28)
                            }
                            Image(systemName: selected ? item.iconOn : item.icon)
                                .font(.system(size: 17, weight: .medium))
                                .foregroundColor(selected ? Theme.accent : Theme.muted)
                        }
                        .frame(height: 28)
                        Text(item.label)
                            .font(.system(size: 11, weight: selected ? .semibold : .regular))
                            .foregroundColor(selected ? Theme.accent : Theme.muted)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
                    .padding(.bottom, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
        .background(Theme.card)
        .overlay(Rectangle().fill(Theme.border).frame(height: 0.5), alignment: .top)
    }
}
