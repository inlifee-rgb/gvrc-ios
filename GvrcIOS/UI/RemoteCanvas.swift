import SwiftUI
import UIKit

/// 稳定的触摸坐标 → 被控端归一化坐标映射（内容区在容器内的几何 + 当前缩放/平移）。
/// 触摸层固定覆盖整个容器（不随缩放/平移变换），所有手势坐标都在稳定坐标系里计算，
/// 避免「视图自己动了 → 下次触摸坐标被反变换 → 拖动/捏合互相追赶」的抖动。
struct TouchViewport {
    var contentSize: CGSize = CGSize(width: 16, height: 9)
    var center: CGPoint = .zero
    var zoom: CGFloat = 1
    var pan: CGSize = .zero

    // 拖动时可以一直留白到两条边相接。黑色区域仍可拖回画面。
    func limitedPan(_ proposed: CGSize, in viewport: CGSize) -> CGSize {
        guard viewport.width > 1, viewport.height > 1 else { return proposed }
        let halfW = contentSize.width * zoom / 2
        let halfH = contentSize.height * zoom / 2
        return CGSize(width: max(-halfW - center.x, min(viewport.width + halfW - center.x, proposed.width)),
                      height: max(-halfH - center.y, min(viewport.height + halfH - center.y, proposed.height)))
    }

    // 沿松手速度继续滑行。到边只消除碰边方向的速度，其余分量继续自然减速。
    mutating func advanceFling(_ velocity: inout CGPoint, elapsed: TimeInterval, in viewport: CGSize) {
        guard elapsed > 0 else { return }
        let dtMs = min(40, elapsed * 1000)
        let seconds = CGFloat(dtMs / 1000)
        let decay = CGFloat(pow(0.998, dtMs))
        let target = CGSize(width: pan.width + velocity.x * seconds, height: pan.height + velocity.y * seconds)
        let next = limitedPan(target, in: viewport)
        velocity.x = next.width == target.width && next.width != pan.width ? velocity.x * decay : 0
        velocity.y = next.height == target.height && next.height != pan.height ? velocity.y * decay : 0
        pan = next
        if hypot(velocity.x, velocity.y) < 20 { velocity = .zero }
    }

    func contains(_ p: CGPoint) -> Bool {
        abs(p.x - center.x - pan.width) <= contentSize.width * zoom / 2 &&
        abs(p.y - center.y - pan.height) <= contentSize.height * zoom / 2
    }

    func normalized(_ p: CGPoint) -> (Float, Float) {
        let w = max(contentSize.width, 1)
        let h = max(contentSize.height, 1)
        let z = max(zoom, 0.01)
        let cx = center.x + pan.width
        let cy = center.y + pan.height
        let lx = (p.x - cx) / z + w / 2
        let ly = (p.y - cy) / z + h / 2
        return (Float(max(0, min(1, lx / w))), Float(max(0, min(1, ly / h))))
    }

    /// 归一化远端坐标 → 容器内屏幕坐标（虚拟鼠标模式下画触点提示用）。
    func screenPoint(nx: Float, ny: Float) -> CGPoint {
        let w = max(contentSize.width, 1)
        let h = max(contentSize.height, 1)
        let z = max(zoom, 0.01)
        let cx = center.x + pan.width
        let cy = center.y + pan.height
        let lx = CGFloat(max(0, min(1, nx))) * w
        let ly = CGFloat(max(0, min(1, ny))) * h
        return CGPoint(x: cx + (lx - w / 2) * z, y: cy + (ly - h / 2) * z)
    }
}

// Exists only while the keyboard owns the vertical position. A manual gesture
// discards it, so neither an IME resize nor dismissal can undo a drag or fling.
struct KeyboardDock {
    let returnY: CGFloat
    let focus: Float?

    func panY(edge: CGFloat, center: CGFloat, height: CGFloat, margin: CGFloat) -> CGFloat {
        var top = edge - height
        // Keep the last input target visible if aligning the bottom would hide it above the screen.
        if top < 0, let focus = focus {
            top = max(top, min(edge * 0.32, margin) - CGFloat(focus) * height)
        }
        return top + height / 2 - center
    }
}

