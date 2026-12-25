import SwiftUI
import UIKit

// =====================================================================
// 会话内键盘面板（对照 UU 远程 4.52 手机端，iOS 版）：
//   三 Tab：输入法 / 快捷键 / 电脑键盘
//   - 输入法：唤起系统输入法，复用 KeyboardBar（Unicode 差分输入）
//   - 快捷键：Alt+A 截屏 / Ctrl+X C V A Z / Enter 大小写锁定 / Win / Win+D / Win+Tab / Win+L + 编辑
//   - 电脑键盘：两页（符号数字 QWERTY / Esc F1-F12 方向键），组合键模式 + Ctrl/Shift/Alt/Win
// =====================================================================

private let kbModCtrl = 1
private let kbModShift = 2
private let kbModAlt = 4
private let kbModWin = 8

private let kbBg = Color(hex: 0x16171B)
private let kbKeyBg = Color(hex: 0x2C2E34)
private let kbKeyActive = Color(hex: 0x6A45D9)
private let kbMuted = Color(hex: 0x9AA0AB)
private let kbTint = Color(hex: 0x9A82E8)
private let kbText = Color(hex: 0xF2F4F7)

struct KKey: Identifiable {
    let label: String
    var vk: UInt16 = 0
    var scan: UInt16 = 0
    var extended: Bool = false
    var weight: CGFloat = 1
    var upper: String = ""
    var symbol: Bool = false
    var modBit: Int = 0

    var id: String { "\(label)-\(vk)-\(scan)-\(modBit)" }
}

private let kCtrl = KKey(label: "Ctrl", vk: 0x11, scan: 0x1D, weight: 1.15, modBit: kbModCtrl)
private let kShift = KKey(label: "Shift", vk: 0x10, scan: 0x2A, weight: 1.15, modBit: kbModShift)
private let kAlt = KKey(label: "Alt", vk: 0x12, scan: 0x38, weight: 1.15, modBit: kbModAlt)
private let kWin = KKey(label: "Win", vk: 0x5B, scan: 0x5B, extended: true, weight: 1.15, modBit: kbModWin)

private func kLetters(_ s: String, _ scans: [UInt16]) -> [KKey] {
    var out: [KKey] = []
    for (i, ch) in s.enumerated() {
        out.append(KKey(label: String(ch), vk: UInt16(ch.asciiValue ?? 0), scan: scans[min(i, scans.count - 1)]))
    }
    return out
}

private func kNumbers() -> [KKey] {
    var out: [KKey] = []
    for (i, ch) in "1234567890".enumerated() {
        out.append(KKey(label: String(ch), vk: UInt16(ch.asciiValue ?? 0), scan: UInt16(0x02 + i)))
    }
    return out
}

private let kbPage1: [[KKey]] = [
    [
        KKey(label: "-", vk: 0xBD, scan: 0x0C, upper: "_", symbol: true),
        KKey(label: "=", vk: 0xBB, scan: 0x0D, upper: "+", symbol: true),
        KKey(label: "[", vk: 0xDB, scan: 0x1A, upper: "{", symbol: true),
        KKey(label: "]", vk: 0xDD, scan: 0x1B, upper: "}", symbol: true),
        KKey(label: "\\", vk: 0xDC, scan: 0x2B, upper: "|", symbol: true),
        KKey(label: ";", vk: 0xBA, scan: 0x27, upper: ":", symbol: true),
        KKey(label: "'", vk: 0xDE, scan: 0x28, upper: "\"", symbol: true),
        KKey(label: ",", vk: 0xBC, scan: 0x33, upper: "<", symbol: true),
        KKey(label: ".", vk: 0xBE, scan: 0x34, upper: ">", symbol: true),
        KKey(label: "/", vk: 0xBF, scan: 0x35, upper: "?", symbol: true)
    ],
    kNumbers(),
    kLetters("QWERTYUIOP", Array(0x10...0x19)),
    kLetters("ASDFGHJKL", Array(0x1E...0x26)) + [KKey(label: "⌫", vk: 0x08, scan: 0x0E, weight: 1.5)],
    kLetters("ZXCVBNM", Array(0x2C...0x32)) + [
        KKey(label: "Space", vk: 0x20, scan: 0x39, weight: 2.4),
        KKey(label: "Enter", vk: 0x0D, scan: 0x1C, weight: 1.5)
    ]
]

