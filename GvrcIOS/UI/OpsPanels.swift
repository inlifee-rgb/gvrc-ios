import SwiftUI
import UIKit
import GameController

// =====================================================================
// 会话内二级面板（对照 UU 远程 4.52 手机端 17 张截图，与 Android 端 0.4.6 对齐）：
//   操作（顶部快捷栏 + 屏幕触控/鼠标指针 + 各页入口）
//   系统快捷操作 / 更多 / 工具 / 安全 / 外设 / 屏幕 / 画质 / 操控指南 / 网络状态 / 展开所有窗口
// =====================================================================

let opsOrange = Color(hex: 0xFFA033)
let opsOrangeSoft = Color(hex: 0xFF8A00, alpha: 0.18)
let vipGold = Color(hex: 0xEAB45A)
let vipSoft = Color(hex: 0xE8A33D, alpha: 0.22)

/// UI v2：会话内深色玻璃配色（操作面板 / 文件传输 / 切换电脑 / 工具栏共用，与 Android 端 Dark* 一致）。
enum Glass {
    static let bg = Color(hex: 0x141419, alpha: 0.94)
    static let card = Color(hex: 0x25252D)
    static let field = Color.white.opacity(0.09)
    static let tile = Color(hex: 0x2E2E37)
    static let blue = Color(hex: 0x60A5FA)
    static let border = Color.white.opacity(0.10)
    static let ink = Color(hex: 0xF4F3F8)
    static let muted = Color(hex: 0xA3A2B3)
    static let chevron = Color(hex: 0x6F6E80)
    static let accent = Color(hex: 0xA698FF)
    static let accentSoft = Color(hex: 0xA698FF, alpha: 0.20)
    static let green = Color(hex: 0x4ADE80)
    static let greenSoft = Color(hex: 0x22C55E, alpha: 0.14)
    static let red = Color(hex: 0xFF7A7A)
    static let redSoft = Color(hex: 0xF04438, alpha: 0.18)
    static let dialog = Color(hex: 0x1E1E25)
}

/// 会话内面板与设置状态（由 SessionScreen 持有并传入各面板）。
final class OpsState: ObservableObject {
    let engine: SessionEngine
    var onExit: () -> Void = {}
    /// 0.8.23：切电脑面板（副入口，操作面板顶部「切换电脑」行触发）
    var onSwitchDevice: () -> Void = {}
    @Published var currentDeviceName: String = ""
    var onRotate: () -> Void = {}
    var onPip: () -> Void = {}
    var onPickFile: () -> Void = {}
    /// 0.8.14：真声音/麦克风通道绑定（由 SessionScreen 接到 AudioChannel）
    var onSpeaker: (Bool) -> Void = { _ in }
    var onMic: (Bool) -> Void = { _ in }
    var onVolume: (Float) -> Void = { _ in }

    // 0.8.1：高频更新的轻量状态（非 @Published，不触发 SwiftUI 重绘，避免手势/拖动时卡顿）
    var lastNx: Float = 0.5
    var lastNy: Float = 0.5
    var lastActivityAt = Date()

    /// 空字符串表示无面板。signal 由顶部直达，netstat 由「更多」进入。
    @Published var panel: String = ""
    @Published var scaleFill = false
    @Published var notice: String?
    @Published var displays: [HostDisplay] = []

    // 操作
    @Published var viewOnly = SessionPrefs.viewOnly
    @Published var virtualMouse = SessionPrefs.virtualMouse
    @Published var showWheel = SessionPrefs.showWheel
    @Published var showMouseButtons = SessionPrefs.showMouseButtons
    @Published var keyMapping = SessionPrefs.keyMapping

    // 更多
    @Published var autoHide = SessionPrefs.autoHideToolbar
    @Published var smartMouse = SessionPrefs.smartMouse

    // 工具 / 外设
    @Published var wowNotify = SessionPrefs.wowNotify
    @Published var micOn = false
    @Published var clipboardEnabled = SessionPrefs.clipboardEnabled
    @Published var speakerOn = false
    @Published var audioVolume: Float = 1.0
    @Published var micQuickBar = SessionPrefs.micQuickBar
    @Published var gamepadId = SessionPrefs.gamepadId

    // 安全
    @Published private(set) var autoUnlock = false
    @Published private(set) var passwordDevice = ""
    private var temporaryPassword = ""
    private var credentialGeneration = -1

    func clearPasswordSession() {
        credentialGeneration = -1
        passwordDevice = ""
        autoUnlock = false
        temporaryPassword = ""
    }
    func bindPasswordSession() {
        clearPasswordSession()
        credentialGeneration = engine.connectionGeneration
        passwordDevice = engine.reportedDeviceId
        autoUnlock = !passwordDevice.isEmpty && LocalSecrets.contains("unlock." + passwordDevice)
    }
    private var samePeer: Bool {
        !viewOnly && engine.state == .connected && credentialGeneration == engine.connectionGeneration &&
            passwordDevice == engine.reportedDeviceId
    }
    func saveUnlock(_ value: String) -> Bool {
        guard samePeer else { return false }
        if passwordDevice.isEmpty { temporaryPassword = value }
        else if !LocalSecrets.put("unlock." + passwordDevice, value) { return false }
        autoUnlock = !value.isEmpty
        engine.hostConfig(key: Msg.cfgAutoUnlock, value: autoUnlock)
        return true
    }
    func promptedPassword() -> String? {
        guard samePeer, autoUnlock else { return nil }
        return passwordDevice.isEmpty ? temporaryPassword : LocalSecrets.get("unlock." + passwordDevice)
    }
    @Published var lockOnEnd = SessionPrefs.lockOnEnd
    @Published var muteHost = false
    @Published var privacy = false // 暂停只跟随当前连接

    // 屏幕
    @Published var fastSwitch = SessionPrefs.fastSwitchScreen
    @Published var adaptiveSafe = SessionPrefs.adaptiveSafe
    @Published var displayIndex = 0

    // 画质
    @Published var fps = 30
    @Published var kbps = 8000
    @Published var customBitrate = SessionPrefs.customBitrate
    @Published var qualityHints = Prefs.qualityHints

    func useVideo(_ cfg: RemoteConfig) {
        fps = cfg.fps
        kbps = cfg.kbps
    }

    func selectVideo(fps: Int, kbps: Int) {
        self.fps = fps
        self.kbps = kbps
        Prefs.saveQuality(QualityPresets.keyFor(fps: fps, kbps: kbps))
        engine.setVideo(fps: fps, kbps: kbps)
    }

    func enableQualityHints(_ enabled: Bool) {
        qualityHints = enabled
        Prefs.qualityHints = enabled
        engine.dismissQualityHint()
    }

    @Published var colorMode = SessionPrefs.colorMode

    private var noticeWork: DispatchWorkItem?
    /// 0.8.43：当前会话是否走云端中继（决定画质上限与状态条展示）。
    @Published var isCloudRelay: Bool

    init(engine: SessionEngine, isCloudRelay: Bool = false) {
        self.engine = engine
        self.isCloudRelay = isCloudRelay
    }

    func clearSessionActions() {
        noticeWork?.cancel()
        noticeWork = nil
        onExit = {}
        onSwitchDevice = {}
        onRotate = {}
        onPip = {}
        onPickFile = {}
        onSpeaker = { _ in }
        onMic = { _ in }
        onVolume = { _ in }
    }

    func open(_ p: String) {
        if viewOnly && ["security", "system", "windows"].contains(p) {
            toast("关闭仅观看后才能操作电脑")
            return
        }
        if engine.paused && ["system", "windows"].contains(p) {
            toast("请先恢复远程画面")
            return
        }
        panel = p
        if p == "display" { engine.requestDisplays() }
    }

