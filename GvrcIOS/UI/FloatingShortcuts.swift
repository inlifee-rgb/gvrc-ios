import SwiftUI
import UIKit

// =====================================================================
// 0.8.25 悬浮快捷键（仿 UU 远程）：
//   - 快捷键以浮块形式停在远端画面上，可随意拖动位置（按屏幕比例持久化）
//   - 点按发送；长按浮块或点底部「编辑」进入编辑态：
//       · 所有浮块像 iOS 桌面图标一样左右晃动
//       · 每个浮块右上角出现红色减号（删除）
//       · 追加虚线「+ 添加」浮块，弹出带键帽键盘的快捷键编辑页（最多 4 键、名称最多 5 字）
//       · 顶部「还原」「完成」；提示条「长按拖动快捷键可移动位置哦」
// =====================================================================

struct FloatingShortcut: Codable, Identifiable, Equatable {
    var id: String
    var label: String
    var title: String
    var combo: String
    var x: CGFloat?   // 归一化中心坐标 0...1；nil 表示默认宫格位置
    var y: CGFloat?
}

enum FloatingShortcutStore {
    private static let key = "gvrc.floatingShortcuts.v1"

    static func load() -> [FloatingShortcut] {
        if let data = UserDefaults.standard.data(forKey: key),
           let list = try? JSONDecoder().decode([FloatingShortcut].self, from: data) {
            return list.map { saved in
                var item = saved
                if item.id == "fixed-4", item.label == "Enter", item.title == "大小写锁定", item.combo == "CapsLock" {
                    item.label = "Caps"
                }
                return item
            }
        }
        return defaults()
    }

    static func save(_ list: [FloatingShortcut]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func defaults() -> [FloatingShortcut] {
        var out: [FloatingShortcut] = kbFixedShortcuts.enumerated().map { i, s in
            FloatingShortcut(id: "fixed-\(i)", label: s.label, title: s.title, combo: s.combo, x: nil, y: nil)
        }
        // 迁移旧版本「自定义快捷键」（KbShortcut）
        let legacy = ShortcutStore.load()
        for (i, c) in legacy.enumerated() where !out.contains(where: { $0.combo.caseInsensitiveCompare(c.combo) == .orderedSame && $0.title == c.name }) {
            out.append(FloatingShortcut(id: "legacy-\(i)", label: c.combo, title: c.name, combo: c.combo, x: nil, y: nil))
        }
        return out
    }
}

private let fsKeyActive = Color(hex: 0x4B7BFF)
private let fsTileBg = Color(hex: 0x2B2D34)
private let fsText = Color(hex: 0xF2F4F7)
private let fsMuted = Color(hex: 0xA3A9B5)

struct JiggleModifier: ViewModifier {
    let active: Bool
    let phase: Double
    @State private var on = false

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(active ? (on ? 1.6 : -1.6) : 0))
            .scaleEffect(active ? 1.03 : 1)
            .onAppear { if active { start() } }
            .onChange(of: active) { a in
                if a { start() }
                else { withAnimation(.easeOut(duration: 0.12)) { on = false } }
            }
    }

    private func start() {
        on = false
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.12 + phase * 0.02).repeatForever(autoreverses: true)) {
                on = true
            }
        }
    }
}

struct ShortcutGrid {
    let columns: Int
    let rows: Int
    let width: CGFloat
    let top: CGFloat
    let bottom: CGFloat
    let block: CGFloat
    var overflow: Bool { top + block > bottom + 0.5 }

    init(_ size: CGSize, count: Int, editing: Bool, inset: CGFloat) {
        let n = max(1, min(8, Int(max(0, size.width - 16) / (size.width < 540 ? 70 : 84))))
        let lines = max(1, (count + n - 1) / n)
        let length = CGFloat(lines) * 60 - 8
        let end = max(0, size.height - inset)
        let floor = min(max(0, end - 54), editing ? 58 : 66)
        columns = n
        rows = lines
        width = max(1, (size.width - 24 - CGFloat(n - 1) * 8) / CGFloat(n))
        top = max(floor, end - length)
        bottom = end
        block = length
    }
}

struct FloatingShortcutLayer: View {
    let engine: SessionEngine
    @Binding var shortcuts: [FloatingShortcut]
    @Binding var editing: Bool
    @Binding var addRequested: Bool
    /// 0.8.28：编辑态点按快捷键可修改其按键/名称
    var onEdit: (FloatingShortcut) -> Void = { _ in }
    var bottomInset: CGFloat = 118

