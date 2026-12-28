import SwiftUI
import UIKit

// =====================================================================
// 会话内键盘面板（对照 UU 远程 4.52 手机端，iOS 版）：
//   三 Tab：输入法 / 快捷键 / 电脑键盘
//   - 输入法：唤起系统输入法，复用 KeyboardBar（Unicode 差分输入）
//   - 快捷键：Alt+A 截屏 / Ctrl+X C V A Z / Caps 大小写锁定 / Win / Win+D / Win+Tab / Win+L + 编辑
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
        KKey(label: "`", vk: 0xC0, scan: 0x29, upper: "~", symbol: true),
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
    m["~"] = KKey(label: "~", vk: 0xC0, scan: 0x29, symbol: true)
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
    if key.symbol && (mods & (kbModCtrl | kbModAlt | kbModWin)) == 0 {
        let shifted = mods & kbModShift != 0 && !key.upper.isEmpty
        Keys.sendUnicode(engine, Character(shifted ? key.upper : key.label))
        return
    }
    let mk = kbModsToKeys(mods)
    if mk.isEmpty {
        Keys.sendVk(engine, vk: key.vk, scan: key.scan, extended: key.extended)
        return
    }
    for m in mk {
        engine.sendKey(m.vk, m.scan, (m.extended ? Msg.keyExtended : 0) | Msg.keyDown)
    }
    Keys.sendVk(engine, vk: key.vk, scan: key.scan, extended: key.extended)
    for m in mk.reversed() {
        engine.sendKey(m.vk, m.scan, m.extended ? Msg.keyExtended : 0)
    }
}

