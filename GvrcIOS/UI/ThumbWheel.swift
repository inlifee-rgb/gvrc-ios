import UIKit

/// Clockwise in screen coordinates is a negative Windows wheel delta.
/// Integrate signed angular travel, ignoring the hub and jumps across it.
struct WheelArc {
    private(set) var angle: CGFloat?
    private var remainder: CGFloat = 0

    mutating func move(x: CGFloat, y: CGFloat, radius: CGFloat) -> Int {
        let distance = hypot(x, y)
        guard distance >= radius * 0.37, distance <= radius * 1.5 else {
            angle = nil
            remainder = 0
            return 0
        }
        let previous = angle
        let current = atan2(y, x)
        angle = current
        guard let previous = previous else { return 0 }
        let delta = atan2(sin(current - previous), cos(current - previous))
        guard abs(delta) <= .pi / 2 else {
            remainder = 0
            return 0
        }
        remainder -= delta * (10 / .pi)
        // Within one degree of a detent, tolerate subpixel differences from
        // touch sampling. Keep the signed residual, so full turns stay exact.
        let tolerance: CGFloat = 1.0 / 18.0
        let ticks = Int(remainder + (remainder < 0 ? -tolerance : tolerance))
        remainder -= CGFloat(ticks)
        return ticks
    }
}

enum ThumbZone: UInt8 {
    case pad = 0, left = 1, right = 2, ring = 3
    static func hit(x: CGFloat, y: CGFloat, radius: CGFloat) -> ThumbZone {
        let d = hypot(x, y)
        if d <= radius * 0.31 { return .pad }
        if d >= radius * 0.725 || abs(x) < d * 0.423 { return .ring }
        return x < 0 ? .left : .right
    }
}

struct MouseOptions: Equatable {
    var enabled = false
    var expanded = false
    var headerVisible = true
    var keyMapping = false
    var mouseButtons = false
}

/// All coordinates are local to the stationary remote canvas. The touch surface
/// and the artwork always share a frame, even while the artwork fades.
struct MouseLayout {
    static let side: CGFloat = 56
    let area: CGRect
    let grip: CGFloat
    let radius: CGFloat
    let top: CGFloat

    init?(safe: CGRect, options: MouseOptions) {
        let below = options.keyMapping && safe.width < 380
        let left: CGFloat = options.keyMapping && !below ? 166 : 8
        let right: CGFloat = options.mouseButtons ? 66 : 8
        let bottom: CGFloat = below ? 236 : 70
        let w = safe.width - left - right
        let h = safe.height - bottom - 8
        let handle: CGFloat = h >= 164 ? 44 : 36
        let diameter = min(w, h - handle, 148, max(124, h - handle - 66))
        guard w >= 96, diameter >= 96 else { return nil }
        area = CGRect(x: safe.minX + left, y: safe.minY + 8, width: w, height: h)
        grip = options.expanded ? handle : 0
        radius = (options.expanded ? diameter : Self.side) / 2
        top = options.headerVisible ? 66 : 0
    }

    func center(anchor: CGPoint) -> CGPoint {
        let x = area.minX + Self.side / 2 + anchor.x * (area.width - Self.side)
        let y = area.minY + Self.side / 2 + anchor.y * (area.height - Self.side)
        return clamp(CGPoint(x: x, y: y))
    }

