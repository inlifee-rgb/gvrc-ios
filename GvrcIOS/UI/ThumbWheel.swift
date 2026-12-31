import SwiftUI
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
        let ticks = Int(remainder + (remainder < 0 ? -0.00001 : 0.00001))
        remainder -= CGFloat(ticks)
        return ticks
    }
}

enum ThumbZone: UInt8 {
    case pad = 0, left = 1, right = 2, ring = 3
    static func hit(x: CGFloat, y: CGFloat, radius: CGFloat) -> ThumbZone {
        let d = hypot(x, y)
        if d <= radius * 0.285 { return .pad }
        if d >= radius * 0.725 || abs(x) < d * 0.423 { return .ring }
        return x < 0 ? .left : .right
    }
}

/// Persist the fraction of the available travel, including on rotation.
/// The visual mouse remains 40 pt; taps also work in the surrounding margin.
private struct MouseBounds {
    static let side: CGFloat = 56
    let size: CGSize
    let bars: Bool

    func point(x: Double, y: Double, delta: CGSize) -> CGPoint {
        let edge = Self.side / 2
        let top = edge + (bars ? 66 : 0)
        let px = edge + CGFloat(x) * (size.width - Self.side)
        let py = edge + CGFloat(y) * (size.height - Self.side)
        return CGPoint(x: min(size.width - edge, max(edge, px + delta.width)),
                       y: min(size.height - edge, max(top, max(top, py) + delta.height)))
    }

    func fraction(at point: CGPoint) -> (Double, Double) {
        let edge = Self.side / 2
        let x = (point.x - edge) / max(1, size.width - Self.side)
        let y = (point.y - edge) / max(1, size.height - Self.side)
        return (Double(min(1, max(0, x))), Double(min(1, max(0, y))))
    }
}

/// The button handles an ordinary tap on its own. Only a recognized pan
/// cancels that tap. Moving the button must not change the pan's reference frame.
private struct MouseLauncher: UIViewRepresentable {
    let open: () -> Void
    let preview: (CGSize?) -> Void
    let drop: (CGSize) -> Void
    let scroll: (Int) -> Void

