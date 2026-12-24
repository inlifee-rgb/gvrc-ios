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

/// 0.8.13：操作面板深色半透明玻璃配色（对齐 UU 半屏操作面板）；
/// 不透明度提高到 0.90/0.84，仍能透出远端画面轮廓，但背后文字不会再穿透与面板文字重合。
enum Glass {
    static let bg = Color(hex: 0x141416, alpha: 0.90)
    static let card = Color(hex: 0x2C2C30, alpha: 0.84)
    static let field = Color.white.opacity(0.10)
    static let border = Color.white.opacity(0.14)
    static let ink = Color.white
    static let muted = Color(hex: 0xB2B7C2)
    static let chevron = Color(hex: 0x9AA1B0)
    static let accent = Color(hex: 0x9C82FF)
    static let accentSoft = Color(hex: 0x8B6CFF, alpha: 0.24)
    static let green = Color(hex: 0x4ADE80)
    static let greenSoft = Color(hex: 0x22C55E, alpha: 0.20)
    static let red = Color(hex: 0xFF6B6B)
    static let redSoft = Color(hex: 0xF04438, alpha: 0.20)
}

/// 会话内面板与设置状态（由 SessionScreen 持有并传入各面板）。
final class OpsState: ObservableObject {
    let engine: SessionEngine
    var onExit: () -> Void = {}
    var onRotate: () -> Void = {}
    var onPip: () -> Void = {}
    var onPickFile: () -> Void = {}

    // 0.8.1：高频更新的轻量状态（非 @Published，不触发 SwiftUI 重绘，避免手势/拖动时卡顿）
    var lastNx: Float = 0.5
    var lastNy: Float = 0.5
    var lastActivityAt = Date()

    /// ""=无面板；ops/system/more/tools/security/periph/display/quality/guide/netstat/windows
    @Published var panel: String = ""
    @Published var scaleFill = false
    @Published var notice: String?
    @Published var displays: [HostDisplay] = []

    // 操作
    @Published var viewOnly = SessionPrefs.viewOnly
    @Published var tabletTouch = SessionPrefs.tabletTouch
    @Published var virtualMouse = SessionPrefs.virtualMouse
    @Published var showMouseButtons = SessionPrefs.showMouseButtons
    @Published var keyMapping = SessionPrefs.keyMapping

    // 更多
    @Published var autoHide = SessionPrefs.autoHideToolbar
    @Published var smartMouse = SessionPrefs.smartMouse

    // 工具 / 外设
    @Published var wowNotify = SessionPrefs.wowNotify
    @Published var micOn = SessionPrefs.micOn
    @Published var micQuickBar = SessionPrefs.micQuickBar
    @Published var gamepadId = SessionPrefs.gamepadId

    // 安全
    @Published var autoUnlock = SessionPrefs.autoUnlock
    @Published var autoUnlockPass = SessionPrefs.autoUnlockPass
    @Published var lockOnEnd = SessionPrefs.lockOnEnd
    @Published var muteHost = SessionPrefs.muteHost
    @Published var privacy = SessionPrefs.privacy

    // 屏幕
    @Published var fastSwitch = SessionPrefs.fastSwitchScreen
    @Published var adaptiveSafe = SessionPrefs.adaptiveSafe
    @Published var displayIndex = SessionPrefs.displayIndex

    // 画质
    @Published var fps = SessionPrefs.fps
    @Published var kbps = SessionPrefs.kbps
    @Published var customBitrate = SessionPrefs.customBitrate
    @Published var qualityPreset = SessionPrefs.qualityPreset
    @Published var colorMode = SessionPrefs.colorMode

    private var noticeWork: DispatchWorkItem?

    init(engine: SessionEngine) {
        self.engine = engine
    }

    func open(_ p: String) {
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

    /// 隐私安全需关注项数量（结束后锁屏未开 / 防窥未开 / 自动解锁已开但未录密码）。
    func privacyIssues() -> Int {
        var n = 0
        if !lockOnEnd { n += 1 }
        if !privacy { n += 1 }
        if autoUnlock && autoUnlockPass.isEmpty { n += 1 }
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
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(Glass.card)
        .cornerRadius(14)
        .padding(.horizontal, 14)
    }
}

private struct OpsGroupLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundColor(Glass.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 20)
            .padding(.top, 14)
            .padding(.bottom, 6)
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
            .padding(.horizontal, 12)
            .padding(.vertical, 13)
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
    @Binding var isOn: Bool
    var onChange: ((Bool) -> Void)? = nil

