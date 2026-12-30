import SwiftUI
import UIKit

/// Shared by the input accessory and both on-screen keyboard pages.
/// Reserve the close target before dividing the remaining space among tabs.
struct KeyboardStripLayout {
    let close: CGRect
    let tabs: [CGRect]

    init(width: CGFloat, height: CGFloat, left: CGFloat = 0, right: CGFloat = 0) {
        let start = min(max(0, left), max(0, width))
        let end = max(start, width - max(0, right))
        let inset = min(6, max(0, (end - start - 48) / 4))
        let target = min(48, end - start)
        let x = max(start, end - inset - target)
        let tabWidth = max(0, (x - start - inset) / 3)
        close = CGRect(x: x, y: 0, width: target, height: height)
        tabs = (0..<3).map {
            CGRect(x: start + inset + CGFloat($0) * tabWidth, y: 0, width: tabWidth, height: height)
        }
    }
}

final class KeyboardAccessoryBar: UIView {
    var onSelect: ((Int) -> Void)?
    var onClose: (() -> Void)?
    var onAttachment: ((Bool) -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onAttachment?(window != nil)
    }
    private var buttons: [UIButton] = []
    private let close = UIButton(type: .custom)
    private let mark = UIView()
    private let selectedLine = UIView()
    private var selection = 0
    private let accent = UIColor(red: 0.77, green: 0.70, blue: 1, alpha: 1)
    private let muted = UIColor(white: 0.80, alpha: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 0.104, green: 0.11, blue: 0.135, alpha: 1)
        layer.cornerRadius = 14
        layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        clipsToBounds = true
        for (index, title) in ["输入法", "快捷键", "电脑键盘"].enumerated() {
            let button = UIButton(type: .custom)
            button.tag = index
            button.setTitle(title, for: .normal)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.72
            button.accessibilityIdentifier = "keyboard.tab.\(index)"
            button.addTarget(self, action: #selector(onTap(_:)), for: .touchUpInside)
            buttons.append(button)
            addSubview(button)
        }
        selectedLine.isUserInteractionEnabled = false
        selectedLine.backgroundColor = accent
        selectedLine.layer.cornerRadius = 1.5
        addSubview(selectedLine)
        mark.isUserInteractionEnabled = false
        mark.backgroundColor = UIColor(white: 1, alpha: 0.13)
        mark.layer.cornerRadius = 15
        addSubview(mark)
        let config = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        close.setImage(UIImage(systemName: "xmark", withConfiguration: config), for: .normal)
        close.tintColor = .white
        close.accessibilityIdentifier = "keyboard.close"
        close.accessibilityLabel = "关闭键盘"
        close.addTarget(self, action: #selector(onCloseTap), for: .touchUpInside)
        addSubview(close)
        setSelected(0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 48) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let layout = KeyboardStripLayout(width: bounds.width, height: bounds.height,
                                         left: safeAreaInsets.left, right: safeAreaInsets.right)
        for (button, frame) in zip(buttons, layout.tabs) { button.frame = frame }
        let rect = layout.tabs[selection]
        selectedLine.frame = CGRect(x: rect.midX - 16, y: max(0, bounds.height - 5), width: 32, height: 3)
        close.frame = layout.close
        mark.frame = CGRect(x: close.frame.midX - 15, y: close.frame.midY - 15, width: 30, height: 30)
    }

    func setSelected(_ index: Int) {
        guard buttons.indices.contains(index) else { return }
        selection = index
        for (i, b) in buttons.enumerated() {
            let sel = i == index
            b.setTitleColor(sel ? accent : muted, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 15, weight: sel ? .semibold : .regular)
            b.accessibilityTraits = sel ? [.button, .selected] : .button
        }
        setNeedsLayout()
    }

    @objc private func onTap(_ sender: UIButton) {
        onSelect?(sender.tag)
    }
    @objc private func onCloseTap() { onClose?() }
}

struct KeyboardPageStrip: UIViewRepresentable {
    let selected: Int
    let onSelect: (Int) -> Void
    let onClose: () -> Void

    func makeUIView(context: Context) -> KeyboardAccessoryBar {
        KeyboardAccessoryBar(frame: .zero)
    }