    private final class HitButton: UIButton {
        override var intrinsicContentSize: CGSize {
            CGSize(width: MouseBounds.side, height: MouseBounds.side)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIButton {
        let button = HitButton(frame: .zero)
        button.isAccessibilityElement = true
        let handler = context.coordinator
        button.accessibilityIdentifier = "remote.mouse.launcher"
        button.accessibilityLabel = "单手滚轮"
        button.accessibilityHint = "轻点展开，拖动换位置"
        button.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "向上滚动") { [weak handler] _ in
                handler?.owner.scroll(1)
                return handler != nil
            },
            UIAccessibilityCustomAction(name: "向下滚动") { [weak handler] _ in
                handler?.owner.scroll(-1)
                return handler != nil
            }
        ]
        button.addTarget(handler, action: #selector(Coordinator.press), for: .touchDown)
        button.addTarget(handler, action: #selector(Coordinator.tap), for: .touchUpInside)
        button.addTarget(handler, action: #selector(Coordinator.cancel), for: [.touchCancel, .touchUpOutside])
        let pan = UIPanGestureRecognizer(target: handler, action: #selector(Coordinator.move(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delaysTouchesBegan = false
        button.addGestureRecognizer(pan)
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.owner = self
    }

    @MainActor final class Coordinator: NSObject {
        var owner: MouseLauncher
        private var panning = false

        init(_ owner: MouseLauncher) { self.owner = owner }

        @objc func press() {
            if !panning { owner.preview(.zero) }
        }

        @objc func tap() {
            guard !panning else { return }
            owner.preview(nil)
            owner.open()
        }

        @objc func cancel() {
            if !panning { owner.preview(nil) }
        }

        @objc func move(_ pan: UIPanGestureRecognizer) {
            let offset = pan.translation(in: pan.view?.window)
            let delta = CGSize(width: offset.x, height: offset.y)
            switch pan.state {
            case .began, .changed:
                panning = true
                owner.preview(delta)
            case .ended:
                if panning { owner.drop(delta) }
                panning = false
                owner.preview(nil)
            case .cancelled, .failed:
                panning = false
                owner.preview(nil)
            default:
                break
            }
        }
    }
}

struct ThumbWheel: View {
    let expanded: Bool
    let barsVisible: Bool
    let onExpand: (Bool) -> Void
    let onMove: (CGPoint) -> Void
    let onButton: (UInt8) -> Void
    let onWheel: (Int) -> Void
    @AppStorage("gvrc.s.wheelX") private var x: Double = 1
    @AppStorage("gvrc.s.wheelY") private var y: Double = 0.73
    @State private var launcherDelta: CGSize?
    @GestureState private var gripDelta = CGSize.zero
    @GestureState private var gripping = false
    @State private var usingFace = false
    @State private var idle = false

    private var busy: Bool { launcherDelta != nil || gripping || usingFace }
    private var opacity: Double { busy || !idle ? 1 : (expanded ? 0.54 : 0.43) }

    var body: some View {
        GeometryReader { area in
            let size = area.size
            let handle: CGFloat = size.height >= 164 ? 44 : 36
            let diameter = min(size.width, size.height - handle, 204, max(132, size.height - handle - 66))
            if diameter >= 96 {
                if expanded {
                    let r = diameter / 2
                    let anchor = wheelPoint(size, r, handle, gripDelta)
                    WheelFace(diameter: diameter, onClose: { onExpand(false) }, onMove: onMove,
                              onButton: onButton, onWheel: onWheel, onTracking: { usingFace = $0 })
                        .id(diameter)
                        .opacity(opacity)
                        .position(anchor)
                    grip(size, r, handle)
                        .opacity(opacity)
                        .position(x: anchor.x, y: anchor.y - r - handle / 2)
                } else {
                    launcher(in: size)
                        .position(position(in: size, delta: launcherDelta ?? .zero))
                }
            } else if expanded {
                Color.clear.allowsHitTesting(false).onAppear { onExpand(false) }
            }
        }
        .task(id: [busy, expanded]) {
            idle = false
            guard !busy else { return }
            do { try await Task.sleep(nanoseconds: 2_500_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.23)) { idle = true }
        }
    }

    private func wheelPoint(_ size: CGSize, _ radius: CGFloat, _ handle: CGFloat, _ delta: CGSize) -> CGPoint {
        let p = position(in: size, delta: .zero)
        let startX = min(size.width - radius, max(radius, p.x))
        let limit = min(size.height - radius, radius + handle + (barsVisible ? 66 : 0))
        let startY = min(size.height - radius, max(limit, p.y))
        return CGPoint(x: min(size.width - radius, max(radius, startX + delta.width)),
                       y: min(size.height - radius, max(limit, startY + delta.height)))
    }

    private func grip(_ size: CGSize, _ radius: CGFloat, _ handle: CGFloat) -> some View {
        Canvas { context, bounds in
            for col in -2...2 {
                for row in [-1, 1] {
                    let dx = bounds.width / 2 + CGFloat(col * 7)
                    let dy = bounds.height / 2 + CGFloat(row * 3)
                    let dot = CGRect(x: dx - 1.6, y: dy - 1.6, width: 3.2, height: 3.2)
                    context.fill(Path(ellipseIn: dot), with: .color(Color(hex: 0xE2DBF5)))
                }
            }
        }
        .frame(width: 62, height: 25)
        .background(Capsule().fill(Color(hex: 0x222131, alpha: 0.94)))
        .overlay(Capsule().stroke(Color(hex: 0x7D719E, alpha: 0.5), lineWidth: 1))
        .frame(width: 84, height: handle).contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($gripping) { _, active, _ in active = true }
            .updating($gripDelta) { value, delta, _ in delta = value.translation }
            .onEnded { value in
                guard hypot(value.translation.width, value.translation.height) > 3 else { return }
                let point = wheelPoint(size, radius, handle, value.translation)
                remember(point, in: size)
            })
        .accessibilityLabel("拖动鼠标面板")
    }

    private func position(in size: CGSize, delta: CGSize) -> CGPoint {
        MouseBounds(size: size, bars: barsVisible).point(x: x, y: y, delta: delta)
    }

    private func remember(_ point: CGPoint, in size: CGSize) {
        let fractions = MouseBounds(size: size, bars: barsVisible).fraction(at: point)
        x = fractions.0
        y = fractions.1
    }

    private func launcher(in size: CGSize) -> some View {
        ZStack {
            // Fade the artwork alone. The full square button always has alpha 1.
            Image(systemName: "computermouse.fill")
                .font(.system(size: 21))
                .foregroundColor(Color(hex: 0xE3D9FF))
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color(hex: 0x252436, alpha: 0.90)))
                .overlay(Circle().stroke(Color(hex: 0x8C82B3, alpha: 0.55), lineWidth: 1))
                .opacity(opacity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            MouseLauncher(open: { onExpand(true) }, preview: { launcherDelta = $0 },
                          drop: { delta in
                              remember(position(in: size, delta: delta), in: size)
                          }, scroll: onWheel)
                .frame(width: MouseBounds.side, height: MouseBounds.side)
        }
    }
}

private struct WheelFace: View {
    let diameter: CGFloat
    let onClose: () -> Void
    let onMove: (CGPoint) -> Void
    let onButton: (UInt8) -> Void
    let onWheel: (Int) -> Void
    let onTracking: (Bool) -> Void

    @State private var arc = WheelArc()
    @GestureState private var tracking = false
    @State private var zone: ThumbZone?
    @State private var previous = CGPoint.zero
    @State private var dragged = false
    private let accent = Color(hex: 0xD3BEFF)
    private var scale: CGFloat { diameter / 204 }
    private var radius: CGFloat { diameter / 2 }

