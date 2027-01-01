import SwiftUI
import UIKit

/// 和 Android 共用判定顺序。确定滚轮或缩放以后，此次触摸不再切换操作。
private final class TwoFingerMotion {
    enum Intent { case pending, scroll, pinch }

    let first: CGPoint
    let second: CGPoint
    let mid: CGPoint
    let span: CGFloat
    private var leadingSince: TimeInterval?
    private(set) var intent = Intent.pending
    private(set) var tap = true

    init(_ a: CGPoint, _ b: CGPoint) {
        first = a
        second = b
        mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        span = max(hypot(b.x - a.x, b.y - a.y), 1)
    }

    func update(_ p: CGPoint, _ q: CGPoint, distance: CGFloat, time: TimeInterval) -> Intent {
        guard intent == .pending else { return intent }
        let dx1 = p.x - first.x
        let dy1 = p.y - first.y
        let dx2 = q.x - second.x
        let dy2 = q.y - second.y
        let a = hypot(dx1, dy1)
        let b = hypot(dx2, dy2)
        let travel = hypot(dx1 + dx2, dy1 + dy2) / 2
        let spread = abs(distance - span)
        let threshold = min(22, max(10, span * 0.065))
        if max(a, b) > 10 || spread >= threshold { tap = false }

        let dot = dx1 * dx2 + dy1 * dy2
        let bothMoving = min(a, b) >= 3
        if bothMoving && travel >= 20 && (dot >= 0.3 * a * b || travel >= 1.15 * spread) {
            intent = .scroll
        } else if bothMoving && dot < 0 && spread >= threshold && spread > 1.15 * travel {
            intent = .pinch
        } else if !bothMoving && spread >= 10 && spread >= 0.78 * max(a, b) {
            // 一根手指固定的捏合需要持续张合，给前后移动的两指留一点时间。
            if leadingSince == nil { leadingSince = time }
            if let since = leadingSince, time - since >= 0.056, spread >= 22 { intent = .pinch }
        } else {
            leadingSince = nil
        }
        if intent != .pending { tap = false }
        return intent
    }
}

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
    var onThumbDismiss: (() -> Void)?
    var onThumbStart: ((CGRect) -> CGPoint?)?
    var thumbBottom: CGFloat?
    var pointerSafeArea: CGRect?
    var onGesture: ((String) -> Void)?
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
    // 虚拟鼠标状态
    private var curNx: Float = 0.5
    private var curNy: Float = 0.5
    private(set) var thumbActive = false
    private(set) var thumbHeld: UInt8 = 0
    private var thumbGeneration = -1
    private var ignoreUntilDown = false
    private var gestureGeneration = -1
    private var movedSinceDown = false
    // 双指手势（捏合缩放 / 平移滚轮）
    private var primaryTouch: UITouch?
    private var secondaryTouch: UITouch?
    private var pair: TwoFingerMotion?
    private var consumingMulti = false
    private var prevDist: CGFloat = 1
    private var prevMid: CGPoint = .zero
    private var twoFingerTap = false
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

    func thumbMode(_ active: Bool, x: Float, y: Float) {
        guard active != thumbActive else { return }
        thumbButton(0)
        resetGesture()
        ignoreUntilDown = true
        thumbActive = active
        guard active else { onDot?(nil); return }
        _ = onTouchDown?()
        virtualMouse = true
        let origin = viewport.screenPoint(nx: 0, ny: 0)
        let end = viewport.screenPoint(nx: 1, ny: 1)
        let desktop = CGRect(x: origin.x, y: origin.y, width: end.x - origin.x, height: end.y - origin.y)
        // Opening is local. The first click or scroll uses this exact new tip.
        if let tip = onThumbStart?(desktop.intersection(bounds)) {
            (curNx, curNy) = viewport.normalized(tip)
        } else if bounds.contains(viewport.screenPoint(nx: x, ny: y)) {
            curNx = x
            curNy = y
        } else {
            let a = viewport.normalized(.zero)
            let b = viewport.normalized(CGPoint(x: bounds.width, y: bounds.height))
            curNx = (a.0 + b.0) / 2
            curNy = (a.1 + b.1) / 2
        }
        onCursor?(curNx, curNy)
        refreshArrow()
    }

    func thumbButton(_ button: UInt8) {
        if button == 0 {
            if thumbHeld != 0 && thumbGeneration == engine.connectionGeneration {
                engine.sendMouse(curNx, curNy, buttons: 0)
            }
            thumbHeld = 0
        } else {
            guard thumbActive, !viewOnly, !engine.paused, thumbHeld == 0, mode == .none, !consumingMulti else { return }
            thumbGeneration = engine.connectionGeneration
            thumbHeld = button
            engine.sendMouse(curNx, curNy, buttons: button)
            onGesture?(button == 1 ? "鼠标左键" : "鼠标右键")
        }
        refreshArrow()
    }

    // Once the pointer enters the edge band, reveal only content which is
    // actually offscreen. The axes are independent. Reversing releases the
    // pointer immediately, even if it started inside the band.
    static func edgePan(from old: CGFloat, to tip: CGFloat, imageMin: CGFloat, imageMax: CGFloat,
                        low: CGFloat, high: CGFloat) -> CGFloat {
        guard high > low else { return 0 }
        let band = min(30, (high - low) * 0.1)
        if tip < old || tip < low {
            let limit = old < low - 0.001 ? low + band : max(low, min(old, low + band))
            let reveal = min(limit - tip, low - imageMin)
            if reveal > 0.001 { return reveal }
        }
        if tip > old || tip > high {
            let limit = old > high + 0.001 ? high - band : min(high, max(old, high - band))
            let reveal = min(tip - limit, imageMax - high)
            if reveal > 0.001 { return -reveal }
        }
        return 0
    }

    private var canRevealDesktop: Bool {
        freeDrag || viewport.zoom > 1.001 || viewport.contentSize.width > bounds.width + 1 ||
            viewport.contentSize.height > bounds.height + 1
    }

    private func visibleTip(_ point: CGPoint) -> CGPoint {
        let safe = pointerSafeArea ?? bounds
        let bottom = min(safe.maxY, thumbBottom ?? bounds.height)
        return CGPoint(x: max(safe.minX, min(safe.maxX, point.x)),
                       y: max(safe.minY, min(bottom, point.y)))
    }

    private func movePointer(_ delta: CGPoint, gain: CGFloat) {
        guard delta != .zero else { return }
        let old = viewport.screenPoint(nx: curNx, ny: curNy)
        // Update the remote target first. Never carry beyond-desktop motion
        // forward into the next swipe, or change the perpendicular coordinate.
        let width = max(1, viewport.contentSize.width * viewport.zoom)
        let height = max(1, viewport.contentSize.height * viewport.zoom)
        curNx = max(0, min(1, curNx + Float(delta.x * gain / width)))
        curNy = max(0, min(1, curNy + Float(delta.y * gain / height)))
        if canRevealDesktop {
            let safe = pointerSafeArea ?? bounds
            let bottom = min(safe.maxY, thumbBottom ?? bounds.height)
            let tip = viewport.screenPoint(nx: curNx, ny: curNy)
            let start = viewport.screenPoint(nx: 0, ny: 0)
            let end = viewport.screenPoint(nx: 1, ny: 1)
            let dx = Self.edgePan(from: old.x, to: tip.x, imageMin: start.x, imageMax: end.x,
                                  low: safe.minX, high: safe.maxX)
            let dy = Self.edgePan(from: old.y, to: tip.y, imageMin: start.y, imageMax: end.y,
                                  low: safe.minY, high: bottom)
            if dx != 0 || dy != 0 { onPan?(CGPoint(x: dx, y: dy)) }
        }
        engine.sendMouse(curNx, curNy, buttons: vmDragging ? 1 : thumbHeld)
        onCursor?(curNx, curNy)
        onDot?(viewport.screenPoint(nx: curNx, ny: curNy))
    }

    func thumbMove(_ delta: CGPoint, withPad: Bool = false) {
        guard thumbActive, !viewOnly, !engine.paused, thumbHeld == 0 || thumbGeneration == engine.connectionGeneration else { return }
        movePointer(delta, gain: withPad ? 1 : 1.6)
    }

    func refreshArrow(wasVisible: Bool = false) {
        // A keyboard or fit change moves the video between touch events. Keep
        // an existing trackpad pointer over its real desktop target without
        // creating a pointer after cancel or sending an input packet.
        if thumbActive || (wasVisible && virtualMouse && !viewOnly) {
            onDot?(viewport.screenPoint(nx: curNx, ny: curNy))
        }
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

    private func scroll(_ p: CGPoint, at anchor: CGPoint? = nil) {
        let target = anchor ?? p
        guard !viewOnly, virtualMouse || viewport.contains(target) else { return }
        scrollAcc += horizontalScroll ? scrollLast.x - p.x : p.y - scrollLast.y
        scrollLast = p
        let ticks = Int(scrollAcc / 26)
        guard ticks != 0 else { return }
        // 每帧限幅，保留不足一格的余量。超出的整格不能留到静止抬手或反向滑动时再发。
        scrollAcc -= CGFloat(ticks) * 26
        let steps = max(-8, min(8, ticks))
        let (x, y) = virtualMouse ? (curNx, curNy) : viewport.normalized(target)
        let delta = Int16(steps * 120)
        if horizontalScroll {
            engine.sendHorizontalWheel(x, y, delta: delta)
            onGesture?(steps > 0 ? "滚轮向右" : "滚轮向左")
        } else {
            engine.sendMouse(x, y, buttons: 0, wheel: delta)
            onGesture?(steps > 0 ? "滚轮向上" : "滚轮向下")
        }
        onCursor?(x, y)
    }

    // A hold gives local feedback only. The first movement commits a drag;
    // a second finger can still request a right click at the original point.
    var onDragReady: (() -> Void)?
    private let holdDelay: TimeInterval = 0.43
    private var holdTask: DispatchWorkItem?
    private var holdGeneration = -1
    private var holdOrigin = CGPoint.zero
    private var vmDragging = false

    private func cancelHold() {
        holdTask?.cancel()
        holdTask = nil
    }

    private func watchHold() {
        cancelHold()
        guard mode == .pending, !viewOnly, virtualMouse || beganOnImage else { return }
        holdGeneration = engine.connectionGeneration
        let work = DispatchWorkItem { [weak self] in
            self?.prepareDrag(feedback: true)
        }
        holdTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + holdDelay, execute: work)
    }

    private func prepareDrag(feedback: Bool) {
        guard holdTask != nil, mode == .pending, !consumingMulti, !viewOnly, !engine.paused,
              !virtualMouse || !movedSinceDown, holdGeneration == engine.connectionGeneration else { return }
        cancelHold()
        mode = .longArmed
        holdOrigin = lastPoint
        if feedback {
            onDragReady?()
            onGesture?(virtualMouse ? "可拖动" : "可拖动 · 原地松开右键")
        }
    }

    private func armLongPress(_ touch: UITouch) {
        if touch.timestamp - downAt >= holdDelay {
            prepareDrag(feedback: touch.phase == .moved)
        }
    }

    private func releaseDrag() {
        cancelHold()
        if vmDragging {
            if holdGeneration == engine.connectionGeneration {
                engine.sendMouse(curNx, curNy, buttons: 0)
            }
            vmDragging = false
        } else if mode == .drag && gestureGeneration == engine.connectionGeneration {
            sendMouse(lastPoint, buttons: 0)
        }
    }

    private func activeTouches(_ event: UIEvent?, _ touches: Set<UITouch>) -> [UITouch] {
        let all = Array(event?.allTouches ?? touches)
        return all.filter { $0.view === self && $0.phase != .ended && $0.phase != .cancelled }
    }

    private func showDotIfNeeded(_ p: CGPoint) {
        // 0.8.11：单指触摸（含放大/键盘拖动）始终显示触点灰点；只有双指手势开始时隐藏（见 beginTwo）
        onDot?(p)
    }

    private func beginTwo(_ active: [UITouch], catching: Bool) {
        guard active.count == 2, !consumingMulti else { return }
        // allTouches 是无序集合。分次落下按 UITouch 身份，真正同时落下才用时间排序。
        if primaryTouch == nil {
            guard let first = active.min(by: { $0.timestamp < $1.timestamp }) else { return }
            primaryTouch = first
            downPoint = first.location(in: self)
            downAt = first.timestamp
            beganOnImage = !catching && viewport.contains(downPoint)
            movedSinceDown = false
            mode = .pending
        }
        guard let first = primaryTouch, active.contains(where: { $0 === first }),
              let second = active.first(where: { $0 !== first }) else { return }
        secondaryTouch = second
        let motion = TwoFingerMotion(first.location(in: self), second.location(in: self))
        twoFingerTap = (mode == .pending || mode == .longArmed) && !viewOnly &&
            (virtualMouse ? !movedSinceDown : beganOnImage) &&
            hypot(motion.first.x - downPoint.x, motion.first.y - downPoint.y) <= slop
        releaseDrag()
        onDot?(nil)
        mode = .none
        consumingMulti = true
        pair = motion
        prevDist = motion.span
        prevMid = motion.mid
        twoDownAt = max(first.timestamp, second.timestamp)
    }

    private func moveTwo() {
        guard let motion = pair, let first = primaryTouch, let second = secondaryTouch,
              first.phase != .cancelled, second.phase != .cancelled else { return }
        let a = first.location(in: self)
        let b = second.location(in: self)
        let distance = max(hypot(b.x - a.x, b.y - a.y), 1)
        let m = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let deciding = motion.intent == .pending
        switch motion.update(a, b, distance: distance, time: max(first.timestamp, second.timestamp)) {
        case .pending:
            return
        case .pinch:
            // Preserve the visible hot spot across pinch, without sending input.
            let pin = virtualMouse && !viewOnly ? visibleTip(viewport.screenPoint(nx: curNx, ny: curNy)) : nil
            if deciding { onZoomBegan?(motion.mid) }
            let before = viewport.zoom
            // 1× 继续捏小不能只移动中点，否则画面会偏移且没有还原按钮。
            if m != prevMid && (before > 1.001 || distance > prevDist) {
                onPan?(CGPoint(x: m.x - prevMid.x, y: m.y - prevMid.y))
            }
            if prevDist > 1 && distance > 1 { onZoomDelta?(distance / prevDist, m) }
            if let pin {
                (curNx, curNy) = viewport.normalized(pin)
                onCursor?(curNx, curNy)
                onDot?(viewport.screenPoint(nx: curNx, ny: curNy))
            }
            if before != viewport.zoom { onGesture?(viewport.zoom > before ? "放大画面" : "缩小画面") }
            prevDist = distance
            prevMid = m
        case .scroll:
            if deciding { beginScroll(from: motion.mid, to: m) }
            let target = viewport.contains(motion.mid) ? motion.mid : motion.first
            scroll(m, at: target)
        }
    }

    private func endTwo(_ touches: Set<UITouch>) {
        guard let motion = pair, let first = primaryTouch, let second = secondaryTouch else { return }
        // 抬指坐标也参与判定，避免短滑松开时误发右键。
        moveTwo()
        if motion.intent == .pinch { onZoomEnded?() }
        let now = max(first.timestamp, second.timestamp)
        let tap = twoFingerTap && motion.tap && !viewOnly &&
            first.phase != .cancelled && second.phase != .cancelled &&
            now - twoDownAt <= 0.42 && (touches.contains(second) || now - downAt <= 0.42)
        pair = nil
        primaryTouch = nil
        secondaryTouch = nil
        guard tap else { return }
        if virtualMouse {
            engine.sendMouse(curNx, curNy, buttons: 2)
            engine.sendMouse(curNx, curNy, buttons: 0)
            onCursor?(curNx, curNy)
        } else {
            sendMouse(downPoint, buttons: 2)
            sendMouse(downPoint, buttons: 0)
        }
        onGesture?("右键单击")
    }

    private func currentGesture() -> Bool {
        if gestureGeneration == engine.connectionGeneration { return true }
        resetGesture()
        return false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let active = activeTouches(event, touches)
        if active.count == touches.count {
            if mode != .none || consumingMulti { resetGesture() }
            ignoreUntilDown = thumbHeld != 0
            gestureGeneration = engine.connectionGeneration
        }
        guard !ignoreUntilDown, currentGesture() else { return }
        let catching = onTouchDown?() ?? false
        panSamples.removeAll(keepingCapacity: true)
        onActivity?()
        if active.count > 2 {
            resetGesture()
            consumingMulti = true
            return
        }
        if active.count == 2 {
            beginTwo(active, catching: catching)
            return
        }
        guard !consumingMulti else { return }
        if catching { onGesture?("停止滑行") }
        primaryTouch = touches.first
        if virtualMouse && !viewOnly {
            onVirtualBegan(touches, all: Array(event?.allTouches ?? touches))
            return
        }
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        downPoint = p
        lastPoint = p
        downAt = t.timestamp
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
            watchHold()
        }
    }

    private func panWithHint(_ delta: CGPoint) {
        let before = viewport.pan
        onPan?(delta)
        if before != viewport.pan { onGesture?("移动画面") }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !ignoreUntilDown, thumbHeld == 0, currentGesture() else { return }
        onActivity?()
        let active = activeTouches(event, touches)
        if consumingMulti {
            if active.count == 2 { moveTwo() }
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
        armLongPress(t)
        if mode == .pan {
            let dx = p.x - lastPoint.x
            let dy = p.y - lastPoint.y
            lastPoint = p
            recordPanSample(t.timestamp, p)
            if dx != 0 || dy != 0 {
                panWithHint(CGPoint(x: dx, y: dy))
            }
            return
        }
        lastPoint = p
        if mode == .longArmed {
            // 0.8.12：长按后拖动 = 左键按下保持拖动（框选文字/文件），框选从长按锚点开始；
            // 与放大画面平移不冲突：放大时先短拖平移，长按后再拖即进入框选。
            let adx = p.x - holdOrigin.x
            let ady = p.y - holdOrigin.y
            if adx * adx + ady * ady > 16 && active.count == 1 {
                mode = .drag
                sendMouse(downPoint, buttons: 1)
                onGesture?("左键拖动")
                if abs(p.x - downPoint.x) > 0.5 || abs(p.y - downPoint.y) > 0.5 {
                    sendMouse(p, buttons: 1)
                }
            }
            return
        }
        if mode == .pending {
            let dx = p.x - downPoint.x
            let dy = p.y - downPoint.y
            if dx * dx + dy * dy > slop * slop {
                if viewport.zoom > 1.001 || freeDrag {
                    // 放大状态下 / 键盘打开时，单指拖动 = 平移画面（键盘模式下 1× 也能把画面拖到任意位置）
                    mode = .pan
                    recordPanSample(t.timestamp, p)
                    panWithHint(CGPoint(x: dx, y: dy))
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
            onGesture?("左键拖动")
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !ignoreUntilDown, thumbHeld == 0, currentGesture() else { return }
        let active = activeTouches(event, touches)
        if consumingMulti {
            endTwo(touches)
            if active.isEmpty {
                consumingMulti = false
                mode = .none
                if !virtualMouse { onDot?(nil) }
            }
            return
        }
        primaryTouch = nil
        defer { cancelHold() }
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
        armLongPress(t)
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
            onGesture?("右键单击")
        case .pending where beganOnImage && viewport.contains(p):
            sendMouse(p, buttons: 1)
            sendMouse(p, buttons: 0)
            onGesture?("左键单击")
        default:
            break
        }
        mode = .none
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        resetGesture()
    }

    private func resetGesture() {
        ignoreUntilDown = true
        if pair?.intent == .pinch { onZoomEnded?() }
        primaryTouch = nil
        secondaryTouch = nil
        pair = nil
        consumingMulti = false
        releaseDrag()
        mode = .none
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
        downAt = t.timestamp
        movedSinceDown = false
        mode = .pending
        watchHold()
        onDot?(viewport.screenPoint(nx: curNx, ny: curNy))
    }

    private func onVirtualMoved(_ touches: Set<UITouch>, all: [UITouch]) {
        if all.count != 1 { return }
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        armLongPress(t)
        if mode == .longArmed {
            guard hypot(p.x - holdOrigin.x, p.y - holdOrigin.y) > 4, holdGeneration == engine.connectionGeneration else { return }
            vmDragging = true
            mode = .drag
            engine.sendMouse(curNx, curNy, buttons: 1)
            onGesture?("左键拖动")
        }
        advanceVirtualPointer(to: p)
    }

    private func advanceVirtualPointer(to p: CGPoint) {
        // Keep the pointer still through the tap slop. A tap outside the disk
        // is local, and a real drag must retain its entire initial displacement.
        if hypot(p.x - downPoint.x, p.y - downPoint.y) > slop { movedSinceDown = true }
        if thumbActive && !vmDragging && !movedSinceDown { return }
        let dx = p.x - lastPoint.x
        let dy = p.y - lastPoint.y
        lastPoint = p
        if thumbActive || canRevealDesktop {
            let delta = CGPoint(x: dx, y: dy)
            if thumbActive { thumbMove(delta) }
            else { movePointer(delta, gain: 1.6) }
            if !vmDragging && movedSinceDown { onGesture?("移动指针") }
            return
        }
        // 灵敏度：整屏宽滑动 ≈ 移动 1.6 屏指针距离
        let speed: Float = 1.6
        let w = Float(max(bounds.width, 1))
        let h = Float(max(bounds.height, 1))
        curNx = max(0, min(1, curNx + Float(dx) / w * speed))
        curNy = max(0, min(1, curNy + Float(dy) / h * speed))
        engine.sendMouse(curNx, curNy, buttons: vmDragging ? 1 : 0)
        if !vmDragging && movedSinceDown { onGesture?("移动指针") }
        onCursor?(curNx, curNy)
        onDot?(viewport.screenPoint(nx: curNx, ny: curNy))
    }

    private func onVirtualEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let left = activeTouches(event, touches)
        if !left.isEmpty {
            // 还有手指在屏上（双指手势中途抬起一指）：等最后一指抬起再判定
            return
        }
        let now = touches.first?.timestamp ?? downAt
        // The final sample can be delivered only in touchesEnded. Keep the
        // button down for that last delta, and leave tap jitter local.
        if let t = touches.first, !viewOnly, !engine.paused, mode == .pending || vmDragging {
            let p = t.location(in: self)
            if p != lastPoint && (vmDragging || movedSinceDown || hypot(p.x - downPoint.x, p.y - downPoint.y) > slop) {
                advanceVirtualPointer(to: p)
            }
        }
        if vmDragging { releaseDrag() }
        if !viewOnly && mode == .pending && !movedSinceDown && now - downAt < holdDelay {
            if thumbActive {
                mode = .none
                onThumbDismiss?()
                return
            }
            engine.sendMouse(curNx, curNy, buttons: 1)
            engine.sendMouse(curNx, curNy, buttons: 0)
            onGesture?("左键单击")
        }
        movedSinceDown = false
        mode = .none
    }
}