    func updateUIView(_ view: KeyboardAccessoryBar, context: Context) {
        view.onSelect = onSelect
        view.onClose = onClose
        view.setSelected(selected)
    }
}

// Custom pages and the hardware-keyboard fallback live in SwiftUI's safe area.
// Read their actual top edge, including any bottom inset, in the canvas coordinate space.
struct KeyboardPanelEdge: PreferenceKey {
    static var defaultValue: CGFloat? { nil }
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        if let next = nextValue() { value = next }
    }
}

extension View {
    func reportKeyboardEdge() -> some View {
        background(GeometryReader { geometry in
            Color.clear.preference(key: KeyboardPanelEdge.self, value: geometry.frame(in: .global).minY)
        })
    }
}

/// A keyboard that is hidden by the user or a hardware keyboard may provide
/// no input accessory. Keep the same close and tab targets reachable.
struct RemoteKeyboardInput: View {
    let engine: SessionEngine
    @Binding var tab: Int
    @Binding var presented: Bool
    let onClose: () -> Void
    @State private var attached = false
    @State private var ready = false
    @State private var focusAttempt = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            KeyboardBar(engine: engine, tab: $tab, presented: $presented, onClose: onClose, attachment: { value in
                attached = value
            })
            .id(focusAttempt)
            .frame(width: 1, height: 1)
            .opacity(0.01)
            .accessibilityHidden(true)
            if ready && !attached {
                KeyboardPageStrip(selected: 0, onSelect: { index in
                    if index == 0 { focusAttempt += 1 } else { tab = index }
                }, onClose: onClose)
                .frame(height: 48)
                .reportKeyboardEdge()
            }
        }
        .frame(maxWidth: .infinity, alignment: .bottom)
        .task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !Task.isCancelled { ready = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            attached = false
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
            attached = true
        }
    }
}