    func toast(_ s: String) {
        notice = s
        noticeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.notice = nil }
        noticeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: w)
    }

    /// 检查结束锁屏和旧版未绑定的密码。
    func privacyIssues() -> Int {
        var n = 0
        if !lockOnEnd { n += 1 }
        if SessionPrefs.hasLegacyPassword { n += 1 }
        return n
    }
}

// MARK: - 通用小组件

private struct OpsCard<Content: View>: View {
    let content: () -> Content
    init(@ViewBuilder content: @escaping () -> Content) { self.content = content }

    var body: some View {
        VStack(spacing: 0) {
            content()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 0)
        .background(Glass.card)
        .cornerRadius(16)
        .padding(.horizontal, 16)
    }
}

private struct OpsGroupLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(Glass.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 20)
            .padding(.top, 18)
            .padding(.bottom, 8)
    }
}

private struct OpsDivider: View {
    var body: some View {
        Rectangle().fill(Glass.border).frame(height: 0.6).padding(.leading, 16)
    }
}

private struct VipBadge: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .foregroundColor(vipGold)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(vipSoft)
            .cornerRadius(4)
    }
}

private struct OpsRow: View {
    let title: String
    var sub: String? = nil
    var value: String? = nil
    var badge: String? = nil
    var icon: String? = nil
    var danger: Bool = false
    var action: (() -> Void)? = nil

    var body: some View {
        Button(action: { action?() }) {
            HStack(spacing: 11) {
                if let icon = icon {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9)
                            .fill(danger ? Glass.redSoft : Glass.accentSoft)
                            .frame(width: 32, height: 32)
                        Image(systemName: icon)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(danger ? Glass.red : Glass.accent)
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(danger ? Glass.red : Glass.ink)
                        if let badge = badge { VipBadge(text: badge) }
                    }
                    if let sub = sub, !sub.isEmpty {
                        Text(sub)
                            .font(.system(size: 12))
                            .foregroundColor(Glass.muted)
                            .lineSpacing(3)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 4)
                if let value = value {
                    Text(value)
                        .font(.system(size: 13))
                        .foregroundColor(Glass.muted)
                        .lineLimit(1)
                }
                if action != nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Glass.chevron)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(action == nil)
    }
}

private struct OpsSwitchRow: View {
    let title: String
    var sub: String? = nil
    var badge: String? = nil
    var icon: String? = nil
    @Binding var isOn: Bool
    var onChange: ((Bool) -> Void)? = nil

    var body: some View {
        HStack(spacing: 11) {
            if let icon = icon {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Glass.field)
                        .frame(width: 32, height: 32)
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Glass.ink)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(Glass.ink)
                    if let badge = badge { VipBadge(text: badge) }
                }
                if let sub = sub, !sub.isEmpty {
                    Text(sub)
                        .font(.system(size: 12))
                        .foregroundColor(Glass.muted)
                        .lineSpacing(3)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: 4)
            Toggle("", isOn: Binding(
                get: { isOn },
                set: { v in
                    isOn = v
                    onChange?(v)
                }
            ))
            .labelsHidden()
            .toggleStyle(SwitchToggleStyle(tint: Glass.accent))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
    }
}

/// 标题栏 `‹ 标题`（图3~图10 顶部样式）。
private struct OpsPageHeader: View {
    @EnvironmentObject private var ops: OpsState
    let title: String
    let onBack: () -> Void
    var body: some View {
        HStack(spacing: 2) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(Glass.ink)
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("返回上一级")
            .buttonStyle(PlainButtonStyle())
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(Glass.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            // 关闭按钮和返回同属页头，确认弹窗出现时两者都在遮罩后面。
            PanelCloseButton { ops.panel = "" }
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .padding(.vertical, 2)
        .background(Glass.card)
    }
}

/// 分段选择（屏幕触控 / 鼠标指针；预设画质 / 自定义码率）。
private struct SegTabs: View {
    let options: [String]
    let selected: Int
    let onSelect: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { i in
                let sel = i == selected
                Button(action: { onSelect(i) }) {
                    Text(options[i])
                        .font(.system(size: 15, weight: sel ? .semibold : .regular))
                        .foregroundColor(sel ? .white : Glass.muted)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(sel ? Glass.blue : Color.clear)
                        .cornerRadius(8)
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
        .padding(3)
        .background(Color(hex: 0x1E1F22, alpha: 0.95))
        .cornerRadius(11)
    }
}

private struct QualityGrid: View {
    let items: [String]
    let selected: String
    let shortLabels: Bool
    let onSelect: (String) -> Void
    @ScaledMetric(relativeTo: .footnote) private var unit: CGFloat = 1

    var body: some View {
        let width: CGFloat = shortLabels ? 58 : 88
        LazyVGrid(columns: [GridItem(.adaptive(minimum: width * max(1, unit)), spacing: 8)], spacing: 8) {
            ForEach(items, id: \.self) { item in
                let active = selected == item
                Button(action: { onSelect(item) }) {
                    Text(item)
                        .font(.system(size: 13, weight: active ? .semibold : .regular))
                        .foregroundColor(active ? .white : Glass.ink)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(active ? Glass.accent : Glass.field)
                        .cornerRadius(10)
                }
                .buttonStyle(PlainButtonStyle())
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }
}

private struct QuickChip: View {
    let label: String
    let icon: String
    var active: Bool = false
    var badge: String? = nil
    var danger: Bool = false
    let action: () -> Void

    var body: some View {
        let bg: Color = active ? Glass.accent : (danger ? Color(hex: 0x4A2A2E, alpha: 0.96) : Glass.tile)
        let fg: Color = danger ? Color(hex: 0xFF8A8A) : .white
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundColor(fg)
                    .frame(height: 26)
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(fg)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 64)
            .background(bg)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(alignment: .topTrailing) {
                if let b = badge {
                    Text(b)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(Color(hex: 0x1B1B1D))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(Color(hex: 0xF5B94A))
                        .cornerRadius(4)
                        .padding(6)
                }
            }
        }
        .buttonStyle(PlainButtonStyle())
    }
}

/// 通用单选弹层（更多/安全/自动隐藏/外设等）。
private struct ChoiceSheet: View {
    let title: String
    let options: [(String, String)]
    let selected: Int
    let onSelect: (Int) -> Void
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            Color(hex: 0x000000, alpha: 0.62).ignoresSafeArea().onTapGesture { onDismiss() }
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(Glass.ink)
                    .padding(.top, 18)
                    .padding(.bottom, 8)
                ForEach(options.indices, id: \.self) { i in
                    Button(action: { onSelect(i) }) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(options[i].0)
                                    .font(.system(size: 15, weight: i == selected ? .semibold : .regular))
                                    .foregroundColor(i == selected ? Glass.accent : Glass.ink)
                                if !options[i].1.isEmpty {
                                    Text(options[i].1)
                                        .font(.system(size: 12))
                                        .foregroundColor(Glass.muted)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                            Spacer(minLength: 4)
                            if i == selected {
                                Text("✓").font(.system(size: 15, weight: .bold)).foregroundColor(Glass.accent)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 10)
                        .background(i == selected ? Glass.accentSoft : Color.clear)
                        .cornerRadius(10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                    if i < options.count - 1 { OpsDivider() }
                }
                Button(action: onDismiss) {
                    Text("取消")
                        .font(.system(size: 15))
                        .foregroundColor(Glass.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(PlainButtonStyle())
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
            .background(Glass.dialog)
            .cornerRadius(18)
            .padding(.horizontal, 28)
        }
    }
}

private struct ConfirmSheet: View {
    let title: String
    let message: String
    let confirmText: String
    var danger: Bool = true
    let onConfirm: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            // 0.8.13：模态确认框必须独立实底 + 加深遮罩，绝不吃 Glass 半透明，
            // 否则背后的操作面板文案会透出来与弹窗文字重合（见东爷 12-24 截图）。
            Color(hex: 0x000000, alpha: 0.62).ignoresSafeArea().onTapGesture { onDismiss() }
            VStack(alignment: .leading, spacing: 10) {
                Text(title)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(Glass.ink)
                Text(message)
                    .font(.system(size: 14))
                    .foregroundColor(Glass.muted)
                    .lineSpacing(4)
                HStack(spacing: 10) {
                    Button(action: onDismiss) {
                        Text("取消")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(Glass.muted)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Color.white.opacity(0.12))
                            .cornerRadius(10)
                    }
                    .buttonStyle(PlainButtonStyle())
                    Button(action: onConfirm) {
                        Text(confirmText)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(danger ? Glass.red : Glass.accent)
                            .cornerRadius(10)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
                .padding(.top, 6)
            }
            .padding(18)
            .background(Glass.dialog)
            .cornerRadius(18)
            .shadow(color: Color.black.opacity(0.45), radius: 24, y: 8)
            .padding(.horizontal, 28)
        }
    }
}

// MARK: - 操作面板（图11/12/13）

struct PanelCloseButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color(hex: 0x393A42)))
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityLabel("关闭面板")
    }
}