    @State private var draggingId: String?
    @State private var dragPoint: CGPoint = .zero
    @State private var flashing: String?
    @State private var showHint = false
    @State private var hintWork: DispatchWorkItem?

    // 0.8.28：改成 UU 那样的固定三列宫格 —— 不再允许把浮块自由拖到任意坐标导致互相重叠；
    // 编辑态长按拖动时经过别的格子就实时交换/重排位置，松手落格。
    // 0.8.30：整体缩小到约一半面积（4 列紧凑宫格），对齐 UU 更轻巧的浮块尺寸。
    private let tileH: CGFloat = 52
    private let gap: CGFloat = 8
    private let hPad: CGFloat = 12
    private func layoutCount() -> Int {
        shortcuts.count + (editing ? 1 : 0)
    }

    private func gridMetrics(width: CGFloat, height: CGFloat, count: Int) -> ShortcutGrid {
        ShortcutGrid(CGSize(width: width, height: height), count: count, editing: editing, inset: bottomInset)
    }

    private func cellCenter(index: Int, count: Int, size: CGSize) -> CGPoint {
        let m = gridMetrics(width: size.width, height: size.height, count: count)
        let row = index / m.columns
        let col = index % m.columns
        return CGPoint(
            x: hPad + m.width / 2 + CGFloat(col) * (m.width + gap),
            y: m.top + tileH / 2 + CGFloat(row) * (tileH + gap)
        )
    }

    private func targetIndex(for p: CGPoint, count: Int, size: CGSize) -> Int {
        let m = gridMetrics(width: size.width, height: size.height, count: count)
        let col = min(max(Int((p.x - hPad) / (m.width + gap)), 0), m.columns - 1)
        let row = min(max(Int((p.y - m.top) / (tileH + gap)), 0), m.rows - 1)
        let raw = row * m.columns + col
        return min(max(raw, 0), max(shortcuts.count - 1, 0))
    }

