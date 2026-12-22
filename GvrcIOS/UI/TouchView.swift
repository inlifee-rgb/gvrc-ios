import SwiftUI
import UIKit

/// 触控层（三种模式 + 双指缩放/平移，与 Android 端一致）：
///  - 平板触控（默认）：单指轻点=左键单击，长按=右键，滑动=按住左键拖动，双指捏合=缩放，双指平移=滚轮；
///    放大状态（>1x）下单指拖动改为平移画面，轻点仍按缩放后坐标精确点击。
///  - 游戏模式（智能鼠标关闭）：按下立即左键按住，拖动即拖拽，无长按延迟（放大时同样先平移，轻点点击）。
///  - 虚拟鼠标：触控板式，单指滑动相对移动指针，轻点=左键，双指轻点=右键，双指滑动=滚轮 / 捏合缩放。
///  - 仅观看：不发送任何输入（仍会上报 onActivity 用于唤出工具栏）。
struct TouchView: UIViewRepresentable {
    let engine: SessionEngine
    var viewOnly: Bool = false
    var virtualMouse: Bool = false
    var smartMouse: Bool = true
    var zoomScale: CGFloat = 1
    var onCursor: ((Float, Float) -> Void)? = nil
    var onActivity: (() -> Void)? = nil
    var onZoom: ((CGFloat, CGPoint) -> Void)? = nil
    var onPan: ((CGPoint) -> Void)? = nil

    func makeUIView(context: Context) -> RemoteTouchUIView {
        let v = RemoteTouchUIView(engine: engine)
        v.viewOnly = viewOnly
        v.virtualMouse = virtualMouse
        v.smartMouse = smartMouse
        v.zoomScale = zoomScale
        v.onCursor = onCursor
        v.onActivity = onActivity
        v.onZoom = onZoom
        v.onPan = onPan
        return v
    }

    func updateUIView(_ uiView: RemoteTouchUIView, context: Context) {
        uiView.viewOnly = viewOnly
        uiView.virtualMouse = virtualMouse
        uiView.smartMouse = smartMouse
        uiView.zoomScale = zoomScale
        uiView.onCursor = onCursor
        uiView.onActivity = onActivity
        uiView.onZoom = onZoom
        uiView.onPan = onPan
    }
}

final class RemoteTouchUIView: UIView {
    private enum Mode {
        case none, pending, drag, scroll, done, pan
    }

    private enum TwoMode {
        case none, undecided, pinch, scroll, done
    }

    private let engine: SessionEngine
    var viewOnly = false
    var virtualMouse = false
    var smartMouse = true
    var zoomScale: CGFloat = 1
    var onCursor: ((Float, Float) -> Void)?
    var onActivity: (() -> Void)?
    var onZoom: ((CGFloat, CGPoint) -> Void)?
    var onPan: ((CGPoint) -> Void)?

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
    // 双指手势（捏合缩放 / 平移滚轮）
    private var twoMode: TwoMode = .none
    private var startDist: CGFloat = 1
    private var startZoom: CGFloat = 1
    private var prevMid: CGPoint = .zero
    private var startMid: CGPoint = .zero
    private var twoMoved = false
    private var twoDownAt: TimeInterval = 0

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

    private func activeTouches(_ event: UIEvent?, _ touches: Set<UITouch>) -> [UITouch] {
        let all = Array(event?.allTouches ?? touches)
        return all.filter { $0.phase != .ended && $0.phase != .cancelled }
    }

    private func fingerDistance(_ t0: UITouch, _ t1: UITouch) -> CGFloat {
        let a = t0.location(in: self)
        let b = t1.location(in: self)
        let dx = a.x - b.x
        let dy = a.y - b.y
        return max(sqrt(dx * dx + dy * dy), 1)
    }

    private func fingerMid(_ t0: UITouch, _ t1: UITouch) -> CGPoint {
        let a = t0.location(in: self)
        let b = t1.location(in: self)
        return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }

    private func beginTwo(_ active: [UITouch]) {
        guard active.count >= 2 else { return }
        cancelLongPress()
        if mode == .drag {
            sendMouse(lastPoint, buttons: 0)
        }
        mode = .none
        let t0 = active[0]
        let t1 = active[1]
        startDist = fingerDistance(t0, t1)
        startZoom = zoomScale
        let m = fingerMid(t0, t1)
        startMid = m
        prevMid = m
        scrollAcc = 0
        twoMoved = false
        twoDownAt = Date().timeIntervalSince1970
        twoMode = .undecided
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        onActivity?()
        if viewOnly { return }
        let active = activeTouches(event, touches)
        if active.count >= 2 {
            beginTwo(active)
            return
        }
        if virtualMouse {
            onVirtualBegan(touches, all: Array(event?.allTouches ?? touches))
            return
        }
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        downPoint = p
        lastPoint = p
        downAt = Date().timeIntervalSince1970
        scrollAcc = 0
        if !smartMouse && zoomScale <= 1.01 {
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
        let active = activeTouches(event, touches)
        if twoMode != .none {
            if twoMode == .done { return }
            guard active.count >= 2 else { return }
            let t0 = active[0]
            let t1 = active[1]
            let scale = fingerDistance(t0, t1) / startDist
            let m = fingerMid(t0, t1)
            if twoMode == .undecided {
                if abs(scale - 1) > 0.08 {
                    twoMode = .pinch
                    twoMoved = true
                } else if sqrt((m.x - startMid.x) * (m.x - startMid.x) + (m.y - startMid.y) * (m.y - startMid.y)) > slop * 1.6 {
                    twoMode = .scroll
                    twoMoved = true
                    scrollLastY = m.y
                    scrollAcc = 0
                }
            }
            if twoMode == .pinch {
                let delta = CGPoint(x: m.x - prevMid.x, y: m.y - prevMid.y)
                if delta.x != 0 || delta.y != 0 {
                    onPan?(delta)
                }
                onZoom?(startZoom * scale, m)
            } else if twoMode == .scroll {
                let dy = m.y - scrollLastY
                scrollLastY = m.y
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
                if notches != 0 {
                    let wheel = Int16(max(-1200, min(1200, notches * 120)))
                    sendMouse(m, buttons: 0, wheel: wheel)
                }
            }
            prevMid = m
            return
        }
        if virtualMouse {
            onVirtualMoved(touches, all: active)
            return
        }
        if mode == .done || mode == .none { return }
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        if mode == .pan {
            let dx = p.x - lastPoint.x
            let dy = p.y - lastPoint.y
            lastPoint = p
            if dx != 0 || dy != 0 {
                onPan?(CGPoint(x: dx, y: dy))
            }
            return
        }
        lastPoint = p
        if mode == .pending {
            let dx = p.x - downPoint.x
            let dy = p.y - downPoint.y
            if dx * dx + dy * dy > slop * slop {
                cancelLongPress()
                if zoomScale > 1.01 {
                    // 放大状态下单指拖动 = 平移画面，不向远端发送拖拽
                    mode = .pan
                } else {
                    mode = .drag
                    sendMouse(p, buttons: 1)
                }
            }
        } else if mode == .drag && active.count == 1 {
            sendMouse(p, buttons: 1)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if viewOnly { return }
        cancelLongPress()
        let active = activeTouches(event, touches)
        if twoMode != .none {
            if !active.isEmpty {
                // 还有手指没抬起：吸收剩余动作直到全部抬起
                if twoMode == .undecided { twoMode = .done }
                return
            }
            let now = Date().timeIntervalSince1970
            if virtualMouse && twoMode == .undecided && !twoMoved && now - twoDownAt < 0.48 {
                // 虚拟鼠标：双指轻点 = 右键
                engine.sendMouse(curNx, curNy, buttons: 2)
                engine.sendMouse(curNx, curNy, buttons: 0)
            }
            twoMode = .none
            mode = .none
            return
        }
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
        twoMode = .none
    }

    // MARK: - 虚拟鼠标（触控板式）

    private func onVirtualBegan(_ touches: Set<UITouch>, all: [UITouch]) {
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