private let kbPage2: [[KKey]] = [
    [
        KKey(label: "Esc", vk: 0x1B, scan: 0x01),
        KKey(label: "Tab", vk: 0x09, scan: 0x0F),
        KKey(label: "~", vk: 0xC0, scan: 0x29, upper: "`", symbol: true),
        KKey(label: "PrtScr", vk: 0x2C, scan: 0x37, extended: true),
        KKey(label: "ScrLK", vk: 0x91, scan: 0x46),
        KKey(label: "Pause", vk: 0x13, scan: 0)
    ],
    (1...6).map { i in KKey(label: "F\(i)", vk: UInt16(0x70 + i - 1), scan: UInt16(0x3A + i)) },
    [UInt16(0x41), 0x42, 0x43, 0x44, 0x57, 0x58].enumerated().map { i, s in
        KKey(label: "F\(i + 7)", vk: UInt16(0x76 + i), scan: s)
    },
    [
        KKey(label: "Ins", vk: 0x2D, scan: 0x52, extended: true),
        KKey(label: "Home", vk: 0x24, scan: 0x47, extended: true),
        KKey(label: "PgUp", vk: 0x21, scan: 0x49, extended: true),
        KKey(label: "Del", vk: 0x2E, scan: 0x53, extended: true),
        KKey(label: "End", vk: 0x23, scan: 0x4F, extended: true),
        KKey(label: "PgDn", vk: 0x22, scan: 0x51, extended: true)
    ],
    [
        KKey(label: "Caps", vk: 0x14, scan: 0x3A),
        KKey(label: "◀", vk: 0x25, scan: 0x4B, extended: true),
        KKey(label: "▼", vk: 0x28, scan: 0x50, extended: true),
        KKey(label: "▲", vk: 0x26, scan: 0x48, extended: true),
        KKey(label: "▶", vk: 0x27, scan: 0x4D, extended: true)
    ]
]

let keyByName: [String: KKey] = {
    var m: [String: KKey] = [:]
    for k in (kbPage1 + kbPage2).flatMap({ $0 }) {
        if k.label.count == 1 {
            m[k.label.uppercased()] = k
            m[k.label.lowercased()] = k
        } else {
            m[k.label.lowercased()] = k
        }
    }
    m["capslock"] = KKey(label: "Caps", vk: 0x14, scan: 0x3A)
    m["backspace"] = KKey(label: "⌫", vk: 0x08, scan: 0x0E)
    m["enter"] = KKey(label: "Enter", vk: 0x0D, scan: 0x1C)
    m["return"] = KKey(label: "Enter", vk: 0x0D, scan: 0x1C)
    m["space"] = KKey(label: "Space", vk: 0x20, scan: 0x39)
    m["printscreen"] = KKey(label: "PrtScr", vk: 0x2C, scan: 0x37, extended: true)
    m["delete"] = KKey(label: "Del", vk: 0x2E, scan: 0x53, extended: true)
    m["insert"] = KKey(label: "Ins", vk: 0x2D, scan: 0x52, extended: true)
    m["pageup"] = KKey(label: "PgUp", vk: 0x21, scan: 0x49, extended: true)
    m["pagedown"] = KKey(label: "PgDn", vk: 0x22, scan: 0x51, extended: true)
    m["home"] = KKey(label: "Home", vk: 0x24, scan: 0x47, extended: true)
    m["end"] = KKey(label: "End", vk: 0x23, scan: 0x4F, extended: true)
    m["up"] = KKey(label: "▲", vk: 0x26, scan: 0x48, extended: true)
    m["down"] = KKey(label: "▼", vk: 0x28, scan: 0x50, extended: true)
    m["left"] = KKey(label: "◀", vk: 0x25, scan: 0x4B, extended: true)
    m["right"] = KKey(label: "▶", vk: 0x27, scan: 0x4D, extended: true)
    m["escape"] = KKey(label: "Esc", vk: 0x1B, scan: 0x01)
    m["esc"] = KKey(label: "Esc", vk: 0x1B, scan: 0x01)
    m["tab"] = KKey(label: "Tab", vk: 0x09, scan: 0x0F)
    m["win"] = kWin
    m["windows"] = kWin
    return m
}()

