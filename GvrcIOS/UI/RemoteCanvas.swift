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

/// 缩放状态控制器：只在手势结束 / 重置时更新 @Published zoom（供「1.5× · 还原」浮标显示）；
/// 连续捏合与单指平移全部由 UIKit 直接改 CALayer transform，不触发 SwiftUI 视图树重算，保证跟手丝滑。
final class ZoomController: ObservableObject {
    @Published var zoom: CGFloat = 1
    weak var canvas: RemoteCanvasUIView?

    func fill() { canvas?.fillViewport() }

    func reset() {
        canvas?.resetZoom()
        if zoom != 1 { zoom = 1 }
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
    weak var zoomController: ZoomController?

    /// 0.8.4：触屏模式触点提示（被控端不再绘制原桌面鼠标，按下的手指位置显示半透明灰点，对齐 UU）。
    private let dotLayer = CALayer()
    private let videoLayer: CALayer
    private var videoW: CGFloat = 16
    private var videoH: CGFloat = 9
    private var scaleFill = false
    private var topPad: CGFloat = 0
    /// 0.8.4：键盘/输入面板打开时为 true —— 允许单指拖动整块远端画面在可视区内移动
    /// （1× 也能拖到键盘上方/任意可放位置），并允许画面在容器内自由停靠。
    private var freeDrag = false

    private var contentSize: CGSize = CGSize(width: 16, height: 9)
    private var contentCenter: CGPoint = .zero
    private var zoom: CGFloat = 1
    private var pan: CGSize = .zero
    /// 0.8.10：捏合手势进行中（此时不做 pan 夹取，保证锚点严格跟随两指中点，松手再夹取）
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
        addSubview(touchView)
        touchView.backgroundColor = .clear
        touchView.isMultipleTouchEnabled = true

        touchView.onDot = { [weak self] p in self?.setDot(p) }
        touchView.onZoomBegan = { [weak self] _ in self?.beginPinch() }
        touchView.onZoomDelta = { [weak self] delta, mid in self?.applyZoom(delta: delta, mid: mid) }
        touchView.onZoomEnded = { [weak self] in self?.endPinch() }
        touchView.onPan = { [weak self] delta in self?.panBy(delta) }
        touchView.onPanFling = { [weak self] v in self?.startFling(v) }
        touchView.onTouchDown = { [weak self] in self?.stopFling() }
    }

    deinit {
        flingLink?.invalidate()
    }

    // MARK: 惯性滑行（0.8.44：仿 iOS 相册拖动放大图片——松手按手速继续滑、指数减速，碰边该方向即停）

    private var flingLink: CADisplayLink?
    private var flingV: CGPoint = .zero
    private var flingLastTs: CFTimeInterval = 0

