import SwiftUI
import UIKit

/// 软键盘输入捕获（0.8.2）：不再画任何可视输入框——1×1 透明 UITextField 只负责承接系统键盘/中文候选栏，
/// 内容变化按「公共前缀 + 公共后缀」求真实编辑区间，转为 GVRC 的 Unicode / 退格 / 回车按键事件。
/// 界面上只保留「输入法 / 快捷键 / 电脑键盘」页签条贴在系统键盘上方，打字体验与手机原生输入一致。
struct KeyboardBar: UIViewRepresentable {
    let engine: SessionEngine

    func makeCoordinator() -> Coordinator {
        Coordinator(engine: engine)
    }

    func makeUIView(context: Context) -> UITextField {
        let tf = UITextField()
        tf.backgroundColor = .clear
        tf.textColor = .clear
        tf.tintColor = .clear
        tf.alpha = 0.01
        // 0.8.6：强制深色键盘外观，与上方面板同色系融为一体（对齐 UU 的深色键盘条，消除浅色缝隙违和感）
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
