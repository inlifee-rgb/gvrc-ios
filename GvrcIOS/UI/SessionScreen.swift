import SwiftUI
import UIKit

struct SessionScreen: View {
    let req: SessionRequest
    let onExit: () -> Void

    @StateObject private var engine: SessionEngine
    @State private var keyboardOn = false
    @State private var everConnected = false

    init(req: SessionRequest, onExit: @escaping () -> Void) {
        self.req = req
        self.onExit = onExit
        _engine = StateObject(wrappedValue: SessionEngine(cfg: req.cfg))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            GeometryReader { geo in
                let aw = CGFloat(engine.videoW > 0 ? engine.videoW : (engine.stats.videoW > 0 ? engine.stats.videoW : 16))
                let ah = CGFloat(engine.videoH > 0 ? engine.videoH : (engine.stats.videoH > 0 ? engine.stats.videoH : 9))
                let ratio = max(aw / max(ah, 1), 0.01)
                let w = min(geo.size.width, geo.size.height * ratio)
                let h = w / ratio
                ZStack {
                    VideoSurface(layer: engine.decoder.layer)
                        .frame(width: w, height: h)
                        .clipped()
                    TouchView(engine: engine)
                        .frame(width: w, height: h)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .ignoresSafeArea()

            // 顶部工具栏
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    Button {
                        exitSession()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 40, height: 40)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(req.displayName)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Text(statusLine)
                            .font(.system(size: 11))
                            .foregroundColor(Theme.toolbarSub)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button {
                        toggleKeyboard()
                    } label: {
                        Image(systemName: "keyboard")
                            .font(.system(size: 18))
                            .foregroundColor(keyboardOn ? Theme.accent : Theme.toolbarSub)
                            .frame(width: 40, height: 40)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 6)
                .background(Theme.toolbarBg.opacity(0.8))
                Spacer(minLength: 0)
            }

            // 连接中浮层
            if engine.state == .connecting {
                VStack(spacing: 14) {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                        .scaleEffect(1.2)
                    Text("正在连接…")
                        .font(.system(size: 14))
                        .foregroundColor(.white)
                }
            }

            // 失败/断开浮层
            if engine.state == .failed {
                VStack(spacing: 0) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 40))
                        .foregroundColor(Color(hex: 0xFF6B6B))
                    Text(everConnected ? "连接已断开" : "连接失败")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.top, 10)
                    Text(engine.failReason ?? "无法连接到主机")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.toolbarSub)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 36)
                        .padding(.top, 6)
                    Button("返回首页") {
                        exitSession()
                    }
                    .buttonStyle(PrimaryButtonStyle(height: 42, fillWidth: false))
                    .padding(.top, 20)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.8))
            }

            // 软键盘输入条
            if keyboardOn && engine.state == .connected {
                VStack {
                    Spacer()
                    KeyboardBar(engine: engine)
                        .frame(height: 46)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                }
            }
        }
        .statusBar(hidden: true)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            engine.start()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            engine.stop()
        }
        .onChange(of: engine.state) { newState in
            if newState == .connected {
                everConnected = true
            }
        }
    }

    private var statusLine: String {
        switch engine.state {
        case .connecting:
            return "正在连接 \(req.cfg.host):\(req.cfg.port) …"
        case .failed:
            return everConnected ? "已断开" : "连接失败"
        case .connected:
            let s = engine.stats
            let mbps = String(format: "%.1f", s.rxKbps / 1000.0)
            var out = "已连接"
            if s.mediaOk { out += " · UDP" }
            out += " · 接收 \(s.rxFps) fps · \(mbps) Mbps"
            out += " · RTT \(s.rttMs) ms"
            if s.hostFps > 0 { out += " · 主机 \(s.hostFps) fps" }
            if s.lost > 0 { out += " · 丢帧 \(s.lost)" }
            return out
        }
    }

    private func toggleKeyboard() {
        keyboardOn.toggle()
        if !keyboardOn {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    private func exitSession() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        onExit()
    }
}

/// 承载 AVSampleBufferDisplayLayer 的容器视图。
final class VideoContainerView: UIView {
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.sublayers?.forEach { $0.frame = bounds }
    }
}

struct VideoSurface: UIViewRepresentable {
    let layer: CALayer

    func makeUIView(context: Context) -> VideoContainerView {
        let v = VideoContainerView()
        v.backgroundColor = .black
        v.layer.masksToBounds = true
        v.layer.addSublayer(layer)
        return v
    }

    func updateUIView(_ uiView: VideoContainerView, context: Context) {
        if layer.superlayer !== uiView.layer {
            uiView.layer.addSublayer(layer)
        }
        layer.frame = uiView.bounds
    }
}