/// 缩放状态控制器：手势结束或重置时才向操作面板同步缩放状态。
/// 连续捏合与单指平移全部由 UIKit 直接改 CALayer transform，不触发 SwiftUI 视图树重算，保证跟手丝滑。
final class ZoomController: ObservableObject {
    @Published var zoom: CGFloat = 1
    @Published fileprivate(set) var moved = false
    weak var canvas: RemoteCanvasUIView?
    @Published private(set) var crowded = false
    private var requestedCrowded = false

    fileprivate func avoidHeader(_ shouldHide: Bool) {
        guard requestedCrowded != shouldHide else { return }
        requestedCrowded = shouldHide
        // UIKit may be laying out as part of updateUIView.
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.crowded != self.requestedCrowded else { return }
            self.crowded = self.requestedCrowded
        }
    }

    var canRestore: Bool { zoom > 1.001 || moved }
    var canFill: Bool { (canvas?.fillZoom ?? 1) > 1.22 }

    func fill() { canvas?.fillViewport() }

    func reset() {
        canvas?.resetZoom()
        if zoom != 1 { zoom = 1 }
        if moved { moved = false }
    }

    fileprivate func update(_ z: CGFloat) {
        if abs(z - zoom) > 0.001 { zoom = z }
    }
}

/// 视频 + 触摸画布（UIKit 直管）：内核 = contentView（视频层）按 zoom/pan 做仿射变换；
/// 上面盖一层固定不动的 RemoteTouchUIView 接收全部触摸。捏合/拖动只改 transform，不经过 SwiftUI 状态刷新。
final class RemoteCanvasUIView: UIView {
    let contentView = VideoContainerView()
    let touchView: RemoteTouchUIView
    let mouse = ThumbWheelView(frame: .zero)
    var mouseOptions = MouseOptions() {
        didSet { if oldValue != mouseOptions { layoutMouse() } }
    }
    weak var zoomController: ZoomController?

    /// 0.8.4：触屏模式触点提示（被控端不再绘制原桌面鼠标，按下的手指位置显示半透明灰点，对齐 UU）。
    private let dotLayer = CALayer()
    private let arrowLayer = CAShapeLayer()
    private let videoLayer: CALayer
    private var videoW: CGFloat = 16
    private var videoH: CGFloat = 9
    private var scaleFill = false
    private var topPad: CGFloat = 0
    /// 0.8.4：键盘/输入面板打开时为 true —— 允许单指拖动整块远端画面在可视区内移动
    /// （1× 也能拖到键盘上方/任意可放位置），并允许画面在容器内自由停靠。
    private var freeDrag = false
    private var keyboardDock: KeyboardDock?
    private var panelTop: CGFloat?
    private var systemKeyboard = false
    private var dockedFrame: CGRect?
    private var lastCursorY: Float?

    private var contentSize: CGSize = CGSize(width: 16, height: 9)
    private var contentCenter: CGPoint = .zero
    private var zoom: CGFloat = 1
    private var pan: CGSize = .zero
    private var manuallyMoved = false
    private var pinching = false
    /// 上一次写进内容的固定尺寸；平移/缩放时只改 center+transform，不再反复改 bounds 与 videoLayer.frame。
    private var appliedContentSize = CGSize.zero