    private func grid(_ size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(shortcuts.enumerated()), id: \.element.id) { idx, item in
                tileView(item: item, index: idx, size: size)
            }
            if editing { addTile(size: size, index: shortcuts.count) }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .coordinateSpace(name: "fsLayer")
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let m = gridMetrics(width: size.width, height: size.height, count: layoutCount())
            ZStack(alignment: .topLeading) {
                if m.overflow {
                    ScrollView(.vertical, showsIndicators: true) {
                        grid(size)
                            .offset(y: -m.top)
                            .frame(width: size.width, height: m.block, alignment: .top)
                    }
                    .frame(width: size.width, height: max(0, m.bottom - m.top))
                    .offset(y: m.top)
                } else {
                    grid(size)
                }
                if editing {
                    editTopBar(size: size)
                    if showHint && m.top >= 110 { hintToast(size: size) }
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
        .onAppear {
            if editing {
                showHint = true
                scheduleHintHide()
            }
        }
        .onChange(of: editing) { on in
            if on {
                showHint = true
                scheduleHintHide()
            } else {
                hintWork?.cancel()
                showHint = false
                draggingId = nil
                FloatingShortcutStore.save(shortcuts)
            }
        }
        .onChange(of: shortcuts) { list in
            FloatingShortcutStore.save(list)
        }
    }

    // MARK: - 浮块

    @ViewBuilder
    private func tileView(item: FloatingShortcut, index: Int, size: CGSize) -> some View {
        let total = layoutCount()
        let base = cellCenter(index: index, count: total, size: size)
        let tw = gridMetrics(width: size.width, height: size.height, count: total).width
        let isDragging = draggingId == item.id
        let pos = isDragging ? dragPoint : base
        let lit = flashing == item.id
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 1) {
                Text(item.label)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(fsText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(item.title)
                    .font(.system(size: 10))
                    .foregroundColor(fsMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 4)
            .frame(width: tw, height: tileH)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(lit ? Color(hex: 0x3A3F52, alpha: 0.78) : fsTileBg.opacity(0.62))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(lit ? fsKeyActive : Color.white.opacity(0.14), lineWidth: lit ? 1.4 : 0.7)
            )
            .shadow(color: Color.black.opacity(isDragging ? 0.42 : 0.24), radius: isDragging ? 9 : 4, x: 0, y: isDragging ? 4 : 2)

            if editing {
                Button {
                    delete(item)
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundColor(.white)
                        .frame(width: 18, height: 18)
                        .background(Color(hex: 0xFF3B30))
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.black.opacity(0.25), lineWidth: 0.6))
                }
                .buttonStyle(PlainButtonStyle())
                // 0.8.30：删除角标略微收进格子里面，避免突出去像「飘在右上角」
                .offset(x: -3, y: 3)
            }
        }
        .frame(width: tw, height: tileH)
        .contentShape(Rectangle())
        .modifier(JiggleModifier(active: editing && !isDragging, phase: Double(index % 5)))
        .scaleEffect(isDragging ? 1.06 : 1)
        .position(x: pos.x, y: pos.y)
        .zIndex(isDragging ? 5 : (editing ? 2 : 1))
        .onTapGesture {
            if editing {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onEdit(item)
            } else {
                fire(item)
            }
        }
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45)
                .onEnded { _ in
                    if !editing { enterEditing() }
                }
        )
        .gesture(
            editing ? DragGesture(minimumDistance: 6, coordinateSpace: .named("fsLayer"))
                .onChanged { v in
                    guard editing else { return }
                    if draggingId == nil {
                        draggingId = item.id
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    }
                    guard draggingId == item.id else { return }
                    dragPoint = v.location
                    guard let cur = shortcuts.firstIndex(where: { $0.id == item.id }) else { return }
                    let ti = targetIndex(for: v.location, count: total, size: size)
                    if ti != cur {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                            let moved = shortcuts.remove(at: cur)
                            shortcuts.insert(moved, at: min(ti, shortcuts.count))
                        }
                        UISelectionFeedbackGenerator().selectionChanged()
                    }
                }
                .onEnded { _ in
                    guard editing, draggingId == item.id else { return }
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        draggingId = nil
                    }
                    FloatingShortcutStore.save(shortcuts)
                } : nil
        )
    }

    private func addTile(size: CGSize, index: Int) -> some View {
        let total = index + 1
        let base = cellCenter(index: index, count: total, size: size)
        let tw = gridMetrics(width: size.width, height: size.height, count: total).width
        return Button {
            addRequested = true
        } label: {
            VStack(spacing: 1) {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .semibold))
                Text("添加")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundColor(Color(hex: 0x8FB4FF))
            .frame(width: tw, height: tileH)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(hex: 0x1B2233, alpha: 0.30))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color(hex: 0x5B8DEF, alpha: 0.92), style: StrokeStyle(lineWidth: 1.3, dash: [5, 3]))
            )
        }
        .buttonStyle(PlainButtonStyle())
        .modifier(JiggleModifier(active: editing, phase: 1.5))
        .position(x: base.x, y: base.y)
        .zIndex(1)
    }

    // MARK: - 编辑态顶栏 / 提示

    private func editTopBar(size: CGSize) -> some View {
        // 0.8.30：编辑操作条贴着快捷键宫格上方右对齐，不再飞到屏幕最右上角
        let m = gridMetrics(width: size.width, height: size.height, count: layoutCount())
        let barY = max(m.top - 48, 10)
        return HStack(spacing: 8) {
            Spacer(minLength: 0)
            Button {
                resetToDefault()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 12, weight: .semibold))
                    Text("还原")
                        .font(.system(size: 14, weight: .medium))
                }
                .foregroundColor(Color(hex: 0x7FA8FF))
                .padding(.horizontal, 10)
                .frame(height: 34)
            }
            .buttonStyle(PlainButtonStyle())

            Button {
                finishEditing()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                    Text("完成")
                        .font(.system(size: 14, weight: .semibold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(fsKeyActive)
                .clipShape(RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(.horizontal, hPad)
        .frame(width: size.width, alignment: .trailing)
        .offset(y: barY)
        .zIndex(10)
    }

    private func hintToast(size: CGSize) -> some View {
        let m = gridMetrics(width: size.width, height: size.height, count: layoutCount())
        let toastY = max(m.top - 100, 10)
        return HStack(spacing: 8) {
            Text("长按拖动快捷键可交换位置哦")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Color(hex: 0x9EC2FF))
            Button {
                showHint = false
                hintWork?.cancel()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 20, height: 20)
                    .background(Color.black.opacity(0.55))
                    .clipShape(Circle())
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(hex: 0x2A2D33, alpha: 0.96))
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.white.opacity(0.12), lineWidth: 0.8))
        .frame(maxWidth: .infinity, alignment: .center)
        .offset(y: toastY)
        .zIndex(10)
    }

    private func scheduleHintHide() {
        hintWork?.cancel()
        let w = DispatchWorkItem {
            withAnimation(.easeOut(duration: 0.25)) { showHint = false }
        }
        hintWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: w)
    }

    // MARK: - 动作

    private func fire(_ item: FloatingShortcut) {
        guard sendComboString(engine, item.combo) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        flashing = item.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            if flashing == item.id { flashing = nil }
        }
    }

    private func enterEditing() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.easeInOut(duration: 0.16)) { editing = true }
    }

    private func delete(_ item: FloatingShortcut) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if draggingId == item.id { draggingId = nil }
        withAnimation(.easeInOut(duration: 0.18)) {
            shortcuts.removeAll { $0.id == item.id }
        }
        FloatingShortcutStore.save(shortcuts)
    }

    private func finishEditing() {
        draggingId = nil
        hintWork?.cancel()
        showHint = false
        withAnimation(.easeInOut(duration: 0.16)) { editing = false }
        FloatingShortcutStore.save(shortcuts)
    }

    private func resetToDefault() {
        var fresh: [FloatingShortcut] = kbFixedShortcuts.enumerated().map { i, s in
            FloatingShortcut(id: "fixed-\(i)", label: s.label, title: s.title, combo: s.combo, x: nil, y: nil)
        }
        let custom = shortcuts.filter { !$0.id.hasPrefix("fixed-") }
        for c in custom {
            var nc = c
            nc.x = nil
            nc.y = nil
            fresh.append(nc)
        }
        draggingId = nil
        withAnimation(.easeInOut(duration: 0.2)) { shortcuts = fresh }
        FloatingShortcutStore.save(fresh)
        showHint = true
        scheduleHintHide()
    }
}

