import SwiftUI
import UIKit
import AVKit
import UniformTypeIdentifiers

/// 0.8.23：会话切换前的设备快照（失败后可「切回」）。
private struct SessionSwitchTarget {
    let cfg: RemoteConfig
    let name: String
    let deviceId: String
    let relay: CloudRelayTunnel?
}

private struct SignalBadgeView: View {
    let level: Int
    let color: Color
    let text: String
    let onTap: () -> Void

    private let barWidths: [CGFloat] = [3, 3, 3, 3]
    private let barHeights: [CGFloat] = [4, 6.5, 9, 11.5]

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 4) {
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(0..<4, id: \.self) { i in
                        Capsule()
                            .fill(i < level ? color : Color.white.opacity(0.22))
                            .frame(width: barWidths[i], height: barHeights[i])
                    }
                }
                Text(text)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(color)
                    .monospacedDigit()
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(hex: 0x000000, alpha: 0.42))
            .clipShape(Capsule())
        }
        .buttonStyle(PlainButtonStyle())
    }
}

/// 只有提示条订阅文字变化。同方向滚动仅延长显示时间，不重建远程画面。
private final class GestureFeedback: ObservableObject {
    @Published private(set) var label = ""
    private var lastAt: TimeInterval = 0

    func show(_ value: String) {
        lastAt = ProcessInfo.processInfo.systemUptime
        if label != value { label = value }
    }

    @MainActor func expire() async {
        while !Task.isCancelled {
            let left = lastAt + 0.82 - ProcessInfo.processInfo.systemUptime
            if left <= 0 {
                label = ""
                return
            }
            try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000))
        }
    }

    func clear() { if !label.isEmpty { label = "" } }
}

private struct GestureHint: View {
    @ObservedObject var feedback: GestureFeedback

    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(Color(hex: 0xC0ABFF)).frame(width: 6, height: 6)
            Text(feedback.label)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(hex: 0x1D1B2C, alpha: 0.93))
        .clipShape(Capsule())
        .opacity(feedback.label.isEmpty ? 0 : 1)
        .allowsHitTesting(false)
        .accessibilityHidden(feedback.label.isEmpty)
        .task(id: feedback.label) {
            if !feedback.label.isEmpty { await feedback.expire() }
        }
        .onDisappear { feedback.clear() }
    }
}

struct SessionScreen: View {
    let req: SessionRequest
    @ObservedObject var model: AppModel
    let onExit: () -> Void

    @StateObject private var engine: SessionEngine
    @StateObject private var ops: OpsState
    @StateObject private var transfer: FileTransferManager
    @StateObject private var audio: AudioChannel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showKbPanel = false
    @State private var panelEdge: CGFloat?
    @State private var everConnected = false
    @State private var wasBackground = false
    @State private var retryCode = ""
    @State private var retryInputError = false
    @State private var headerVisible = true
    @State private var mouseOpen = false
    @StateObject private var zoomCtl = ZoomController()
    @State private var gestures = GestureFeedback()
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var canShowGesture: Bool {
        engine.state == .connected && !paused && !showSwitch && ops.panel.isEmpty && ops.notice == nil && (engine.qualityHint == nil || !ops.qualityHints)
    }
    @State private var kbTab = 0      // 0 输入法(inputAccessoryView 页签条) / 1 快捷键 / 2 电脑键盘
    @State private var uiTimer: Timer?
    @StateObject private var pip = PipController()
    // 0.8.23：切电脑
    @State private var curName: String
    @State private var curDeviceId: String
    @State private var showSwitch = false
    @State private var backTarget: SessionSwitchTarget?
    @State private var activeRelay: CloudRelayTunnel?
    @State private var openingRelay: CloudRelayTunnel?
    @State private var pendingSwitchToast: String?
    @State private var openedInitialPanel = false
    /// 0.8.24：退出防重入
    @State private var exiting = false
    // 0.8.25：悬浮快捷键 + 编辑态
    @State private var shortcuts: [FloatingShortcut] = FloatingShortcutStore.load()
    @State private var shortcutEditing = false
    @State private var shortcutAdd = false
    /// 0.8.28：编辑态点按某个快捷键 → 进入编辑该快捷键（改按键/名称）
    @State private var shortcutEditItem: FloatingShortcut?

    init(req: SessionRequest, model: AppModel, onExit: @escaping () -> Void) {
        self.req = req
        _model = ObservedObject(wrappedValue: model)
        self.onExit = onExit
        let e = SessionEngine(cfg: req.cfg, requirePicture: req.initialPanel != "files")
        _engine = StateObject(wrappedValue: e)
        let o = OpsState(engine: e, isCloudRelay: req.relay != nil)
        o.useVideo(req.cfg)
        _ops = StateObject(wrappedValue: o)
        _transfer = StateObject(wrappedValue: FileTransferManager(engine: e))
        _audio = StateObject(wrappedValue: AudioChannel(engine: e))
        _curName = State(initialValue: req.displayName)
        _curDeviceId = State(initialValue: req.deviceId)
        _activeRelay = State(initialValue: req.relay)
    }

    private var hideHeader: Bool {
        (!headerVisible && engine.state == .connected) || (showKbPanel && (zoomCtl.crowded || zoomCtl.canRestore))
    }

    // Keep the four controls stationary when opening the pad or moving the cursor.
    private var dockVoice: Bool { ops.showWheel || ops.virtualMouse }

    private var canUseWheel: Bool {
        engine.state == .connected && !ops.viewOnly && !paused && !showSwitch && !showKbPanel &&
            !shortcutEditing && ops.panel.isEmpty && !wasBackground && scenePhase == .active
    }

    private func expandMouse(_ open: Bool) {
        mouseOpen = open && canUseWheel && ops.showWheel
        zoomCtl.canvas?.touchView.thumbMode(mouseOpen, x: ops.lastNx, y: ops.lastNy)
        if mouseOpen { gestures.show("拖中心控制鼠标 · 拖把手挪圆盘") }
    }

    private func scrollWheel(_ ticks: Int) {
        guard canUseWheel, ops.showWheel else { return }
        engine.sendMouse(ops.lastNx, ops.lastNy, buttons: 0, wheel: Int16(ticks * 120))
        gestures.show(ticks > 0 ? "滚轮向上" : "滚轮向下")
    }

    private var clipboardOn: Bool {
        ops.clipboardEnabled && !ops.viewOnly && !paused && !wasBackground && scenePhase == .active
    }
    private var paused: Bool { engine.state == .connected && (ops.privacy || engine.stats.videoPaused) }