struct OpsMainPage: View {
    @ObservedObject var ops: OpsState
    let canRestore: Bool
    let canFill: Bool
    let onViewportAction: () -> Void

    private var quickColumns: [GridItem] {
        let count = 5 + (ops.micQuickBar ? 1 : 0) + (ops.fastSwitch ? 1 : 0)
        let columns = count == 5 ? 5 : (count == 6 ? 3 : 4)
        return Array(repeating: GridItem(.flexible(minimum: 0), spacing: 6), count: columns)
    }
    @State private var confirmExit = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("操作")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(Glass.ink)
                Spacer(minLength: 4)
                if canRestore || canFill {
                    Button(action: onViewportAction) {
                        HStack(spacing: 5) {
                            Image(systemName: canRestore ? "arrow.counterclockwise" : "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 15, weight: .medium))
                                .accessibilityHidden(true)
                            Text(canRestore ? "画面复位" : "铺满画面")
                                .font(.system(size: 14, weight: .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .foregroundColor(Glass.accent)
                        .padding(.horizontal, 8)
                        .frame(height: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                }
                PanelCloseButton { ops.panel = "" }
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .frame(height: 52)
            .background(Color(hex: 0x1E1F22, alpha: 0.98))

            ScrollView {
                VStack(spacing: 0) {
                    // 0.8.23：切换电脑（副入口：顶部设备名/顶部信息隐藏时从这里进）
                    Button(action: { ops.onSwitchDevice() }) {
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 9)
                                    .fill(Glass.accentSoft)
                                    .frame(width: 36, height: 36)
                                Image(systemName: "desktopcomputer")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundColor(Glass.accent)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("切换电脑")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundColor(Glass.ink)
                                Text("当前：\(ops.currentDeviceName)")
                                    .font(.system(size: 12))
                                    .foregroundColor(Glass.muted)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(Glass.chevron)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(Glass.card)
                        .cornerRadius(16)
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())

                    // 隐私安全状态条
                    let issues = ops.privacyIssues()
                    Button(action: { ops.open("security") }) {
                        HStack(spacing: 8) {
                            Image(systemName: "shield.fill")
                                .font(.system(size: 14))
                                .foregroundColor(issues > 0 ? opsOrange : Glass.green)
                            Text(issues > 0 ? "隐私安全状态需关注" : "隐私安全状态良好")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(issues > 0 ? opsOrange : Glass.green)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor((issues > 0 ? opsOrange : Glass.green).opacity(0.8))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(issues > 0 ? Color(hex: 0x3A2C18, alpha: 0.95) : Color(hex: 0x1E3326, alpha: 0.95))
                        .cornerRadius(12)
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                    }
                    .buttonStyle(PlainButtonStyle())

                    LazyVGrid(columns: quickColumns, spacing: 6) {
                        QuickChip(label: "退出远控", icon: "power", danger: true) { confirmExit = true }
                        QuickChip(label: "旋转屏幕", icon: "rotate.right") { ops.onRotate() }
                        QuickChip(label: "声音", icon: "speaker.wave.2.fill", active: ops.speakerOn) {
                            ops.speakerOn.toggle()
                            ops.onSpeaker(ops.speakerOn)
                            ops.toast(ops.speakerOn ? "已开启被控端声音" : "已关闭被控端声音")
                        }
                        QuickChip(label: "仅观看", icon: "eye", active: ops.viewOnly) {
                            ops.viewOnly.toggle()
                            ops.engine.viewOnly = ops.viewOnly
                            SessionPrefs.viewOnly = ops.viewOnly
                            ops.toast(ops.viewOnly ? "仅观看已开启，可双指缩放、单指移动画面" : "已关闭仅观看")
                        }
                        QuickChip(label: "小窗模式", icon: "pip") { ops.onPip() }
                        if ops.micQuickBar {
                            QuickChip(label: "麦克风", icon: "mic.fill", active: ops.micOn) {
                                ops.onMic(!ops.micOn)
                            }
                        }
                        if ops.fastSwitch {
                            QuickChip(label: "切换屏幕", icon: "arrow.left.arrow.right") {
                                guard !ops.engine.paused else { ops.toast("请先恢复远程画面"); return }
                                guard !ops.viewOnly else { ops.toast("关闭仅观看后才能切换屏幕"); return }
                                let list = ops.displays
                                if list.count <= 1 {
                                    ops.toast(list.isEmpty ? "尚未获取被控端显示器列表" : "被控端只有 1 个显示屏")
                                    ops.engine.requestDisplays()
                                } else {
                                    let current = list.firstIndex(where: { $0.index == ops.displayIndex }) ?? -1
                                    let next = list[(current + 1) % list.count].index
                                    ops.engine.setDisplay(index: next)
                                    ops.toast("正在切换到显示屏 " + String(next + 1))
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 10)

                    OpsGroupLabel("操作")
                    OpsCard {
                        OpsSwitchRow(title: "启用按键映射", sub: "画面左下角显示游戏键位（W/A/S/D/空格/Shift）", icon: "keyboard", isOn: $ops.keyMapping) { v in
                            SessionPrefs.keyMapping = v
                            ops.toast(v ? "已启用按键映射（默认方案 WASD）" : "已关闭按键映射")
                        }
                    }
                    OpsCard {
                        SegTabs(options: ["屏幕触控", "虚拟鼠标"], selected: ops.virtualMouse ? 1 : 0, onSelect: { next in
                            let pointer = next == 1
                            ops.virtualMouse = pointer
                            SessionPrefs.virtualMouse = pointer
                            SessionPrefs.tabletTouch = !pointer
                        })
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                        Text(ops.virtualMouse ? "滑动移指针，靠边带动画面，轻点左键，双指滚动" : "轻点定位，放大后单指拖动画面。快甩可滑行，轻按即停")
                            .font(.system(size: 12))
                            .foregroundColor(Glass.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                        if !ops.virtualMouse {
                            OpsDivider()
                            OpsSwitchRow(title: "智能鼠标", sub: "原始比例下，滑动滚动页面，长按后拖动框选。关闭后按下即拖动", isOn: $ops.smartMouse) { v in
                                SessionPrefs.smartMouse = v
                            }
                        }
                        OpsDivider()
                        OpsSwitchRow(title: "单手滚轮", sub: "拖中心移动指针，靠近边缘时画面跟随", isOn: $ops.showWheel) { v in
                            SessionPrefs.showWheel = v
                        }
                        OpsDivider()
                        OpsSwitchRow(title: "显示鼠标按键", sub: "在画面右侧显示左键、中键和右键", isOn: $ops.showMouseButtons) { v in
                            SessionPrefs.showMouseButtons = v
                        }
                    }
                    .padding(.top, 10)

                    OpsGroupLabel("设置")
                    OpsCard {
                        OpsRow(title: "画质", value: "\(ops.fps)帧 · \(SessionBitrates.label(ops.kbps))M", icon: "sparkles.rectangle.stack", action: { ops.open("quality") })
                        OpsDivider()
                        OpsRow(title: "屏幕", value: "显示屏 \(ops.displayIndex + 1)", icon: "display", action: { ops.open("display") })
                        OpsDivider()
                        OpsRow(title: "音频与外设", value: ops.speakerOn ? "声音已开" : "静音", icon: "speaker.wave.2", action: { ops.open("periph") })
                        OpsDivider()
                        OpsRow(title: "更多", icon: "ellipsis", action: { ops.open("more") })
                        OpsDivider()
                        OpsRow(title: "工具", icon: "wrench.and.screwdriver", action: { ops.open("tools") })
                        OpsDivider()
                        OpsRow(title: "安全", value: ops.privacyIssues() > 0 ? "\(ops.privacyIssues()) 项建议" : "已加固", icon: "lock.shield", action: { ops.open("security") })
                        OpsDivider()
                        OpsRow(title: "系统快捷操作", value: "锁屏 / 重启 / 关机", icon: "memorychip", action: { ops.open("system") })
                    }
                    Spacer(minLength: 24)
                }
            }
        }
        .background(Glass.bg)
        .overlay {
            if confirmExit {
                ConfirmSheet(title: "退出远程控制？", message: "退出后将断开与被控端的连接，返回设备列表。", confirmText: "退出远控", danger: true,
                             onConfirm: { confirmExit = false; ops.onExit() }, onDismiss: { confirmExit = false })
            }
        }
    }
}

// MARK: - 图3 系统快捷操作

struct SystemActionsPage: View {
    @ObservedObject var ops: OpsState
    let onBack: () -> Void
    @State private var confirmAction: Int = 0 // 1=重启 2=关机

    var body: some View {
        VStack(spacing: 0) {
            OpsPageHeader(title: "系统快捷操作", onBack: onBack)
            ScrollView {
                VStack(spacing: 0) {
                    OpsGroupLabel("电源与锁定")
                    OpsCard {
                        OpsRow(title: "锁定桌面", sub: "立即锁定被控端 Windows 桌面（Win+L）", icon: "lock.fill", action: {
                            ops.engine.systemAction(Msg.sysLock)
                            ops.toast("已发送「锁定桌面」到被控端")
                        })
                        OpsDivider()
                        OpsRow(title: "重启电脑", sub: "被控端立即重启（会中断当前会话）", icon: "arrow.clockwise", danger: true, action: { confirmAction = 1 })
                        OpsDivider()
                        OpsRow(title: "关机", sub: "被控端立即关机（会中断当前会话）", icon: "power", danger: true, action: { confirmAction = 2 })
                    }
                    OpsGroupLabel("任务管理")
                    OpsCard {
                        OpsRow(title: "任务管理器", sub: "在被控端打开任务管理器（Ctrl+Shift+Esc）", icon: "memorychip", action: {
                            Keys.sendCtrlShiftEsc(ops.engine)
                            ops.toast("已发送 Ctrl+Shift+Esc：被控端任务管理器")
                        })
                    }
                    Text("说明：重启 / 关机由被控端直接执行系统命令，操作前需二次确认；锁定桌面与任务管理器为即时操作。")
                        .font(.system(size: 12))
                        .foregroundColor(Glass.muted)
                        .lineSpacing(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.top, 16)
                    Spacer(minLength: 24)
                }
            }
        }
        .background(Glass.bg)
        .overlay {
            if confirmAction != 0 {
                let isReboot = confirmAction == 1
                ConfirmSheet(
                    title: isReboot ? "确认重启被控端电脑？" : "确认关闭被控端电脑？",
                    message: isReboot ? "被控端将立即重启，当前远程会话会中断，未保存的工作可能丢失。" : "被控端将立即关机，当前远程会话会中断，未保存的工作可能丢失。",
                    confirmText: isReboot ? "确认重启" : "确认关机",
                    danger: true,
                    onConfirm: {
                        ops.engine.systemAction(isReboot ? Msg.sysReboot : Msg.sysShutdown)
                        ops.toast(isReboot ? "已发送「重启电脑」" : "已发送「关机」")
                        confirmAction = 0
                    },
                    onDismiss: { confirmAction = 0 }
                )
            }
        }
    }
}

// MARK: - 图4 更多

struct MorePage: View {
    @ObservedObject var ops: OpsState
    let stats: SessionStats
    let onBack: () -> Void
    @State private var showAutoHide = false
    private let autoHideValues = [0, 3, 5, 10]

    var body: some View {
        VStack(spacing: 0) {
            OpsPageHeader(title: "更多", onBack: onBack)
            ScrollView {
                VStack(spacing: 0) {
                    OpsGroupLabel("连接与显示")
                    OpsCard {
                        OpsSwitchRow(title: "同步电脑剪贴板", sub: "接收新复制的文字。仅观看或退到后台时暂停", isOn: $ops.clipboardEnabled) { v in
                            SessionPrefs.clipboardEnabled = v
                        }
                        OpsDivider()
                        OpsRow(title: "网络状态", value: "\(stats.rttMs) ms", icon: "wifi", action: { ops.open("netstat") })
                        OpsDivider()
                        OpsRow(title: "顶部信息", value: ops.autoHide == 0 ? "常驻" : "\(ops.autoHide) 秒后隐藏", icon: "rectangle.compress.vertical", action: { showAutoHide = true })
                    }
                    OpsGroupLabel("操控")
                    OpsCard {
                        OpsRow(title: "操控指南", sub: "触控手势与虚拟鼠标说明", icon: "info.circle", action: { ops.open("guide") })
                    }
                    Spacer(minLength: 24)
                }
            }
        }
        .background(Glass.bg)
        .overlay {
            if showAutoHide {
                ChoiceSheet(
                    title: "自动隐藏顶部信息",
                    options: [("不隐藏", "顶部设备信息常驻显示"), ("3 秒", "3 秒后自动隐藏顶部信息"), ("5 秒", "5 秒后自动隐藏顶部信息"), ("10 秒", "10 秒后自动隐藏顶部信息")],
                    selected: autoHideValues.firstIndex(of: ops.autoHide) ?? 0,
                    onSelect: { i in
                        showAutoHide = false
                        ops.autoHide = autoHideValues[i]
                        SessionPrefs.autoHideToolbar = ops.autoHide
                        ops.toast(ops.autoHide == 0 ? "顶部信息将常驻显示" : "\(ops.autoHide) 秒后自动隐藏顶部信息")
                    },
                    onDismiss: { showAutoHide = false }
                )
            }
        }
    }
}

// MARK: - 图5 工具

struct ToolsPage: View {
    @ObservedObject var ops: OpsState
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            OpsPageHeader(title: "工具", onBack: onBack)
            ScrollView {
                VStack(spacing: 0) {
                    OpsGroupLabel("文件与窗口")
                    OpsCard {
                        OpsRow(title: "文件传输", sub: "发送照片/文件、浏览并下载被控端文件（PC 端保存至「下载\\GVRC 接收」）", icon: "folder", action: {
                            ops.onPickFile()
                        })
                        OpsDivider()
                        OpsRow(title: "小窗模式", sub: "把远程画面缩为悬浮小窗（画中画）", icon: "pip", action: {
                            ops.panel = ""
                            ops.onPip()
                        })
                    }
                    Spacer(minLength: 24)
                }
            }
        }
        .background(Glass.bg)
    }
}

// MARK: - 图6 安全

struct SecurityPage: View {
    @ObservedObject var ops: OpsState
    let onBack: () -> Void
    @State private var showPrivacy = false
    @State private var showPassEditor = false
    @State private var confirmUnlock = false
    @State private var legacy = SessionPrefs.hasLegacyPassword
    @State private var passDraft = ""
    @State private var passError: String?
    @FocusState private var passwordFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            OpsPageHeader(title: "安全", onBack: onBack)
            ScrollView {
                VStack(spacing: 0) {
                    OpsGroupLabel("被控端安全")
                    OpsCard {
                        OpsSwitchRow(title: ops.passwordDevice.isEmpty ? "本次临时使用开机密码" : "记住这台电脑的开机密码",
                                     sub: ops.passwordDevice.isEmpty ? "电脑端未提供设备标识，断开后即清除" : "按设备保存在本机，关闭即删除",
                                     isOn: Binding(get: { ops.autoUnlock }, set: { _ in })) { on in
                            if on {
                                passDraft = ""
                                passError = nil
                                showPassEditor = true
                            } else {
                                ops.toast(ops.saveUnlock("") ? "已清除这台电脑的开机密码" : "清除失败，请重试")
                            }
                        }
                        if ops.autoUnlock {
                            OpsDivider()
                            OpsRow(title: "解锁被控端", sub: "仅在确认电脑和网络可信时使用", icon: "lock.open",
                                   action: { confirmUnlock = true })
                            OpsDivider()
                            OpsRow(title: "更新本机记住的密码", sub: "不会修改 Windows 密码", action: {
                                passDraft = ""
                                passError = nil
                                showPassEditor = true
                            })
                        }
                        if legacy {
                            OpsDivider()
                            OpsRow(title: "清除旧版未绑定的密码", sub: "旧版记录无法确定所属电脑，已停用", action: {
                                SessionPrefs.forgetLegacyPassword()
                                legacy = false
                                ops.toast("已清除旧版记录")
                            })
                        }
                    }
                    Text("密码仅保存在本机，不会自动发送；只有被控端处于锁屏/登录界面（Winlogon）且你主动点「解锁被控端」时才会把密码注入登录框。微软账户 PIN 登录需在被控端手动输入 PIN。")
                        .font(.system(size: 11))
                        .foregroundColor(Glass.muted)
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.top, 6)
                    OpsGroupLabel("远程期间")
                    OpsCard {
                        OpsSwitchRow(title: "远程结束后，被控端锁屏", sub: "任一控制端请求后，最后一路退出时锁屏", isOn: $ops.lockOnEnd) { v in
                            SessionPrefs.lockOnEnd = v
                            ops.engine.hostConfig(key: Msg.cfgLockOnEnd, value: v)
                            ops.toast(v ? "已开启：远程结束后锁屏被控端" : "已撤销本机的锁屏请求")
                        }
                        OpsDivider()
                        OpsSwitchRow(title: "被控端静音运行", sub: "仅本次连接。新版电脑端在所有静音请求结束后恢复原状态", isOn: $ops.muteHost) { v in
                            ops.engine.hostConfig(key: Msg.cfgMute, value: v)
                            ops.toast(v ? "已请求电脑静音" : "已撤销本机的静音请求")
                        }
                        OpsDivider()
                        OpsRow(title: "暂停远程画面", value: ops.privacy ? "本机已请求" : "未请求", icon: "lock.shield", action: { showPrivacy = true })
                    }
                    Spacer(minLength: 24)
                }
            }
        }
        .background(Glass.bg)
        .overlay {
            if showPrivacy {
                ChoiceSheet(
                    title: "暂停远程画面",
                    options: [("正常传输", "显示电脑发送的实时画面"), ("暂停传输", "暂停所有观看端的视频，电脑本机屏幕仍正常显示。仅对当前连接生效")],
                    selected: ops.privacy ? 1 : 0,
                    onSelect: { i in
                        showPrivacy = false
                        ops.privacy = i == 1
                        ops.engine.hostConfig(key: Msg.cfgPrivacy, value: ops.privacy)
                        if ops.privacy { ops.panel = "" }
                        ops.toast(ops.privacy ? "已请求暂停所有观看端的画面" : "已请求恢复画面")
                    },
                    onDismiss: { showPrivacy = false }
                )
            }
            if confirmUnlock {
                ConfirmSheet(title: "向当前电脑发送开机密码？",
                             message: "仅在受信任的网络中操作。请确认电脑是「" + ops.currentDeviceName + "」。",
                             confirmText: "确认发送", danger: true, onConfirm: {
                    confirmUnlock = false
                    guard let value = ops.promptedPassword(), !value.isEmpty else {
                        ops.toast("当前设备没有可用的密码，请重新录入")
                        return
                    }
                    guard !ops.engine.paused else { ops.toast("请先恢复远程画面"); return }
                    ops.engine.sendAutoUnlock(value)
                    ops.toast("已请求解锁，等待电脑回应")
                }, onDismiss: { confirmUnlock = false })
            }
        }
        // 会话画布忽略键盘安全区，独立输入页跟随系统键盘调整，不改变远程画面位置。
        .sheet(isPresented: $showPassEditor, onDismiss: clearPassDraft) {
            passwordEditor
        }
    }

    private func clearPassDraft() {
        passwordFocused = false
        passDraft = ""
        passError = nil
    }

    private func savePassDraft() {
        if passDraft.isEmpty { passError = "密码不能为空"; return }
        if passDraft.count < 4 { passError = "密码至少 4 位"; return }
        if passDraft.utf16.count > 256 { passError = "密码过长"; return }
        guard ops.saveUnlock(passDraft) else { passError = "未能保存，请检查连接和系统存储"; return }
        passDraft = ""
        ops.toast(ops.passwordDevice.isEmpty ? "仅本次连接可用" : "已保存到本机")
        showPassEditor = false
    }

    private var passwordEditor: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text(passError ?? "开机密码")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(passError == nil ? Glass.ink : Glass.red)
                    SecureField(passwordFocused ? "" : "请输入开机密码", text: $passDraft)
                        .focused($passwordFocused)
                        .accessibilityLabel("开机密码")
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .foregroundColor(Glass.ink).tint(.white)
                        .submitLabel(.done)
                        .onSubmit { passwordFocused = false }
                        .onChange(of: passDraft) { _ in passError = nil }
                        .padding(.horizontal, 14).frame(height: 48)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Glass.field))
                        .overlay(RoundedRectangle(cornerRadius: 12)
                            .stroke(passwordFocused ? Glass.accent : Glass.border, lineWidth: 1.5)
                            .allowsHitTesting(false))
                        .contentShape(Rectangle())
                        .onTapGesture { passwordFocused = true }
                    Text(ops.passwordDevice.isEmpty ? "只保留到本次连接结束，不会自动发送" : "仅保存到本机，向当前电脑发送前须确认")
                        .font(.system(size: 13)).foregroundColor(Glass.muted)
                }
                .padding(16).frame(maxWidth: 580)
                .frame(maxWidth: .infinity)
            }
            .background(Glass.bg.ignoresSafeArea())
            .navigationTitle("录入被控端开机密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { clearPassDraft(); showPassEditor = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定", action: savePassDraft).disabled(passDraft.isEmpty)
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
        .tint(Glass.accent)
    }
}