    private func startFling(_ v: CGPoint) {
        guard zoom > 1.01 || freeDrag else { return }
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
        let now = CACurrentMediaTime()
        let dtMs = max(1, min(40, (now - flingLastTs) * 1000))
        flingLastTs = now
        // 与 UIScrollView.DecelerationRate.normal 相同：每毫秒速度 ×0.998
        let decay = CGFloat(pow(0.998, dtMs))
        let before = pan
        pan = clampedPan(CGSize(width: pan.width + flingV.x * CGFloat(dtMs) / 1000,
                                height: pan.height + flingV.y * CGFloat(dtMs) / 1000), for: zoom)
        if abs(pan.width - before.width) < 0.01 { flingV.x = 0 }
        if abs(pan.height - before.height) < 0.01 { flingV.y = 0 }
        flingV.x *= decay
        flingV.y *= decay
        applyTransform()
        if sqrt(flingV.x * flingV.x + flingV.y * flingV.y) < 20 {
            stopFling()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        touchView.frame = bounds
        recomputeGeometry()
        applyTransform()
    }

    func configure(videoW: CGFloat, videoH: CGFloat, scaleFill: Bool, topPad: CGFloat,
                   viewOnly: Bool, virtualMouse: Bool, smartMouse: Bool, freeDrag: Bool,
                   onCursor: ((Float, Float) -> Void)?, onActivity: (() -> Void)?) {
        self.videoW = max(videoW, 1)
        self.videoH = max(videoH, 1)
        self.scaleFill = scaleFill
        self.topPad = topPad
        self.freeDrag = freeDrag
        touchView.freeDrag = freeDrag
        touchView.viewOnly = viewOnly
        touchView.virtualMouse = virtualMouse && !viewOnly
        touchView.smartMouse = smartMouse
        touchView.onCursor = onCursor
        touchView.onActivity = onActivity
        recomputeGeometry()
        clampPan()
        applyTransform()
    }

    private func recomputeGeometry() {
        let size = bounds.size
        guard size.width > 1, size.height > 1 else { return }
        let availH = max(size.height - topPad, 1)
        let ratio = max(videoW / max(videoH, 1), 0.01)
        let screenRatio = size.width / availH
        let w = scaleFill ? (screenRatio > ratio ? size.width : availH * ratio)
                          : (screenRatio < ratio ? size.width : availH * ratio)
        let h = w / ratio
        let ns = CGSize(width: max(w, 1), height: max(h, 1))
        let nc = CGPoint(x: size.width / 2, y: size.height / 2 + topPad / 2)
        if ns != contentSize || nc != contentCenter {
            contentSize = ns
            contentCenter = nc
            clampPan()
        }
    }

    private func clampedPan(_ target: CGSize, for z: CGFloat) -> CGSize {
        if pinching { return target }
        let W = max(bounds.width, 1)
        let H = max(bounds.height, 1)
        let dispW = contentSize.width * z
        let dispH = contentSize.height * z
        if !freeDrag {
            let mx = max(0, (dispW - W) / 2)
            let my = max(0, (dispH - max(H - topPad, 1)) / 2)
            return CGSize(width: max(-mx, min(mx, target.width)),
                          height: max(-my, min(my, target.height)))
        }
        let keep: CGFloat = 36
        // 纵向：允许一直拖出黑边（至少留 keep 可见）；横向：放大后也允许留边，
        // 这样手指在画面外黑边区域捏合时锚点不会被 clamp 拉回中心造成"甩一下再回来"。
        let pMinY = keep - dispH / 2 - contentCenter.y
        let pMaxY = H - keep + dispH / 2 - contentCenter.y
        let pMinX: CGFloat
        let pMaxX: CGFloat
        if freeDrag && z <= 1.01 && dispW <= W {
            let minCx = dispW / 2, maxCx = W - dispW / 2
            pMinX = minCx - contentCenter.x; pMaxX = maxCx - contentCenter.x
        } else {
            pMinX = keep - dispW / 2 - contentCenter.x
            pMaxX = W - keep + dispW / 2 - contentCenter.x
        }
        return CGSize(width: max(min(pMinX, pMaxX), min(max(pMinX, pMaxX), target.width)),
                      height: max(min(pMinY, pMaxY), min(max(pMinY, pMaxY), target.height)))
    }

    private func clampPan() {
        pan = clampedPan(pan, for: zoom)
    }

    private func setDot(_ p: CGPoint?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let p = p {
            dotLayer.position = p
            dotLayer.isHidden = false
        } else {
            dotLayer.isHidden = true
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
        if z1 <= 1.001 {
            zoom = 1
            pan = freeDrag ? clampedPan(pan, for: 1) : .zero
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
        // 放大时夹到画面边缘，只有键盘打开时允许额外拖动。
        pan = clampedPan(pan, for: zoom)
        applyTransform()
        zoomController?.update(zoom)
    }

    // MARK: 单指平移（容器坐标增量直接加到 pan，1:1 跟手）

    private func panBy(_ delta: CGPoint) {
        guard zoom > 1.01 || freeDrag || pinching else { return }
        pan = clampedPan(CGSize(width: pan.width + delta.x, height: pan.height + delta.y), for: zoom)
        applyTransform()
    }

    func fillViewport() {
        guard contentSize.width > 1, contentSize.height > 1 else { return }
        stopFling()
        pinching = false
        pan = .zero
        let ratio = max(bounds.width / contentSize.width, (bounds.height - topPad) / contentSize.height)
        zoom = min(8, max(1, ratio))
        applyTransform()
        zoomController?.update(zoom)
    }

    func resetZoom() {
        stopFling()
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
    let controller: ZoomController
    let onCursor: (Float, Float) -> Void
    let onActivity: () -> Void

    func makeUIView(context: Context) -> RemoteCanvasUIView {
        let v = RemoteCanvasUIView(engine: engine, videoLayer: engine.decoder.layer)
        v.zoomController = controller
        controller.canvas = v
        v.configure(videoW: videoW, videoH: videoH, scaleFill: scaleFill, topPad: topPad,
                    viewOnly: viewOnly, virtualMouse: virtualMouse, smartMouse: smartMouse, freeDrag: freeDrag,
                    onCursor: onCursor, onActivity: onActivity)
        return v
    }

    func updateUIView(_ uiView: RemoteCanvasUIView, context: Context) {
        uiView.zoomController = controller
        controller.canvas = uiView
        uiView.configure(videoW: videoW, videoH: videoH, scaleFill: scaleFill, topPad: topPad,
                         viewOnly: viewOnly, virtualMouse: virtualMouse, smartMouse: smartMouse, freeDrag: freeDrag,
                         onCursor: onCursor, onActivity: onActivity)
    }
}