    init(engine: SessionEngine, videoLayer: CALayer) {
        self.videoLayer = videoLayer
        self.touchView = RemoteTouchUIView(engine: engine)
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true
        contentView.backgroundColor = .black
        // 0.8.48：放大 4.7× 拖动时若 contentView 开 masksToBounds，CoreAnimation 会为裁剪生成离屏合成层，
        // 每帧重算超大遮罩导致发黏/拖影；子视频层尺寸恒等于自身 bounds 且外层根视图已 clipsToBounds，无需再裁剪。
        contentView.layer.masksToBounds = false
        addSubview(contentView)
        contentView.layer.addSublayer(videoLayer)
        dotLayer.bounds = CGRect(x: 0, y: 0, width: 24, height: 24)
        dotLayer.cornerRadius = 12
        dotLayer.backgroundColor = UIColor(red: 0.58, green: 0.58, blue: 0.58, alpha: 0.62).cgColor
        dotLayer.isHidden = true
        layer.addSublayer(dotLayer)
        let arrow = CGMutablePath()
        arrow.addLines(between: [.zero, CGPoint(x: 1, y: 20), CGPoint(x: 6, y: 15), CGPoint(x: 10, y: 24),
                                 CGPoint(x: 14, y: 22), CGPoint(x: 10, y: 13), CGPoint(x: 17, y: 13)])
        arrow.closeSubpath()
        arrowLayer.path = arrow
        arrowLayer.bounds = CGRect(x: 0, y: 0, width: 18, height: 25)
        arrowLayer.anchorPoint = .zero
        arrowLayer.fillColor = UIColor.white.cgColor
        arrowLayer.strokeColor = UIColor(white: 0.06, alpha: 1).cgColor
        arrowLayer.lineWidth = 1.5
        arrowLayer.lineJoin = .round
        arrowLayer.isHidden = true
        // Keep the non-interactive arrow visible as it crosses the fixed pad.
        arrowLayer.zPosition = 1
        layer.addSublayer(arrowLayer)
        addSubview(touchView)
        // Both input views live in the same stationary coordinate space. The
        // mouse gets first refusal only within its button, disk and grip.
        addSubview(mouse)
        mouse.onMove = { [weak self] in self?.touchView.thumbMove($0) }
        mouse.onPadMove = { [weak self] in self?.touchView.thumbMove($0, withPad: true) }
        touchView.onThumbStart = { [weak self] in self?.mouse.openingPoint(in: $0) }
        mouse.onButton = { [weak self] in self?.touchView.thumbButton($0) }
        touchView.onThumbDismiss = { [weak self] in self?.mouse.onExpand?(false) }

        // Let UIKit request layout whenever the actual docked keyboard moves.
        // Its layout guide already includes inputAccessoryView and the home indicator.
        let marker = UIView()
        marker.isHidden = true
        marker.isUserInteractionEnabled = false
        marker.translatesAutoresizingMaskIntoConstraints = false
        addSubview(marker)
        NSLayoutConstraint.activate([
            marker.topAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor),
            marker.leadingAnchor.constraint(equalTo: leadingAnchor),
            marker.widthAnchor.constraint(equalToConstant: 1),
            marker.heightAnchor.constraint(equalToConstant: 1)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardFrameChanged(_:)),
                                               name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
        touchView.backgroundColor = .clear
        touchView.isMultipleTouchEnabled = true

        touchView.onDot = { [weak self] p in self?.setDot(p) }
        touchView.onDragReady = { [weak self] in
            guard self?.window != nil, UIApplication.shared.applicationState == .active else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.55)
        }
        touchView.onZoomBegan = { [weak self] _ in self?.beginPinch() }
        touchView.onZoomDelta = { [weak self] delta, mid in self?.applyZoom(delta: delta, mid: mid) }
        touchView.onZoomEnded = { [weak self] in self?.endPinch() }
        touchView.onPan = { [weak self] delta in self?.panBy(delta) }
        touchView.onPanFling = { [weak self] v in self?.startFling(v) }
        touchView.onTouchDown = { [weak self] in
            guard let self, self.flingLink != nil else { return false }
            self.stopFling()
            return true
        }
    }

    deinit {
        flingLink?.invalidate()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopFling() }
        setNeedsLayout()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    // SwiftUI allows the video to extend under the home indicator and notch.
    // Use the window's physical safe area for the stationary controls.
    private var controlBounds: CGRect {
        guard let window else { return bounds.inset(by: safeAreaInsets) }
        let safe = convert(window.safeAreaLayoutGuide.layoutFrame, from: window).intersection(bounds)
        return safe.isEmpty ? bounds.inset(by: safeAreaInsets) : safe
    }

    private func layoutMouse() {
        let safe = controlBounds
        mouse.configure(mouseOptions, safe: safe)
    }

    // MARK: 惯性滑行

    private var flingLink: CADisplayLink?
    private var flingV: CGPoint = .zero
    private var flingLastTs: CFTimeInterval = 0

    private func startFling(_ v: CGPoint) {
        guard window != nil, !pinching, zoom > 1.001 || freeDrag || manuallyMoved else { return }
        stopFling()
        flingV = v
        flingLastTs = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(flingStep(_:)))
        if #available(iOS 15.0, *) {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        }
        link.add(to: .main, forMode: .common)
        flingLink = link
    }

    private func stopFling() {
        flingLink?.invalidate()
        flingLink = nil
        flingV = .zero
    }

    @objc private func flingStep(_ link: CADisplayLink) {
        guard link === flingLink else { return }
        let now = CACurrentMediaTime()
        let elapsed = now - flingLastTs
        guard elapsed < 0.25 else { stopFling(); return }
        flingLastTs = now
        var viewport = TouchViewport(contentSize: contentSize, center: contentCenter, zoom: zoom, pan: pan)
        viewport.advanceFling(&flingV, elapsed: elapsed, in: bounds.size)
        pan = viewport.pan
        applyTransform()
        if flingV == .zero { stopFling() }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // Some input methods finish resizing without a separate canvas size change.
    // Use the final screen frame only as a fallback for an empty layout guide.
    @objc private func keyboardFrameChanged(_ event: Notification) {
        guard freeDrag, systemKeyboard, window != nil else { return }
        dockedFrame = event.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        setNeedsLayout()
    }

    private var inputTop: CGFloat? {
        guard systemKeyboard else { return nil }
        let guide = keyboardLayoutGuide.layoutFrame
        if guide.height > safeAreaInsets.bottom + 1, guide.minY > 0 { return guide.minY }
        guard let frame = dockedFrame, let screen = window?.screen else { return nil }
        let local = convert(frame, from: screen.coordinateSpace)
        guard local.minX <= 1, local.maxX >= bounds.width - 1,
              local.minY < bounds.height, local.maxY >= bounds.height - 1 else { return nil }
        return local.minY
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        touchView.frame = bounds
        layoutMouse()
        recomputeGeometry()
        applyTransform()
    }

    func configure(videoW: CGFloat, videoH: CGFloat, scaleFill: Bool, topPad: CGFloat,
                   viewOnly: Bool, virtualMouse: Bool, smartMouse: Bool, freeDrag: Bool,
                   panelTop: CGFloat?, systemKeyboard: Bool,
                   onCursor: ((Float, Float) -> Void)?, onActivity: (() -> Void)?, onGesture: @escaping (String) -> Void) {
        if self.freeDrag != freeDrag || touchView.virtualMouse != (virtualMouse && !viewOnly) {
            stopFling()
        }
        self.videoW = max(videoW, 1)
        self.videoH = max(videoH, 1)
        self.scaleFill = scaleFill
        self.topPad = topPad
        if !self.freeDrag && freeDrag {
            let focus = lastCursorY.flatMap { ny -> Float? in
                let y = contentCenter.y + pan.height + (CGFloat(ny) - 0.5) * contentSize.height * zoom
                return (0...bounds.height).contains(y) ? ny : nil
            }
            keyboardDock = KeyboardDock(returnY: pan.height, focus: focus)
        } else if self.freeDrag && !freeDrag {
            if let dock = keyboardDock { pan.height = dock.returnY }
            zoomController?.avoidHeader(false)
            keyboardDock = nil
        }
        if !freeDrag || !systemKeyboard { dockedFrame = nil }
        self.systemKeyboard = systemKeyboard
        self.panelTop = panelTop
        self.freeDrag = freeDrag
        touchView.freeDrag = freeDrag || manuallyMoved
        touchView.viewOnly = viewOnly
        touchView.virtualMouse = virtualMouse && !viewOnly
        touchView.smartMouse = smartMouse
        touchView.onCursor = { [weak self] x, y in
            self?.lastCursorY = y
            onCursor?(x, y)
        }
        touchView.onActivity = onActivity
        touchView.onGesture = onGesture
        recomputeGeometry()
        clampPan()
        applyTransform()
    }

    private func recomputeGeometry() {
        let size = bounds.size
        guard size.width > 1, size.height > 1 else { return }
        // Fit keeps the remote taskbar above the persistent controls. Leave
        // portrait letterboxing centered and explicit fill mode unchanged.
        let safe = controlBounds
        let toolbarTop = max(topPad + 1, safe.maxY - 62)
        let pointerTop = max(safe.minY, topPad)
        let inputEdge = freeDrag ? (panelTop ?? inputTop) : nil
        let visibleBottom = inputEdge.flatMap { $0 > 0 && $0 <= size.height ? $0 : nil } ?? toolbarTop
        touchView.thumbBottom = max(1, min(safe.maxY, visibleBottom))
        touchView.pointerSafeArea = CGRect(x: safe.minX, y: pointerTop, width: safe.width,
                                            height: max(1, safe.maxY - pointerTop))
        let bottom = scaleFill ? size.height : toolbarTop
        let availH = max(bottom - topPad, 1)
        let ratio = max(videoW / max(videoH, 1), 0.01)
        let screenRatio = size.width / availH
        let w = scaleFill ? (screenRatio > ratio ? size.width : availH * ratio)
                          : (screenRatio < ratio ? size.width : availH * ratio)
        let h = w / ratio
        let ns = CGSize(width: max(w, 1), height: max(h, 1))
        let normalY = (size.height + topPad) / 2
        let nc = CGPoint(x: size.width / 2, y: scaleFill ? normalY : min(normalY, bottom - ns.height / 2))
        if ns != contentSize || nc != contentCenter {
            stopFling()
            contentSize = ns
            contentCenter = nc
            clampPan()
        }
        guard let dock = keyboardDock, !pinching else { return }
        guard let edge = panelTop ?? inputTop, edge > 0, edge <= size.height else { return }
        let crowded = edge - ns.height * zoom < safeAreaInsets.top + 76
        zoomController?.avoidHeader(crowded)
        let margin = safeAreaInsets.top + (crowded ? 16 : 76)
        pan.height = dock.panY(edge: edge, center: nc.y, height: ns.height * zoom, margin: margin)
    }

    private func clampedPan(_ target: CGSize, for z: CGFloat) -> CGSize {
        guard z > 1.001 || freeDrag || manuallyMoved || pinching else { return .zero }
        return TouchViewport(contentSize: contentSize, center: contentCenter, zoom: z)
            .limitedPan(target, in: bounds.size)
    }

    private func setMoved(_ value: Bool) {
        guard value != manuallyMoved else { return }
        manuallyMoved = value
        touchView.freeDrag = freeDrag || value
        zoomController?.moved = value
    }

    private func clampPan() {
        pan = clampedPan(pan, for: zoom)
    }

    private func setDot(_ p: CGPoint?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let pointer = touchView.thumbActive || touchView.virtualMouse
        arrowLayer.isHidden = p == nil || !pointer
        dotLayer.isHidden = p == nil || pointer
        if let point = p {
            if pointer {
                arrowLayer.position = point
                arrowLayer.fillColor = touchView.thumbHeld == 0 ? UIColor.white.cgColor :
                    UIColor(red: 0.78, green: 0.72, blue: 1, alpha: 1).cgColor
                let bottom = touchView.thumbBottom ?? bounds.height
                arrowLayer.setAffineTransform(CGAffineTransform(scaleX: point.x > (touchView.pointerSafeArea?.maxX ?? bounds.width) - 20 ? -1 : 1,
                                                                y: point.y > bottom - 26 ? -1 : 1))
            } else { dotLayer.position = point }
        }
        CATransaction.commit()
    }

    private func applyTransform() {
        guard contentSize.width > 1 else { return }
        // 0.8.49：视频层固定按远端原始像素分辨率（如 2560x1440，contentsScale=1）铺设，不再缩到屏幕适配尺寸。
        // 旧实现 layer.bounds 约 393x221pt（1179px 宽），AVSampleBufferDisplayLayer 先把 2560px 桌面压到 1179px，
        // 再被外层 transform 放大 4.7x；任务栏小图标经「先缩小再放大」产生摩尔纹，拖动时颜色像鱼鳞闪。
        // 现在始终直接从 2560x1440 原始纹理采样，缩放/平移仍只改 center+transform，不重排图层。
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if videoLayer.superlayer !== contentView.layer {
            contentView.layer.addSublayer(videoLayer)
        }
        let renderSize = CGSize(width: max(videoW, 1), height: max(videoH, 1))
        if appliedContentSize != renderSize {
            appliedContentSize = renderSize
            contentView.transform = .identity
            contentView.layer.contentsScale = 1
            videoLayer.contentsScale = 1
            contentView.bounds = CGRect(origin: .zero, size: renderSize)
            videoLayer.frame = contentView.layer.bounds
        }
        let fitScale = contentSize.width / renderSize.width
        let totalScale = zoom * fitScale
        contentView.center = CGPoint(x: contentCenter.x + pan.width, y: contentCenter.y + pan.height)
        contentView.transform = CGAffineTransform(scaleX: totalScale, y: totalScale)
        CATransaction.commit()
        touchView.viewport = TouchViewport(contentSize: contentSize, center: contentCenter, zoom: zoom, pan: pan)
        touchView.refreshArrow(wasVisible: !arrowLayer.isHidden)
    }
    // MARK: 捏合缩放（0.8.9：逐帧增量式——每帧只用「上一帧→这一帧」的缩放增量与当前中点重算，
    // 不再依赖手势开始时的快照，避免锚点漂移/夹取造成的左右甩动回弹）

    private func beginPinch() {
        pinching = true
    }

    private func applyZoom(delta: CGFloat, mid: CGPoint) {
        let z0 = zoom
        let z1 = max(1, min(8, z0 * delta))
        if abs(z1 - z0) < 0.0001 { return }
        keyboardDock = nil
        if z1 <= 1.001 {
            zoom = 1
            setMoved(false)
            pan = .zero
            applyTransform()
            return
        }
        let denom = max(z0, 0.01)
        let px = (mid.x - contentCenter.x - pan.width) / denom
        let py = (mid.y - contentCenter.y - pan.height) / denom
        zoom = z1
        let raw = CGSize(width: mid.x - contentCenter.x - px * z1,
                         height: mid.y - contentCenter.y - py * z1)
        pan = clampedPan(raw, for: z1)
        applyTransform()
    }

    private func endPinch() {
        guard pinching else { return }
        pinching = false
        zoomController?.update(zoom)
    }

    // MARK: 单指平移（容器坐标增量直接加到 pan，1:1 跟手）

    private func panBy(_ delta: CGPoint) {
        guard zoom > 1.001 || freeDrag || manuallyMoved || pinching ||
              (scaleFill && touchView.virtualMouse) else { return }
        if delta != .zero { keyboardDock = nil }
        if !pinching && delta != .zero { setMoved(true) }
        pan = clampedPan(CGSize(width: pan.width + delta.x, height: pan.height + delta.y), for: zoom)
        applyTransform()
    }

    // 使用实际画布尺寸，面板自身的高度和安全区不能改变铺满比例。
    fileprivate var fillZoom: CGFloat {
        guard contentSize.width > 1, contentSize.height > 1 else { return 1 }
        let ratio = max(bounds.width / contentSize.width, (bounds.height - topPad) / contentSize.height)
        return min(8, max(1, ratio))
    }

    func fillViewport() {
        guard contentSize.width > 1, contentSize.height > 1 else { return }
        stopFling()
        keyboardDock = nil
        lastCursorY = nil
        setMoved(false)
        pinching = false
        // Fill uses the full viewport center. Fit may have shifted the image
        // upward to clear the bottom controls, especially in landscape.
        zoom = fillZoom
        pan = zoom > 1.001 ? CGSize(width: 0, height: (bounds.height + topPad) / 2 - contentCenter.y) : .zero
        applyTransform()
        zoomController?.update(zoom)
    }

    func resetZoom() {
        stopFling()
        keyboardDock = nil
        lastCursorY = nil
        setMoved(false)
        pinching = false
        zoom = 1
        pan = .zero
        applyTransform()
        zoomController?.update(1)
    }
}