    /// 0.8.86：语音输入不可用时的提示（仅观看 / 远控麦克风正占用麦克风）。
    private var voiceBlockedHint: String? {
        if ops.viewOnly { return "仅观看已开启，关闭后可控制电脑" }
        if ops.micOn || audio.micOn { return "请先关闭远控麦克风再使用语音输入" }
        return nil
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            GeometryReader { geometry in
                // 适应模式为底栏留位。键盘只改变画面位置，拖动后交由手指控制。
                RemoteCanvas(
                    engine: engine,
                    videoW: CGFloat(engine.videoW > 0 ? engine.videoW : (engine.stats.videoW > 0 ? engine.stats.videoW : 16)),
                    videoH: CGFloat(engine.videoH > 0 ? engine.videoH : (engine.stats.videoH > 0 ? engine.stats.videoH : 9)),
                    scaleFill: ops.scaleFill,
                    topPad: ops.adaptiveSafe ? 52 : 0,
                    viewOnly: ops.viewOnly || engine.state != .connected || paused ||
                        scenePhase != .active || !ops.panel.isEmpty || showSwitch,
                    virtualMouse: ops.virtualMouse || (mouseOpen && canUseWheel),
                    smartMouse: ops.smartMouse,
                    freeDrag: showKbPanel && !shortcutEditing,
                    panelTop: panelEdge.map { $0 - geometry.frame(in: .global).minY },
                    systemKeyboard: kbTab == 0,
                    controller: zoomCtl,
                    onCursor: { nx, ny in
                        ops.lastNx = nx
                        ops.lastNy = ny
                    },
                    onActivity: {},
                    onGesture: gestures.show,
                    mouseOptions: MouseOptions(enabled: canUseWheel && ops.showWheel, expanded: mouseOpen,
                                               headerVisible: !hideHeader, keyMapping: ops.keyMapping,
                                               mouseButtons: ops.showMouseButtons),
                    onExpandMouse: expandMouse,
                    onWheel: scrollWheel
                )
                .allowsHitTesting(engine.state == .connected && !paused)
                .overlay {
                    if engine.state != .connected { Color.black.ignoresSafeArea() }
                }
            }
            .ignoresSafeArea()

            // 鼠标按键浮层（「显示鼠标按键」开启时）
            if !mouseOpen && engine.state == .connected && ops.showMouseButtons && !ops.viewOnly && !showKbPanel && !shortcutEditing && ops.panel.isEmpty {
                HStack {
                    Spacer(minLength: 0)
                    VStack(spacing: 8) {
                        MouseButton(label: "左键") {
                            engine.sendMouse(ops.lastNx, ops.lastNy, buttons: 1)
                            engine.sendMouse(ops.lastNx, ops.lastNy, buttons: 0)
                        }
                        MouseButton(label: "中键") {
                            engine.sendMouse(ops.lastNx, ops.lastNy, buttons: 4)
                            engine.sendMouse(ops.lastNx, ops.lastNy, buttons: 0)
                        }
                        MouseButton(label: "右键") {
                            engine.sendMouse(ops.lastNx, ops.lastNy, buttons: 2)
                            engine.sendMouse(ops.lastNx, ops.lastNy, buttons: 0)
                        }
                    }
                    .padding(.trailing, 10)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            }

            // 按键映射浮层（游戏键位 WASD / Space / Shift）
            if engine.state == .connected && ops.keyMapping && !ops.viewOnly && !showKbPanel && !shortcutEditing && ops.panel.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Spacer(minLength: 0)
                    GameKeyRow(keys: [("W", 0x57, 0x11), ("Shift", 0xA0, 0x2A)], engine: engine, onUse: dismissMouse)
                    GameKeyRow(keys: [("A", 0x41, 0x1E), ("S", 0x53, 0x1F), ("D", 0x44, 0x20)], engine: engine, onUse: dismissMouse)
                    GameKeyRow(keys: [("Space", 0x20, 0x39)], engine: engine, onUse: dismissMouse)
                }
                .padding(.leading, 14)
                .padding(.bottom, 78)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }

            if paused { pauseOverlay }