private func kbModsToKeys(_ mods: Int) -> [KKey] {
    var out: [KKey] = []
    if (mods & kbModCtrl) != 0 { out.append(kCtrl) }
    if (mods & kbModShift) != 0 { out.append(kShift) }
    if (mods & kbModAlt) != 0 { out.append(kAlt) }
    if (mods & kbModWin) != 0 { out.append(kWin) }
    return out
}

private func kbSendKey(_ engine: SessionEngine, _ key: KKey, mods: Int) {
    let mk = kbModsToKeys(mods)
    if mk.isEmpty {
        if key.symbol { Keys.sendUnicode(engine, Character(key.label)) }
        else { Keys.sendVk(engine, vk: key.vk, scan: key.scan, extended: key.extended) }
        return
    }
    for m in mk {
        engine.sendKey(m.vk, m.scan, (m.extended ? Msg.keyExtended : 0) | Msg.keyDown)
    }
    if key.symbol && (mods & (kbModCtrl | kbModAlt | kbModWin)) == 0 {
        let shift = (mods & kbModShift) != 0
        let ch = (shift && !key.upper.isEmpty) ? String(key.upper.prefix(1)) : key.label
        Keys.sendUnicode(engine, Character(ch))
    } else {
        Keys.sendVk(engine, vk: key.vk, scan: key.scan, extended: key.extended)
    }
    for m in mk.reversed() {
        engine.sendKey(m.vk, m.scan, m.extended ? Msg.keyExtended : 0)
    }
}

/// 解析并发送组合键，如 "Ctrl+Shift+Esc" / "Win+D" / "Alt+A" / "CapsLock"；无法解析返回 false。
@discardableResult
func sendComboString(_ engine: SessionEngine, _ combo: String) -> Bool {
    let parts = combo.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    if parts.isEmpty { return false }
    var mods = 0
    var main: KKey?
    for p in parts {
        switch p.lowercased() {
        case "ctrl", "control": mods |= kbModCtrl
        case "shift": mods |= kbModShift
        case "alt": mods |= kbModAlt
        case "win", "windows", "meta", "cmd": mods |= kbModWin
        default:
            guard let k = keyByName[p.lowercased()] else { return false }
            main = k
        }
    }
    let mk = kbModsToKeys(mods)
    if main == nil {
        if mk.count == 1 {
            let m = mk[0]
            Keys.sendVk(engine, vk: m.vk, scan: m.scan, extended: m.extended)
            return true
        }
        return false
    }
    if mk.isEmpty {
        kbSendKey(engine, main!, mods: 0)
        return true
    }
    kbSendKey(engine, main!, mods: mods)
    return true
}

// ---------- 自定义快捷键持久化 ----------

struct KbShortcut: Codable, Equatable {
    var name: String
    var combo: String
}

enum ShortcutStore {
    private static let key = "gvrc.customShortcuts"