// MARK: - 图7 外设

struct PeripheralsPage: View {
    @ObservedObject var ops: OpsState
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            OpsPageHeader(title: "音频与外设", onBack: onBack)
            ScrollView {
                VStack(spacing: 0) {
                    OpsGroupLabel("音频")
                    OpsCard {
                        OpsSwitchRow(title: "被控端声音", sub: "开启后播放被控端声音（GVA1 48kHz 立体声）", isOn: $ops.speakerOn) { v in
                            ops.onSpeaker(v)
                            ops.toast(v ? "已开启被控端声音" : "已关闭被控端声音")
                        }
                        OpsDivider()
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("播放音量").font(.system(size: 15, weight: .medium)).foregroundColor(Glass.ink)
                                Spacer(minLength: 0)
                                Text("\(Int(ops.audioVolume * 100))%").font(.system(size: 13)).foregroundColor(Glass.muted)
                            }
                            Slider(value: $ops.audioVolume, in: 0...1, step: 0.05) { _ in
                                ops.onVolume(ops.audioVolume)
                            }
                            .accentColor(Glass.accent)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        OpsDivider()
                        OpsSwitchRow(title: "麦克风", sub: "仅本次连接使用，切换电脑或退到后台时关闭", isOn: $ops.micOn) { v in
                            ops.onMic(v)
                        }
                        OpsDivider()
                        OpsSwitchRow(title: "在【操作】顶部快捷栏显示", sub: "开启后可在【操作】顶部快捷栏快速使用麦克风", isOn: $ops.micQuickBar) { v in
                            SessionPrefs.micQuickBar = v
                            ops.toast(v ? "已在操作顶部快捷栏显示麦克风" : "已从快捷栏移除麦克风")
                        }
                    }
                    Spacer(minLength: 24)
                }
            }
        }
        .background(Glass.bg)
    }
}