    func clamp(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(area.maxX - radius, max(area.minX + radius, p.x)),
                y: min(area.maxY - radius, max(area.minY + top + grip + radius, p.y)))
    }

    func fraction(_ center: CGPoint) -> CGPoint {
        let x = (center.x - area.minX - Self.side / 2) / (area.width - Self.side)
        let y = (center.y - area.minY - Self.side / 2) / (area.height - Self.side)
        return CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
    }

    func frame(center: CGPoint) -> CGRect {
        CGRect(x: center.x - radius, y: center.y - radius - grip,
               width: 2 * radius, height: 2 * radius + grip)
    }

    /// Aim the arrow's tip just beyond the upper-left rim. If that point is
    /// off the desktop, prefer the nearest visible point clear of the controls.
    func arrowTip(anchor: CGPoint, desktop: CGRect) -> CGPoint? {
        let c = center(anchor: anchor)
        let base = area.intersection(desktop)
        guard !base.isEmpty else { return nil }
        let belowHeader = area.insetBy(dx: 0, dy: top / 2).offsetBy(dx: 0, dy: top / 2)
        let space = belowHeader.intersection(desktop)
        let box = space.isEmpty ? base : space
        let minX = box.minX + min(2, box.width / 2)
        let minY = box.minY + min(2, box.height / 2)
        let maxX = max(minX, box.maxX - min(20, box.width / 2))
        let maxY = max(minY, box.maxY - min(26, box.height / 2))
        // Small landscape disks still need room for the unscaled arrow.
        let d = max(radius + 4, radius * 0.72 + 23)
        let west = min(maxX, max(minX, c.x - d))
        let east = min(maxX, max(minX, c.x + d))
        let north = min(maxY, max(minY, c.y - d))
        let south = min(maxY, max(minY, c.y + d))
        let gripBox = CGRect(x: c.x - 25, y: c.y - radius - grip / 2 - 10, width: 50, height: 20)
        let preferred = CGPoint(x: west, y: north)
        var best = preferred
        var farthest: CGFloat = -1
        for p in [preferred, CGPoint(x: east, y: north), CGPoint(x: west, y: south), CGPoint(x: east, y: south),
                  CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: minY),
                  CGPoint(x: minX, y: maxY), CGPoint(x: maxX, y: maxY)] {
            let arrow = CGRect(origin: p, size: CGSize(width: 18, height: 24))
            let dx = max(0, arrow.minX - c.x, c.x - arrow.maxX)
            let dy = max(0, arrow.minY - c.y, c.y - arrow.maxY)
            let gap = hypot(dx, dy)
            if gap >= radius + 2 && !gripBox.intersects(arrow) { return p }
            if gap > farthest { farthest = gap; best = p }
        }
        return best
    }

    func contains(_ p: CGPoint) -> Bool {
        if grip == 0 { return CGRect(x: 0, y: 0, width: Self.side, height: Self.side).contains(p) }
        if p.y < grip { return p.y >= 0 && abs(p.x - radius) <= 42 }
        return hypot(p.x - radius, p.y - grip - radius) <= radius
    }
}

/// UIKit owns the entire contact from finger down to finger up. Only the
/// non-interactive drawing subview changes opacity. Never animate this view.
final class ThumbWheelView: UIView {
    var onExpand: ((Bool) -> Void)?
    var onButton: ((UInt8) -> Void)?
    var onMove: ((CGPoint) -> Void)?
    var onPadMove: ((CGPoint) -> Void)?
    var onWheel: ((Int) -> Void)?