    static func load() -> [KbShortcut] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([KbShortcut].self, from: data) else { return [] }
        return list
    }

    static func save(_ list: [KbShortcut]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

struct FixedShortcut {
    let label: String
    let title: String
    let combo: String
}

let kbFixedShortcuts: [FixedShortcut] = [
    FixedShortcut(label: "Alt+A", title: "截屏", combo: "Alt+A"),
    FixedShortcut(label: "Ctrl+X", title: "剪切", combo: "Ctrl+X"),
    FixedShortcut(label: "Ctrl+C", title: "复制", combo: "Ctrl+C"),
    FixedShortcut(label: "Ctrl+V", title: "粘贴", combo: "Ctrl+V"),
    FixedShortcut(label: "Enter", title: "大小写锁定", combo: "CapsLock"),
    FixedShortcut(label: "Ctrl+A", title: "全选", combo: "Ctrl+A"),
    FixedShortcut(label: "Ctrl+Z", title: "撤销", combo: "Ctrl+Z"),
    FixedShortcut(label: "Win", title: "开始", combo: "Win"),
    FixedShortcut(label: "Win+D", title: "显示桌面", combo: "Win+D"),
    FixedShortcut(label: "Win+Tab", title: "切换窗口", combo: "Win+Tab"),
    FixedShortcut(label: "Win+L", title: "锁屏", combo: "Win+L")
]

// ---------- 面板 UI ----------

/// 0.8.6：仅上方圆角、底部平直——面板底边与系统键盘无缝贴合（仿 UU 键盘顶部页签条）。
struct TopRoundedRect: Shape {
    var radius: CGFloat = 14
    func path(in rect: CGRect) -> Path {
        let r = min(radius, min(rect.width, rect.height) / 2)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addArc(center: CGPoint(x: rect.minX + r, y: rect.minY + r), radius: r,
                 startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addArc(center: CGPoint(x: rect.maxX - r, y: rect.minY + r), radius: r,
                 startAngle: .degrees(270), endAngle: .degrees(360), clockwise: false)
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// 0.8.8：打开键盘面板期间把窗口外观临时切深色，让系统/第三方键盘跟随变深色，与深色操作栏无缝衔接（仿 UU）。
func setKeyboardWindowStyle(_ style: UIUserInterfaceStyle) {
    for scene in UIApplication.shared.connectedScenes {
        guard let ws = scene as? UIWindowScene else { continue }
        for w in ws.windows { w.overrideUserInterfaceStyle = style }
    }
}

/// 0.8.25：校验组合键字符串（1~4 个按键、最多一个非修饰键），供快捷键编辑页保存前校验。
func kbComboIsValid(_ combo: String) -> Bool {
    let parts = combo.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    if parts.isEmpty || parts.count > 4 { return false }
    let modNames: Set<String> = ["ctrl", "control", "shift", "alt", "win", "windows", "meta", "cmd"]
    var mainCount = 0
    for p in parts {
        if modNames.contains(p.lowercased()) { continue }
        if keyByName[p.lowercased()] != nil { mainCount += 1 } else { return false }
    }
    return mainCount <= 1
}

struct KeyboardPanel: View {
    let engine: SessionEngine
    @Binding var tab: Int      // 0 输入法（由 SessionScreen 挂 KeyboardBar 的 inputAccessoryView 页签条）/ 1 快捷键 / 2 电脑键盘
    let onClose: () -> Void
    var onEditShortcuts: () -> Void = {}

    @State private var mods = 0
    @State private var page = 0
    @State private var notice: String?
    @Environment(\.verticalSizeClass) private var vSize

    /// 横屏（iPhone 横屏 verticalSizeClass == .compact）：使用紧凑双列键盘，避免面板被屏幕底部/右侧裁切。
    private var compact: Bool { vSize == .compact }

    var body: some View {
        VStack(spacing: 0) {
            header
            Group {
                if tab == 0 {
                    EmptyView()
                } else if tab == 1 {
                    shortcutTab
                } else {
                    pcTab
                }
            }
            if let n = notice {
                Text(n)
                    .font(.system(size: 11))
                    .foregroundColor(Color(hex: 0xB3A0F5))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 4)
            }
            if tab != 0 { Spacer(minLength: 0).frame(height: compact ? (tab == 1 ? 0 : 4) : (tab == 1 ? 2 : 8)) }
        }
        .background(
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Color(hex: 0x1B1C20, alpha: 0.74)
            }
        )
        .environment(\.colorScheme, .dark)
        .clipShape(TopRoundedRect(radius: 14))
        .overlay(
            TopRoundedRect(radius: 14)
                .stroke(Color.white.opacity(0.10), lineWidth: 0.6)
        )
        .onChange(of: tab) { newValue in
            if newValue != 0 {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            ForEach(Array(["输入法", "快捷键", "电脑键盘"].enumerated()), id: \.offset) { i, t in
                VStack(spacing: compact ? 2 : 4) {
                    Text(t)
                        .font(.system(size: compact ? 13 : 15, weight: tab == i ? .semibold : .regular))
                        .foregroundColor(tab == i ? kbTint : kbMuted)
                    Rectangle()
                        .fill(tab == i ? kbTint : Color.clear)
                        .frame(width: 40, height: 2)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, compact ? 4 : 8)
                .contentShape(Rectangle())
                .onTapGesture {
                    tab = i
                    notice = nil
                }
            }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(kbText)
                    .frame(width: 28, height: 28)
                    .background(kbKeyBg)
                    .clipShape(Circle())
            }
            .buttonStyle(PlainButtonStyle())
            .padding(.trailing, 12)
            .padding(.leading, 4)
        }
        .padding(.top, 6)
        .padding(.horizontal, 8)
    }

    private var pcTab: some View {
        VStack(spacing: 0) {
            // 组合键模式 + 修饰键
            HStack(spacing: 6) {
                Button {
                    mods = (mods != 0) ? 0 : kbModCtrl
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: (mods != 0) ? "checkmark.square.fill" : "square")
                            .font(.system(size: 15))
                            .foregroundColor((mods != 0) ? kbKeyActive : Color(hex: 0x6B7280))
                        Text("组合键模式")
                            .font(.system(size: 12))
                            .foregroundColor(kbText)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 6)
                }
                .buttonStyle(PlainButtonStyle())

                ForEach([kCtrl, kShift, kAlt, kWin]) { m in
                    let active = (mods & m.modBit) != 0
                    Button {
                        mods ^= m.modBit
                    } label: {
                        Text(m.label)
                            .font(.system(size: compact ? 12 : 13, weight: .medium))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: compact ? 30 : 38)
                            .background(active ? kbKeyActive : kbKeyBg)
                            .cornerRadius(8)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
            .padding(.horizontal, compact ? 6 : 10)
            .padding(.vertical, compact ? 2 : 6)

            if compact {
                // 横屏紧凑布局：两页键位并排左右两列，每页 5 行 × 30pt，任意横屏高度都能完整显示
                HStack(alignment: .top, spacing: 8) {
                    VStack(spacing: 2) {
                        ForEach(Array(kbPage1.enumerated()), id: \.offset) { _, row in
                            keyRow(row, keyHeight: 30)
                        }
                    }
                    VStack(spacing: 2) {
                        ForEach(Array(kbPage2.enumerated()), id: \.offset) { _, row in
                            keyRow(row, keyHeight: 30)
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.top, 2)
            } else {
                // 两页键位
                TabView(selection: $page) {
                    keyPageView(kbPage1).tag(0)
                    keyPageView(kbPage2).tag(1)
                }
                .tabViewStyle(PageTabViewStyle(indexDisplayMode: .never))
                .frame(height: 268)

                // 指示点（可点击切页）
                HStack(spacing: 4) {
                    ForEach(0..<2, id: \.self) { i in
                        Button {
                            withAnimation { page = i }
                        } label: {
                            Capsule()
                                .fill(page == i ? Color(hex: 0xD0D5DD) : Color(hex: 0x4B5563))
                                .frame(width: page == i ? 16 : 6, height: 3)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func keyPageView(_ rows: [[KKey]]) -> some View {
        VStack(spacing: 4) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                keyRow(row)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.top, 2)
    }

    private func keyRow(_ keys: [KKey], keyHeight: CGFloat = 42) -> some View {
        GeometryReader { geo in
            let total = keys.reduce(CGFloat(0)) { $0 + $1.weight }
            let avail = max(0, geo.size.width - CGFloat(keys.count - 1) * 4)
            HStack(spacing: 4) {
                ForEach(keys) { k in
                    let active = k.modBit != 0 && (mods & k.modBit) != 0
                    Button {
                        if k.modBit != 0 {
                            mods ^= k.modBit
                        } else {
                            kbSendKey(engine, k, mods: mods)
                            if mods != 0 { mods = 0 }
                        }
                    } label: {
                        Text(k.label)
                            .font(.system(size: k.label.count > 2 ? (keyHeight < 36 ? 9 : 11) : (keyHeight < 36 ? 12 : 14), weight: .medium))
                            .foregroundColor(kbText)
                            .lineLimit(1)
                            .frame(width: avail * k.weight / total, height: keyHeight)
                            .background(active ? kbKeyActive : kbKeyBg)
                            .cornerRadius(8)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
        }
        .frame(height: keyHeight)
    }

    /// 0.8.25：快捷键页改成紧凑工具条（不再固定 380 高度留大片空白）。
    /// 快捷键本身以可拖动浮块显示在远端画面上，由 SessionScreen 的 FloatingShortcutLayer 渲染。
    private var shortcutTab: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("快捷键已悬浮在画面上")
                    .font(.system(size: compact ? 12 : 13, weight: .medium))
                    .foregroundColor(kbText)
                Text("点按发送 · 长按可拖动/编辑")
                    .font(.system(size: 10))
                    .foregroundColor(kbMuted)
            }
            Spacer(minLength: 0)
            Button {
                notice = nil
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                onEditShortcuts()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 12, weight: .semibold))
                    Text("编辑")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .frame(height: compact ? 32 : 36)
                .background(kbKeyActive)
                .clipShape(Capsule())
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(.horizontal, 14)
        .padding(.top, compact ? 2 : 6)
        .padding(.bottom, compact ? 6 : 10)
    }
}
