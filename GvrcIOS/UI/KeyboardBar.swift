import SwiftUI
import UIKit

/// 软键盘输入条：把输入框内容变化按「公共前缀 + 公共后缀」求真实编辑区间，
/// 转为 GVRC 的 Unicode / 退格 / 回车按键事件。
struct KeyboardBar: UIViewRepresentable {
    let engine: SessionEngine

    func makeCoordinator() -> Coordinator {
        Coordinator(engine: engine)
    }

    func makeUIView(context: Context) -> UITextField {
        let tf = UITextField()
        tf.placeholder = "在此打字，逐字实时输入到电脑焦点输入框"
        tf.font = UIFont.systemFont(ofSize: 15)
        tf.textColor = UIColor(hex: 0x1D2129)
        tf.backgroundColor = .white
        tf.layer.cornerRadius = 10
        tf.autocorrectionType = .no
        tf.autocapitalizationType = .none
        tf.spellCheckingType = .no
        tf.returnKeyType = .send
        tf.delegate = context.coordinator
        tf.addTarget(context.coordinator, action: #selector(Coordinator.editingChanged(_:)), for: .editingChanged)
        let pad = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        tf.leftView = pad
        tf.leftViewMode = .always
        return tf
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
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

        init(engine: SessionEngine) {
            self.engine = engine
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
