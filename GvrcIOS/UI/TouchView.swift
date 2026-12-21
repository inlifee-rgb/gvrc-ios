import SwiftUI
import UIKit

/// 触控层（三种模式，与 Android 端一致）：
///  - 平板触控（默认）：单指轻点=左键单击，长按=右键，滑动=按住左键拖动，双指滑动=滚轮；坐标绝对映射到远端画面。
///  - 游戏模式（智能鼠标关闭）：按下立即左键按住，拖动即拖拽，无长按延迟。
///  - 虚拟鼠标：触控板式，单指滑动相对移动指针，轻点=左键，双指轻点=右键，双指滑动=滚轮。
///  - 仅观看：不发送任何输入（仍会上报 onActivity 用于唤出工具栏）。
struct TouchView: UIViewRepresentable {
    let engine: SessionEngine
    var viewOnly: Bool = false
    var virtualMouse: Bool = false
    var smartMouse: Bool = true
    var onCursor: ((Float, Float) -> Void)? = nil
    var onActivity: (() -> Void)? = nil

    func makeUIView(context: Context) -> RemoteTouchUIView {
        let v = RemoteTouchUIView(engine: engine)
        v.viewOnly = viewOnly
        v.virtualMouse = virtualMouse
        v.smartMouse = smartMouse
        v.onCursor = onCursor
        v.onActivity = onActivity
        return v
    }

    func updateUIView(_ uiView: RemoteTouchUIView, context: Context) {
        uiView.viewOnly = viewOnly
        uiView.virtualMouse = virtualMouse
        uiView.smartMouse = smartMouse
        uiView.onCursor = onCursor
        uiView.onActivity = onActivity
    }
}

final class RemoteTouchUIView: UIView {
    private enum Mode {
        case none, pending, drag, scroll, done
    }

    private let engine: SessionEngine
    var viewOnly = false
    var virtualMouse = false
    var smartMouse = true
    var onCursor: ((Float, Float) -> Void)?
    var onActivity: (() -> Void)?

    private let slop: CGFloat = 10
    private var downPoint: CGPoint = .zero
    private var lastPoint: CGPoint = .zero
    private var downAt: TimeInterval = 0
    private var mode: Mode = .none
    private var scrollLastY: CGFloat = 0
    private var scrollAcc: CGFloat = 0
    private var longPressWork: DispatchWorkItem?
    // 虚拟鼠标状态
    private var curNx: Float = 0.5
    private var curNy: Float = 0.5
    private var vmMoved: CGFloat = 0
    private var movedSinceDown = false
    private var twoFingerTap = false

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
        let x = nx(p.x)
        let y = ny(p.y)
        engine.sendMouse(x, y, buttons: buttons, wheel: wheel)
        onCursor?(x, y)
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
            guard let self = self, self.mode == .pending, !self.virtualMouse, self.smartMouse else { return }
            let p = self.lastPoint
            self.sendMouse(p, buttons: 2)
            self.sendMouse(p, buttons: 0)
            self.mode = .done
        }
        longPressWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.52, execute: work)
    }

    private func remaining(_ event: UIEvent?, excluding touches: Set<UITouch>) -> [UITouch] {
        let all = Array(event?.allTouches ?? touches)
        return all.filter { $0.phase != .ended && $0.phase != .cancelled }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        onActivity?()
        if viewOnly { return }
        let all = Array(event?.allTouches ?? touches)
        if virtualMouse {
            onVirtualBegan(touches, all: all)
            return
        }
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
        downAt = Date().timeIntervalSince1970
        scrollAcc = 0
        if !smartMouse {
            // 游戏模式：按下立即按住左键
            mode = .drag
            sendMouse(p, buttons: 1)
        } else {
            mode = .pending
            sendMouse(p, buttons: 0)
            scheduleLongPress()
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        onActivity?()
        if viewOnly { return }
        let all = Array(event?.allTouches ?? touches)
        if virtualMouse {
            onVirtualMoved(touches, all: all)
            return
        }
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
        if viewOnly { return }
        cancelLongPress()
        if virtualMouse {
            onVirtualEnded(touches, with: event)
            return
        }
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

    // MARK: - 虚拟鼠标（触控板式）

    private func onVirtualBegan(_ touches: Set<UITouch>, all: [UITouch]) {
        if all.count >= 2 {
            // 第二指落下：进入滚动/右键判定
            twoFingerTap = true
            mode = .scroll
            scrollLastY = avgY(all)
            scrollAcc = 0
            return
        }
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        downPoint = p
        lastPoint = p
        downAt = Date().timeIntervalSince1970
        movedSinceDown = false
        twoFingerTap = false
        vmMoved = 0
        mode = .pending
    }

    private func onVirtualMoved(_ touches: Set<UITouch>, all: [UITouch]) {
        if mode == .scroll {
            let ay = avgY(all)
            let dy = ay - scrollLastY
            scrollLastY = ay
            scrollAcc += dy
            vmMoved += abs(dy)
            if vmMoved > slop { movedSinceDown = true }
            var notches = 0
            while scrollAcc >= 26 && notches < 4 {
                scrollAcc -= 26
                notches += 1
            }
            while scrollAcc <= -26 && notches > -4 {
                scrollAcc += 26
                notches -= 1
            }
            if notches != 0 {
                let wheel = Int16(max(-1200, min(1200, notches * 120)))
                engine.sendMouse(curNx, curNy, buttons: 0, wheel: wheel)
            }
            return
        }
        if all.count != 1 { return }
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        let dx = p.x - lastPoint.x
        let dy = p.y - lastPoint.y
        lastPoint = p
        vmMoved += abs(dx) + abs(dy)
        if vmMoved > slop { movedSinceDown = true }
        // 灵敏度：整屏宽滑动 ≈ 移动 1.6 屏指针距离
        let speed: Float = 1.6
        let w = Float(max(bounds.width, 1))
        let h = Float(max(bounds.height, 1))
        curNx = max(0, min(1, curNx + Float(dx) / w * speed))
        curNy = max(0, min(1, curNy + Float(dy) / h * speed))
        engine.sendMouse(curNx, curNy, buttons: 0)
        onCursor?(curNx, curNy)
    }

    private func onVirtualEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let left = remaining(event, excluding: touches)
        if !left.isEmpty {
            // 还有手指在屏上（双指手势中途抬起一指）：等最后一指抬起再判定
            return
        }
        let now = Date().timeIntervalSince1970
        if twoFingerTap {
            // 双指轻点 = 右键；双指滑动过则不触发
            if !movedSinceDown {
                engine.sendMouse(curNx, curNy, buttons: 2)
                engine.sendMouse(curNx, curNy, buttons: 0)
            }
        } else if mode == .pending && !movedSinceDown && now - downAt < 0.4 {
            engine.sendMouse(curNx, curNy, buttons: 1)
            engine.sendMouse(curNx, curNy, buttons: 0)
        }
        twoFingerTap = false
        movedSinceDown = false
        vmMoved = 0
        mode = .none
    }
}
