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
/// 内容变化按「公共前缀 + 公共后缀」求真实编辑区间，转为 GVRC 的 Unicode / 退格 / 回车按键事件。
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
            DispatchQueue.main.async {
                uiView.becomeFirstResponder()
            }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        let engine: SessionEngine
        var prev = ""
        var autoFocus = true
        var setTab: ((Int) -> Void)?
        var close: (() -> Void)?
        weak var accessory: KeyboardAccessoryBar?
        weak var textField: UITextField?

        init(engine: SessionEngine) {
            self.engine = engine
        }

        /// 0.8.52：隐藏输入框文本已为空时，系统键盘 ⌫ 不触发 editingChanged，由 deleteBackward() 回调补发远端退格。
        func sendRawBackspace() {
            Keys.backspace(engine)
        }

        /// 0.8.52：中文/日文/韩文正在组词（markedTextRange）时按删除只取消本地候选，不往远端发退格。
        func isComposingMarkedText(_ tf: UITextField) -> Bool {
            guard tf.markedTextRange != nil else { return false }
            let lang = (tf.textInputMode?.primaryLanguage ?? "").lowercased()
            return lang.hasPrefix("zh") || lang.hasPrefix("ja") || lang.hasPrefix("ko")
        }

        @objc func editingChanged(_ tf: UITextField) {
            // 中文/日文/韩文输入法组词（marked text，如拼音候选未上屏）期间不发送中途拼音；
            // 上屏/提交后 markedTextRange 清空再与 prev 做差分。英文等直接输入法即使处于 marked 状态也实时发送，
            // 保证敲一个字电脑输入框立刻出现一个字。
            let now = tf.text ?? ""
            if now == prev { return }
            if tf.markedTextRange != nil {
                let lang = (tf.textInputMode?.primaryLanguage ?? "").lowercased()
                if lang.hasPrefix("zh") || lang.hasPrefix("ja") || lang.hasPrefix("ko") { return }
            }
            let old = Array(prev)
            let new = Array(now)
            var p = 0
            let minLen = min(old.count, new.count)
            while p < minLen && old[p] == new[p] {
                p += 1
            }
            var sfx = 0
            while sfx < minLen - p && old[old.count - 1 - sfx] == new[new.count - 1 - sfx] {
                sfx += 1
            }
            let removed = old.count - p - sfx
            if removed > 0 {
                for _ in 0..<removed {
                    Keys.backspace(engine)
                }
            }
            if p < new.count - sfx {
                for ch in new[p..<(new.count - sfx)] {
                    if ch == "\n" || ch == "\r" {
                        Keys.enter(engine)
                    } else {
                        Keys.sendUnicode(engine, ch)
                    }
                }
            }
            prev = now
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            Keys.enter(engine)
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