// MARK: - 图8/9 屏幕

struct DisplayPage: View {
    @ObservedObject var ops: OpsState
    let onBack: () -> Void

    var body: some View {
        let active = ops.displays.first(where: { $0.index == ops.displayIndex }) ?? ops.displays.first
        VStack(spacing: 0) {
            OpsPageHeader(title: "屏幕", onBack: onBack)
            ScrollView {
                VStack(spacing: 0) {
                    OpsGroupLabel("被控端显示屏")
                    OpsCard {
                        if ops.displays.isEmpty {
                            OpsRow(title: "正在读取显示屏…", sub: "主机未响应显示器列表时，请确认主机为 0.4.5 及以上版本", action: { ops.engine.requestDisplays() })
                        } else {
                            ForEach(Array(ops.displays.enumerated()), id: \.element.id) { idx, d in
                                Button(action: {
                                    guard !ops.engine.paused else { ops.toast("请先恢复远程画面"); return }
                                    guard !ops.viewOnly else { ops.toast("关闭仅观看后才能切换屏幕"); return }
                                    guard d.index != ops.displayIndex else { return }
                                    ops.engine.setDisplay(index: d.index)
                                    ops.toast("正在切换到显示屏 " + String(d.index + 1))
                                }) {
                                    HStack(spacing: 10) {
                                        ZStack {
                                            Circle().stroke(d.index == ops.displayIndex ? Glass.accent : Glass.chevron, lineWidth: 2).frame(width: 18, height: 18)
                                            if d.index == ops.displayIndex {
                                                Circle().fill(Glass.accent).frame(width: 9, height: 9)
                                            }
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("显示屏 \(d.index + 1) (\(d.name))")
                                                .font(.system(size: 15, weight: .medium))
                                                .foregroundColor(Glass.ink)
                                            Text("\(d.w) × \(d.h)" + (d.primary ? " · 主屏" : "") + (d.active ? " · 当前采集" : ""))
                                                .font(.system(size: 12))
                                                .foregroundColor(Glass.muted)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 13)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(PlainButtonStyle())
                                if idx < ops.displays.count - 1 { OpsDivider() }
                            }
                        }
                        OpsDivider()
                        OpsRow(title: "刷新列表", sub: "重新向被控端请求显示器枚举", icon: "wifi", action: { ops.engine.requestDisplays() })
                    }
                    OpsGroupLabel("显示参数")
                    OpsCard {
                        HStack {
                            Text("分辨率").font(.system(size: 15, weight: .medium)).foregroundColor(Glass.ink)
                            Spacer(minLength: 0)
                            Text(active != nil ? "\(active!.w) × \(active!.h)" : "—").font(.system(size: 14)).foregroundColor(Glass.muted)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 12)
                        OpsDivider()
                        HStack {
                            Text("缩放").font(.system(size: 15, weight: .medium)).foregroundColor(Glass.ink)
                            Spacer(minLength: 0)
                            Text("由被控端 Windows 显示设置决定").font(.system(size: 12)).foregroundColor(Glass.muted)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 12)
                    }
                    OpsGroupLabel("快捷与适配")
                    OpsCard {
                        OpsSwitchRow(title: "快速切换屏幕", sub: "开启后可在【操作】顶部快捷栏快速切换下一个屏幕", isOn: $ops.fastSwitch) { v in
                            SessionPrefs.fastSwitchScreen = v
                            if v { ops.engine.requestDisplays() }
                            ops.toast(v ? "已开启：操作顶部快捷栏出现「切换屏幕」" : "已关闭快速切换屏幕")
                        }
                        OpsDivider()
                        OpsSwitchRow(title: "自适应防遮挡", sub: "开启后，跟随当前显示屏分辨率的画面将会避开摄像头等遮挡区域", isOn: $ops.adaptiveSafe) { v in
                            SessionPrefs.adaptiveSafe = v
                            ops.toast(v ? "已开启自适应防遮挡：画面下移避开屏幕顶部遮挡区" : "已关闭自适应防遮挡")
                        }
                    }
                    Spacer(minLength: 24)
                }
            }
        }
        .background(Glass.bg)
    }
}

// MARK: - 图10 画质

// The two low-bandwidth profiles must also be representable by the manual slider.
enum SessionBitrates {
    static let regular = Array(stride(from: 1000, through: 30000, by: 500))
    static let relay = (regular + [700, 1050]).sorted()

    static func position(_ rates: [Int], value: Int) -> Int {
        rates.indices.min { abs(rates[$0] - value) < abs(rates[$1] - value) } ?? 0
    }

    static func label(_ kbps: Int) -> String {
        if kbps % 1000 == 0 { return String(kbps / 1000) }
        var fraction = String(1000 + kbps % 1000).dropFirst()
        while fraction.last == "0" { fraction = fraction.dropLast() }
        return "\(kbps / 1000).\(fraction)"
    }
}

struct NetworkQualityHint: View {
    @ObservedObject var ops: OpsState
    let rate: Int
    let top: CGFloat
    let onOpen: () -> Void
    @State private var open = false
    @State private var mute = false

    private func answer(_ accept: Bool) {
        guard ops.qualityHints, ops.engine.qualityHint == rate, ops.engine.state == .connected,
              !ops.engine.paused, ops.panel.isEmpty else { return }
        if accept {
            ops.selectVideo(fps: ops.fps, kbps: rate)
            ops.toast("已固定为 \(SessionBitrates.label(rate)) Mbps")
        } else {
            ops.engine.dismissQualityHint()
        }
        if mute { ops.enableQualityHints(false) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if open {
                VStack(alignment: .leading, spacing: 5) {
                    Text("网络持续波动").font(.system(size: 16, weight: .semibold))
                    Text("建议从 \(SessionBitrates.label(ops.kbps)) 降至 \(SessionBitrates.label(rate)) Mbps，保留 \(ops.fps) 帧目标。切换后会记住新画质。")
                        .font(.system(size: 13)).foregroundColor(.white.opacity(0.82)).fixedSize(horizontal: false, vertical: true)
                    Button { mute.toggle() } label: {
                        Label("下次不再提醒", systemImage: mute ? "checkmark.square.fill" : "square")
                            .frame(minHeight: 40)
                    }
                    .accessibilityValue(mute ? "已勾选" : "未勾选")
                    HStack(spacing: 18) {
                        Spacer(minLength: 0)
                        Button("保持当前") { answer(false) }.frame(minHeight: 44)
                        Button("切换到 \(SessionBitrates.label(rate))M") { answer(true) }
                            .foregroundColor(Color(hex: 0xBDB3FF)).frame(minHeight: 44)
                    }
                }
                .font(.system(size: 14, weight: .medium)).foregroundColor(.white)
                .padding(.horizontal, 16).padding(.vertical, 10).frame(maxWidth: 340)
                .background(Color(hex: 0x1B1B25, alpha: 0.97))
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .contentShape(Rectangle()).onTapGesture { }
            } else {
                Button {
                    onOpen()
                    open = true
                } label: {
                    Text("网络波动 · 查看建议  ›").font(.system(size: 13, weight: .medium))
                        .foregroundColor(Color(hex: 0xFFE0A0))
                        .padding(.horizontal, 16).frame(minHeight: 44)
                        .background(Color(hex: 0x252331, alpha: 0.94)).clipShape(Capsule())
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.top, top)
        .buttonStyle(PlainButtonStyle())
    }
}

struct QualityPage: View {
    @ObservedObject var ops: OpsState
    let onBack: () -> Void
    @State private var draft: Int?
    private let presets: [(String, Int)] = [
        ("省流 1.5M", 1500), ("流畅 4M", 4000), ("均衡 8M", 8000),
        ("高清 12M", 12000), ("超清 20M", 20000), ("原画 30M", 30000)
    ]

    private var rate: Int { draft ?? ops.kbps }
    private var rateLabel: String {
        SessionBitrates.label(rate)
    }
    private var preset: String {
        presets.first { $0.1 == ops.kbps }?.0 ?? ""
    }

    private func apply(fps: Int, kbps: Int) {
        draft = nil
        ops.selectVideo(fps: fps, kbps: kbps)
    }

    private var customSlider: some View {
        let rates = SessionBitrates.relay
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("码率").font(.system(size: 13)).foregroundColor(Glass.ink)
                Spacer(minLength: 8)
                Text("\(rateLabel) Mbps").font(.system(size: 13, weight: .semibold)).foregroundColor(Glass.ink)
            }
            Slider(value: Binding(
                get: { Double(SessionBitrates.position(rates, value: rate)) },
                set: { draft = rates[max(0, min(rates.count - 1, Int($0.rounded())))] }
            ), in: 0...Double(rates.count - 1), step: 1, onEditingChanged: { editing in
                guard !editing, let value = draft else { return }
                draft = nil
                guard value != ops.kbps else { return }
                apply(fps: ops.fps, kbps: value)
            })
            .accentColor(Glass.accent)
            .accessibilityLabel("码率")
            .accessibilityValue("\(rateLabel) Mbps")
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("固定画质 · 目标 \(ops.fps) 帧 / \(rateLabel) Mbps")
                .font(.system(size: 13)).foregroundColor(Glass.ink)
            QualityGrid(items: [15, 20, 24, 30, 60, 90, 144].map { "\($0) 帧" },
                        selected: "\(ops.fps) 帧", shortLabels: true, onSelect: { label in
                guard let part = label.split(separator: " ").first, let f = Int(part) else { return }
                apply(fps: f, kbps: ops.kbps)
            })
            SegTabs(options: ["预设画质", "自定义码率"], selected: ops.customBitrate ? 1 : 0, onSelect: { i in
                draft = nil
                ops.customBitrate = i == 1
                SessionPrefs.customBitrate = ops.customBitrate
            })
            if ops.customBitrate {
                customSlider
            } else {
                QualityGrid(items: presets.map { $0.0 }, selected: preset, shortLabels: false, onSelect: { label in
                    guard let k = presets.first(where: { $0.0 == label })?.1 else { return }
                    apply(fps: ops.fps, kbps: k)
                })
            }
            let mb = Int((Double(rate) * 60 / 8 / 1000).rounded())
            Text("约 \(mb) MB/分钟 · 已保存在本机，重连和切换电脑沿用")
                .font(.system(size: 12)).foregroundColor(Glass.muted)
            Button {
                ops.enableQualityHints(!ops.qualityHints)
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("网络波动提醒").font(.system(size: 15, weight: .medium)).foregroundColor(Glass.ink)
                        Text("仅在持续卡顿时建议降低码率，由你确认后切换")
                            .font(.system(size: 12)).foregroundColor(Glass.muted).multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 4)
                    Toggle("", isOn: .constant(ops.qualityHints))
                        .labelsHidden().toggleStyle(SwitchToggleStyle(tint: Glass.accent))
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .padding(.vertical, 6).contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle()).accessibilityValue(ops.qualityHints ? "开" : "关")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
    }

    var body: some View {
        VStack(spacing: 0) {
            OpsPageHeader(title: "画质", onBack: onBack)
            ScrollView {
                VStack(spacing: 0) {
                    OpsGroupLabel("帧率与画面")
                    OpsCard { options }
                    Spacer(minLength: 24)
                }
            }
        }
        .background(Glass.bg)
    }
}

// MARK: - 操控指南 / 网络状态

struct GuidePage: View {
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            OpsPageHeader(title: "操控指南", onBack: onBack)
            ScrollView {
                VStack(spacing: 0) {
                    OpsGroupLabel("单手操作")
                    OpsCard {
                OpsRow(title: "显示顶部信息", sub: "底部按钮常驻。点「操作」可调出顶部设备信息和画质按钮。")
                OpsRow(title: "单手滚轮", sub: "展开时箭头优先出现在圆盘左上方。拖中心点或在画面上滑动，圆盘不动。滑动先移动指针。靠近屏幕边缘时，画面才会跟着走。往回滑，指针立刻离开边缘。拖上方把手可移圆盘。两侧是左右键，按住左键可拖选。外圈顺时针下滚，逆时针上滚。轻点中心或外侧收起。")
                        OpsDivider()
                        OpsRow(title: "键盘贴边", sub: "打开键盘时画面自动贴近面板。手动拖动后保留你选的位置")
                    }
                    OpsGroupLabel("屏幕触控（平板触控模式）")
                    OpsCard {
                        OpsRow(title: "单指轻点", sub: "在被控端对应位置单击左键")
                        OpsDivider()
                        OpsRow(title: "按住目标，另一指轻点", sub: "在第一指按住的位置单击右键，第二指可点画面任意处")
                        OpsDivider()
                        OpsRow(title: "单指长按", sub: "轻震后可以拖动。触屏模式原地松手为右键，也可按住时用另一指轻点")
                        OpsDivider()
                        OpsRow(title: "单指滑动", sub: "原始比例下滚动页面，左右滑动可横向滚动表格")
                        OpsDivider()
                        OpsRow(title: "放大后单指拖动", sub: "慢拖可为键盘留空，快甩后轻按可停。点「操作」里的「画面复位」回到原位")
                        OpsDivider()
                        OpsRow(title: "长按后拖动", sub: "轻震后不松手直接拖动，可框选文字或移动窗口。虚拟鼠标从箭头处开始拖动")
                        OpsDivider()
                        OpsRow(title: "双指捏合", sub: "缩放 1× 到 8×，放大后单指移动画面")
                        OpsDivider()
                        OpsRow(title: "双指平行滑动", sub: "上下或左右滚动页面。要缩放时先抬手，再捏合")
                    }
                    OpsGroupLabel("虚拟鼠标")
                    OpsCard {
                        OpsRow(title: "单指滑动", sub: "按触控板方式移动被控端指针")
                        OpsDivider()
                        OpsRow(title: "单指轻点", sub: "左键单击")
                        OpsDivider()
                        OpsRow(title: "双指轻点", sub: "右键单击")
                        OpsDivider()
                        OpsRow(title: "双指滑动", sub: "滚轮")
                    }
                    OpsGroupLabel("键盘")
                    OpsCard {
                        OpsRow(title: "底部「键盘」", sub: "默认直接输入，中文选词后上屏。可切到快捷键或电脑键盘")
                        OpsDivider()
                        OpsRow(title: "底部「展示所有窗口」", sub: "向被控端发送 Win+Tab 任务视图快捷键（与 Windows 一致）")
                        OpsDivider()
                        OpsRow(title: "底部「操作」", sub: "顶部快捷栏与画质、屏幕、外设、安全、工具等入口")
                    }
                    Spacer(minLength: 24)
                }
            }
        }
        .background(Glass.bg)
    }
}

