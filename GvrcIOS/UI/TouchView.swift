import SwiftUI
import UIKit

struct TouchView: UIViewRepresentable {
    let engine: SessionEngine

    func makeUIView(context: Context) -> RemoteTouchUIView {
        RemoteTouchUIView(engine: engine)
    }

    func updateUIView(_ uiView: RemoteTouchUIView, context: Context) {}
}

/// 触控转鼠标：
///  - 单指轻点 = 左键单击；长按不动 = 右键单击；单指滑动 = 按住左键拖动
///  - 双指上下滑动 = 滚轮
/// 坐标归一化到远端画面（0~1）。
final class RemoteTouchUIView: UIView {
    private enum Mode {
        case none, pending, drag, scroll, done
    }

    private let engine: SessionEngine
    private let slop: CGFloat = 10
    private var downPoint: CGPoint = .zero
    private var lastPoint: CGPoint = .zero
    private var mode: Mode = .none
    private var scrollLastY: CGFloat = 0
    private var scrollAcc: CGFloat = 0
    private var longPressWork: DispatchWorkItem?

    init(engine: SessionEngine) {
        self.engine = engine
        super.init(frame: .zero)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func nx(_ x: CGFloat) -> Float {
        Float(max(0, min(1, x / max(bounds.width, 1))))
    }

    private func ny(_ y: CGFloat) -> Float {
        Float(max(0, min(1, y / max(bounds.height, 1))))
    }

    private func sendMouse(_ p: CGPoint, buttons: UInt8, wheel: Int16 = 0) {
        engine.sendMouse(nx(p.x), ny(p.y), buttons: buttons, wheel: wheel)
    }

    private func avgY(_ touches: [UITouch]) -> CGFloat {
        if touches.isEmpty { return 0 }
        var sum: CGFloat = 0
        for t in touches {
            sum += t.location(in: self).y
        }
        return sum / CGFloat(touches.count)
    }

    private func cancelLongPress() {
        longPressWork?.cancel()
        longPressWork = nil
    }

    private func scheduleLongPress() {
        cancelLongPress()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.mode == .pending else { return }
            let p = self.lastPoint
            self.sendMouse(p, buttons: 2)
            self.sendMouse(p, buttons: 0)
            self.mode = .done
        }
        longPressWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.52, execute: work)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let all = Array(event?.allTouches ?? touches)
        if all.count >= 2 {
            cancelLongPress()
            if mode == .pending || mode == .drag {
                if mode == .drag {
                    sendMouse(lastPoint, buttons: 0)
                }
                mode = .scroll
                scrollLastY = avgY(all)
                scrollAcc = 0
            }
            return
        }
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        downPoint = p
        lastPoint = p
        mode = .pending
        scrollAcc = 0
        sendMouse(p, buttons: 0)
        scheduleLongPress()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let all = Array(event?.allTouches ?? touches)
        if mode == .scroll {
            let ay = avgY(all)
            let dy = ay - scrollLastY
            scrollLastY = ay
            scrollAcc += dy
            var notches = 0
            while scrollAcc >= 26 && notches < 4 {
                scrollAcc -= 26
                notches += 1
            }
            while scrollAcc <= -26 && notches > -4 {
                scrollAcc += 26
                notches -= 1
            }
            if notches != 0, let t = all.first {
                let wheel = Int16(max(-1200, min(1200, notches * 120)))
                sendMouse(t.location(in: self), buttons: 0, wheel: wheel)
            }
            return
        }
        if mode == .done || mode == .none { return }
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        lastPoint = p
        if mode == .pending {
            let dx = p.x - downPoint.x
            let dy = p.y - downPoint.y
            if dx * dx + dy * dy > slop * slop {
                cancelLongPress()
                mode = .drag
                sendMouse(p, buttons: 1)
            }
        } else if mode == .drag && all.count == 1 {
            sendMouse(p, buttons: 1)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        cancelLongPress()
        if mode == .scroll {
            mode = .done
            return
        }
        guard let t = touches.first else {
            mode = .none
            return
        }
        let p = t.location(in: self)
        switch mode {
        case .drag:
            sendMouse(p, buttons: 0)
        case .pending:
            sendMouse(p, buttons: 1)
            sendMouse(p, buttons: 0)
        default:
            break
        }
        mode = .none
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        cancelLongPress()
        if mode == .drag {
            sendMouse(lastPoint, buttons: 0)
        }
        mode = .none
    }
}
