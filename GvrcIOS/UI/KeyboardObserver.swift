import SwiftUI
import UIKit

/// 软键盘高度观察（0.8.1）：让「键盘面板 / 输入条」始终贴在键盘上方，而不是被键盘盖住。
/// 根视图已忽略 SwiftUI 自动键盘安全区，由这里的 height 显式驱动面板上移，避免双重位移。
final class KeyboardObserver: ObservableObject {
    @Published var height: CGFloat = 0
    private var tokens: [NSObjectProtocol] = []

    init() {
        let nc = NotificationCenter.default
        let onChange: (Notification) -> Void = { [weak self] note in
            guard let self = self else { return }
            if note.name == UIResponder.keyboardWillHideNotification {
                withAnimation(.easeOut(duration: 0.22)) { self.height = 0 }
                return
            }
            guard let info = note.userInfo,
                  let value = info[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
            let frame = value.cgRectValue
            let window = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
                .first(where: { $0.isKeyWindow })
            let screenH = window?.bounds.height ?? UIScreen.main.bounds.height
            let top = window != nil ? window!.convert(frame, from: nil).minY : frame.minY
            let overlap = max(0, screenH - top)
            let duration = (info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
            withAnimation(.easeOut(duration: max(duration, 0.12))) { self.height = overlap }
        }
        tokens.append(nc.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main, using: onChange))
        tokens.append(nc.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main, using: onChange))
    }

    deinit {
        tokens.forEach { NotificationCenter.default.removeObserver($0) }
    }
}