// =====================================================================
// 快捷键编辑页（仿 UU：快捷键 + 名称 + 键帽键盘）
// =====================================================================

private let fsModOrder = ["Ctrl", "Shift", "Alt", "Win"]

private let fsKeyRows: [[String]] = [
    ["Esc", "Tab", "CapsLock", "Backspace", "Space", "Enter"],
    ["A", "B", "C", "D", "E", "F"],
    ["G", "H", "I", "J", "K", "L"],
    ["M", "N", "O", "P", "Q", "R"],
    ["S", "T", "U", "V", "W", "X"],
    ["Y", "Z", "1", "2", "3", "4"],
    ["5", "6", "7", "8", "9", "0"],
    ["F1", "F2", "F3", "F4", "F5", "F6"],
    ["F7", "F8", "F9", "F10", "F11", "F12"],
    ["Left", "Up", "Down", "Right", "Delete", "PrtScr"],
    ["Home", "End", "PgUp", "PgDn", "Insert", "Tab"]
]

private func fsDisplay(_ token: String) -> String {
    switch token {
    case "CapsLock": return "Caps"
    case "Backspace": return "⌫"
    case "Left": return "◀"
    case "Right": return "▶"
    case "Up": return "▲"
    case "Down": return "▼"
    case "Delete": return "Del"
    default: return token
    }
}

struct ShortcutAddSheet: View {
    /// 0.8.28：传入即为「编辑已有快捷键」，不传为新增
    var editing: FloatingShortcut? = nil
    let onSave: (FloatingShortcut) -> Void
    @Environment(\.presentationMode) private var presentation
    @State private var mods: Set<String> = []
    @State private var mainKey: String?
    @State private var name: String = ""
    @State private var error: String?

    init(editing: FloatingShortcut? = nil, onSave: @escaping (FloatingShortcut) -> Void) {
        self.editing = editing
        self.onSave = onSave
        if let e = editing {
            let parts = e.combo.split(separator: "+").map(String.init)
            var m = Set<String>()
            var mk: String? = nil
            for p in parts {
                if fsModOrder.contains(p) { m.insert(p) } else if mk == nil { mk = p }
            }
            _mods = State(initialValue: m)
            _mainKey = State(initialValue: mk)
            _name = State(initialValue: e.title)
        }
    }