/// 软键盘输入捕获（0.8.9）：1×1 透明 UITextField 承接系统键盘/中文候选栏 + inputAccessoryView 页签条；
/// 提交后的差分以一次写入发送。换连接或关闭输入条时清空草稿。
struct KeyboardBar: UIViewRepresentable {
    let engine: SessionEngine
    @Binding var tab: Int
    @Binding var presented: Bool
    var onClose: () -> Void
    var attachment: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(engine: engine)
    }

    func makeUIView(context: Context) -> UITextField {
        // 0.8.52：自定义 UITextField，接管 deleteBackward()。之前用 editingChanged 差分发退格，
        // 当隐藏输入框自身文本为空（或已删空）时系统 ⌫ 不会改变 text，editingChanged 不触发，
        // 远端就收不到退格；微信输入法/系统键盘的删除键因此“按了没反应”，只有电脑键盘面板能用。
        let tf = BackspaceReportingTextField()
        tf.backgroundColor = .clear
        tf.textColor = .clear
        tf.tintColor = .clear
        tf.alpha = 0.01
        // 0.8.6：强制深色键盘外观，与上方页签条同色系融为一体（对齐 UU 的深色键盘条）
        tf.keyboardAppearance = .dark
        tf.overrideUserInterfaceStyle = .dark
        tf.borderStyle = .none
        tf.autocorrectionType = .no
        tf.autocapitalizationType = .none
        tf.spellCheckingType = .no
        tf.smartQuotesType = .no
        tf.smartDashesType = .no
        tf.smartInsertDeleteType = .no
        tf.returnKeyType = .send
        tf.delegate = context.coordinator
        tf.addTarget(context.coordinator, action: #selector(Coordinator.editingChanged(_:)), for: .editingChanged)
        context.coordinator.textField = tf
        tf.onBackspaceWhenEmpty = { [weak c = context.coordinator] in c?.sendRawBackspace() }
        let bar = KeyboardAccessoryBar(frame: CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: 48))
        bar.autoresizingMask = [.flexibleWidth]
        bar.onSelect = { [weak c = context.coordinator] idx in c?.setTab?(idx) }
        bar.onClose = { [weak c = context.coordinator] in c?.close?() }
        let report = attachment
        bar.onAttachment = { [weak c = context.coordinator] visible in
            DispatchQueue.main.async {
                if c?.attached == true { report(visible) }
            }
        }
        bar.setSelected(tab)
        context.coordinator.accessory = bar
        tf.inputAccessoryView = bar
        return tf
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        let binding = _tab
        let visible = _presented
        context.coordinator.acceptingInput = { visible.wrappedValue && binding.wrappedValue == 0 }
        context.coordinator.setTab = { binding.wrappedValue = $0 }
        context.coordinator.close = onClose
        context.coordinator.accessory?.setSelected(tab)
        if context.coordinator.autoFocus && !uiView.isFirstResponder {
            context.coordinator.autoFocus = false
            DispatchQueue.main.async { [weak coordinator = context.coordinator, weak uiView] in
                guard let uiView = uiView, coordinator?.active == true, uiView.window != nil else { return }
                uiView.becomeFirstResponder()
            }
        }
    }

    static func dismantleUIView(_ uiView: UITextField, coordinator: Coordinator) {
        coordinator.accessory?.onAttachment = nil
        coordinator.accessory?.onSelect = nil
        coordinator.accessory?.onClose = nil
        coordinator.attached = false
        coordinator.acceptingInput = nil
        coordinator.prev = ""
        uiView.delegate = nil
        uiView.removeTarget(coordinator, action: nil, for: .allEvents)
        uiView.resignFirstResponder()
        uiView.text = ""
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        let engine: SessionEngine
        let generation: Int
        var prev = ""
        var attached = true
        var acceptingInput: (() -> Bool)?
        var ending = false
        var active: Bool {
            attached && !ending && acceptingInput?() == true &&
                generation == engine.connectionGeneration && !engine.paused && !engine.viewOnly && engine.state == .connected
        }
        var autoFocus = true
        var setTab: ((Int) -> Void)?
        var close: (() -> Void)?
        weak var accessory: KeyboardAccessoryBar?
        weak var textField: UITextField?

        init(engine: SessionEngine) {
            self.engine = engine
            self.generation = engine.connectionGeneration
        }

        // 关闭、换页或系统收起键盘时，拒绝随后才到的候选确认和选择变化。
        func textFieldShouldEndEditing(_ textField: UITextField) -> Bool {
            ending = true
            return true
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            prev = ""
            textField.text = ""
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            ending = false
        }

        /// 0.8.52：隐藏输入框文本已为空时，系统键盘 ⌫ 不触发 editingChanged，由 deleteBackward() 回调补发远端退格。
        func sendRawBackspace() {
            if active { Keys.backspace(engine) }
        }

        func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString text: String) -> Bool {
            guard active else { return false }
            if text.utf16.count > 1024 || text.utf16.contains(0) {
                engine.onHostNotice?("一次最多输入 1024 个英文或汉字，请分段输入")
                return false
            }
            return true
        }

        func textFieldDidChangeSelection(_ textField: UITextField) {
            // 部分输入法确认原样候选时只移除 marked 范围，不再触发文本变更事件。
            DispatchQueue.main.async { [weak self, weak textField] in
                guard let self = self, let tf = textField, tf.markedTextRange == nil else { return }
                self.editingChanged(tf)
            }
        }

        @objc func editingChanged(_ tf: UITextField) {
            guard active else { return }
            let now = tf.text ?? ""
            if now == prev { return }
            if tf.markedTextRange != nil {
                if now.utf16.count > 256 { return }
                let language = (tf.textInputMode?.primaryLanguage ?? "").lowercased()
                if language.isEmpty || ["zh", "ja", "ko"].contains(where: { language.hasPrefix($0) }) { return }
            }
            guard engine.sendTextEdit(previous: prev, current: now, generation: generation) else {
                tf.text = prev
                return
            }
            prev = now
            if tf.markedTextRange == nil && (now.utf16.count > 256 || now.contains(where: { $0.isNewline })) {
                prev = ""
                tf.text = ""
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            guard active, textField.markedTextRange == nil else { return false }
            editingChanged(textField)
            Keys.enter(engine)
            prev = ""
            textField.text = ""
            return false
        }
    }
}

/// 0.8.52：可感知 deleteBackward 的透明 UITextField。
/// - 自身文本有内容时 super 会删掉字符 → editingChanged 差分照常发远端退格；
/// - 文本已空 / 无法再删时 super 不改 text → editingChanged 不会触发，这里补发一次远端退格；
/// - 中文输入法组词中（markedTextRange != nil）按 ⌫ 只是取消候选，不补发远端退格，避免误删远端文字。
final class BackspaceReportingTextField: UITextField {
    var onBackspaceWhenEmpty: (() -> Void)?

    override func deleteBackward() {
        let before = text ?? ""
        let hadMarked = markedTextRange != nil
        super.deleteBackward()
        let after = text ?? ""
        if before == after && !hadMarked {
            onBackspaceWhenEmpty?()
        }
    }
}
