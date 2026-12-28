import SwiftUI
import UIKit

/// 0.8.9：系统键盘自带的 inputAccessoryView 页签条（输入法 / 快捷键 / 电脑键盘 + 关闭）。
/// 由 iOS 键盘容器直接托管，紧贴键盘顶边、随键盘动画/高度自动对齐，不再靠测量 keyboardFrame 悬浮定位，
/// 彻底消除第三方输入法（微信输入法等）浅色键盘顶部留白造成的「缝隙」（对齐 UU：间隙位置直接就是操控栏）。
final class KeyboardAccessoryBar: UIView {
    var onSelect: ((Int) -> Void)?
    var onClose: (() -> Void)?

    private let titles = ["输入法", "快捷键", "电脑键盘"]
    private var buttons: [UIButton] = []
    private let accent = UIColor(red: 0x9A / 255.0, green: 0x82 / 255.0, blue: 0xE8 / 255.0, alpha: 1)
    private let muted = UIColor(red: 0x9A / 255.0, green: 0xA0 / 255.0, blue: 0xAB / 255.0, alpha: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 0x1B / 255.0, green: 0x1C / 255.0, blue: 0x20 / 255.0, alpha: 0.98)
        layer.cornerRadius = 14
        layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        clipsToBounds = true
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        for (i, title) in titles.enumerated() {
            let b = UIButton(type: .custom)
            b.tag = i
            b.setTitle(title, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 15, weight: .regular)
            b.addTarget(self, action: #selector(onTap(_:)), for: .touchUpInside)
            buttons.append(b)
            stack.addArrangedSubview(b)
        }
        let close = UIButton(type: .custom)
        close.setImage(UIImage(systemName: "xmark"), for: .normal)
        close.tintColor = .white
        close.addTarget(self, action: #selector(onCloseTap), for: .touchUpInside)
        close.widthAnchor.constraint(equalToConstant: 52).isActive = true
        stack.addArrangedSubview(close)
        setSelected(0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 50) }

    func setSelected(_ index: Int) {
        for (i, b) in buttons.enumerated() {
            let sel = i == index
            b.setTitleColor(sel ? accent : muted, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 15, weight: sel ? .semibold : .regular)
        }
    }

    @objc private func onTap(_ sender: UIButton) { onSelect?(sender.tag) }
    @objc private func onCloseTap() { onClose?() }
}

/// 软键盘输入捕获（0.8.9）：1×1 透明 UITextField 承接系统键盘/中文候选栏 + inputAccessoryView 页签条；
/// 提交后的差分以一次写入发送。换连接或关闭输入条时清空草稿。
struct KeyboardBar: UIViewRepresentable {
    let engine: SessionEngine
    @Binding var tab: Int
    var onClose: () -> Void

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
        let bar = KeyboardAccessoryBar(frame: CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: 50))
        bar.autoresizingMask = [.flexibleWidth]
        bar.onSelect = { [weak c = context.coordinator] idx in c?.setTab?(idx) }
        bar.onClose = { [weak c = context.coordinator] in c?.close?() }
        bar.setSelected(tab)
        context.coordinator.accessory = bar
        tf.inputAccessoryView = bar
        return tf
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        let binding = _tab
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
        coordinator.attached = false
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
        var active: Bool {
            attached && generation == engine.connectionGeneration && !engine.paused && !engine.viewOnly && engine.state == .connected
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