/// 解析并发送组合键，如 "Ctrl+Shift+Esc" / "Win+D" / "Alt+A" / "CapsLock"；无法解析返回 false。
@discardableResult
func sendComboString(_ engine: SessionEngine, _ combo: String) -> Bool {
    guard let parsed = parseKeyboardCombo(combo) else { return false }
    let mods = parsed.mods
    let main = parsed.key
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
    FixedShortcut(label: "Caps", title: "大小写锁定", combo: "CapsLock"),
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

/// 0.8.25：校验组合键字符串（1~4 个按键、最多一个非修饰键），供快捷键编辑页保存前校验。
func kbComboIsValid(_ combo: String) -> Bool { parseKeyboardCombo(combo) != nil }

private func parseKeyboardCombo(_ combo: String) -> (mods: Int, key: KKey?)? {
    let parts = combo.split(separator: "+", omittingEmptySubsequences: false)
    guard (1...4).contains(parts.count) else { return nil }
    var mods = 0
    var main: KKey?
    for raw in parts {
        let part = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let bit: Int
        switch part {
        case "ctrl", "control": bit = kbModCtrl
        case "shift": bit = kbModShift
        case "alt": bit = kbModAlt
        case "win", "windows", "meta", "cmd": bit = kbModWin
        default:
            guard main == nil, let key = keyByName[part] else { return nil }
            main = key
            continue
        }
        guard mods & bit == 0 else { return nil }
        mods |= bit
    }
    guard main != nil || mods.nonzeroBitCount == 1 else { return nil }
    return (mods, main)
}

/// The strip stays outside both the pager and the vertical overflow area.
/// A narrow split view uses two pages, even on a landscape iPad.
struct KeyboardPanelLayout {
    let width: CGFloat
    let strip: CGFloat
    let paired: Bool
    let keyHeight: CGFloat
    let modifiers: CGFloat
    let content: CGFloat
    let visible: CGFloat
    var height: CGFloat { strip + visible }

    init(size: CGSize, page: Int) {
        let w = max(0, size.width)
        let h = max(0, size.height)
        let sideBySide = w >= 540 && w > h
        let key: CGFloat = sideBySide ? (h >= 510 ? 44 : (h >= 360 ? 35 : 30)) : 42
        let mod: CGFloat = sideBySide ? (h >= 510 ? 48 : 38) : 48
        let length: CGFloat = page == 1 ? 60 : mod + 5 * key + (sideBySide ? 14 : 60)
        let header = min(48, h)
        width = w
        strip = header
        paired = sideBySide
        keyHeight = key
        modifiers = mod
        content = length
        visible = max(0, min(length, h - header - min(52, max(0, h - header - 96))))
    }
}

struct KeyboardPanel: View {
    let engine: SessionEngine
    @Binding var tab: Int
    let available: CGSize
    let onClose: () -> Void
    var onEditShortcuts: () -> Void = {}

    @State private var mods = 0
    @State private var page = 0
    private var metrics: KeyboardPanelLayout { KeyboardPanelLayout(size: available, page: tab) }
    private var compact: Bool { metrics.paired }

    var body: some View {
        let m = metrics
        VStack(spacing: 0) {
            KeyboardPageStrip(selected: tab, onSelect: { index in
                mods = 0
                tab = index
            }, onClose: onClose)
            .frame(width: m.width, height: m.strip)
            .layoutPriority(2)
            .zIndex(1)
            Group {
                if m.visible < m.content {
                    ScrollView(.vertical, showsIndicators: true) {
                        keys.frame(width: m.width, height: m.content, alignment: .top)
                    }
                } else {
                    keys
                }
            }
            .frame(width: m.width, height: m.visible, alignment: .top)
            .clipped()
        }
        .frame(width: m.width, height: m.height, alignment: .top)
        .background(Color(hex: 0x1B1C22).contentShape(Rectangle()).onTapGesture { })
        .environment(\.colorScheme, .dark)
        .clipShape(TopRoundedRect(radius: 14))
        .overlay(TopRoundedRect(radius: 14).stroke(Color.white.opacity(0.12), lineWidth: 0.7)
            .allowsHitTesting(false))
        .onChange(of: tab) { _ in mods = 0 }
    }

    @ViewBuilder private var keys: some View {
        if tab == 1 { shortcutTab } else { pcTab }
    }

    private var pcTab: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                ForEach([kCtrl, kShift, kAlt, kWin]) { m in
                    let active = (mods & m.modBit) != 0
                    Button {
                        mods ^= m.modBit
                    } label: {
                        Text(m.label)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundColor(active ? .white : Color(hex: 0xD4CAFF))
                            .frame(maxWidth: .infinity)
                            .frame(height: metrics.modifiers - 6)
                            .background(active ? kbKeyActive : Color(hex: 0x34333F))
                            .cornerRadius(8)
                    }
                    .buttonStyle(PlainButtonStyle())
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityHint("选中后与下一个按键组合，再点取消")
                }
            }
            .padding(.horizontal, 6)
            .frame(height: metrics.modifiers)
            if compact {
                HStack(alignment: .top, spacing: 8) {
                    keyColumn(kbPage1)
                        .frame(width: max(0, (metrics.width - 20) * 0.60))
                    keyColumn(kbPage2)
                        .frame(width: max(0, (metrics.width - 20) * 0.40))
                }
                .padding(.horizontal, 6)
                .padding(.top, 2)
            } else {
                TabView(selection: $page) {
                    keyPageView(kbPage1).tag(0)
                    keyPageView(kbPage2).tag(1)
                }
                .tabViewStyle(PageTabViewStyle(indexDisplayMode: .never))
                .frame(width: metrics.width, height: 5 * metrics.keyHeight + 18)
                .clipped()
                HStack(spacing: 8) {
                    ForEach(0..<2, id: \.self) { i in
                        Button {
                            withAnimation(.easeOut(duration: 0.16)) { page = i }
                        } label: {
                            Text(i == 0 ? "字母与符号" : "功能与方向")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(page == i ? Color(hex: 0xD2C4FF) : kbMuted)
                                .frame(maxWidth: .infinity)
                                .frame(height: 40)
                                .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(page == i ? .isSelected : [])
                        .buttonStyle(PlainButtonStyle())
                    }
                }
            }
        }
    }

    private func keyColumn(_ rows: [[KKey]]) -> some View {
        VStack(spacing: 2) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                keyRow(row, keyHeight: metrics.keyHeight)
            }
        }
    }

    private func keyPageView(_ rows: [[KKey]]) -> some View {
        VStack(spacing: 4) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                keyRow(row)
            }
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
                        Text(k.symbol && (mods & kbModShift) != 0 && !k.upper.isEmpty ? k.upper : k.label)
                            .font(.system(size: k.label.count > 2 ? (keyHeight < 36 ? 9 : 11) : (keyHeight < 36 ? 12 : 14), weight: .medium))
                            .foregroundColor(kbText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.68)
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