            // The failure view owns its navigation, including the VoiceOver actions.
            if hideHeader && canShowGesture {
                VStack {
                    GestureHint(feedback: gestures)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.trailing, 12)
                        .padding(.top, 4)
                    Spacer(minLength: 0)
                }
                .allowsHitTesting(false)
            }
            if !shortcutEditing && engine.state != .failed && !hideHeader {
                VStack(spacing: 0) {
                    HStack(alignment: .top, spacing: 8) {
                        Button {
                            if showKbPanel {
                                showKbPanel = false
                                hideKeyboard()
                                markActivity()
                            } else {
                                exitSession()
                            }
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(width: 36, height: 36)
                                .background(Color(hex: 0x000000, alpha: 0.35))
                                .clipShape(Circle())
                                .frame(width: 48, height: 48)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(showKbPanel ? "返回远程画面" : "退出远控")
                        .buttonStyle(PlainButtonStyle())

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                statePill
                                // 0.8.23：设备名 ▾ 变成按钮 → 弹出「切换电脑」面板
                                Button {
                                    guard engine.state == .connected else { return }
                                    ops.lastActivityAt = Date()
                                    ops.panel = ""
                                    showKbPanel = false
                                    shortcutEditing = false
                                    hideKeyboard()
                                    showSwitch = true
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(curName)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundColor(.white)
                                            .lineLimit(1)
                                        if engine.state == .connected {
                                            Image(systemName: "chevron.down")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundColor(Color.white.opacity(0.85))
                                        }
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 10)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(PlainButtonStyle())
                                .disabled(engine.state != .connected)
                                if ops.viewOnly {
                                    Text("仅观看")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Color(hex: 0x5530CE, alpha: 0.72))
                                        .clipShape(Capsule())
                                }
                            }
                            HStack(spacing: 6) {
                                if engine.state == .connected {
                                    signalBadge
                                }
                                Text(statusLine)
                                    .font(.system(size: 10))
                                    .foregroundColor(Color.white.opacity(0.82))
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                        if engine.state == .connected && !showKbPanel && !showSwitch {
                            qualityControl
                        }
                        if canShowGesture && showKbPanel && verticalSizeClass == .compact {
                            GestureHint(feedback: gestures).frame(width: 98, height: 48)
                        }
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
                        .allowsHitTesting(false)
                    )
                    if canShowGesture && !(showKbPanel && verticalSizeClass == .compact) {
                        GestureHint(feedback: gestures)
                            .padding(.horizontal, 12)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .allowsHitTesting(false)
                    }
                    Spacer(minLength: 0)
                }
            }

            // 0.8.25：悬浮快捷键层（快捷键页激活时常驻；长按或点「编辑」进入抖动编辑态）
            if engine.state == .connected && !ops.viewOnly && ((showKbPanel && kbTab == 1) || shortcutEditing) {
                FloatingShortcutLayer(
                    engine: engine,
                    shortcuts: $shortcuts,
                    editing: $shortcutEditing,
                    addRequested: $shortcutAdd,
                    onEdit: { shortcutEditItem = $0 },
                    bottomInset: shortcutEditing ? 10 : 116
                )
            }

            // 连接中 / 重新加载 / 切电脑浮层
            if engine.state == .connecting {
                VStack(spacing: 14) {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                        .scaleEffect(1.2)
                    Text(connectingLabel)
                        .font(.system(size: 14))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    if let previous = backTarget {
                        switchBackButton(previous.name)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .background(engine.switchingTo != nil ? Color(hex: 0x000000, alpha: 0.66) : Color.clear)
                .cornerRadius(14)
            }

            // 失败/断开浮层
            if engine.state == .failed {
                connectionFailure
            }

            // 二级面板（操作 / 系统快捷操作 / 更多 / 工具 / 安全 / 外设 / 屏幕 / 画质 / 操控指南 / 网络状态）
            if engine.state == .connected && !ops.panel.isEmpty && !showKbPanel && !shortcutEditing {
                sessionPanel.padding(.bottom, 62)
            }

            // 底部四按钮栏：展示所有窗口（Win+Tab） / 显示桌面（Win+D） / 键盘 / 操作（贯穿会话内所有页面）
            if engine.state == .connected && !showKbPanel && !shortcutEditing {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    HStack(spacing: 0) {
                        ToolItem(icon: "square.grid.2x2", label: "展示所有窗口", active: false) {
                            guard !paused else { ops.toast("请先恢复远程画面"); return }
                            guard !ops.viewOnly else { ops.toast("仅观看已开启，关闭后可控制电脑"); return }
                            useBottomControl()
                            ops.panel = ""
                            Keys.winTab(engine)
                            ops.toast("已发送 Win+Tab：展示所有窗口")
                        }
                        ToolItem(icon: "desktopcomputer", label: "显示桌面", active: false) {
                            guard !paused else { ops.toast("请先恢复远程画面"); return }
                            guard !ops.viewOnly else { ops.toast("仅观看已开启，关闭后可控制电脑"); return }
                            useBottomControl()
                            ops.panel = ""
                            Keys.winD(engine)
                            ops.toast("已发送 Win+D")
                        }
                        ToolItem(icon: "keyboard", label: "键盘", active: showKbPanel) {
                            guard !paused else { ops.toast("请先恢复远程画面"); return }
                            guard !ops.viewOnly else { ops.toast("仅观看已开启，关闭后可控制电脑"); return }
                            useBottomControl()
                            showKbPanel.toggle()
                            if showKbPanel { kbTab = 0 } else { hideKeyboard() }
                            ops.panel = ""
                        }
                        ToolItem(icon: "slider.horizontal.3", label: "操作", active: !ops.panel.isEmpty) {
                            useBottomControl()
                            if !ops.panel.isEmpty {
                                ops.panel = ""
                            } else {
                                ops.open("ops")
                            }
                        }
                    }
                    .padding(.trailing, dockVoice ? VoiceDock.width : 0)
                    .frame(height: 62)
                    .background(Color(hex: 0x000000, alpha: 0.72))
                }
            }

            if let rate = engine.qualityHint, ops.qualityHints && engine.state == .connected &&
                !paused && !wasBackground && !showSwitch && !shortcutEditing && !showKbPanel &&
                ops.panel.isEmpty && scenePhase == .active {
                NetworkQualityHint(ops: ops, rate: rate, top: headerVisible ? 68 : 4, onOpen: dismissMouse)
                    .id(rate)
            }

            // 键盘面板：0.8.9 输入法页的「输入法/快捷键/电脑键盘/X」页签条改为 UITextField.inputAccessoryView，
            // 由系统键盘容器直接托管（紧贴键盘顶、无间隙，不靠测量键盘高度）；快捷键/电脑键盘页仍为底部面板。
            if showKbPanel && engine.state == .connected && !shortcutEditing && !paused && !ops.viewOnly {
                if kbTab == 0 {
                    RemoteKeyboardInput(engine: engine, tab: $kbTab, presented: $showKbPanel, onClose: {
                        showKbPanel = false
                        hideKeyboard()
                    })
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                } else {
                    GeometryReader { kg in
                        ZStack(alignment: .bottom) {
                            KeyboardPanel(engine: engine, tab: $kbTab, available: kg.size, onClose: {
                                showKbPanel = false
                                shortcutEditing = false
                                hideKeyboard()
                            }, onEditShortcuts: {
                                shortcuts = FloatingShortcutStore.load()
                                showKbPanel = false
                                shortcutEditing = true
                                hideKeyboard()
                            })
                            .frame(maxWidth: .infinity)
                            .reportKeyboardEdge()
                        }
                        .frame(width: kg.size.width, height: kg.size.height, alignment: .bottom)
                    }
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                }
            }

            if showSwitch && engine.state == .connected { switchPanel }

            // 启用鼠标时把语音入口放进底栏，避免挡住右下角的指针和圆盘。
            if engine.state == .connected && !showSwitch {
                VoiceInputOverlay(
                    docked: dockVoice,
                    onActivate: dismissMouse,
                    available: !showKbPanel && ops.panel.isEmpty && !paused && !shortcutEditing &&
                        !wasBackground && scenePhase == .active,
                    blockedHint: voiceBlockedHint,
                    onHideKeyboard: { hideKeyboard() },
                    onToast: { ops.toast($0) },
                    onSend: { text in
                        guard engine.state == .connected else { ops.toast("未连接，无法发送语音"); return false }
                        if ops.viewOnly { ops.toast("仅观看已开启，关闭后可控制电脑"); return false }
                        if ops.privacy || engine.stats.videoPaused || engine.paused { ops.toast("请先恢复远程画面"); return false }
                        let generation = engine.connectionGeneration
                        guard engine.sendTextEdit(previous: "", current: text, generation: generation) else {
                            ops.toast("发送失败，请确认连接状态后重试")
                            return false
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                            guard engine.connectionGeneration == generation, engine.state == .connected,
                                  !ops.viewOnly, !engine.paused, !ops.privacy else { return }
                            Keys.enter(engine)
                        }
                        ops.toast("已发送到远端")
                        return true
                    }
                )
            }

            // 提示条（画质切换 / 剪贴板同步 / 文件进度）—— 最上层
            if let n = ops.notice {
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
                .allowsHitTesting(false)
            }
        }
        .onPreferenceChange(KeyboardPanelEdge.self) { panelEdge = $0 }
        .statusBar(hidden: true)
        .ignoresSafeArea(engine.state == .failed ? [] : .keyboard, edges: .bottom)
        .sheet(isPresented: $shortcutAdd) {
            ShortcutAddSheet { item in
                shortcuts.append(item)
                FloatingShortcutStore.save(shortcuts)
            }
        }
        .sheet(item: $shortcutEditItem) { item in
            ShortcutAddSheet(editing: item) { updated in
                if let i = shortcuts.firstIndex(where: { $0.id == updated.id }) {
                    shortcuts[i] = updated
                    FloatingShortcutStore.save(shortcuts)
                }
            }
        }
        .onAppear { setup() }
        .onChange(of: audio.micOn) { ops.micOn = $0 }
        .onChange(of: audio.message) { text in
            if !text.isEmpty { ops.toast(text) }
        }
        .onChange(of: clipboardOn) { enabled in
            if engine.state == .connected { engine.setClipboardSync(enabled) }
        }
        .onChange(of: paused) { value in
            if value {
                if ops.micOn || audio.micOn { ops.onMic(false) }
                headerVisible = true
                showKbPanel = false
                shortcutEditing = false
                hideKeyboard()
                if ops.panel == "system" || ops.panel == "windows" { ops.panel = "" }
            }
        }
        .onChange(of: ops.viewOnly) { enabled in
            engine.viewOnly = enabled
            if enabled {
                if ops.muteHost {
                    ops.muteHost = false
                    engine.hostConfig(key: Msg.cfgMute, value: false)
                }
                if ops.privacy {
                    ops.privacy = false
                    engine.hostConfig(key: Msg.cfgPrivacy, value: false)
                }
                transfer.resetForReconnect(viewOnly: true)
                if ops.panel == "files" { ops.panel = "" }
                if ops.micOn || audio.micOn { ops.onMic(false) }
                showKbPanel = false
                shortcutEditing = false
                hideKeyboard()
            }
        }
        .onChange(of: curName) { ops.currentDeviceName = $0 }
        .onDisappear {
            uiTimer?.invalidate()
            uiTimer = nil
            UIApplication.shared.isIdleTimerDisabled = false
            hideKeyboard()
            // 0.8.24：先停网络，再释放音频（stopAll 已改为后台队列停 AVAudioEngine，不再卡主线程）
            transfer.close()
            ops.clearPasswordSession()
            ops.clearSessionActions()
            engine.stop()
            cancelOpeningRelay()
            activeRelay?.stop()
            backTarget?.relay?.stop()
            audio.stopAll()
        }
        .onChange(of: engine.state) { newState in
            markActivity()
            if newState != .connected {
                showKbPanel = false
                if showSwitch { cancelOpeningRelay() }
                shortcutEditing = false
                hideKeyboard()
                ops.clearPasswordSession()
                if ops.micOn || audio.micOn { ops.onMic(false) }
            }
            if newState == .connected {
                // 0.8.43：进入远控成功时给一次明确的成功震动反馈，提示已经可以操控
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                transfer.setPeer(curDeviceId)
                if (!everConnected || pendingSwitchToast != nil) &&
                    (pendingSwitchToast != nil || req.recordRecent || (ops.isCloudRelay && DeviceIds.isValid(curDeviceId))) {
                    let host = ops.isCloudRelay ? nil : engine.cfg.host
                    model.pushRecent(name: curName, id: curDeviceId, host: host, port: engine.cfg.port)
                    if let host = host { Prefs.addKnownHost(host) }
                }
                if let previous = backTarget?.relay, previous !== activeRelay { previous.stop() }
                everConnected = true
                retryCode = ""
                retryInputError = false
                // 0.8.3：连接成功后记住验证码，下次直接进入会话（0.8.23：按当前设备 key 保存，切电脑后跟着换）
                Prefs.saveCode(engine.cfg.password, keys: [curDeviceId])
                model.refreshFavoriteCode(curDeviceId)
                if let switched = pendingSwitchToast {
                    pendingSwitchToast = nil
                    backTarget = nil
                    ops.toast("已切换到 \(switched)")
                }
                syncHostConfig()
                // 0.8.35：被控端声音默认关闭，不再连上自动开启；只有用户主动打开才开启
                ops.speakerOn = audio.speakerOn
                // 0.8.18：每次连上（含重连）都要按当前开关重发 Audio=31 / Mic=36，
                // Host 新会话的 AudioOn/MicOn 默认为 false，仅靠本地状态判断会让重连后静默失声
                audio.resendToHost()
                if !openedInitialPanel && req.initialPanel == "files" {
                    openedInitialPanel = true
                    ops.onPickFile()
                }
            } else if newState == .failed {
                shortcutEditing = false
                shortcutAdd = false
                // 验证码已失效（被控端改了长期验证码）：清掉旧记录，提示重新输入
                let rejected = engine.failReason?.hasPrefix("鉴权失败") == true
                if rejected || engine.failReason == RemoteClient.pairingReplyLost {
                    retryCode = ""
                    retryInputError = false
                }
                if rejected {
                    Prefs.discardRejectedCode(id: curDeviceId, rejected: engine.cfg.password)
                    model.refreshFavoriteCode(curDeviceId)
                }
            }
        }
        .onChange(of: canUseWheel && ops.showWheel) { canUse in
            if !canUse && mouseOpen { expandMouse(false) }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                // 程序切到后台：系统会挂起网络，连接随之断开
                wasBackground = true
                if openingRelay != nil { cancelOpeningRelay() }
                if ops.micOn || audio.micOn { ops.onMic(false) }
                engine.suspendRecovery()
                // 0.8.30：后台释放音频会话，不能占着音频通道把其他 App 的音乐挤到听筒
                audio.suspendForBackground()
            } else if phase == .active, wasBackground {
                wasBackground = false
                // 0.8.30：回前台先恢复音频会话，再重连
                audio.resumeAfterForeground()
                engine.resumeConnection()
            }
        }
        .onChange(of: ops.panel) { panel in
            if panel.isEmpty { markActivity() }
        }
        .onChange(of: showKbPanel) { on in
            if !on { kbTab = 0; markActivity() }
        }
        .onChange(of: kbTab) { t in
            if t != 0 { hideKeyboard() }
        }
    }

    private var pauseOverlay: some View {
        ZStack {
            Color(hex: 0x101218).ignoresSafeArea().contentShape(Rectangle()).onTapGesture { markActivity() }
            VStack(spacing: 12) {
                Text("画面已暂停").font(.system(size: 21, weight: .semibold)).foregroundColor(.white)
                Text(!ops.privacy ? "请在发起暂停的设备上恢复画面" :
                     ops.viewOnly ? "请在操作面板关闭仅观看，再恢复画面" :
                     "所有观看端的视频已暂停，电脑本机屏幕仍正常显示")
                    .font(.system(size: 14)).foregroundColor(Color(hex: 0xC3C7D2))
                    .multilineTextAlignment(.center)
                if ops.privacy && !ops.viewOnly {
                    Button("恢复画面") {
                        ops.privacy = false
                        engine.hostConfig(key: Msg.cfgPrivacy, value: false)
                    }
                    .buttonStyle(PrimaryButtonStyle(height: 44, fillWidth: false))
                }
            }
            .padding(.horizontal, 24)
        }
    }

    private var sessionPanel: some View {
        GeometryReader { pg in
            let w = pg.size.width
            let h = pg.size.height
            let files = ops.panel == "files"
            let wide = w >= 840 && h >= 440 && w > h
            let gap: CGFloat = wide ? 12 : 0
            let width: CGFloat = wide
                ? (files ? min(640, w * 0.68) : min(500, max(432, w * 0.40)))
                : min(w, files ? 720 : 600)
            let fraction: CGFloat = h < 440 ? 0.96 : (files ? 0.92 : (w >= 600 ? 0.72 : 0.64))
            let quality = ops.panel == "quickQuality" || ops.panel == "quality"
            let sheetHeight = quality ? min(h * 0.94, 568) : h * fraction
            let height = wide ? h - gap * 2 : sheetHeight
            ZStack(alignment: wide ? .bottomTrailing : .bottom) {
                Color.black.opacity(0.22)
                    .contentShape(Rectangle())
                    .onTapGesture { ops.panel = ""; markActivity() }
                ZStack(alignment: .topTrailing) {
                    // Retain the root scroll position while visiting a settings page.
                    OpsMainPage(ops: ops, canRestore: zoomCtl.canRestore, canFill: zoomCtl.canFill) {
                        markActivity()
                        if zoomCtl.canRestore { zoomCtl.reset() } else { zoomCtl.fill() }
                        ops.panel = ""
                    }
                        .opacity(ops.panel == "ops" ? 1 : 0)
                        .accessibilityHidden(ops.panel != "ops")
                        .allowsHitTesting(ops.panel == "ops")
                    if ops.panel != "ops" {
                        panelView.environmentObject(ops)
                    }
                }
                    .frame(width: width, height: height)
                    .background(Color(hex: 0x17181E, alpha: 0.98))
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .contentShape(Rectangle())
                    .padding([.bottom, .trailing], gap)
            }
            .frame(width: w, height: h)
        }
    }

    // MARK: - 子视图

    @ViewBuilder
    private var panelView: some View {
        switch ops.panel {
        case "system":
            SystemActionsPage(ops: ops, onBack: { ops.panel = "ops" })
        case "more":
            MorePage(ops: ops, stats: engine.stats, onBack: { ops.panel = "ops" })
        case "tools":
            ToolsPage(ops: ops, onBack: { ops.panel = "ops" })
        case "security":
            SecurityPage(ops: ops, onBack: { ops.panel = "ops" })
        case "periph":
            PeripheralsPage(ops: ops, onBack: { ops.panel = "ops" })
        case "display":
            DisplayPage(ops: ops, onBack: { ops.panel = "ops" })
        case "quality", "quickQuality":
            QualityPage(ops: ops, onBack: { ops.panel = ops.panel == "quality" ? "ops" : "" })
        case "guide":
            GuidePage(onBack: { ops.panel = "more" })
        case "netstat", "signal":
            NetStatusPage(stats: engine.stats, isCloudRelay: ops.isCloudRelay, onBack: { ops.panel = ops.panel == "netstat" ? "more" : "" })
        case "files":
            FileTransferPage(manager: transfer, onClose: { ops.panel = "" })
        default:
            EmptyView()
        }
    }

    private var statePill: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(engine.state == .connected ? Theme.green : (engine.state == .connecting ? Theme.amber : Color(hex: 0xB8C0CC)))
                .frame(width: 6, height: 6)
            Text(engine.state == .connected ? "在线" : (engine.state == .connecting ? (engine.reloading ? "重新加载中" : "连接中") : "已断开"))
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.white)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(hex: 0x000000, alpha: 0.45))
        .clipShape(Capsule())
    }

    // MARK: - 状态与动作

    private func switchBackButton(_ name: String) -> some View {
        Button(action: switchBack) {
            Text("切回 \(name)")
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(width: 220, height: 44)
                .foregroundColor(.white)
                .background(Color(hex: 0x3A3F47))
                .cornerRadius(12)
        }
        .buttonStyle(PlainButtonStyle())
    }

    private var canRetryCode: Bool {
        (engine.failReason == RemoteClient.pairingReplyLost && retryCode.isEmpty) || CodeEntry.valid(retryCode)
    }

    private func retryWithCode() {
        guard engine.state == .failed else { return }
        guard canRetryCode else {
            retryInputError = true
            return
        }
        retryInputError = false
        hideKeyboard()
        engine.reconnect(password: retryCode.isEmpty ? nil : retryCode)
    }

    private var retryCodeRow: some View {
        HStack(spacing: 10) {
            V2Field(
                placeholder: "电脑验证码",
                text: Binding(get: { retryCode }, set: { next in
                    retryCode = next
                    retryInputError = CodeEntry.malformed(next)
                }),
                numeric: true,
                filter: CodeEntry.compact,
                sessionStyle: true,
                invalid: retryInputError,
                actionTitle: "重新连接",
                onAction: { retryWithCode() }
            )
            .frame(minWidth: 0, maxWidth: .infinity)
            .frame(height: 46)
            Button("重试") { retryWithCode() }
                .buttonStyle(PrimaryButtonStyle(height: 46, fillWidth: false))
                .fixedSize()
                .disabled(!canRetryCode)
                .opacity(canRetryCode ? 1 : 0.62)
        }
        .frame(maxWidth: 354)
    }

    private func recoveryAction(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .foregroundColor(.white)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color(hex: 0x343945))
                .cornerRadius(12)
        }
        .buttonStyle(PlainButtonStyle())
    }

    private var connectionFailure: some View {
        GeometryReader { geometry in
            let unconfirmed = engine.failReason == RemoteClient.pairingReplyLost
            let requestCode = unconfirmed || engine.failReason?.hasPrefix("鉴权失败") == true
            let hint = unconfirmed ? "验证时连接中断。留空重试原码，或输入新码" : "电脑验证码不正确或已过期，请重新输入"
            let short = requestCode && geometry.size.height < 184
            let compact = geometry.size.height < 330
            let title = backTarget != nil ? "切换到 \(curName) 失败" : (everConnected ? "连接已断开" : "连接失败")
            ScrollView {
                VStack(spacing: 0) {
                    if !compact {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 40))
                            .foregroundColor(Color(hex: 0xFF6B6B))
                            .padding(.bottom, 10)
                    }
                    if !short {
                        Text(title)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(2)
                            .padding(.bottom, 6)
                    }
                    if requestCode {
                        Text(retryInputError ? "请输入 6 位数字电脑验证码" : hint)
                            .font(.system(size: 13))
                            .foregroundColor(Color(hex: 0xFFB5BB))
                            .padding(.bottom, short ? 4 : 12)
                        // Keep the same field and native cursor while the keyboard changes height.
                        retryCodeRow
                    } else {
                        Text(engine.failReason ?? "无法连接到主机")
                            .font(.system(size: 13))
                            .foregroundColor(Theme.toolbarSub)
                            .padding(.horizontal, 18)
                        Button("重试") { engine.reconnect() }
                            .buttonStyle(PrimaryButtonStyle(height: 44))
                            .frame(maxWidth: 354)
                            .padding(.top, 16)
                    }
                    HStack(spacing: 10) {
                        if let b = backTarget {
                            recoveryAction("切回 \(b.name)", action: switchBack)
                        }
                        recoveryAction("返回首页", action: exitSession)
                            .frame(maxWidth: backTarget == nil ? .infinity : 120)
                    }
                    .frame(maxWidth: 354)
                    .padding(.top, 10)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 14)
                .padding(.vertical, short ? 4 : (compact ? 8 : 16))
                .frame(maxWidth: .infinity, minHeight: max(0, geometry.size.height))
            }
        }
        .background(Color(hex: 0x101218).ignoresSafeArea())
    }

    private var connectingLabel: String {
        if engine.waitingForPicture { return "正在等待\(curName)的画面…" }
        if let name = engine.switchingTo { return "正在切换到 \(name)…" }
        return engine.reloading ? "正在重新加载…" : "正在连接…"
    }

    /// 0.8.43：顶部信号强度徽标（4 格）＋实时延迟。点一下打开「网络状态」详情页。
    private var signalBadge: some View {
        let q = signalQuality(engine.stats)
        return SignalBadgeView(level: q.level, color: q.color, text: q.text) {
            markActivity()
            if showKbPanel { showKbPanel = false; hideKeyboard() }
            ops.open("signal")
        }
        .accessibilityLabel("网络状态")
        .accessibilityValue(q.text)
    }

    private func signalQuality(_ s: SessionStats) -> (level: Int, color: Color, text: String) {
        guard engine.state == .connected else { return (0, Color.white.opacity(0.45), "离线") }
        if s.rttMs <= 0 && s.rxFps <= 0 {
            return (1, Color(hex: 0xEF4444), "无响应")
        }
        var level: Int
        if s.rttMs <= 0 {
            level = s.rxFps >= 6 ? 3 : 1
        } else if s.rttMs <= 200 {
            level = 4
        } else if s.rttMs <= 450 {
            level = 3
        } else if s.rttMs <= 900 {
            level = 2
        } else {
            level = 1
        }
        if ops.isCloudRelay && s.rxFps * 10 < ops.fps * 7 { level = min(level, 2) }
        if (s.localSubmitMs ?? 0) >= 200 { level = min(level, 2) }
        if s.rxFps == 0 {
            level = 1
        } else if s.rxFps < 6 {
            level = min(level, 2)
        }
        let color: Color
        switch level {
        case 4: color = Color(hex: 0x22C55E)
        case 3: color = Color(hex: 0xA3E635)
        case 2: color = Color(hex: 0xF59E0B)
        default: color = Color(hex: 0xEF4444)
        }
        return (level, color, s.rttMs > 0 ? "\(s.rttMs) ms" : "检测中")
    }

    private var statusLine: String {
        switch engine.state {
        case .connecting:
            if let name = engine.switchingTo { return "正在切换到 \(name)…" }
            if ops.isCloudRelay { return "正在连接云端电脑…" }
            return engine.reloading ? "正在重新加载会话…" : "正在连接 \(engine.cfg.host):\(engine.cfg.port) …"
        case .failed:
            return everConnected ? "已断开" : "连接失败"
        case .connected:
            let s = engine.stats
            let mbps = String(format: "%.1f", s.rxKbps / 1000.0)
            var parts: [String] = []
            if ops.isCloudRelay {
                parts.append("云端中继")
            } else if s.mediaOk {
                parts.append("UDP")
            }
            parts.append("接收 \(s.rxFps) fps")
            parts.append("\(mbps) Mbps")
            if s.lost > 0 { parts.append("丢帧 \(s.lost)") }
            if s.desktopState == 1 { parts.append("锁屏/登录界面") }
            else if s.desktopState == 2 { parts.append("其他桌面") }
            return parts.joined(separator: " · ")
        }
    }

    private func setup() {
        UIApplication.shared.isIdleTimerDisabled = true
        ops.onExit = { exitSession() }
        ops.onSwitchDevice = {
            ops.panel = ""
            showKbPanel = false
            hideKeyboard()
            showSwitch = true
        }
        ops.currentDeviceName = curName
        ops.onRotate = { rotateScreen() }
        ops.onPip = { enterPip() }
        ops.onPickFile = {
            if ops.viewOnly { ops.toast("关闭仅观看后才能传输文件") }
            else { ops.panel = "files" }
        }
        ops.speakerOn = audio.speakerOn
        ops.onSpeaker = { on in
            audio.setSpeaker(on)
            ops.speakerOn = audio.speakerOn
            if !audio.message.isEmpty { ops.toast(audio.message) }
        }
        ops.onMic = { on in
            let allowed = on && !ops.viewOnly && !wasBackground && !engine.paused && engine.state == .connected
            ops.micOn = allowed
            if on && !allowed {
                ops.toast(ops.viewOnly ? "关闭仅观看后才能使用麦克风" : "请在连接后使用麦克风")
                return
            }
            audio.setMic(allowed)
        }
        ops.onVolume = { v in audio.volume = v }
        engine.onHostNotice = { text in
            if text.hasPrefix("电脑静音未生效") { ops.muteHost = false }
            ops.toast(text)
        }
        engine.onSessionReset = { transfer.resetForReconnect() }
        engine.onClipboard = { text in
            handleClipboard(text)
        }
        // 0.8.14：文件传输回调由 FileTransferManager 接管（init 时已挂接真实双向链路）
        engine.onDisplays = { list in
            ops.displays = list
            ops.displayIndex = list.first(where: { $0.active })?.index ?? 0
        }
        engine.viewOnly = ops.viewOnly
        if ops.viewOnly { ops.micOn = false }
        engine.start()
        // 预览图只在会话退出那一刻由被控端生成模糊快照；会话期间不再轮询预览画面
        // 远端点击不展开本地菜单，避免挡住操作区域。
        uiTimer?.invalidate()
        uiTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            guard engine.state == .connected, ops.autoHide > 0, headerVisible,
                  !paused, ops.panel.isEmpty, !showKbPanel, !shortcutEditing, !showSwitch, !wasBackground else { return }
            if Date().timeIntervalSince(ops.lastActivityAt) >= Double(ops.autoHide) {
                headerVisible = false
            }
        }
    }

    /// 首次连上时同步主机端安全设置（锁屏 / 暂停画面 / 静音 / 解锁标记），并拉取显示器列表。
    private func syncHostConfig() {
        engine.hostConfig(key: Msg.cfgLockOnEnd, value: ops.lockOnEnd)
        if ops.privacy && !ops.viewOnly { engine.hostConfig(key: Msg.cfgPrivacy, value: true) }
        else { ops.privacy = false }
        ops.bindPasswordSession()
        engine.hostConfig(key: Msg.cfgAutoUnlock, value: ops.autoUnlock)
        if ops.muteHost {
            engine.hostConfig(key: Msg.cfgMute, value: true)
        }
        engine.setClipboardSync(clipboardOn)
        engine.requestDisplays()
    }

    private var qualityControl: some View {
        Button {
            markActivity()
            ops.open("quickQuality")
        } label: {
            Text("画质 · \(SessionBitrates.label(ops.kbps))M")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.white).lineLimit(1).fixedSize()
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(Color(hex: 0x131620, alpha: 0.78))
                .clipShape(Capsule()).frame(minHeight: 48).contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }

    private func dismissMouse() {
        if mouseOpen { expandMouse(false) }
    }

    private func useBottomControl() {
        dismissMouse()
        markActivity()
    }

    private func markActivity() {
        ops.lastActivityAt = Date()
        if !headerVisible {
            headerVisible = true
        }
    }

    private func rotateScreen() {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let cur = scene?.interfaceOrientation ?? .portrait
        let landscape = cur == .landscapeLeft || cur == .landscapeRight
        let target: UIInterfaceOrientation = landscape ? .portrait : .landscapeRight
        if #available(iOS 16.0, *), let sc = scene {
            let mask: UIInterfaceOrientationMask = target == .portrait ? .portrait : .landscapeRight
            sc.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
            for w in sc.windows {
                w.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
        }
        UIDevice.current.setValue(target.rawValue, forKey: "orientation")
        UIViewController.attemptRotationToDeviceOrientation()
        ops.toast("已旋转本机屏幕方向")
    }

    private func enterPip() {
        if pip.start(layer: engine.decoder.layer) {
            ops.toast("已进入小窗模式（画中画）")
        } else {
            ops.toast("小窗模式启动失败：当前设备不支持画中画或需在播放画面时启用")
        }
    }

    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func handleClipboard(_ text: String) {
        guard clipboardOn,
              UIApplication.shared.applicationState == .active else { return }
        UIPasteboard.general.string = text
        ops.toast("已同步电脑剪贴板")
    }

    // MARK: - 在会话中切换电脑

    private var switchPanel: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.3)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { cancelOpeningRelay() }
            if openingRelay != nil {
                HStack(spacing: 12) {
                    ProgressView().tint(.white)
                    Text("正在连接云端电脑…").foregroundColor(Glass.ink)
                    Spacer()
                    Button("取消") { cancelOpeningRelay() }
                        .foregroundColor(Glass.accent).padding(.vertical, 10)
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .background(Glass.bg).cornerRadius(18).padding(12)
            } else {
                SwitchDeviceSheet(model: model, transfer: transfer, cfg: engine.cfg,
                    currentDeviceId: curDeviceId, currentName: curName,
                    onPick: selectComputer, onClose: cancelOpeningRelay)
            }
        }
    }

    private func cancelOpeningRelay() {
        let opening = openingRelay
        openingRelay = nil
        opening?.stop()
        showSwitch = false
    }

    private func selectComputer(_ target: SwitchCandidate, _ code: String) {
        guard !exiting, engine.state == .connected, openingRelay == nil, !target.isCurrent else { return }
        let account = AccountCenter.shared
        if !target.viaCloud, let host = target.host, !host.isEmpty,
           model.devices.contains(where: { $0.address == host && $0.announce.controlPort == target.port &&
               $0.announce.deviceId == target.previewKey }) {
            performSwitch(host: host, port: target.port, mediaPort: target.mediaPort, name: target.name,
                          deviceKey: target.deviceKey, code: code, relay: nil)
            return
        }
        guard target.accountId == account.snapshot.accountId, account.cloudAvailable == true,
              let peer = CloudHost.match(target.deviceKey, in: account.cloudHosts), peer.online,
              !account.cloudToken.isEmpty else {
            cancelOpeningRelay()
            ops.toast("设备状态已改变，请刷新后重试")
            return
        }
        let token = account.cloudToken
        let relay = CloudRelayTunnel(hostId: peer.hostId, token: token)
        openingRelay = relay
        relay.start { [weak relay] result in
            guard let relay = relay, openingRelay === relay, !exiting else { relay?.stop(); return }
            openingRelay = nil
            guard showSwitch, engine.state == .connected, account.cloudToken == token,
                  account.snapshot.accountId == target.accountId, account.cloudAvailable == true,
                  CloudHost.match(peer.hostId, in: account.cloudHosts)?.online == true else {
                relay.stop()
                showSwitch = false
                ops.toast("目标电脑状态已变化，已保留当前连接")
                return
            }
            switch result {
            case .success(let endpoint):
                performSwitch(host: "127.0.0.1", port: endpoint.controlPort, mediaPort: endpoint.mediaPort,
                              name: target.name, deviceKey: peer.hostId, code: code, relay: relay)
            case .failure:
                relay.stop()
                showSwitch = false
                ops.toast("云端连接失败，已保留当前连接")
            }
        }
    }

    private func performSwitch(host: String, port: UInt16, mediaPort: UInt16, name: String,
                               deviceKey: String, code: String, relay: CloudRelayTunnel?) {
        showSwitch = false
        let clientName = "GVRC-iOS-" + UIDevice.current.model.replacingOccurrences(of: " ", with: "") + "-v" + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
        let newCfg = RemoteConfig(
            host: host,
            port: port,
            mediaPort: mediaPort,
            password: code,
            clientName: clientName,
            fps: ops.fps,
            kbps: ops.kbps,
            expectedDeviceId: deviceKey
        )
        // 记下当前连接，切换失败时可一键切回
        backTarget = SessionSwitchTarget(cfg: engine.cfg, name: curName, deviceId: curDeviceId, relay: activeRelay)
        activeRelay = relay
        if ops.micOn { ops.onMic(false) }
        ops.clearPasswordSession()
        ops.isCloudRelay = relay != nil
        ops.privacy = false
        ops.muteHost = false
        zoomCtl.reset()
        ops.lastNx = 0.5
        ops.lastNy = 0.5
        ops.displays = []
        ops.displayIndex = 0
        curName = name
        curDeviceId = deviceKey
        pendingSwitchToast = name
        hideKeyboard()
        ops.useVideo(newCfg)
        engine.switchHost(to: newCfg, name: name)
    }

    /// 切换失败后撤销本次操作，连回原电脑。
    private func switchBack() {
        guard let b = backTarget else { return }
        backTarget = nil
        retryCode = ""
        hideKeyboard()
        ops.privacy = false
        ops.muteHost = false
        zoomCtl.reset()
        ops.lastNx = 0.5
        ops.lastNy = 0.5
        ops.displays = []
        ops.displayIndex = 0
        if let failed = activeRelay, failed !== b.relay { failed.stop() }
        activeRelay = b.relay
        ops.isCloudRelay = b.relay != nil
        curName = b.name
        curDeviceId = b.deviceId
        pendingSwitchToast = b.name
        var restored = b.cfg
        restored.fps = ops.fps
        restored.kbps = ops.kbps
        engine.switchHost(to: restored, name: b.name)
    }

    private func exitSession() {
        if exiting { return }
        exiting = true
        cancelOpeningRelay()
        transfer.close()
        hideKeyboard()
        // 0.8.24：让当前这次点按事件先结束再收起 fullScreenCover，避免在按钮响应中同步拆控制器卡住
        DispatchQueue.main.async { onExit() }
    }
}

