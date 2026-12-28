import SwiftUI
import UIKit

/// 触控层（三种模式 + 双指缩放/平移，与 Android 端一致）：
///  - 平板触控（默认）：单指轻点=左键单击，长按=右键，滑动=滚动，长按后拖动=框选，双指捏合=缩放，双指平移=滚轮；
///    放大状态（>1x）下单指拖动改为平移画面，轻点仍按缩放后坐标精确点击。
///  - 游戏模式（智能鼠标关闭）：按下立即左键按住，拖动即拖拽，无长按延迟（放大时同样先平移，轻点点击）。
///  - 虚拟鼠标：触控板式，单指滑动相对移动指针，轻点=左键，双指轻点=右键，双指滑动=滚轮 / 捏合缩放。
///  - 仅观看：不发送任何输入（仍会上报 onActivity 用于唤出工具栏）。
///
/// 0.8.1：触摸层固定覆盖整个画布容器（不随内容缩放/平移），坐标始终是稳定的容器坐标；
/// 缩放的锚点由外层 RemoteCanvasUIView 直接改 CALayer transform 处理，不再触发 SwiftUI 重绘。
final class RemoteTouchUIView: UIView {
    private enum Mode {
        case none, pending, drag, scroll, done, pan, longArmed
    }

    private enum TwoMode {
        case none, undecided, pinch, scroll, done
    }

    private let engine: SessionEngine
    var viewOnly = false {
        willSet { if newValue != viewOnly { resetGesture() } }
    }
    var virtualMouse = false {
        willSet { if newValue != virtualMouse { resetGesture() } }
    }
    var smartMouse = true
    /// 0.8.4：键盘/输入面板打开时为 true —— 单指滑动改为拖动整块远端画面（轻点仍是点击）。
    var freeDrag = false
    var viewport = TouchViewport()
    var onCursor: ((Float, Float) -> Void)?
    var onActivity: (() -> Void)?
    /// 0.8.4：触点提示位置（nil=隐藏）。触屏模式跟随手指；虚拟鼠标模式显示远端指针位置。
    var onDot: ((CGPoint?) -> Void)?
    var onZoomBegan: ((CGPoint) -> Void)?
    var onZoomDelta: ((CGFloat, CGPoint) -> Void)?
    var onZoomEnded: (() -> Void)?
    var onPan: ((CGPoint) -> Void)?
    var onPanFling: ((CGPoint) -> Void)?
    // 按下即制动，返回 true 表示这次轻按只用来接住滑行中的画面。
    var onTouchDown: (() -> Bool)?
    private var panSamples: [(TimeInterval, CGPoint)] = []

    private let slop: CGFloat = 10
    private var downPoint: CGPoint = .zero
    private var lastPoint: CGPoint = .zero
    private var downAt: TimeInterval = 0
    private var mode: Mode = .none
    private var beganOnImage = false
    private var horizontalScroll = false
    private var scrollLast = CGPoint.zero
    private var scrollAcc: CGFloat = 0
    private var longPressWork: DispatchWorkItem?
    /// 0.8.12：长按触发时的锚点，用于长按后拖动从原位置开始左键框选。
    private var longAnchor: CGPoint = .zero
    // 虚拟鼠标状态
    private var curNx: Float = 0.5
    private var curNy: Float = 0.5
    private var vmMoved: CGFloat = 0
    private var movedSinceDown = false
    // 双指手势（捏合缩放 / 平移滚轮）
    private var twoMode: TwoMode = .none
    private var startDist: CGFloat = 1
    private var prevDist: CGFloat = 1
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

    private func sendMouse(_ p: CGPoint, buttons: UInt8, wheel: Int16 = 0) {
        guard !viewOnly else { return }
        let (x, y) = viewport.normalized(p)
        engine.sendMouse(x, y, buttons: buttons, wheel: wheel)
        onCursor?(x, y)
    }

    private func beginScroll(from start: CGPoint, to p: CGPoint) {
        horizontalScroll = abs(p.x - start.x) > abs(p.y - start.y) * 1.3
        scrollLast = start
        scrollAcc = 0
    }

