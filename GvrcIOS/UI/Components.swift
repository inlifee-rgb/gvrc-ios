import SwiftUI
import UIKit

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
                    .allowsHitTesting(false)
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

/// 主按钮（主色底白字；禁用时浅紫）。UI v2：大按钮 14pt 圆角，可带图标。
struct PrimaryButton: View {
    let text: String
    var enabled: Bool = true
    var height: CGFloat = 50
    var icon: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .semibold))
                }
                Text(text)
                    .font(.system(size: height >= 48 ? 16 : 14.5, weight: .semibold))
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(enabled ? Theme.accent : Theme.accentDisabled)
            .cornerRadius(height >= 48 ? 14 : 12)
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
            .cornerRadius(12)
    }
}

/// 灰底次按钮样式（弹窗「取消」等）。
struct OutlineButtonStyle: ButtonStyle {
    var height: CGFloat = 46

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(Theme.ink)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(Theme.field)
            .cornerRadius(12)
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


// MARK: - UI v2 组件（与 Windows / Android 端 v2 同一套：分组白卡 + 列表行 + 等宽数字）

enum DevState {
    case online, busy, offline

    var dot: Color {
        switch self {
        case .online: return Theme.green
        case .busy: return Theme.amber
        case .offline: return Color(hex: 0xA3A2B0)
        }
    }
}

/// 页面大标题 + 副标题 + 右侧图标按钮。
struct V2Header<Actions: View>: View {
    let title: String
    var subtitle: String? = nil
    let actions: Actions

    init(title: String, subtitle: String? = nil, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.subtitle = subtitle
        self.actions = actions()
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 28, weight: .bold))
                    .foregroundColor(Theme.ink)
                if let s = subtitle, !s.isEmpty {
                    Text(s)
                        .font(.system(size: 12.5))
                        .foregroundColor(Theme.muted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) { actions }
                .padding(.bottom, 2)
        }
        .padding(.leading, 4)
        .padding(.top, 14)
        .padding(.bottom, 14)
    }
}

extension V2Header where Actions == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

struct HeaderIconButton: View {
    let systemName: String
    var primary: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(primary ? .white : Theme.ink)
                .frame(width: 38, height: 38)
                .background(primary ? Theme.accent : Theme.card)
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(PlainButtonStyle())
    }
}

/// 分组小标题：灰字 + 数量徽标 + 右侧文字操作。
struct SectionLabel: View {
    let text: String
    var count: Int? = nil
    var action: String? = nil
    var onAction: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 6) {
            Text(text)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(Theme.muted)
            if let c = count {
                Text(String(c))
                    .font(.system(size: 11))
                    .foregroundColor(Theme.ink2)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Theme.border))
            }
            Spacer(minLength: 0)
            if let a = action, let tap = onAction {
                Button(action: tap) {
                    Text(a)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(Theme.accent)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
        .padding(.bottom, 8)
    }
}

/// 分组白卡（16pt 圆角），里面放列表行。
struct GroupCard<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

struct RowDivider: View {
    var leading: CGFloat = 14
    var body: some View {
        Rectangle()
            .fill(Theme.border)
            .frame(height: 0.5)
            .padding(.leading, leading)
    }
}

struct V2Tag: View {
    let text: String
    var bg: Color = Theme.accentSoft
    var fg: Color = Theme.accent

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundColor(fg)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(bg))
    }
}

struct StateTag: View {
    let state: DevState
    var body: some View {
        switch state {
        case .online: V2Tag(text: "在线", bg: Theme.greenSoft, fg: Theme.greenText)
        case .busy: V2Tag(text: "使用中", bg: Theme.amberSoft, fg: Theme.amberText)
        case .offline: V2Tag(text: "离线", bg: Theme.border, fg: Theme.muted)
        }
    }
}

/// 列表行用的小号渐变占位（按设备 ID 区分色相）。
struct MiniThumb: View {
    var id: String = ""
    private var hue1: Double { id.isEmpty ? 0.72 : Double(PreviewStore.seed(id) % 360) / 360.0 }
    private var hue2: Double { (hue1 + 0.10).truncatingRemainder(dividingBy: 1.0) }

    var body: some View {
        ZStack {
            LinearGradient(
                gradient: Gradient(colors: [
                    Color(hue: hue1, saturation: 0.50, brightness: 0.80),
                    Color(hue: hue2, saturation: 0.55, brightness: 0.52)
                ]),
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Circle().fill(Color.white.opacity(0.24)).frame(width: 30, height: 30)
        }
    }
}

/// 列表行左侧 72×46 桌面预览，右下角叠状态圆点；离线时整体变淡。
struct DevicePreview: View {
    let image: UIImage?
    let state: DevState
    var seedId: String = ""

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                if let img = image {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    MiniThumb(id: seedId)
                }
                if state == .offline { Theme.bg.opacity(0.6) }
            }
            .frame(width: 72, height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 9))

            Circle()
                .fill(state.dot)
                .frame(width: 8, height: 8)
                .padding(2)
                .background(Circle().fill(Color.white))
                .offset(x: 3, y: 3)
        }
        .frame(width: 72, height: 46)
    }
}