    private var orderedMods: [String] { fsModOrder.filter { mods.contains($0) } }
    private var parts: [String] { orderedMods + (mainKey.map { [$0] } ?? []) }
    private var combo: String { parts.joined(separator: "+") }
    private var comboDisplay: String { parts.joined(separator: " + ") }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }
    private var canSave: Bool {
        !trimmedName.isEmpty && (mainKey != nil || !mods.isEmpty) && kbComboIsValid(combo)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView(showsIndicators: false) {
                VStack(spacing: 14) {
                    comboRow
                    nameRow
                    if let e = error {
                        Text(e)
                            .font(.system(size: 12))
                            .foregroundColor(Color(hex: 0xFF6B6B))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    modifierRow
                    keypad
                }
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 24)
            }
        }
        .background(Color(hex: 0x131417).ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .statusBar(hidden: true)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(editing == nil ? "快捷键编辑" : "编辑快捷键")
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.white)
            Spacer(minLength: 0)
            Button {
                presentation.wrappedValue.dismiss()
            } label: {
                Text("取消")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .frame(height: 34)
                    .background(Color(hex: 0x2A2C32))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(PlainButtonStyle())

            Button {
                save()
            } label: {
                Text("保存")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(canSave ? .white : Color(hex: 0x6B7280))
                    .padding(.horizontal, 16)
                    .frame(height: 34)
                    .background(canSave ? fsKeyActive : Color(hex: 0x22242A))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(PlainButtonStyle())
            .disabled(!canSave)
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var comboRow: some View {
        HStack(spacing: 10) {
            Text("快捷键：")
                .font(.system(size: 14))
                .foregroundColor(Color(hex: 0xC9CED8))
                .frame(width: 82, alignment: .leading)
            HStack(spacing: 6) {
                Text(parts.isEmpty ? "最多 4 个按键组合" : comboDisplay)
                    .font(.system(size: 14, weight: parts.isEmpty ? .regular : .semibold))
                    .foregroundColor(parts.isEmpty ? Color(hex: 0x6B7280) : .white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Spacer(minLength: 0)
                if !parts.isEmpty {
                    Button {
                        mods = []
                        mainKey = nil
                        error = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundColor(Color(hex: 0x7A8090))
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(hex: 0x1B1D22)))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(parts.isEmpty ? Color.white.opacity(0.12) : fsKeyActive, lineWidth: parts.isEmpty ? 1 : 1.5)
            )
        }
    }

    private var nameRow: some View {
        HStack(spacing: 10) {
            Text("快捷键名称：")
                .font(.system(size: 14))
                .foregroundColor(Color(hex: 0xC9CED8))
                .frame(width: 82, alignment: .leading)
            TextField("请输入名称，最多 5 个字符", text: $name)
                .font(.system(size: 14))
                .foregroundColor(.white)
                .accentColor(fsKeyActive)
                .autocapitalization(.none)
                .disableAutocorrection(true)
                .padding(.horizontal, 12)
                .frame(height: 44)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(hex: 0x1B1D22)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.12), lineWidth: 1))
                .onChange(of: name) { v in
                    if v.count > 5 { name = String(v.prefix(5)) }
                }
        }
    }

    private var modifierRow: some View {
        HStack(spacing: 6) {
            ForEach(fsModOrder, id: \.self) { m in
                keyButton(m, selected: mods.contains(m))
            }
        }
        .padding(.top, 2)
    }

    private var keypad: some View {
        VStack(spacing: 6) {
            ForEach(Array(fsKeyRows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 6) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, token in
                        keyButton(token, selected: mainKey == token)
                    }
                }
            }
        }
    }

    private func keyButton(_ token: String, selected: Bool) -> some View {
        Button {
            tap(token)
        } label: {
            Text(fsDisplay(token))
                .font(.system(size: token.count > 2 ? 11 : 13, weight: .medium))
                .foregroundColor(selected ? .white : Color(hex: 0xE5E7EB))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(selected ? fsKeyActive : Color(hex: 0x2A2C32))
                .cornerRadius(8)
        }
        .buttonStyle(PlainButtonStyle())
    }

    private func tap(_ token: String) {
        error = nil
        if fsModOrder.contains(token) {
            if mods.contains(token) {
                mods.remove(token)
            } else {
                mods.insert(token)
                trimIfNeeded()
            }
        } else {
            mainKey = (mainKey == token) ? nil : token
            trimIfNeeded()
        }
    }

    private func trimIfNeeded() {
        while mods.count + (mainKey == nil ? 0 : 1) > 4 {
            if let drop = fsModOrder.reversed().first(where: { mods.contains($0) }) {
                mods.remove(drop)
            } else {
                break
            }
        }
    }

    private func save() {
        let nm = trimmedName
        guard !nm.isEmpty else {
            error = "请输入快捷键名称"
            return
        }
        let cb = combo
        guard !cb.isEmpty, kbComboIsValid(cb) else {
            error = "请先按下按键组合（最多 4 个键）"
            return
        }
        let item = FloatingShortcut(id: editing?.id ?? "u-\(UUID().uuidString.prefix(8))", label: cb, title: nm, combo: cb, x: nil, y: nil)
        onSave(item)
        presentation.wrappedValue.dismiss()
    }
}