struct NetStatusPage: View {
    let stats: SessionStats
    let isCloudRelay: Bool
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            OpsPageHeader(title: "网络状态", onBack: onBack)
            ScrollView {
                VStack(spacing: 0) {
                    OpsGroupLabel("实时数据")
                    OpsCard {
                        OpsRow(title: "延迟 (RTT)", value: "\(stats.rttMs) ms")
                        OpsDivider()
                        OpsRow(title: "接收帧率", value: "\(stats.rxFps) fps")
                        OpsDivider()
                        OpsRow(title: "本地排队与提交", value: stats.localSubmitMs.map { "\($0) ms" } ?? "—")
                        OpsDivider()
                        OpsRow(title: "接收码率", value: String(format: "%.2f Mbps", Double(stats.rxKbps) / 1000.0))
                        OpsDivider()
                        OpsRow(title: "丢帧", value: "\(stats.lost) 帧")
                        OpsDivider()
                        OpsRow(title: "主机编码", value: stats.hostFps > 0 ? String(format: "%d fps · %.2f Mbps", stats.hostFps, Double(stats.hostKbps) / 1000.0) : "—")
                        OpsDivider()
                        OpsRow(title: "媒体通道", value: isCloudRelay ? (stats.mediaOk ? "云端中继 · 已连接" : "云端中继 · 等待画面") : (stats.mediaOk ? "UDP 已绑定" : "等待绑定"))
                        OpsDivider()
                        OpsRow(title: "画面尺寸", value: stats.videoW > 0 ? "\(stats.videoW) × \(stats.videoH)" : "—")
                    }
                    Text("RTT 是控制通道的往返时间。本地耗时从收到完整帧算到提交给系统，不含系统解码和屏幕刷新。卡顿时可在画质中选择自动。")
                        .font(.system(size: 12))
                        .foregroundColor(Glass.muted)
                        .lineSpacing(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                    Spacer(minLength: 24)
                }
            }
        }
        .background(Glass.bg)
    }
}