/// 设备列表行：预览 + 名称 + 状态标签 / 元信息 + 箭头。
struct DeviceListRow: View {
    let name: String
    let image: UIImage?
    let state: DevState
    let meta: String
    var seedId: String = ""
    var metaMono: Bool = false
    var showTag: Bool = true
    var cloud: Bool = false
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                DevicePreview(image: image, state: state, seedId: seedId)
                VStack(alignment: .leading, spacing: 4) {
                    Text(name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(state == .offline ? Theme.ink2 : Theme.ink)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if showTag { StateTag(state: state) }
                        if cloud {
                            Image(systemName: "icloud")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(Theme.accent)
                        }
                        Text(meta)
                            .font(.system(size: 11.5, design: metaMono ? .monospaced : .default))
                            .foregroundColor(Theme.muted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.chevron)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }
}

/// 大号等宽输入框：聚焦时白底 + 主色描边。
// Keep one native editor while focus, masking and the insertion point change.
struct V2Field: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    var numeric: Bool = false
    var filter: (String) -> String = { $0 }
    var sessionStyle = false
    var invalid = false
    var focusRequest = 0
    var actionTitle = "完成"
    var dialogLabel: String? = nil
    var plainKeyboard = false
    var onFocus: (() -> Void)? = nil
    var onBlur: (() -> Void)? = nil
    var onAction: (() -> Void)?

    final class Coordinator: NSObject, UITextFieldDelegate {
        var owner: V2Field
        weak var input: UITextField?
        weak var reveal: UIButton?
        private var timer: Timer?
        private var lastFocusRequest = 0

        init(_ owner: V2Field) { self.owner = owner }

        func updateAppearance() {
            guard let input = input else { return }
            let active = input.isFirstResponder
            let dark = owner.sessionStyle
            let normal = dark ? Glass.field : Theme.field
            let focused = dark ? Glass.card : Theme.card
            let accent = dark ? Glass.accent : Theme.accent
            let outline = active ? accent : (dark ? Glass.muted : Color.clear)
            input.backgroundColor = UIColor(active ? focused : normal)
            input.layer.borderColor = UIColor(owner.invalid ? (dark ? Glass.red : Theme.red) : outline).cgColor
            input.attributedPlaceholder = active ? nil : NSAttributedString(string: owner.placeholder,
                attributes: [.foregroundColor: UIColor(dark ? Glass.muted : Theme.placeholder), .font: UIFont.systemFont(ofSize: 15)])
            if owner.focusRequest > 0 && owner.focusRequest != lastFocusRequest {
                let request = owner.focusRequest
                lastFocusRequest = request
                DispatchQueue.main.async { [weak self, weak input] in
                    guard let self = self, let input = input, self.owner.focusRequest == request,
                          input.window != nil, !input.isFirstResponder else { return }
                    input.becomeFirstResponder()
                }
            }
            reveal?.isEnabled = !(input.text ?? "").isEmpty
            reveal?.setTitle(input.isSecureTextEntry ? "显示" : "隐藏", for: .normal)
            reveal?.accessibilityLabel = input.isSecureTextEntry ? "显示电脑验证码" : "隐藏电脑验证码"
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            updateAppearance()
            owner.onFocus?()
        }
        func textFieldDidEndEditing(_ textField: UITextField) {
            conceal()
            updateAppearance()
            owner.onBlur?()
        }

        @objc func changed(_ field: UITextField) {
            guard field.markedTextRange == nil else { return }
            let raw = field.text ?? ""
            let value = owner.filter(raw)
            if raw != value {
                let index = field.selectedTextRange.map { field.offset(from: field.beginningOfDocument, to: $0.start) }
                field.text = value
                if let index = index {
                    let prefix = String(decoding: raw.utf16.prefix(max(0, index)), as: UTF16.self)
                    let count = min(value.utf16.count, owner.filter(prefix).utf16.count)
                    if let pos = field.position(from: field.beginningOfDocument, offset: count) {
                        field.selectedTextRange = field.textRange(from: pos, to: pos)
                    }
                }
            }
            if value.isEmpty { conceal() }
            if owner.text != value { owner.text = value }
            updateAppearance()
        }

        private func mask(_ enabled: Bool) {
            guard owner.numeric, let field = input, field.isSecureTextEntry != enabled else { return }
            let selection = field.selectedTextRange
            let value = field.text
            field.isSecureTextEntry = enabled
            if field.text != value { field.text = value }
            if let selection = selection { field.selectedTextRange = selection }
            updateAppearance()
        }

        @objc func suspended(_ notification: Notification) { conceal() }