    private func scroll(_ p: CGPoint) {
        guard !viewOnly, virtualMouse || viewport.contains(p) else { return }
        scrollAcc += horizontalScroll ? scrollLast.x - p.x : p.y - scrollLast.y
        scrollLast = p
        let steps = max(-8, min(8, Int(scrollAcc / 26)))
        guard steps != 0 else { return }
        scrollAcc -= CGFloat(steps) * 26
        let (x, y) = virtualMouse ? (curNx, curNy) : viewport.normalized(p)
        let delta = Int16(steps * 120)
        if horizontalScroll {
            engine.sendHorizontalWheel(x, y, delta: delta)
        } else {
            engine.sendMouse(x, y, buttons: 0, wheel: delta)
        }
        onCursor?(x, y)
    }

    private func cancelLongPress() {
        longPressWork?.cancel()
        longPressWork = nil
    }

    private func scheduleLongPress() {
        cancelLongPress()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.mode == .pending, !self.virtualMouse, self.smartMouse, !self.viewOnly, self.beganOnImage else { return }
            // 0.8.12：长按先「解锁」为待判定态，暂不发任何鼠标键，彻底避免右键与左键框选冲突：
            //  - 长按后拖动 → 左键按下保持 + 移动 = 框选文字/文件（从长按锚点开始）；
            //  - 长按后原地抬手 → 右键点击 = 弹出右键菜单（复制等）。
            self.longAnchor = self.downPoint
            self.mode = .longArmed
        }
        longPressWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.48, execute: work)
    }

    private func remaining(_ event: UIEvent?, excluding touches: Set<UITouch>) -> [UITouch] {
        let all = Array(event?.allTouches ?? touches)
        return all.filter { $0.view === self && $0.phase != .ended && $0.phase != .cancelled }
    }

    private func activeTouches(_ event: UIEvent?, _ touches: Set<UITouch>) -> [UITouch] {
        let all = Array(event?.allTouches ?? touches)
        return all.filter { $0.view === self && $0.phase != .ended && $0.phase != .cancelled }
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

    private func showDotIfNeeded(_ p: CGPoint) {
        // 0.8.11：单指触摸（含放大/键盘拖动）始终显示触点灰点；只有双指手势开始时隐藏（见 beginTwo）
        onDot?(p)
    }

    private func beginTwo(_ active: [UITouch]) {
        guard active.count >= 2 else { return }
        cancelLongPress()
        if mode == .drag {
            sendMouse(lastPoint, buttons: 0)
        }
        onDot?(nil)
        mode = .none
        let t0 = active[0]
        let t1 = active[1]
        startDist = fingerDistance(t0, t1)
        prevDist = startDist
        let m = fingerMid(t0, t1)
        startMid = m
        prevMid = m
        scrollAcc = 0
        twoMoved = false
        twoDownAt = Date().timeIntervalSince1970
        twoMode = .undecided
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let catching = onTouchDown?() ?? false
        panSamples.removeAll(keepingCapacity: true)
        onActivity?()
        let active = activeTouches(event, touches)
        if active.count > 2 {
            resetGesture()
            twoMode = .done
            return
        }
        if active.count == 2 {
            if twoMode == .pinch { onZoomEnded?() }
            if twoMode == .done { return }
            beginTwo(active)
            return
        }
        if virtualMouse && !viewOnly {
            onVirtualBegan(touches, all: Array(event?.allTouches ?? touches))
            return
        }
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        downPoint = p
        lastPoint = p
        downAt = Date().timeIntervalSince1970
        scrollAcc = 0
        showDotIfNeeded(p)
        beganOnImage = !catching && viewport.contains(p)
        if viewport.zoom > 1.001 || freeDrag { recordPanSample(t.timestamp, p) }
        if !viewOnly && beganOnImage && !smartMouse && viewport.zoom <= 1.001 && !freeDrag {
            // 游戏模式：按下立即按住左键
            mode = .drag
            sendMouse(p, buttons: 1)
        } else {
            mode = .pending
            if !viewOnly && beganOnImage { scheduleLongPress() }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        onActivity?()
        let active = activeTouches(event, touches)
        if twoMode != .none {
            if twoMode == .done { return }
            guard active.count >= 2 else { return }
            let t0 = active[0]
            let t1 = active[1]
            let dist = fingerDistance(t0, t1)
            let scale = dist / startDist
            let m = fingerMid(t0, t1)
            if (twoMode == .undecided || twoMode == .scroll) &&
                abs(scale - 1) > (twoMode == .undecided ? 0.04 : 0.10) {
                twoMode = .pinch
                twoMoved = true
                onZoomBegan?(startMid)
            } else if twoMode == .undecided && hypot(m.x - startMid.x, m.y - startMid.y) > slop * 1.6 {
                twoMode = .scroll
                twoMoved = true
                beginScroll(from: startMid, to: m)
            }
            if twoMode == .pinch {
                // 0.8.9：逐帧增量——先按两指中点位移平移，再按两指距离增量缩放；锚点用当前中点，稳定不甩。
                let pdx = m.x - prevMid.x
                let pdy = m.y - prevMid.y
                if pdx != 0 || pdy != 0 { onPan?(CGPoint(x: pdx, y: pdy)) }
                if prevDist > 1 && dist > 1 { onZoomDelta?(dist / prevDist, m) }
                prevDist = dist
            } else if twoMode == .scroll && (virtualMouse || viewport.contains(startMid)) {
                scroll(m)
            }
            prevMid = m
            return
        }
        if virtualMouse && !viewOnly {
            onVirtualMoved(touches, all: active)
            return
        }
        if mode == .done || mode == .none { return }
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        showDotIfNeeded(p)
        if mode == .pan {
            let dx = p.x - lastPoint.x
            let dy = p.y - lastPoint.y
            lastPoint = p
            recordPanSample(t.timestamp, p)
            if dx != 0 || dy != 0 {
                onPan?(CGPoint(x: dx, y: dy))
            }
            return
        }
        lastPoint = p
        if mode == .longArmed {
            // 0.8.12：长按后拖动 = 左键按下保持拖动（框选文字/文件），框选从长按锚点开始；
            // 与放大画面平移不冲突：放大时先短拖平移，长按后再拖即进入框选。
            let adx = p.x - downPoint.x
            let ady = p.y - downPoint.y
            if adx * adx + ady * ady > slop * slop && active.count == 1 {
                mode = .drag
                sendMouse(longAnchor, buttons: 1)
                if abs(p.x - longAnchor.x) > 0.5 || abs(p.y - longAnchor.y) > 0.5 {
                    sendMouse(p, buttons: 1)
                }
            }
            return
        }
        if mode == .pending {
            let dx = p.x - downPoint.x
            let dy = p.y - downPoint.y
            if dx * dx + dy * dy > slop * slop {
                cancelLongPress()
                if viewport.zoom > 1.001 || freeDrag {
                    // 放大状态下 / 键盘打开时，单指拖动 = 平移画面（键盘模式下 1× 也能把画面拖到任意位置）
                    mode = .pan
                    recordPanSample(t.timestamp, p)
                    onPan?(CGPoint(x: dx, y: dy))
                } else if !beganOnImage || viewOnly {
                    mode = .done
                } else if smartMouse {
                    mode = .scroll
                    beginScroll(from: downPoint, to: p)
                    scroll(p)
                } else {
                    mode = .drag
                    sendMouse(p, buttons: 1)
                }
            }
        } else if mode == .scroll {
            scroll(p)
        } else if mode == .drag && active.count == 1 {
            sendMouse(p, buttons: 1)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        cancelLongPress()
        let active = activeTouches(event, touches)
        if twoMode != .none {
            if !active.isEmpty {
                // 还有手指没抬起：保持双指手势状态（undecided 不清成 done，否则「先后轻点」的第二指先抬起会漏判右键）
                return
            }
            let now = Date().timeIntervalSince1970
            if twoMode == .pinch {
                onZoomEnded?()
            } else if !viewOnly && twoMode == .undecided && !twoMoved && now - twoDownAt < 0.56 && (virtualMouse || viewport.contains(startMid)) {
                // 0.8.8：双指轻点（两根手指先后轻触同一时段内）→ 鼠标右键，触屏模式与虚拟鼠标都生效
                if virtualMouse {
                    engine.sendMouse(curNx, curNy, buttons: 2)
                    engine.sendMouse(curNx, curNy, buttons: 0)
                } else {
                    sendMouse(startMid, buttons: 2)
                    sendMouse(startMid, buttons: 0)
                }
            }
            twoMode = .none
            mode = .none
            if !virtualMouse && activeTouches(event, touches).isEmpty { onDot?(nil) }
            return
        }
        if virtualMouse && !viewOnly {
            onVirtualEnded(touches, with: event)
            return
        }
        if active.isEmpty { onDot?(nil) }
        if mode == .scroll {
            mode = .none
            return
        }
        guard let t = touches.first else {
            mode = .none
            return
        }
        let p = t.location(in: self)
        switch mode {
        case .pan:
            if p != lastPoint { onPan?(CGPoint(x: p.x - lastPoint.x, y: p.y - lastPoint.y)) }
            recordPanSample(t.timestamp, p)
            if let v = panReleaseVelocity(now: t.timestamp) { onPanFling?(v) }
            panSamples.removeAll(keepingCapacity: true)
        case .drag:
            sendMouse(p, buttons: 0)
        case .longArmed where viewport.contains(p):
            // 长按不动抬手 = 右键点击（弹出右键菜单，可选「复制」）
            sendMouse(p, buttons: 2)
            sendMouse(p, buttons: 0)
        case .pending where beganOnImage && viewport.contains(p):
            sendMouse(p, buttons: 1)
            sendMouse(p, buttons: 0)
        default:
            break
        }
        mode = .none
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        resetGesture()
    }

    private func resetGesture() {
        cancelLongPress()
        if twoMode == .pinch { onZoomEnded?() }
        if mode == .drag {
            sendMouse(lastPoint, buttons: 0)
        }
        mode = .none
        twoMode = .none
        panSamples.removeAll(keepingCapacity: true)
        onDot?(nil)
    }

    // MARK: - 惯性速度估算

    private func recordPanSample(_ ts: TimeInterval, _ p: CGPoint) {
        if let previous = panSamples.last, ts == previous.0 && p == previous.1 { return }
        panSamples.append((ts, p))
        // 只保留最近 100ms
        while let first = panSamples.first, ts - first.0 > 0.1, panSamples.count > 2 {
            panSamples.removeFirst()
        }
    }

    /// 松手速度（pt/s）：取最近 ~100ms 首尾位移/时间；若松手前手指已停住（>60ms 没动）或手速太慢则不滑行。
    private func panReleaseVelocity(now: TimeInterval) -> CGPoint? {
        guard panSamples.count >= 2, let last = panSamples.last, let first = panSamples.first else { return nil }
        // 找到最后一次真正有位移的采样时间
        var lastMoveTs = first.0
        for i in stride(from: panSamples.count - 1, to: 0, by: -1) {
            let a = panSamples[i - 1].1, b = panSamples[i].1
            if abs(a.x - b.x) > 0.5 || abs(a.y - b.y) > 0.5 { lastMoveTs = panSamples[i].0; break }
        }
        if now - lastMoveTs > 0.06 { return nil }
        let dt = last.0 - first.0
        guard dt > 0.008 else { return nil }
        var vx = (last.1.x - first.1.x) / CGFloat(dt)
        var vy = (last.1.y - first.1.y) / CGFloat(dt)
        // 指尖临停前反向微调时，不能把更早的反方向速度再带回来。
        if let recent = panSamples.last(where: { last.0 - $0.0 >= 0.032 }) {
            if vx * (last.1.x - recent.1.x) < 0 { vx = 0 }
            if vy * (last.1.y - recent.1.y) < 0 { vy = 0 }
        }
        let maxV: CGFloat = 6000
        vx = max(-maxV, min(maxV, vx))
        vy = max(-maxV, min(maxV, vy))
        if sqrt(vx * vx + vy * vy) < 120 { return nil }
        return CGPoint(x: vx, y: vy)
    }

    // MARK: - 虚拟鼠标（触控板式）

    private func onVirtualBegan(_ touches: Set<UITouch>, all: [UITouch]) {
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        downPoint = p
        lastPoint = p
        downAt = Date().timeIntervalSince1970
        movedSinceDown = false
        vmMoved = 0
        mode = .pending
        onDot?(viewport.screenPoint(nx: curNx, ny: curNy))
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
        onDot?(viewport.screenPoint(nx: curNx, ny: curNy))
    }

    private func onVirtualEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let left = remaining(event, excluding: touches)
        if !left.isEmpty {
            // 还有手指在屏上（双指手势中途抬起一指）：等最后一指抬起再判定
            return
        }
        let now = Date().timeIntervalSince1970
        if !viewOnly && mode == .pending && !movedSinceDown && now - downAt < 0.4 {
            engine.sendMouse(curNx, curNy, buttons: 1)
            engine.sendMouse(curNx, curNy, buttons: 0)
        }
        movedSinceDown = false
        vmMoved = 0
        mode = .none
    }
}