    private let artwork = MouseArtwork(frame: .zero)
    private var options = MouseOptions()
    private var layout: MouseLayout?
    private var safeRect = CGRect.zero
    private let defaults = UserDefaults.standard
    private let xKey = "gvrc.s.wheelX"
    private let yKey = "gvrc.s.wheelY"
    private lazy var anchor = CGPoint(x: defaults.object(forKey: xKey) as? Double ?? 1,
                                      y: defaults.object(forKey: yKey) as? Double ?? 0.73)
    private var fade: DispatchWorkItem?
    private var tracking: UITouch?
    private var start = CGPoint.zero
    private var previous = CGPoint.zero
    private var initialCenter = CGPoint.zero
    private var repositioning = false
    private var dragged = false
    private var zone: ThumbZone?
    private var arc = WheelArc()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        backgroundColor = .clear
        isOpaque = false
        isExclusiveTouch = true
        isAccessibilityElement = true
        accessibilityTraits = .button
        addSubview(artwork)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            finish()
            fade?.cancel()
        } else if !isHidden { scheduleFade() }
    }

    // The session asks for the initial arrow before SwiftUI's next update.
    // Predict the expanded center using the same geometry that will draw it.
    func openingPoint(in desktop: CGRect) -> CGPoint? {
        guard options.enabled, !isHidden else { return nil }
        var open = options
        open.expanded = true
        return MouseLayout(safe: safeRect, options: open)?.arrowTip(anchor: anchor, desktop: desktop)
    }

    func configure(_ next: MouseOptions, safe: CGRect) {
        safeRect = safe
        let geometry = next.enabled ? MouseLayout(safe: safe, options: next) : nil
        let changed = options.expanded != next.expanded || (layout == nil) != (geometry == nil)
        if changed || layout?.area != geometry?.area { finish() }
        options = next
        layout = geometry
        guard let geometry else {
            isHidden = true
            fade?.cancel()
            return
        }
        isHidden = false
        if tracking == nil {
            place(geometry.center(anchor: anchor))
        }
        if changed {
            updateAccessibility()
            wake()
            scheduleFade()
        }
    }

    private func place(_ center: CGPoint) {
        guard let layout else { return }
        let target = layout.frame(center: center)
        if frame != target { frame = target }
        if artwork.frame != bounds { artwork.frame = bounds }
        artwork.grip = layout.grip
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        !isHidden && options.enabled && layout?.contains(point) == true
    }

    private func wake() {
        fade?.cancel()
        fade = nil
        artwork.fade(to: 1)
    }

    private func scheduleFade() {
        fade?.cancel()
        guard window != nil, !isHidden, tracking == nil else { return }
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.tracking == nil, !self.isHidden else { return }
            self.artwork.fade(to: self.options.expanded ? 0.54 : 0.43)
        }
        fade = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: task)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first, let layout, tracking == nil, !isHidden else { return }
        wake()
        tracking = touch
        start = touch.location(in: superview)
        previous = start
        initialCenter = CGPoint(x: frame.midX, y: frame.maxY - layout.radius)
        let local = touch.location(in: self)
        repositioning = !options.expanded || local.y < layout.grip
        if repositioning {
            artwork.pressed = true
            return
        }
        let hit = ThumbZone.hit(x: start.x - initialCenter.x, y: start.y - initialCenter.y,
                                radius: layout.radius)
        zone = hit
        artwork.zone = hit
        if hit == .left || hit == .right { onButton?(hit.rawValue) }
        if hit == .ring { sample(start) }
    }

    private func sample(_ p: CGPoint) {
        guard let layout else { return }
        let ticks = arc.move(x: p.x - initialCenter.x, y: p.y - initialCenter.y, radius: layout.radius)
        artwork.angle = arc.angle
        if ticks != 0 { onWheel?(ticks) }
    }

    private func advance(_ p: CGPoint) {
        guard let layout else { return }
        let dx = p.x - start.x
        let dy = p.y - start.y
        let threshold: CGFloat = options.expanded ? 4 : 10
        let from = dragged ? previous : start
        if hypot(dx, dy) > threshold { dragged = true }
        if repositioning {
            if dragged {
                let target = CGPoint(x: initialCenter.x + dx, y: initialCenter.y + dy)
                place(layout.clamp(target))
            }
        } else if zone == .pad {
            // The center is a trackpad. Only the grip can move the open controls.
            if dragged && p != from {
                onPadMove?(CGPoint(x: p.x - from.x, y: p.y - from.y))
            }
        } else if zone == .ring {
            sample(p)
        } else if dragged && p != from {
            // Keep the entire first stroke when a held button becomes a drag.
            onMove?(CGPoint(x: p.x - from.x, y: p.y - from.y))
        }
        previous = p
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = tracking, touches.contains(touch) else { return }
        advance(touch.location(in: superview))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = tracking, touches.contains(touch), let layout else { return }
        advance(touch.location(in: superview))
        let open = !options.expanded
        let toggle = !dragged && (open || zone == .pad)
        if repositioning && dragged {
            anchor = layout.fraction(CGPoint(x: frame.midX, y: frame.maxY - layout.radius))
            defaults.set(Double(anchor.x), forKey: xKey)
            defaults.set(Double(anchor.y), forKey: yKey)
        }
        finish()
        if toggle { onExpand?(open) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        finish()
    }

    private func finish() {
        guard tracking != nil else { return }
        tracking = nil
        if zone == .left || zone == .right { onButton?(0) }
        zone = nil
        arc = WheelArc()
        artwork.pressed = false
        artwork.zone = nil
        artwork.angle = nil
        dragged = false
        repositioning = false
        if let layout { place(layout.center(anchor: anchor)) }
        scheduleFade()
    }

    override func accessibilityActivate() -> Bool {
        guard !isHidden else { return false }
        onExpand?(!options.expanded)
        return true
    }

    private func updateAccessibility() {
        let open = options.expanded
        accessibilityIdentifier = open ? "remote.mouse.disk" : "remote.mouse.launcher"
        accessibilityLabel = open ? "单手鼠标" : "单手滚轮"
        accessibilityHint = open ? "拖中心控制鼠标，拖上方把手换位置。两侧按键，外圈滚动，轻点外侧收起" : "轻点展开，拖动换位置"
        var actions = [UIAccessibilityCustomAction]()
        if open {
            for (name, key) in [("鼠标左键", UInt8(1)), ("鼠标右键", UInt8(2))] {
                actions.append(UIAccessibilityCustomAction(name: name) { [weak self] _ in
                    guard let self, !self.isHidden, self.options.expanded else { return false }
                    self.onButton?(key)
                    self.onButton?(0)
                    return true
                })
            }
        }
        for (name, delta) in [("向上滚动", 1), ("向下滚动", -1)] {
            actions.append(UIAccessibilityCustomAction(name: name) { [weak self] _ in
                guard let self, !self.isHidden else { return false }
                self.onWheel?(delta)
                return true
            })
        }
        accessibilityCustomActions = actions
    }
}