    var body: some View {
        HStack(spacing: 10) {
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
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
    }
}

/// 标题栏 `‹ 标题`（图3~图10 顶部样式）。
private struct OpsPageHeader: View {
    let title: String
    let onBack: () -> Void
    var body: some View {
        HStack(spacing: 2) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(Glass.ink)
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(Glass.ink)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(Glass.card)
    }
}

/// 分段选择（屏幕触控 / 鼠标指针；预设画质 / 自定义码率）。
private struct SegTabs: View {
    let options: [String]
    let selected: Int
    let onSelect: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { i in
                let sel = i == selected
                Button(action: { onSelect(i) }) {
                    Text(options[i])
                        .font(.system(size: 14, weight: sel ? .semibold : .regular))
                        .foregroundColor(sel ? Glass.accent : Glass.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(sel ? Glass.card : Color.clear)
                        .cornerRadius(8)
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
        .padding(3)
        .background(Glass.field)
        .cornerRadius(10)
    }
}

private struct ChipRow: View {
    struct Item: Identifiable {
        let label: String
        var badge: String? = nil
        var enabled: Bool = true
        var id: String { label }
    }
    let items: [Item]
    let selected: String
    let onSelect: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items) { item in
                    let sel = selected == item.label
                    Button(action: { if item.enabled { onSelect(item.label) } }) {
                        HStack(spacing: 4) {
                            Text(item.label)
                                .font(.system(size: 13, weight: sel ? .semibold : .regular))
                                .foregroundColor(sel ? .white : (item.enabled ? Glass.ink : Glass.muted))
                            if let b = item.badge {
                                Text(b)
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundColor(sel ? .white : vipGold)
                                    .padding(.horizontal, 3)
                                    .padding(.vertical, 1)
                                    .background(sel ? Color.white.opacity(0.2) : vipSoft)
                                    .cornerRadius(3)
                            }
                        }
                        .padding(.horizontal, 13)
                        .padding(.vertical, 9)
                        .background(sel ? Glass.accent : Glass.field)
                        .cornerRadius(10)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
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
        let bg: Color = active ? Glass.accent : (danger ? Glass.redSoft : Glass.field)
        let fg: Color = active ? .white : (danger ? Glass.red : Glass.ink)
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 12, weight: .medium)).foregroundColor(fg)
                Text(label).font(.system(size: 13, weight: .medium)).foregroundColor(fg)
                if let b = badge {
                    Text(b)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(active ? .white : vipGold)
                        .padding(.horizontal, 3)
                        .padding(.vertical, 1)
                        .background(active ? Color.white.opacity(0.2) : vipSoft)
                        .cornerRadius(3)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(bg)
            .clipShape(Capsule())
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
            .background(Color(hex: 0x1C1C1E, alpha: 0.98))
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
            .background(Color(hex: 0x1C1C1E, alpha: 0.98))
            .cornerRadius(18)
            .shadow(color: Color.black.opacity(0.45), radius: 24, y: 8)
            .padding(.horizontal, 28)
        }
    }
}

// MARK: - 操作面板（图11/12/13）

struct OpsMainPage: View {
    @ObservedObject var ops: OpsState
    @State private var seg = 0
    @State private var confirmExit = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("操作")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(Glass.ink)
                Spacer()
                Button(action: { ops.panel = "" }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Glass.ink)
                        .frame(width: 32, height: 32)
                        .background(Glass.field)
                        .clipShape(Circle())
                }
                .buttonStyle(PlainButtonStyle())
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Glass.card)

            ScrollView {
                VStack(spacing: 0) {
                    // 隐私安全状态条
                    let issues = ops.privacyIssues()
                    Button(action: { ops.open("security") }) {
                        HStack(spacing: 6) {
                            Image(systemName: "shield.fill")
                                .font(.system(size: 13))
                                .foregroundColor(issues > 0 ? opsOrange : Glass.green)
                            Text(issues > 0 ? "隐私安全状态需关注（\(issues) 项建议）" : "隐私安全状态良好")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(issues > 0 ? opsOrange : Glass.green)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(issues > 0 ? opsOrange : Glass.green)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(issues > 0 ? opsOrangeSoft : Glass.greenSoft)
                    }
                    .buttonStyle(PlainButtonStyle())

                    // 顶部快捷栏
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            QuickChip(label: "退出远控", icon: "power", danger: true) { confirmExit = true }
                            QuickChip(label: "旋转屏幕", icon: "rotate.right") { ops.onRotate() }
                            QuickChip(label: "声音", icon: "speaker.wave.2.fill") {
                                ops.toast("音频通道未实现：协议暂无音频传输，仅保留入口")
                            }
                            QuickChip(label: "仅观看", icon: "eye", active: ops.viewOnly, badge: "限免") {
                                ops.viewOnly.toggle()
                                SessionPrefs.viewOnly = ops.viewOnly
                                ops.toast(ops.viewOnly ? "已开启仅观看：本机触控不再控制被控端" : "已关闭仅观看")
                            }
                            QuickChip(label: "小窗模式", icon: "pip") { ops.onPip() }
                            if ops.micQuickBar {
                                QuickChip(label: "麦克风", icon: "mic.fill", active: ops.micOn) {
                                    ops.micOn.toggle()
                                    SessionPrefs.micOn = ops.micOn
                                    ops.toast(ops.micOn ? "麦克风已开（音频通道未实现，仅本地状态）" : "麦克风已关")
                                }
                            }
                            if ops.fastSwitch {
                                QuickChip(label: "切换屏幕", icon: "arrow.left.arrow.right") {
                                    let list = ops.displays
                                    if list.count <= 1 {
                                        ops.toast(list.isEmpty ? "尚未获取被控端显示器列表" : "被控端只有 1 个显示屏")
                                        ops.engine.requestDisplays()
                                    } else {
                                        let next = (ops.displayIndex + 1) % list.count
                                        ops.displayIndex = next
                                        SessionPrefs.displayIndex = next
                                        ops.engine.setDisplay(index: next)
                                        ops.toast("已切换被控端屏幕：显示屏 \(next + 1)")
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                    }
                    .background(Glass.card)

                    OpsGroupLabel("操作")
                    OpsCard {
                        OpsSwitchRow(title: "启用按键映射", sub: "开启后在画面左下角显示游戏键位（W/A/S/D/空格/Shift）", isOn: $ops.keyMapping) { v in
                            SessionPrefs.keyMapping = v
                            ops.toast(v ? "已启用按键映射（默认方案 WASD）" : "已关闭按键映射")
                        }
                        OpsDivider()
                        VStack(spacing: 10) {
                            SegTabs(options: ["屏幕触控", "鼠标指针"], selected: seg, onSelect: { seg = $0 })
                            if seg == 0 {
                                OpsSwitchRow(title: "平板触控模式", sub: "支持多点触控，建议玩原神、杀戮尖塔等游戏触屏版时开启", isOn: $ops.tabletTouch) { v in
                                    if v && ops.virtualMouse {
                                        ops.virtualMouse = false
                                        SessionPrefs.virtualMouse = false
                                    }
                                    SessionPrefs.tabletTouch = v
                                    ops.toast(v ? "平板触控：触屏直接点按被控端（单点绝对定位）" : "已关闭平板触控模式")
                                }
                                OpsSwitchRow(title: "虚拟鼠标", sub: "滑动移动指针、轻点左键、双指轻点右键、双指滑动滚轮", isOn: $ops.virtualMouse) { v in
                                    if v && ops.tabletTouch {
                                        ops.tabletTouch = false
                                        SessionPrefs.tabletTouch = false
                                    }
                                    SessionPrefs.virtualMouse = v
                                    ops.toast(v ? "虚拟鼠标：以触控板方式操作被控端指针" : "已关闭虚拟鼠标")
                                }
                            } else {
                                OpsSwitchRow(title: "显示鼠标按键", sub: "在画面右侧显示 左键/中键/右键 悬浮按键", isOn: $ops.showMouseButtons) { v in
                                    SessionPrefs.showMouseButtons = v
                                    ops.toast(v ? "已显示鼠标按键" : "已隐藏鼠标按键")
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                    }

                    OpsGroupLabel("设置")
                    OpsCard {
                        OpsRow(title: "画质", value: "\(ops.fps)帧 · \(ops.kbps % 1000 == 0 ? "\(ops.kbps / 1000)M" : String(format: "%.1fM", Double(ops.kbps) / 1000.0))", icon: "sparkles.rectangle.stack", action: { ops.open("quality") })
                        OpsDivider()
                        OpsRow(title: "屏幕", value: "显示屏 \(ops.displayIndex + 1)", icon: "display", action: { ops.open("display") })
                        OpsDivider()
                        OpsRow(title: "外设", value: ops.gamepadId.isEmpty ? "未连接" : ops.gamepadId, icon: "gamecontroller", action: { ops.open("periph") })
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
                        OpsRow(title: "网络状态", value: "\(stats.rttMs) ms", icon: "wifi", action: { ops.open("netstat") })
                        OpsDivider()
                        OpsRow(title: "自动隐藏工具栏", value: ops.autoHide == 0 ? "不隐藏" : "\(ops.autoHide) 秒", icon: "rectangle.compress.vertical", action: { showAutoHide = true })
                    }
                    OpsGroupLabel("操控")
                    OpsCard {
                        OpsSwitchRow(title: "智能鼠标", sub: "自适应软件使用场景，若玩《梦幻西游》等游戏可关闭此功能", isOn: $ops.smartMouse) { v in
                            SessionPrefs.smartMouse = v
                            ops.toast(v ? "智能鼠标：轻点左键 / 长按右键 / 拖动按住左键" : "游戏模式：按下即左键、拖动即拖拽（无长按延迟）")
                        }
                        OpsDivider()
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
                    title: "自动隐藏工具栏",
                    options: [("不隐藏", "工具栏常驻显示"), ("3 秒", "无操作 3 秒后自动隐藏工具栏"), ("5 秒", "无操作 5 秒后自动隐藏工具栏"), ("10 秒", "无操作 10 秒后自动隐藏工具栏")],
                    selected: autoHideValues.firstIndex(of: ops.autoHide) ?? 0,
                    onSelect: { i in
                        showAutoHide = false
                        ops.autoHide = autoHideValues[i]
                        SessionPrefs.autoHideToolbar = ops.autoHide
                        ops.toast(ops.autoHide == 0 ? "工具栏将常驻显示" : "无操作 \(ops.autoHide) 秒后自动隐藏工具栏")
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
                        OpsRow(title: "文件传输", sub: "把本机文件发送到被控端「下载\\GVRC 接收」", icon: "folder", action: {
                            ops.panel = ""
                            ops.onPickFile()
                        })
                        OpsDivider()
                        OpsRow(title: "小窗模式", sub: "把远程画面缩为悬浮小窗（画中画）", icon: "pip", action: {
                            ops.panel = ""
                            ops.onPip()
                        })
                    }
                    OpsGroupLabel("游戏")
                    OpsCard {
                        OpsSwitchRow(title: "魔兽世界排队提醒工具", sub: "开启后，将被控端上实时监测游戏排队进度，排队完成时以通知形式推送提醒（需主机端游戏窗口检测，当前未实现，仅保存开关状态）", isOn: $ops.wowNotify) { v in
                            SessionPrefs.wowNotify = v
                            ops.toast(v ? "已开启开关；排队监测需主机端支持，当前未实现" : "已关闭魔兽排队提醒")
                        }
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
    @State private var passDraft = ""
    @State private var passError: String?

    var body: some View {
        VStack(spacing: 0) {
            OpsPageHeader(title: "安全", onBack: onBack)
            ScrollView {
                VStack(spacing: 0) {
                    OpsGroupLabel("被控端安全")
                    OpsCard {
                        OpsSwitchRow(title: "自动解锁被控端",
                                     sub: ops.autoUnlockPass.isEmpty ? "录入 Windows 开机密码后可快速访问被控端（尚未录入密码）" : "录入 Windows 开机密码后可快速访问被控端（已录入，仅保存在本机）",
                                     isOn: Binding(get: { ops.autoUnlock }, set: { _ in })) { _ in
                            if ops.autoUnlock {
                                ops.autoUnlock = false
                                SessionPrefs.autoUnlock = false
                                ops.engine.hostConfig(key: Msg.cfgAutoUnlock, value: false)
                                ops.toast("已关闭自动解锁")
                            } else {
                                passDraft = ops.autoUnlockPass
                                passError = nil
                                showPassEditor = true
                            }
                        }
                        if ops.autoUnlock && !ops.autoUnlockPass.isEmpty {
                            OpsDivider()
                            OpsRow(title: "修改开机密码", sub: "本地保存，不上传", action: {
                                passDraft = ops.autoUnlockPass
                                passError = nil
                                showPassEditor = true
                            })
                        }
                    }
                    Text("将仅在本地保存密码，不会上传你的密码信息；主机端开机锁屏后的自动登录需主机端登录界面支持（当前仅保存凭据）。")
                        .font(.system(size: 11))
                        .foregroundColor(Glass.muted)
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.top, 6)
                    OpsGroupLabel("远程期间")
                    OpsCard {
                        OpsSwitchRow(title: "远程结束后，被控端锁屏", sub: "最后一路远控结束时锁定被控端桌面", isOn: $ops.lockOnEnd) { v in
                            SessionPrefs.lockOnEnd = v
                            ops.engine.hostConfig(key: Msg.cfgLockOnEnd, value: v)
                            ops.toast(v ? "已开启：远程结束后锁屏被控端" : "已关闭：远程结束后不锁屏")
                        }
                        OpsDivider()
                        OpsSwitchRow(title: "被控端静音运行", sub: "开启后将被控端设置为静音，控制端仍能播放被控端声音（音频通道未实现）", isOn: $ops.muteHost) { v in
                            SessionPrefs.muteHost = v
                            ops.engine.hostConfig(key: Msg.cfgMute, value: v)
                            ops.toast(v ? "已开启：被控端静音运行" : "已关闭：被控端恢复声音")
                        }
                        OpsDivider()
                        OpsRow(title: "被控端防窥模式", value: ops.privacy ? "开启防窥" : "不启用", icon: "lock.shield", action: { showPrivacy = true })
                    }
                    Spacer(minLength: 24)
                }
            }
        }
        .background(Glass.bg)
        .overlay {
            if showPrivacy {
                ChoiceSheet(
                    title: "被控端防窥模式",
                    options: [("不启用", "正常向本机传输被控端画面"), ("开启防窥", "被控端暂停发送画面（本机画面定格在最后一帧），避免他人看到远程画面")],
                    selected: ops.privacy ? 1 : 0,
                    onSelect: { i in
                        showPrivacy = false
                        ops.privacy = i == 1
                        SessionPrefs.privacy = ops.privacy
                        ops.engine.hostConfig(key: Msg.cfgPrivacy, value: ops.privacy)
                        ops.toast(ops.privacy ? "已开启被控端防窥模式（被控端暂停发送画面）" : "已关闭被控端防窥模式")
                    },
                    onDismiss: { showPrivacy = false }
                )
            }
            if showPassEditor {
                ZStack {
                    Color(hex: 0x000000, alpha: 0.62).ignoresSafeArea().onTapGesture { showPassEditor = false }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("录入被控端开机密码")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(Glass.ink)
                        Text("密码仅保存在本机，不会上传；用于后续主机端自动解锁")
                            .font(.system(size: 12))
                            .foregroundColor(Glass.muted)
                        SecureField("请输入开机密码", text: $passDraft)
                            .textFieldStyle(RoundedBorderTextFieldStyle())
                            .autocapitalization(.none)
                        if let err = passError {
                            Text(err).font(.system(size: 12)).foregroundColor(Glass.red)
                        }
                        HStack(spacing: 10) {
                            Button(action: { showPassEditor = false }) {
                                Text("取消").font(.system(size: 15)).foregroundColor(Glass.muted)
                                    .frame(maxWidth: .infinity).frame(height: 42).background(Glass.field).cornerRadius(10)
                            }.buttonStyle(PlainButtonStyle())
                            Button(action: {
                                if passDraft.isEmpty { passError = "密码不能为空"; return }
                                if passDraft.count < 4 { passError = "密码至少 4 位"; return }
                                ops.autoUnlockPass = passDraft
                                ops.autoUnlock = true
                                SessionPrefs.autoUnlockPass = passDraft
                                SessionPrefs.autoUnlock = true
                                ops.engine.hostConfig(key: Msg.cfgAutoUnlock, value: true)
                                ops.toast("已录入开机密码并开启自动解锁（仅保存在本机）")
                                showPassEditor = false
                            }) {
                                Text("确定").font(.system(size: 15, weight: .semibold)).foregroundColor(.white)
                                    .frame(maxWidth: .infinity).frame(height: 42).background(Glass.accent).cornerRadius(10)
                            }.buttonStyle(PlainButtonStyle())
                        }
                    }
                    .padding(18)
                    .background(Color(hex: 0x1C1C1E, alpha: 0.98))
                    .cornerRadius(18)
                    .padding(.horizontal, 28)
                }
            }
        }
    }
}

// MARK: - 图7 外设

struct PeripheralsPage: View {
    @ObservedObject var ops: OpsState
    let onBack: () -> Void
    @State private var pick = 0 // 1=手柄 2=键盘 3=鼠标
    @State private var gamepads: [String] = []

    var body: some View {
        VStack(spacing: 0) {
            OpsPageHeader(title: "外设", onBack: onBack)
            ScrollView {
                VStack(spacing: 0) {
                    OpsGroupLabel("外设选择")
                    OpsCard {
                        OpsRow(title: "手柄", sub: "使用本机蓝牙/USB 手柄（虚拟摇杆映射为键鼠事件，未实现）", value: ops.gamepadId.isEmpty ? "无" : ops.gamepadId, badge: "限免", icon: "gamecontroller", action: { pick = 1 })
                        OpsDivider()
                        OpsRow(title: "键盘", sub: "外接键盘映射（未实现）", value: "无", badge: "VIP", icon: "keyboard", action: { pick = 2 })
                        OpsDivider()
                        OpsRow(title: "鼠标", sub: "外接鼠标映射（未实现）", value: "无", badge: "VIP", icon: "computermouse", action: { pick = 3 })
                    }
                    OpsGroupLabel("音频")
                    OpsCard {
                        OpsSwitchRow(title: "麦克风", sub: "开启后把本机麦克风声音发送到被控端（音频通道未实现，仅保存开关状态）", isOn: $ops.micOn) { v in
                            SessionPrefs.micOn = v
                            ops.toast(v ? "麦克风已开（音频通道未实现，仅本地状态）" : "麦克风已关")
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
        .overlay {
            if pick != 0 {
                let kind = pick
                let options: [(String, String)] = {
                    if kind == 1 {
                        if gamepads.isEmpty {
                            return [("无", "未检测到已连接的手柄（系统 GameController 无控制器）")]
                        }
                        return gamepads.map { ($0, "系统检测到的已连接手柄（映射为键鼠事件未实现，仅记录选择）") }
                    }
                    return [("无", "当前仅使用触屏/系统软键盘，外接外设映射未实现")]
                }()
                let sel: Int = {
                    if kind == 1 {
                        let cur = ops.gamepadId.isEmpty ? "无" : ops.gamepadId
                        return options.firstIndex(where: { $0.0 == cur }) ?? 0
                    }
                    return 0
                }()
                ChoiceSheet(
                    title: kind == 1 ? "选择手柄" : (kind == 2 ? "选择键盘" : "选择鼠标"),
                    options: options,
                    selected: sel,
                    onSelect: { i in
                        pick = 0
                        if kind == 1 {
                            let label = options[i].0
                            ops.gamepadId = label == "无" ? "" : label
                            SessionPrefs.gamepadId = ops.gamepadId
                            ops.toast(ops.gamepadId.isEmpty ? "手柄：无" : "已选择手柄：\(ops.gamepadId)（映射未实现）")
                        } else {
                            ops.toast("外接\(kind == 2 ? "键盘" : "鼠标")映射未实现，仅保留入口")
                        }
                    },
                    onDismiss: { pick = 0 }
                )
            }
        }
        .onAppear {
            gamepads = GCController.controllers().map { $0.vendorName ?? "手柄" }
        }
    }
}

// MARK: - 图8/9 屏幕

struct DisplayPage: View {
    @ObservedObject var ops: OpsState
    let onBack: () -> Void
    @State private var infoTitle: String?
    @State private var infoText = ""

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
                                    ops.displayIndex = d.index
                                    SessionPrefs.displayIndex = d.index
                                    ops.engine.setDisplay(index: d.index)
                                    ops.toast("已切换到显示屏 \(d.index + 1)\(d.primary ? "（主屏）" : "")")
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
                        OpsRow(title: "分辨率", value: active != nil ? "\(active!.w) × \(active!.h)" : "—", action: {
                            infoTitle = "分辨率"
                            infoText = active != nil ? "被控端当前分辨率：\(active!.w) × \(active!.h)。\n远程修改被控端分辨率需在 Windows 显示设置中调整，本协议暂不支持修改；可切换不同显示屏获得其原生分辨率。" : "尚未获取被控端显示屏信息。"
                        })
                        OpsDivider()
                        OpsRow(title: "缩放 (推荐 100%)", value: "100%", action: {
                            infoTitle = "缩放"
                            infoText = "被控端缩放由 Windows 显示设置决定（推荐 100%）。本机画面缩放请使用操作面板中的「显示方式：适应 / 填充」。远程修改 DPI 缩放暂不支持。"
                        })
                        OpsDivider()
                        OpsRow(title: "切换使用超级屏", sub: "虚拟扩展屏（需主机端虚拟显示器驱动）", badge: "VIP", icon: "rectangle.inset.filled", action: {
                            ops.toast("超级屏：需主机端虚拟显示器驱动，当前未实现")
                        })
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
        .overlay {
            if let t = infoTitle {
                ConfirmSheet(title: t, message: infoText, confirmText: "知道了", danger: false, onConfirm: { infoTitle = nil }, onDismiss: { infoTitle = nil })
            }
        }
    }
}

// MARK: - 图10 画质

private func presetTitle(_ key: String) -> String {
    switch key {
    case "hd8", "hd12": return "高清 12M"
    case "uhd14", "uhd20": return "超清 20M"
    case "raw30": return "原画 30M"
    default: return "自动"
    }
}

private func autoBitrate(_ fps: Int) -> Int {
    if fps >= 144 { return 30000 }
    if fps >= 90 { return 20000 }
    if fps >= 60 { return 12000 }
    return 6000
}

struct QualityPage: View {
    @ObservedObject var ops: OpsState
    let onBack: () -> Void

    private func apply(fps: Int, kbps: Int) {
        ops.fps = fps
        ops.kbps = kbps
        SessionPrefs.fps = fps
        SessionPrefs.kbps = kbps
        ops.engine.setVideo(fps: fps, kbps: kbps)
    }

    var body: some View {
        VStack(spacing: 0) {
            OpsPageHeader(title: "画质", onBack: onBack)
            ScrollView {
                VStack(spacing: 0) {
                    OpsGroupLabel("帧率与画面")
                    OpsCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("帧率").font(.system(size: 13)).foregroundColor(Glass.muted)
                            ChipRow(items: [
                                ChipRow.Item(label: "30 帧"), ChipRow.Item(label: "60 帧"),
                                ChipRow.Item(label: "90 帧", badge: "VIP"), ChipRow.Item(label: "144 帧", badge: "VIP")
                            ], selected: "\(ops.fps) 帧", onSelect: { label in
                                let f = Int(label.split(separator: " ").first.map(String.init) ?? "") ?? 30
                                apply(fps: f, kbps: ops.kbps)
                                ops.toast("帧率已切换：\(f) 帧")
                            })
                            SegTabs(options: ["预设画质", "自定义码率"], selected: ops.customBitrate ? 1 : 0, onSelect: { i in
                                ops.customBitrate = i == 1
                                SessionPrefs.customBitrate = ops.customBitrate
                            })
                            if !ops.customBitrate {
                                ChipRow(items: [
                                    ChipRow.Item(label: "自动"),
                                    ChipRow.Item(label: "高清 12M"),
                                    ChipRow.Item(label: "超清 20M", badge: "VIP"),
                                    ChipRow.Item(label: "原画 30M", badge: "VIP")
                                ], selected: presetTitle(ops.qualityPreset), onSelect: { label in
                                    let key: String
                                    let mbps: Int
                                    switch label {
                                    case "高清 12M": key = "hd12"; mbps = 12000
                                    case "超清 20M": key = "uhd20"; mbps = 20000
                                    case "原画 30M": key = "raw30"; mbps = 30000
                                    default: key = "auto"; mbps = 0
                                    }
                                    ops.qualityPreset = key
                                    SessionPrefs.qualityPreset = key
                                    let kbps = mbps == 0 ? autoBitrate(ops.fps) : mbps
                                    apply(fps: ops.fps, kbps: kbps)
                                    ops.toast("画质预设：\(label)（\(ops.fps) 帧 · \(kbps / 1000) Mbps）")
                                })
                            } else {
                                HStack(spacing: 8) {
                                    Text("码率").font(.system(size: 13)).foregroundColor(Glass.ink)
                                    Slider(value: Binding(
                                        get: { Double(ops.kbps) / 1000.0 },
                                        set: { v in
                                            let kbps = max(1000, min(30000, Int((v * 2).rounded()) * 500))
                                            if kbps != ops.kbps { apply(fps: ops.fps, kbps: kbps) }
                                        }
                                    ), in: 1...30, step: 0.5)
                                    .accentColor(Glass.accent)
                                    Text("\(ops.kbps / 1000) Mbps").font(.system(size: 13, weight: .semibold)).foregroundColor(Glass.ink).frame(width: 78, alignment: .trailing)
                                }
                            }
                            let mb = Int((Double(ops.kbps) * 60.0 / 8.0 / 1024.0).rounded())
                            Text("使用流量时，预估消耗：\(mb) MB/分钟").font(.system(size: 12)).foregroundColor(Glass.muted)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                    }
                    OpsGroupLabel("色彩")
                    OpsCard {
                        VStack(alignment: .leading, spacing: 8) {
                            ChipRow(items: [
                                ChipRow.Item(label: "常规"),
                                ChipRow.Item(label: "真彩", badge: "VIP", enabled: false)
                            ], selected: ops.colorMode == 1 ? "真彩" : "常规", onSelect: { label in
                                if label == "真彩" {
                                    ops.toast("真彩：需 H.264 4:4:4 编码与硬解，当前主机端仅支持常规 4:2:0 编码，暂未支持")
                                } else {
                                    ops.colorMode = 0
                                    SessionPrefs.colorMode = 0
                                    ops.toast("色彩：常规")
                                }
                            })
                            Text("常规：标准 4:2:0 编码；真彩（4:4:4）需主机端编码与设备硬解支持，当前未实现。")
                                .font(.system(size: 12))
                                .foregroundColor(Glass.muted)
                                .lineSpacing(3)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                    }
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
                    OpsGroupLabel("屏幕触控（平板触控模式）")
                    OpsCard {
                        OpsRow(title: "单指轻点", sub: "在被控端对应位置单击左键")
                        OpsDivider()
                        OpsRow(title: "单指长按", sub: "弹出右键菜单（按住约 0.5 秒）")
                        OpsDivider()
                        OpsRow(title: "单指拖动", sub: "按住左键拖动（选择文字 / 拖窗口）")
                        OpsDivider()
                        OpsRow(title: "双指上下滑动", sub: "鼠标滚轮")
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
                        OpsRow(title: "底部「键盘」", sub: "输入法（系统软键盘 Unicode 直输）/ 快捷键 / 电脑键盘（含 F1-F12 与组合键）")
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
                        OpsRow(title: "接收码率", value: String(format: "%.2f Mbps", Double(stats.rxKbps) / 1000.0))
                        OpsDivider()
                        OpsRow(title: "丢帧", value: "\(stats.lost) 帧")
                        OpsDivider()
                        OpsRow(title: "主机编码", value: stats.hostFps > 0 ? "\(stats.hostFps) fps · \(stats.hostKbps / 1000) Mbps" : "—")
                        OpsDivider()
                        OpsRow(title: "媒体通道", value: stats.mediaOk ? "UDP 已绑定" : "未绑定（TCP 控制正常）")
                        OpsDivider()
                        OpsRow(title: "画面尺寸", value: stats.videoW > 0 ? "\(stats.videoW) × \(stats.videoH)" : "—")
                    }
                    Text("延迟为控制通道 Ping/Pong 往返时间；丢帧为 UDP 分片缺失后等待关键帧恢复的次数，弱网下主机端会自动降档码率。")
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