// MARK: - 会话内小组件

private struct ToolItem: View {
    let icon: String
    let label: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundColor(active ? Glass.accent : .white)
                    .frame(width: 48, height: 26)
                    .background(Capsule().fill(active ? Glass.accentSoft : Color.clear))
                Text(label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    .font(.system(size: 11, weight: active ? .semibold : .regular))
                    .foregroundColor(active ? Glass.accent : Color.white.opacity(0.9))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 62)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }
}

private struct MouseButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.white)
                .frame(width: 46, height: 46)
                .background(Color(hex: 0x000000, alpha: 0.6))
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.33), lineWidth: 1))
        }
        .buttonStyle(PlainButtonStyle())
    }
}

private struct GameKeyRow: View {
    let keys: [(String, UInt16, UInt16)]
    let engine: SessionEngine
    let onUse: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(keys.indices, id: \.self) { i in
                let k = keys[i]
                Button {
                    onUse()
                    engine.sendKey(k.1, k.2, Msg.keyDown)
                    engine.sendKey(k.1, k.2, 0)
                } label: {
                    Text(k.0)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: k.0.count > 1 ? 66 : 44, height: 44)
                        .background(Color(hex: 0x000000, alpha: 0.53))
                        .cornerRadius(10)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.33), lineWidth: 1))
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
    }
}