/// Visual-only child. The parent remains the same hit-test target even during
/// the fade animation and while switching between the launcher and the disk.
private final class MouseArtwork: UIView {
    var grip: CGFloat = 0 { didSet { if oldValue != grip { setNeedsDisplay() } } }
    var pressed = false { didSet { setNeedsDisplay() } }
    var zone: ThumbZone? { didSet { setNeedsDisplay() } }
    var angle: CGFloat? { didSet { setNeedsDisplay() } }
    private let accent = UIColor(hex: 0xD3BEFF)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        isUserInteractionEnabled = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func fade(to opacity: Float) {
        let from = layer.presentation()?.opacity ?? layer.opacity
        layer.removeAnimation(forKey: "idle")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = opacity
        CATransaction.commit()
        if opacity < from {
            let dim = CABasicAnimation(keyPath: "opacity")
            dim.fromValue = from
            dim.toValue = opacity
            dim.duration = 0.23
            dim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(dim, forKey: "idle")
        }
    }

    private func capsule(_ rect: CGRect, _ fill: UIColor, _ stroke: UIColor) {
        let path = UIBezierPath(roundedRect: rect, cornerRadius: rect.height / 2)
        fill.setFill()
        path.fill()
        stroke.setStroke()
        path.stroke()
    }

    private func symbol(_ name: String, at p: CGPoint, size: CGFloat, color: UIColor) {
        let config = UIImage.SymbolConfiguration(pointSize: size, weight: .medium)
        guard let image = UIImage(systemName: name, withConfiguration: config)?.withTintColor(color, renderingMode: .alwaysOriginal) else { return }
        image.draw(at: CGPoint(x: p.x - image.size.width / 2, y: p.y - image.size.height / 2))
    }

