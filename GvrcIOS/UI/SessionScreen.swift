import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SessionScreen: View {
    let req: SessionRequest
    let onExit: () -> Void

    @StateObject private var engine: SessionEngine
    @State private var showKbPanel = false
    @State private var scaleFill = false
    @State private var showOps = false
    @State private var clipEnabled = true
    @State private var qualityKey: String
    @State private var notice: String?
    @State private var noticeWork: DispatchWorkItem?
    @State private var showFileImporter = false
    @State private var everConnected = false
    @State private var showWindows = false
    @State private var windows: [HostWindow]?
    @State private var previewTimer: Timer?

    init(req: SessionRequest, onExit: @escaping () -> Void) {
        self.req = req
        self.onExit = onExit
        _engine = StateObject(wrappedValue: SessionEngine(cfg: req.cfg))
        let key = QualityPresets.all.first(where: { $0.fps == req.cfg.fps && $0.kbps == req.cfg.kbps })?.key ?? "smooth"
        _qualityKey = State(initialValue: key)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            GeometryReader { geo in
                let aw = CGFloat(engine.videoW > 0 ? engine.videoW : (engine.stats.videoW > 0 ? engine.stats.videoW : 16))
                let ah = CGFloat(engine.videoH > 0 ? engine.videoH : (engine.stats.videoH > 0 ? engine.stats.videoH : 9))
                let ratio = max(aw / max(ah, 1), 0.01)
                let screenRatio = geo.size.width / max(geo.size.height, 1)
                let w: CGFloat = scaleFill
                    ? (screenRatio > ratio ? geo.size.width : geo.size.height * ratio)
                    : (screenRatio < ratio ? geo.size.width : geo.size.height * ratio)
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

            // 顶部：返回 / 状态胶囊 / 设备名 / 状态行
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 8) {
                    Button {
                        exitSession()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 36, height: 36)
                            .background(Color(hex: 0x000000, alpha: 0.35))
                            .clipShape(Circle())
                    }
                    .buttonStyle(PlainButtonStyle())

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            statePill
                            Text(req.displayName)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                        }
                        Text(statusLine)
                            .font(.system(size: 10))
                            .foregroundColor(Color.white.opacity(0.82))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 10)
                .background(
                    LinearGradient(
                        gradient: Gradient(colors: [Color(hex: 0x000000, alpha: 0.6), Color(hex: 0x000000, alpha: 0.0)]),
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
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

            // 底部工具栏（对照 UU 远控页底部黑条四项）
            if engine.state == .connected && !showOps && !showKbPanel {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    HStack(spacing: 0) {
                        ToolItem(icon: "desktopcomputer", label: "显示桌面", active: false) {
                            Keys.winD(engine)
                            showNotice("已发送「显示桌面」")
                        }
                        ToolItem(icon: "keyboard", label: "键盘", active: showKbPanel) {
                            showKbPanel.toggle()
                        }
                        ToolItem(icon: "square.grid.2x2", label: "展开所有窗口", active: showWindows) {
                            windows = nil
                            showWindows = true
                            showOps = false
                            engine.requestWindows()
                        }
                        ToolItem(icon: "slider.horizontal.3", label: "操作", active: false) {
                            showOps = true
                        }
                    }
                    .frame(height: 62)
                    .background(Color(hex: 0x000000, alpha: 0.72))
                }
            }

            // 键盘面板（输入法 / 快捷键 / 电脑键盘 三 Tab）
            if showKbPanel && engine.state == .connected {
                ZStack(alignment: .bottom) {
                    Color(hex: 0x000000, alpha: 0.4)
                        .ignoresSafeArea()
                        .onTapGesture { showKbPanel = false }
                    KeyboardPanel(engine: engine, onClose: { showKbPanel = false })
                }
            }

            // 操作面板（画质 / 剪贴板 / 文件传输 / 断开）
            if showOps && engine.state == .connected {
                Color(hex: 0x000000, alpha: 0.6)
                    .ignoresSafeArea()
                    .onTapGesture { showOps = false }

                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    opsSheet
                }
                .ignoresSafeArea(edges: .bottom)
            }

            // 展开所有窗口（列出被控端可见窗口，点击切到前台）
            if showWindows && engine.state == .connected {
                Color(hex: 0x000000, alpha: 0.6)
                    .ignoresSafeArea()
                    .onTapGesture { showWindows = false }

                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    windowsSheet
                }
                .ignoresSafeArea(edges: .bottom)
            }

            // 提示条（画质切换 / 剪贴板同步 / 文件进度）—— 最上层
            if let n = notice {
                VStack(spacing: 0) {
                    Text(n)
                        .font(.system(size: 12))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color(hex: 0x000000, alpha: 0.9))
                        .cornerRadius(12)
                        .padding(.horizontal, 24)
                        .padding(.top, 72)
                    Spacer(minLength: 0)
                }
            }
        }
        .statusBar(hidden: true)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            engine.onClipboard = { text in
                handleClipboard(text)
            }
            engine.onFileResult = { ok, msg in
                showNotice(ok ? "文件已保存到被控端：\(msg)" : "文件传输失败：\(msg)")
            }
            engine.onFileProgress = { msg in
                showNotice(msg)
            }
            engine.onWindows = { list in
                windows = list
            }
            engine.start()
            // 会话期间定时拉取被控端桌面缩略图写入本地缓存：断开后「最近连接」仍保留最后的预览屏
            PreviewStore.shared.refresh(id: req.deviceId, ip: req.cfg.host)
            previewTimer?.invalidate()
            previewTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { _ in
                PreviewStore.shared.refresh(id: req.deviceId, ip: req.cfg.host)
            }
        }
        .onDisappear {
            previewTimer?.invalidate()
            previewTimer = nil
            UIApplication.shared.isIdleTimerDisabled = false
            engine.stop()
        }
        .onChange(of: engine.state) { newState in
            if newState == .connected {
                everConnected = true
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: false
        ) { result in
            handleFilePick(result)
        }
    }

    // MARK: - 子视图

    private var statePill: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(engine.state == .connected ? Theme.green : (engine.state == .connecting ? Theme.amber : Color(hex: 0xB8C0CC)))
                .frame(width: 6, height: 6)
            Text(engine.state == .connected ? "在线" : (engine.state == .connecting ? "连接中" : "已断开"))
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.white)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(hex: 0x000000, alpha: 0.45))
        .clipShape(Capsule())
    }

    private var opsSheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(hex: 0xDDE1E8))
                .frame(width: 36, height: 4)
                .frame(maxWidth: .infinity)
                .padding(.top, 10)

            Text("操作")
                .font(.system(size: 17, weight: .bold))
                .foregroundColor(Theme.ink)
                .padding(.top, 14)

            Text("画质")
                .font(.system(size: 13))
                .foregroundColor(Theme.muted)
                .padding(.top, 14)

            HStack(spacing: 10) {
                ForEach(QualityPresets.all) { p in
                    let sel = qualityKey == p.key
                    Button {
                        qualityKey = p.key
                        engine.setVideo(fps: p.fps, kbps: p.kbps)
                        showNotice("画质已切换：\(p.title)（\(p.fps) fps · \(p.kbps / 1000) Mbps）")
                    } label: {
                        VStack(spacing: 2) {
                            Text(p.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(sel ? .white : Theme.ink)
                            Text("\(p.fps)fps")
                                .font(.system(size: 10))
                                .foregroundColor(sel ? Color.white.opacity(0.8) : Theme.muted)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(sel ? Theme.accent : Theme.field)
                        .cornerRadius(10)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
            .padding(.top, 8)

            Text("显示方式")
                .font(.system(size: 13))
                .foregroundColor(Theme.muted)
                .padding(.top, 14)

            HStack(spacing: 10) {
                segOption("适应", subtitle: "完整显示画面", selected: !scaleFill) {
                    if scaleFill {
                        scaleFill = false
                        showNotice("画面已切换为适应（完整显示）")
                    }
                }
                segOption("填充", subtitle: "裁切铺满屏幕", selected: scaleFill) {
                    if !scaleFill {
                        scaleFill = true
                        showNotice("画面已切换为填充（裁切铺满屏幕）")
                    }
                }
            }
            .padding(.top, 8)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("同步剪贴板")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(Theme.ink)
                    Text("开启后可接收被控端复制的文字")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.muted)
                }
                Spacer(minLength: 0)
                Toggle("", isOn: $clipEnabled)
                    .labelsHidden()
                    .toggleStyle(SwitchToggleStyle(tint: Theme.accent))
            }
            .padding(.top, 16)

            HStack(spacing: 10) {
                SheetAction(text: "发送本机剪贴板") {
                    sendLocalClipboard()
                }
                SheetAction(text: "发送文件") {
                    showOps = false
                    showFileImporter = true
                }
            }
            .padding(.top, 6)

            Button {
                showOps = false
                exitSession()
            } label: {
                Text("断开远控")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Theme.red)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(Theme.redSoft)
                    .cornerRadius(10)
            }
            .buttonStyle(PlainButtonStyle())
            .padding(.top, 16)
            .padding(.bottom, 22)
        }
        .padding(.horizontal, 20)
        .padding(.top, 0)
        .background(Theme.card)
        .cornerRadius(22)
    }

    private func segOption(_ title: String, subtitle: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(selected ? .white : Theme.ink)
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundColor(selected ? Color.white.opacity(0.8) : Theme.muted)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(selected ? Theme.accent : Theme.field)
            .cornerRadius(10)
        }
        .buttonStyle(PlainButtonStyle())
    }

    private var windowsSheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(hex: 0xDDE1E8))
                .frame(width: 36, height: 4)
                .frame(maxWidth: .infinity)
                .padding(.top, 10)

            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("展开所有窗口")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(Theme.ink)
                    Text("被控电脑上打开的窗口 · 点击切到前台")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.muted)
                }
                Spacer(minLength: 0)
                Button {
                    windows = nil
                    engine.requestWindows()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(Theme.ink)
                        Text("刷新")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Theme.ink)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Theme.field)
                    .clipShape(Capsule())
                }
                .buttonStyle(PlainButtonStyle())
            }
            .padding(.top, 14)

            if let list = windows {
                if list.isEmpty {
                    Text("被控端当前没有可切换的窗口")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 22)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(list.enumerated()), id: \.element.id) { idx, w in
                                Button {
                                    engine.switchWindow(hwnd: w.hwnd)
                                    showWindows = false
                                    showNotice("已切换到「\(String(w.title.prefix(22)))」")
                                } label: {
                                    HStack(spacing: 10) {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 9)
                                                .fill(Theme.accentSoft)
                                                .frame(width: 30, height: 30)
                                            Image(systemName: "desktopcomputer")
                                                .font(.system(size: 14))
                                                .foregroundColor(Theme.accent)
                                        }
                                        Text(w.title)
                                            .font(.system(size: 14))
                                            .foregroundColor(Theme.ink)
                                            .lineLimit(1)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundColor(Theme.chevron)
                                    }
                                    .padding(.vertical, 10)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(PlainButtonStyle())
                                if idx < list.count - 1 {
                                    Rectangle()
                                        .fill(Theme.border)
                                        .frame(height: 0.6)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 340)
                    .padding(.top, 6)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .scaleEffect(0.8)
                    Text("正在读取被控端窗口…")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.muted)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 22)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 0)
        .padding(.bottom, 22)
        .background(Theme.card)
        .cornerRadius(22)
    }

    // MARK: - 状态与动作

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

    private func showNotice(_ text: String) {
        notice = text
        noticeWork?.cancel()
        let work = DispatchWorkItem { [self] in
            self.notice = nil
        }
        noticeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: work)
    }

    private func handleClipboard(_ text: String) {
        let preview = String(text.prefix(24)).replacingOccurrences(of: "\n", with: " ")
        if clipEnabled {
            UIPasteboard.general.string = text
            showNotice("已同步被控端剪贴板：" + preview)
        } else {
            // 同步开关关闭时不写入本机剪贴板，提示也如实说明未同步
            showNotice("被控端复制了新内容（同步剪贴板已关闭）：" + preview)
        }
    }

    private func sendLocalClipboard() {
        let text = UIPasteboard.general.string ?? ""
        if text.isEmpty {
            showNotice("本机剪贴板为空")
        } else {
            engine.sendClipboard(text)
            let preview = String(text.prefix(24)).replacingOccurrences(of: "\n", with: " ")
            showNotice("已发送剪贴板内容：" + preview)
        }
    }

    private func handleFilePick(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            showNotice("无法打开文件选择器：\(error.localizedDescription)")
        case .success(let urls):
            guard let url = urls.first else { return }
            let name = url.lastPathComponent
            showNotice("正在读取 \(name) …")
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let data = try Data(contentsOf: url)
                    DispatchQueue.main.async {
                        self.showNotice("发送完毕，等待被控端确认…")
                    }
                    self.engine.sendFile(name: name, data: data)
                } catch {
                    DispatchQueue.main.async {
                        self.showNotice("无法读取所选文件：\(error.localizedDescription)")
                    }
                }
            }
        }
    }

    private func exitSession() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        onExit()
    }
}

private struct ToolItem: View {
    let icon: String
    let label: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundColor(active ? Theme.accent : .white)
                    .frame(height: 24)
                Text(label)
                    .font(.system(size: 11))
                    .foregroundColor(active ? Theme.accent : Color.white.opacity(0.9))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 62)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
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
