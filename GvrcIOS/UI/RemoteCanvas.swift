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
    /// 0.8.6：渲染分辨率随缩放提交——捏合结束后把视频层 bounds 放大到 zoom 倍，
    /// 让 AVSampleBufferDisplayLayer 直接按显示尺寸采样源画面（解决放大 4× 后用 1× 小位图放大发糊）。
    private var renderZoom: CGFloat = 1

    private var pinchStartZoom: CGFloat = 1
    private var pinchStartPan: CGSize = .zero
    private var pinchStartMid: CGPoint = .zero

    init(engine: SessionEngine, videoLayer: CALayer) {
        self.videoLayer = videoLayer
        self.touchView = RemoteTouchUIView(engine: engine)
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true
        contentView.backgroundColor = .black
        contentView.layer.masksToBounds = true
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
        touchView.onZoomBegan = { [weak self] mid in self?.beginPinch(mid) }
        touchView.onZoom = { [weak self] target, mid in self?.updatePinch(target, mid: mid) }
        touchView.onZoomEnded = { [weak self] in self?.endPinch() }
        touchView.onPan = { [weak self] delta in self?.panBy(delta) }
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
        touchView.virtualMouse = virtualMouse
        touchView.smartMouse = smartMouse
        touchView.onCursor = onCursor
        touchView.onActivity = onActivity
        recomputeGeometry()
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

    private func limits(for z: CGFloat) -> (CGFloat, CGFloat) {
        let mx = max(0, (contentSize.width * z - contentSize.width) / 2)
        let my = max(0, (contentSize.height * z - contentSize.height) / 2)
        return (mx, my)
    }

    /// 把目标 pan 夹到合法范围：普通模式沿用原有限制；键盘打开（freeDrag）时按容器计算——
    /// 横向比容器小时允许在容器内停靠、比容器大时保证铺满；
    /// 纵向（0.8.5 按用户反馈）允许一直往上/下拉，哪怕拖出黑边，只保留至少 36pt 画面可见，
    /// 这样被键盘挡住的输入框也能拖到键盘上方看到。
    private func clampedPan(_ target: CGSize, for z: CGFloat) -> CGSize {
        guard freeDrag else {
            let (mx, my) = limits(for: z)
            return CGSize(width: max(-mx, min(mx, target.width)),
                          height: max(-my, min(my, target.height)))
        }
        let W = max(bounds.width, 1)
        let H = max(bounds.height, 1)
        let dispW = contentSize.width * z
        let dispH = contentSize.height * z
        let minCx = dispW <= W ? dispW / 2 : W - dispW / 2
        let maxCx = dispW <= W ? W - dispW / 2 : dispW / 2
        let pMinX = minCx - contentCenter.x, pMaxX = maxCx - contentCenter.x
        let keep: CGFloat = 36
        // 内容底边 >= keep（向上拖到底仍露出底部一条）；内容顶边 <= H - keep
        let pMinY = keep - dispH / 2 - contentCenter.y
        let pMaxY = H - keep + dispH / 2 - contentCenter.y
        return CGSize(width: max(pMinX, min(pMaxX, target.width)),
                      height: max(pMinY, min(pMaxY, target.height)))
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
        // 以 renderZoom 为已提交的渲染倍率：捏合过程中仅用 transform 平滑缩放（不重排视频层），
        // 松手/还原时把 bounds 真正放大到最终倍率并重置 transform，保证放大后画面按源分辨率渲染清晰。
        let rz = max(renderZoom, 0.01)
        contentView.transform = .identity
        contentView.bounds = CGRect(x: 0, y: 0, width: contentSize.width * rz, height: contentSize.height * rz)
        contentView.center = CGPoint(x: contentCenter.x + pan.width, y: contentCenter.y + pan.height)
        let rel = zoom / rz
        if abs(rel - 1) > 0.0005 {
            contentView.transform = CGAffineTransform(scaleX: rel, y: rel)
        }
        if videoLayer.superlayer !== contentView.layer {
            contentView.layer.addSublayer(videoLayer)
        }
        videoLayer.frame = contentView.bounds
        touchView.viewport = TouchViewport(contentSize: contentSize, center: contentCenter, zoom: zoom, pan: pan)
    }

    // MARK: 捏合缩放（确定性公式：以捏合开始时手指下的内容点为锚，不累积误差）

    private func beginPinch(_ mid: CGPoint) {
        pinchStartZoom = zoom
        pinchStartPan = pan
        pinchStartMid = mid
    }

    private func updatePinch(_ target: CGFloat, mid: CGPoint) {
        let z1 = max(1, min(4, target))
        if z1 <= 1.001 {
            zoom = 1
            pan = freeDrag ? clampedPan(pan, for: 1) : .zero
            applyTransform()
            return
        }
        let sx = (pinchStartMid.x - contentCenter.x - pinchStartPan.width) / max(pinchStartZoom, 0.01)
        let sy = (pinchStartMid.y - contentCenter.y - pinchStartPan.height) / max(pinchStartZoom, 0.01)
        let nx = mid.x - contentCenter.x - sx * z1
        let ny = mid.y - contentCenter.y - sy * z1
        zoom = z1
        pan = clampedPan(CGSize(width: nx, height: ny), for: z1)
        applyTransform()
    }

    private func endPinch() {
        pinchStartZoom = zoom
        pinchStartPan = pan
        // 提交最终倍率：放大视频层实际渲染尺寸（清晰），再以 transform 倍数归零
        if abs(zoom - renderZoom) > 0.001 {
            renderZoom = max(1, zoom)
            applyTransform()
        }
        zoomController?.update(zoom)
    }

    // MARK: 单指平移（容器坐标增量直接加到 pan，1:1 跟手）

    private func panBy(_ delta: CGPoint) {
        guard zoom > 1.01 || freeDrag else { return }
        pan = clampedPan(CGSize(width: pan.width + delta.x, height: pan.height + delta.y), for: zoom)
        applyTransform()
    }

    func resetZoom() {
        zoom = 1
        pan = .zero
        pinchStartZoom = 1
        pinchStartPan = .zero
        renderZoom = 1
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