    private func label(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat, color: UIColor = .white) {
        let attrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: color, .font: UIFont.systemFont(ofSize: size, weight: .medium)
        ]
        let extent = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: CGPoint(x: x - extent.width / 2, y: y - extent.height / 2), withAttributes: attrs)
    }

    override func draw(_ rect: CGRect) {
        let x = bounds.midX
        if grip == 0 {
            let center = CGPoint(x: x, y: bounds.midY)
            capsule(CGRect(x: x - 20, y: center.y - 20, width: 40, height: 40),
                    UIColor(hex: pressed ? 0x6446B3 : 0x252436, alpha: 0.9),
                    UIColor(hex: 0x8C82B3, alpha: 0.55))
            symbol("computermouse.fill", at: center, size: 21, color: UIColor(hex: 0xE3D9FF))
            return
        }

        capsule(CGRect(x: x - 25, y: grip / 2 - 10, width: 50, height: 20),
                UIColor(hex: pressed ? 0x6446B3 : 0x222131, alpha: 0.94), UIColor(hex: 0x7D719E, alpha: 0.5))
        UIColor(hex: 0xE2DBF5).setFill()
        for col in -2...2 {
            for row in [-1, 1] {
                let dot = CGRect(x: x + CGFloat(col * 6) - 1.35, y: grip / 2 + CGFloat(row * 3) - 1.35,
                                 width: 2.7, height: 2.7)
                UIBezierPath(ovalIn: dot).fill()
            }
        }

        // Draw in the disk's 204-point design space, centered at (0, 0).
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: x, y: grip + x)
        ctx.scaleBy(x: x / 102, y: x / 102)
        capsule(CGRect(x: -101.5, y: -101.5, width: 203, height: 203),
                UIColor(hex: 0x1C1B2A, alpha: 0.94), UIColor(hex: 0x9D8BCF, alpha: 0.56))

        for left in [true, false] {
            let active = zone == (left ? ThumbZone.left : ThumbZone.right)
            let mid: CGFloat = left ? .pi : 0
            let half: CGFloat = .pi * 65 / 180
            let key = UIBezierPath(arcCenter: .zero, radius: 51.5, startAngle: mid - half, endAngle: mid + half, clockwise: true)
            key.lineWidth = 41
            UIColor(hex: active ? 0x8662EA : 0x423859).setStroke()
            key.stroke()
            label(left ? "左" : "右", x: left ? -53 : 53, y: 0, size: 19)
            let y: CGFloat = left ? -68 : 68
            symbol(left ? "arrow.counterclockwise" : "arrow.clockwise", at: CGPoint(x: -17, y: y), size: 16, color: accent)
            label(left ? "上滚" : "下滚", x: 10, y: y, size: 14)
        }
        let activePad = zone == .pad
        capsule(CGRect(x: -28, y: -28, width: 56, height: 56),
                UIColor(hex: activePad ? 0x8662EA : 0x443465),
                UIColor(hex: 0xCCB9FF, alpha: activePad ? 1 : 0.72))
        let dot: CGFloat = activePad ? 13 : 10
        (activePad ? UIColor.white : UIColor(hex: 0xDFCEFF)).setFill()
        UIBezierPath(ovalIn: CGRect(x: -dot, y: -dot, width: dot * 2, height: dot * 2)).fill()
        func point(_ a: CGFloat, _ d: CGFloat) -> CGPoint { CGPoint(x: d * cos(a), y: d * sin(a)) }
        for index in 0..<40 {
            let a = CGFloat(index) * .pi / 20
            let major = index.isMultiple(of: 5)
            let tick = UIBezierPath()
            tick.move(to: point(a, major ? 87 : 90))
            tick.addLine(to: point(a, 92))
            tick.lineWidth = 1.5
            tick.lineCapStyle = .round
            (major ? accent : UIColor(hex: 0x7F749F, alpha: 0.55)).setStroke()
            tick.stroke()
        }
        if let a = angle {
            let trace = UIBezierPath(arcCenter: .zero, radius: 92, startAngle: a - 0.38, endAngle: a + 0.38, clockwise: true)
            trace.lineWidth = 4
            trace.lineCapStyle = .round
            UIColor(hex: 0xAB85FF).setStroke()
            trace.stroke()
            let p = point(a, 92)
            UIColor.white.setFill()
            UIBezierPath(ovalIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)).fill()
        }
    }
}