    var body: some View {
        ZStack {
            Circle().fill(Color(hex: 0x1C1B2A, alpha: 0.94))
            Circle().strokeBorder(Color(hex: 0x9D8BCF, alpha: 0.56), lineWidth: 1)
            track
            label(up: true)
            label(up: false)
            ForEach([true, false], id: \.self) { left in
                Text(left ? "左" : "右")
                    .font(.system(size: 16 * scale, weight: .medium)).foregroundColor(.white)
                    .offset(x: (left ? -52 : 52) * scale)
            }
            VStack(spacing: 2) {
                Image(systemName: "xmark").font(.system(size: 12 * scale, weight: .semibold)).foregroundColor(.white)
                Text("移指针").font(.system(size: 10 * scale)).foregroundColor(accent)
            }
            .frame(width: 54 * scale, height: 54 * scale)
            .background(Circle().fill(Color(hex: 0x302F40)))
            .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 1))
        }
        .frame(width: diameter, height: diameter)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0)
            .updating($tracking) { _, active, _ in active = true }
            .onChanged { value in
                if zone == nil {
                    onTracking(true)
                    let start = value.startLocation
                    let hit = ThumbZone.hit(x: start.x - radius, y: start.y - radius, radius: radius)
                    zone = hit
                    previous = start
                    if hit == .left || hit == .right { onButton(hit.rawValue) }
                    if hit == .ring { sample(start) }
                }
                if hypot(value.translation.width, value.translation.height) > 4 { dragged = true }
                if zone == .ring {
                    sample(value.location)
                } else if dragged {
                    onMove(CGPoint(x: value.location.x - previous.x, y: value.location.y - previous.y))
                }
                previous = value.location
            }
            .onEnded { value in
                if zone == .ring { sample(value.location) }
                let close = zone == .pad && !dragged && hypot(value.translation.width, value.translation.height) <= 4
                clear()
                if close { onClose() }
            })
        .onDisappear { clear() }
        .onChange(of: tracking) { active in if !active { clear() } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("单手滚轮")
        .accessibilityHint("中心拖动移动指针，外圈顺时针向下，逆时针向上。轻点收起")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onClose() }
        .accessibilityAction(named: Text("鼠标左键")) { onButton(1); onButton(0) }
        .accessibilityAction(named: Text("鼠标右键")) { onButton(2); onButton(0) }
        .accessibilityAction(named: Text("向上滚动")) { onWheel(1) }
        .accessibilityAction(named: Text("向下滚动")) { onWheel(-1) }
    }

    private func sample(_ point: CGPoint) {
        let ticks = arc.move(x: point.x - radius, y: point.y - radius, radius: radius)
        if ticks != 0 { onWheel(ticks) }
    }

    private func clear() {
        onTracking(false)
        arc = WheelArc()
        if zone == .left || zone == .right { onButton(0) }
        zone = nil
        dragged = false
    }

    private func label(up: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: up ? "arrow.counterclockwise" : "arrow.clockwise")
                .font(.system(size: 14 * scale, weight: .semibold))
                .foregroundColor(accent)
            Text(up ? "上滚" : "下滚")
                .font(.system(size: 12 * scale, weight: .medium))
                .foregroundColor(.white)
        }
        .offset(y: (up ? -68 : 68) * scale)
    }

    private var track: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let r = size.width * 0.45
            func point(_ angle: CGFloat, _ distance: CGFloat) -> CGPoint {
                CGPoint(x: center.x + distance * cos(angle), y: center.y + distance * sin(angle))
            }
            for left in [true, false] {
                let pressed = zone == (left ? ThumbZone.left : ThumbZone.right)
                let color = Color(hex: pressed ? 0x8662EA : 0x423859)
                var key = Path()
                key.addArc(center: center, radius: radius * 0.505, startAngle: .degrees(left ? 115 : -65),
                           endAngle: .degrees(left ? 245 : 65), clockwise: false)
                context.stroke(key, with: .color(color), lineWidth: radius * 0.406)
            }
            for i in 0..<40 {
                let a = CGFloat(i) * .pi / 20
                let major = i.isMultiple(of: 5)
                var tick = Path()
                tick.move(to: point(a, r - (major ? 5 : 2)))
                tick.addLine(to: point(a, r))
                let color = major ? accent : Color(hex: 0x7F749F, alpha: 0.55)
                context.stroke(tick, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            }
            if let a = arc.angle {
                let degrees = Double(a) * 180 / .pi
                var trace = Path()
                trace.addArc(center: center, radius: r, startAngle: .degrees(degrees - 22),
                             endAngle: .degrees(degrees + 22), clockwise: false)
                context.stroke(trace, with: .color(Color(hex: 0xAB85FF)), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                let p = point(a, r)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(.white))
            }
        }
    }
}
