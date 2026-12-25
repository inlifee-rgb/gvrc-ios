import SwiftUI

// MARK: - 基础组件（UU 远控风格）

/// 小胶囊标签（旧组件保留：绿/灰等状态标签）。
struct Pill: View {
    let text: String
    let fg: Color
    let bg: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(fg)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(bg)
            .cornerRadius(6)
    }
}

/// 灰底胶囊按钮（标题行右侧「全部设备」「添加」「刷新状态」等）。
struct PillButton: View {
    let text: String
    var icon: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Theme.ink)
                }
                Text(text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Theme.ink)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Theme.field)
            .clipShape(Capsule())
        }
        .buttonStyle(PlainButtonStyle())
    }
}

/// 页面大标题（26pt 粗体）。
struct PageTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 26, weight: .bold))
            .foregroundColor(Theme.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 14)
            .padding(.bottom, 10)
    }
}

/// 分区小标题（14pt 灰色）。
struct SectionTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 14, weight: .medium))
            .foregroundColor(Theme.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
            .padding(.bottom, 8)
    }
}

/// 白色圆角卡片容器（18pt 圆角无阴影）。
struct WhiteCardBox<Content: View>: View {
    var radius: CGFloat = 18
    let content: () -> Content

    init(radius: CGFloat = 18, @ViewBuilder content: @escaping () -> Content) {
        self.radius = radius
        self.content = content
    }

    var body: some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card)
            .cornerRadius(radius)
    }
}

struct CardBackground: ViewModifier {
    var radius: CGFloat = 18

    func body(content: Content) -> some View {
        content
            .background(Theme.card)
            .cornerRadius(radius)
    }
}

extension View {
    func card(radius: CGFloat = 18) -> some View {
        modifier(CardBackground(radius: radius))
    }
}

/// 在线状态小胶囊：绿色圆点 + 在线。
struct OnlineBadge: View {
    var onThumb: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(Theme.green)
                .frame(width: 6, height: 6)
            Text("在线")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(onThumb ? .white : Theme.greenText)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(onThumb ? Color(hex: 0x000000, alpha: 0.6) : Theme.greenSoft)
        .clipShape(Capsule())
    }
}

/// 状态胶囊（离线 / 使用中 / 在线 / 连接中）。
struct StatusPill: View {
    let text: String
    let dot: Color
    let fg: Color
    let bg: Color

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(dot).frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(fg)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(bg)
        .clipShape(Capsule())
    }
}

/// 蓝色小标签（「电脑」/ 设备 ID）。
struct InfoChip: View {
    let text: String
    var icon: String? = nil

    var body: some View {
        HStack(spacing: 3) {
            if let icon = icon {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundColor(Theme.accent)
            }
            Text(text)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(Theme.accent)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Theme.accentSoft)
        .cornerRadius(6)
    }
}

/// 设备缩略图：按 deviceId 生成各自不同的渐变占位（没有真实桌面壁纸缓存时用）。
struct DeviceThumb: View {
    var id: String = ""

    private var hue1: Double { id.isEmpty ? 0.75 : Double(PreviewStore.seed(id) % 360) / 360.0 }
    private var hue2: Double { (hue1 + 0.10).truncatingRemainder(dividingBy: 1.0) }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(
                    LinearGradient(
                        gradient: Gradient(colors: [
                            Color(hue: hue1, saturation: 0.52, brightness: 0.72),
                            Color(hue: hue2, saturation: 0.48, brightness: 0.50),
                            Color(hue: hue1, saturation: 0.60, brightness: 0.38)
                        ]),
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Image(systemName: "desktopcomputer")
                .font(.system(size: 32, weight: .medium))
                .foregroundColor(Color.white.opacity(0.45))
        }
    }
}

/// 离线设备缩略图：同样按 deviceId 区分色相，整体略暗表示离线。
struct OfflineThumb: View {
    var id: String = ""

    private var hue1: Double { id.isEmpty ? 0.71 : Double(PreviewStore.seed(id) % 360) / 360.0 }
    private var hue2: Double { (hue1 + 0.08).truncatingRemainder(dividingBy: 1.0) }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(
                    LinearGradient(
                        gradient: Gradient(colors: [
                            Color(hue: hue1, saturation: 0.26, brightness: 0.58),
                            Color(hue: hue2, saturation: 0.24, brightness: 0.40)
                        ]),
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Image(systemName: "desktopcomputer")
                .font(.system(size: 30, weight: .medium))
                .foregroundColor(Color.white.opacity(0.38))
        }
    }
}