        func conceal() {
            timer?.invalidate()
            timer = nil
            mask(true)
        }

        @objc func toggle() {
            guard let field = input, !(field.text ?? "").isEmpty else { return }
            if !field.isSecureTextEntry { conceal(); return }
            field.becomeFirstResponder()
            mask(false)
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in self?.conceal() }
        }

        @objc func dismissKeyboard() { input?.resignFirstResponder() }

        @objc func done() {
            if let action = owner.onAction { action() }
            else { input?.resignFirstResponder() }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            done()
            return false
        }
        deinit { timer?.invalidate(); NotificationCenter.default.removeObserver(self) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        let coordinator = context.coordinator
        coordinator.input = field
        field.delegate = coordinator
        field.textColor = UIColor(sessionStyle ? Glass.ink : Theme.ink)
        field.tintColor = UIColor(sessionStyle ? Color.white : Theme.accent)
        field.keyboardAppearance = sessionStyle ? .dark : .default
        field.font = dialogLabel != nil ? .systemFont(ofSize: 16) :
            UIFont.monospacedDigitSystemFont(ofSize: sessionStyle ? 17 : 20, weight: .medium)
        field.returnKeyType = actionTitle == "下一项" ? .next : .done
        field.keyboardType = numeric ? .numberPad : (plainKeyboard ? .default : .numbersAndPunctuation)
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.accessibilityLabel = dialogLabel ?? (numeric ? "电脑验证码" : "设备 ID 或 IP 地址")
        field.isSecureTextEntry = numeric
        field.layer.cornerRadius = 13
        field.layer.borderWidth = 1.5
        if sessionStyle && numeric {
            let hint = UILabel(frame: CGRect(x: 0, y: 0, width: 46, height: 44))
            hint.text = "6 位"
            hint.textColor = UIColor(Glass.muted)
            hint.textAlignment = .center
            hint.font = .systemFont(ofSize: 12, weight: .medium)
            hint.isAccessibilityElement = false
            field.leftView = hint
        } else {
            field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 1))
        }
        field.leftViewMode = .always
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addTarget(coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        if numeric {
            let button = UIButton(type: .system)
            button.frame = CGRect(x: 0, y: 0, width: sessionStyle ? 52 : 60, height: 46)
            button.tintColor = UIColor(sessionStyle ? Glass.accent : Theme.accent)
            button.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
            button.addTarget(coordinator, action: #selector(Coordinator.toggle), for: .touchUpInside)
            field.rightView = button
            field.rightViewMode = .always
            coordinator.reveal = button
            NotificationCenter.default.addObserver(coordinator, selector: #selector(Coordinator.suspended(_:)),
                name: UIApplication.willResignActiveNotification, object: nil)
        } else {
            field.clearButtonMode = .whileEditing
        }
        let bar = UIToolbar()
        if sessionStyle { bar.barStyle = .black; bar.tintColor = UIColor(Glass.accent) }
        bar.sizeToFit()
        bar.items = [
            UIBarButtonItem(title: "收起", style: .plain, target: coordinator, action: #selector(Coordinator.dismissKeyboard)),
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: actionTitle, style: .done, target: coordinator, action: #selector(Coordinator.done))
        ]
        field.inputAccessoryView = bar
        return field
    }

    static func dismantleUIView(_ field: UITextField, coordinator: Coordinator) {
        field.resignFirstResponder()
        coordinator.conceal()
        field.delegate = nil
    }

    func updateUIView(_ field: UITextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.owner = self
        if field.markedTextRange == nil && field.text != text {
            coordinator.conceal()
            field.text = text
        }
        coordinator.updateAppearance()
    }
}

struct SecondaryButtonV2: View {
    let text: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundColor(Theme.ink)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(Theme.field)
                .cornerRadius(12)
        }
        .buttonStyle(PlainButtonStyle())
    }
}

/// 单选圆点（画质选择）。
struct RadioDot: View {
    let on: Bool
    var body: some View {
        Circle()
            .strokeBorder(on ? Theme.accent : Color(hex: 0xD6D5E0), lineWidth: on ? 6 : 1.8)
            .frame(width: 20, height: 20)
    }
}

/// 设置行：图标块 + 标题 + 右侧值 + 箭头。
struct SettingRow: View {
    let icon: String
    var neutral: Bool = true
    let title: String
    var value: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(neutral ? Theme.ink2 : Theme.accent)
                    .frame(width: 36, height: 36)
                    .background(RoundedRectangle(cornerRadius: 11).fill(neutral ? Theme.line2 : Theme.accentSoft))
                Text(title)
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundColor(Theme.ink)
                Spacer(minLength: 6)
                if let v = value {
                    Text(v)
                        .font(.system(size: 13))
                        .foregroundColor(Theme.muted)
                        .lineLimit(1)
                        .frame(maxWidth: 160, alignment: .trailing)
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