/// 承载 AVSampleBufferDisplayLayer 的容器视图。
final class VideoContainerView: UIView {
    override func layoutSubviews() {
        super.layoutSubviews()
        // 0.8.10：sublayers 里的视频层是独立 CALayer，改 frame 会触发隐式动画，这里同样关闭
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayers?.forEach { $0.frame = bounds }
        CATransaction.commit()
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

// MARK: - 小窗模式（画中画）

/// 用 AVSampleBufferDisplayLayer 作为画中画内容源（iOS 15+），把实时解码画面放进系统小窗。
final class PipController: NSObject, ObservableObject, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    private var controller: AVPictureInPictureController?

    func start(layer: AVSampleBufferDisplayLayer) -> Bool {
        if AVPictureInPictureController.isPictureInPictureSupported() == false { return false }
        if let c = controller {
            if c.isPictureInPictureActive { return true }
            c.startPictureInPicture()
            return true
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback)
            try session.setActive(true)
        } catch {
            return false
        }
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let c = AVPictureInPictureController(contentSource: source)
        c.delegate = self
        controller = c
        c.startPictureInPicture()
        return true
    }

    func stop() {
        controller?.stopPictureInPicture()
        controller = nil
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        controller = nil
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        controller = nil
    }

    // AVPictureInPictureSampleBufferPlaybackDelegate（实时流：时间范围无限、始终播放）

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {}

    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        false
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    func pictureInPictureControllerShouldContinuePlaybackInBackground(_ controller: AVPictureInPictureController) -> Bool {
        true
    }
}