/// 大号壁纸预览（设备详情页「进入桌面」预览卡）：优先真实壁纸缓存，否则按设备 ID 生成不同渐变占位。
struct WallpaperPreview: View {
    var deviceId: String = ""
    var body: some View {
        if let img = PreviewStore.shared.cached(deviceId) {
            Image(uiImage: img)
                .resizable()
                .scaledToFill()
        } else {
            GeometryReader { geo in
                let side = min(geo.size.width, geo.size.height)
                let h1 = deviceId.isEmpty ? 0.75 : Double(PreviewStore.seed(deviceId) % 360) / 360.0
                let h2 = (h1 + 0.10).truncatingRemainder(dividingBy: 1.0)
                ZStack {
                    LinearGradient(
                        gradient: Gradient(colors: [
                            Color(hue: h1, saturation: 0.54, brightness: 0.76),
                            Color(hue: h2, saturation: 0.50, brightness: 0.56),
                            Color(hue: h1, saturation: 0.62, brightness: 0.40)
                        ]),
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Circle()
                        .fill(Color.white.opacity(0.16))
                        .frame(width: side * 0.62, height: side * 0.62)
                    Circle()
                        .fill(Color.white.opacity(0.22))
                        .frame(width: side * 0.41, height: side * 0.41)
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: side * 0.22, weight: .medium))
                        .foregroundColor(Color.white.opacity(0.5))
                }
            }
        }
    }
}

/// UU 风格输入框：灰底圆角、无边框、占位文字。
struct UuField: View {
    let placeholder: String
    @Binding var text: String
    var numeric: Bool = false
    var limit: Int? = nil
    var filter: ((String) -> String)? = nil

    var body: some View {
        ZStack(alignment: .leading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.system(size: 15))
                    .foregroundColor(Theme.placeholder)
            }
            TextField("", text: Binding(get: { text }, set: { raw in
                var v = filter?(raw) ?? raw
                if let limit = limit, v.count > limit {
                    v = String(v.prefix(limit))
                }
                text = v
            }))
            .keyboardType(numeric ? .numberPad : .default)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .font(.system(size: 15))
            .foregroundColor(Theme.ink)
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.field)
        .cornerRadius(10)
    }
}

/// 主按钮（蓝底白字；禁用时浅蓝）。
struct PrimaryButton: View {
    let text: String
    var enabled: Bool = true
    var height: CGFloat = 50
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .background(enabled ? Theme.accent : Theme.accentDisabled)
                .cornerRadius(10)
        }
        .disabled(!enabled)
        .buttonStyle(PlainButtonStyle())
    }
}

/// 弹窗里的主按钮样式（保留给旧弹窗使用）。
struct PrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = 48
    var fillWidth: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, fillWidth ? 0 : 18)
            .frame(maxWidth: fillWidth ? .infinity : nil)
            .frame(height: height)
            .background(Theme.accent.opacity(configuration.isPressed ? 0.85 : 1))
            .cornerRadius(10)
    }
}

/// 灰底次按钮样式（弹窗「取消」等）。
struct OutlineButtonStyle: ButtonStyle {
    var height: CGFloat = 46

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundColor(Theme.ink)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(Theme.field)
            .cornerRadius(10)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// 面板里的灰底操作按钮（发送本机剪贴板 / 发送文件）。
struct SheetAction: View {
    let text: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Theme.ink)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(Theme.field)
                .cornerRadius(10)
        }
        .buttonStyle(PlainButtonStyle())
    }
}

/// 旧版图标盒子（收藏设备等位置继续使用）。
struct IconBox: View {
    let systemName: String
    var size: CGFloat = 44
    var iconSize: CGFloat = 22
    var bg: Color = Theme.accentSoft
    var fg: Color = Theme.accent
    var radius: CGFloat = 12

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: radius).fill(bg).frame(width: size, height: size)
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundColor(fg)
        }
    }
}