struct RemoteCanvas: UIViewRepresentable {
    let engine: SessionEngine
    let videoW: CGFloat
    let videoH: CGFloat
    let scaleFill: Bool
    let topPad: CGFloat
    let viewOnly: Bool
    let virtualMouse: Bool
    let smartMouse: Bool
    let freeDrag: Bool
    let panelTop: CGFloat?
    let systemKeyboard: Bool
    let controller: ZoomController
    let onCursor: (Float, Float) -> Void
    let onActivity: () -> Void
    let onGesture: (String) -> Void
    let mouseOptions: MouseOptions
    let onExpandMouse: (Bool) -> Void
    let onWheel: (Int) -> Void

    func makeUIView(context: Context) -> RemoteCanvasUIView {
        let v = RemoteCanvasUIView(engine: engine, videoLayer: engine.decoder.layer)
        updateUIView(v, context: context)
        return v
    }

    func updateUIView(_ uiView: RemoteCanvasUIView, context: Context) {
        uiView.zoomController = controller
        controller.canvas = uiView
        uiView.mouse.onExpand = onExpandMouse
        uiView.mouse.onWheel = onWheel
        uiView.mouseOptions = mouseOptions
        uiView.configure(videoW: videoW, videoH: videoH, scaleFill: scaleFill, topPad: topPad,
                         viewOnly: viewOnly, virtualMouse: virtualMouse, smartMouse: smartMouse, freeDrag: freeDrag,
                         panelTop: panelTop, systemKeyboard: systemKeyboard,
                         onCursor: onCursor, onActivity: onActivity, onGesture: onGesture)
    }
}
