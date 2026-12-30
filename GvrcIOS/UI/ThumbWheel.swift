import SwiftUI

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

struct ThumbWheel: View {
    let onActivity: () -> Void
    let onWheel: (Int) -> Void
    @AppStorage("gvrc.s.wheelX") private var x: Double = 1
    @AppStorage("gvrc.s.wheelY") private var y: Double = 0.73
    @State private var expanded = false
    @GestureState private var translation = CGSize.zero
    @GestureState private var movingButton = false
    @State private var dragged = false

    var body: some View {
        GeometryReader { area in
            let size = area.size
            let diameter = min(size.width, size.height, 152)
            if diameter >= 116 {
                let anchor = position(in: size, delta: translation)
                if expanded {
                    let r = diameter / 2
                    WheelFace(diameter: diameter, onClose: { expanded = false }, onWheel: onWheel)
                        .id(size.width)
                        .position(x: min(size.width - r, max(r, anchor.x)),
                                  y: min(size.height - r, max(r, anchor.y)))
                } else {
                    launcher(in: size)
                        .position(anchor)
                }
            }
        }
    }

    private func position(in size: CGSize, delta: CGSize) -> CGPoint {
        let px = 24 + CGFloat(x) * (size.width - 48) + delta.width
        let py = 24 + CGFloat(y) * (size.height - 48) + delta.height
        return CGPoint(x: min(size.width - 24, max(24, px)),
                       y: min(size.height - 24, max(24, py)))
    }

    private func launcher(in size: CGSize) -> some View {
        Image(systemName: "computermouse.fill")
            .font(.system(size: 21))
            .foregroundColor(Color(hex: 0xE3D9FF))
            .frame(width: 40, height: 40)
            .background(Circle().fill(Color(hex: 0x252436, alpha: 0.90)))
            .overlay(Circle().stroke(Color(hex: 0x8C82B3, alpha: 0.55), lineWidth: 1))
            .frame(width: 48, height: 48)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .updating($movingButton) { _, active, _ in active = true }
                .updating($translation) { value, state, _ in
                    if hypot(value.translation.width, value.translation.height) > 7 || state != .zero {
                        state = value.translation
                    }
                }
                .onChanged { value in
                    if hypot(value.translation.width, value.translation.height) > 7 { dragged = true }
                }
                .onEnded { value in
                    onActivity()
                    if dragged || hypot(value.translation.width, value.translation.height) > 7 {
                        let point = position(in: size, delta: value.translation)
                        x = Double((point.x - 24) / (size.width - 48))
                        y = Double((point.y - 24) / (size.height - 48))
                    } else {
                        expanded = true
                    }
                    dragged = false
                })
            .onChange(of: movingButton) { active in if !active { dragged = false } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("单手滚轮")
            .accessibilityHint("轻点展开，拖动换位置")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onActivity(); expanded = true }
            .accessibilityAction(named: Text("向上滚动")) { onWheel(1) }
            .accessibilityAction(named: Text("向下滚动")) { onWheel(-1) }
    }
}

private struct WheelFace: View {
    let diameter: CGFloat
    let onClose: () -> Void
    let onWheel: (Int) -> Void

    @State private var arc = WheelArc()
    @GestureState private var tracking = false
    @State private var hub = false
    @State private var dragged = false
    private let accent = Color(hex: 0xD3BEFF)
    private var scale: CGFloat { diameter / 152 }
    private var radius: CGFloat { diameter / 2 }

    var body: some View {
        ZStack {
            Circle().fill(Color(hex: 0x1C1B2A, alpha: 0.94))
            Circle().strokeBorder(Color(hex: 0x9D8BCF, alpha: 0.56), lineWidth: 1)
            track
            label(up: true)
            label(up: false)
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 46, height: 46)
                .background(Circle().fill(Color(hex: 0x38354C)))
                .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 1))
        }
        .frame(width: diameter, height: diameter)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0)
            .updating($tracking) { _, active, _ in active = true }
            .onChanged { value in
                if !hub && arc.angle == nil && !dragged {
                    hub = hypot(value.startLocation.x - radius, value.startLocation.y - radius) <= 24
                    if !hub { sample(value.startLocation) }
                }
                if hypot(value.translation.width, value.translation.height) > 7 { dragged = true }
                if !hub { sample(value.location) }
            }
            .onEnded { value in
                if hub {
                    if !dragged && hypot(value.translation.width, value.translation.height) <= 7 {
                        onClose()
                    }
                } else {
                    sample(value.location)
                }
                clear()
            })
        .onChange(of: tracking) { active in if !active { clear() } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("单手滚轮")
        .accessibilityHint("顺时针向下，逆时针向上。轻点收起")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onClose() }
        .accessibilityAction(named: Text("向上滚动")) { onWheel(1) }
        .accessibilityAction(named: Text("向下滚动")) { onWheel(-1) }
    }

    private func sample(_ point: CGPoint) {
        let ticks = arc.move(x: point.x - radius, y: point.y - radius, radius: radius)
        if ticks != 0 { onWheel(ticks) }
    }

    private func clear() {
        arc = WheelArc()
        hub = false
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
        .offset(y: (up ? -42 : 42) * scale)
    }

    private var track: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let r = size.width * 0.45
            func point(_ angle: CGFloat, _ distance: CGFloat) -> CGPoint {
                CGPoint(x: center.x + distance * cos(angle), y: center.y + distance * sin(angle))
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