// MARK: - 图17 展开所有窗口（桌面分页 + 窗口网格）

struct WindowsPage: View {
    @ObservedObject var ops: OpsState
    let windows: [HostWindow]?
    let onRefresh: () -> Void
    let onSwitch: (HostWindow) -> Void
    let onBack: () -> Void
    @State private var desktop = 0

    private let cols = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(Glass.ink)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(0..<3, id: \.self) { i in
                            let sel = desktop == i
                            Button(action: {
                                let delta = i - desktop
                                if delta != 0 {
                                    for _ in 0..<abs(delta) {
                                        Keys.ctrlWinArrow(ops.engine, right: delta > 0)
                                    }
                                }
                                desktop = i
                                ops.toast("已切换到虚拟桌面 \(i + 1)")
                            }) {
                                Text("桌面 \(i + 1)")
                                    .font(.system(size: 13, weight: sel ? .semibold : .regular))
                                    .foregroundColor(sel ? .white : Glass.ink)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(sel ? Glass.accent : Glass.field)
                                    .cornerRadius(9)
                            }
                            .buttonStyle(PlainButtonStyle())
                        }
                        Button(action: {
                            Keys.ctrlWinD(ops.engine)
                            ops.toast("已发送 Win+Ctrl+D：被控端新建虚拟桌面")
                        }) {
                            HStack(spacing: 3) {
                                Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).foregroundColor(Glass.ink)
                                Text("新建桌面").font(.system(size: 13)).foregroundColor(Glass.ink)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Glass.field)
                            .cornerRadius(9)
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                }
                Button(action: onRefresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Glass.ink)
                        .frame(width: 34, height: 34)
                        .background(Glass.field)
                        .clipShape(Circle())
                }
                .buttonStyle(PlainButtonStyle())
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Glass.card)

            if let list = windows {
                if list.isEmpty {
                    Text("被控端当前没有可切换的窗口")
                        .font(.system(size: 13))
                        .foregroundColor(Glass.muted)
                        .padding(.vertical, 40)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            LazyVGrid(columns: cols, spacing: 8) {
                                ForEach(list) { w in
                                    Button(action: { onSwitch(w) }) {
                                        VStack(alignment: .leading, spacing: 6) {
                                            ZStack {
                                                RoundedRectangle(cornerRadius: 8).fill(Glass.accentSoft).frame(height: 52)
                                                Image(systemName: "desktopcomputer")
                                                    .font(.system(size: 20))
                                                    .foregroundColor(Glass.accent)
                                            }
                                            Text(w.title.isEmpty ? "未命名窗口" : w.title)
                                                .font(.system(size: 12))
                                                .foregroundColor(Glass.ink)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .padding(10)
                                        .frame(minHeight: 104, alignment: .top)
                                        .background(Glass.card)
                                        .cornerRadius(12)
                                    }
                                    .buttonStyle(PlainButtonStyle())
                                }
                            }
                            Text("点击窗口缩略图：把对应窗口切到被控端前台；桌面 1/2/3 通过 Win+Ctrl+←/→ 切换虚拟桌面。")
                                .font(.system(size: 11))
                                .foregroundColor(Glass.muted)
                                .lineSpacing(3)
                                .padding(.horizontal, 6)
                                .padding(.top, 4)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.8)
                    Text("正在读取被控端窗口…").font(.system(size: 13)).foregroundColor(Glass.muted)
                }
                .padding(.vertical, 40)
            }
            Spacer(minLength: 0)
        }
        .background(Glass.bg)
    }
}
