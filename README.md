# GvrcIOS — GVRC 远程 iOS 主控端（SwiftUI，MVP）

对标网易 UU 远程 iOS 4.52 的功能范围，按 **GVRC 自建局域网协议** 实现的 iOS 主控端：连接运行 `Gvrc.Host` 的 Windows 电脑，看屏 + 触控鼠标 + 软键盘输入。独立协议与后端，不兼容网易官方客户端/服务端，不复用其任何二进制或素材。

- 同协议实现：Windows `E:\项目\gvrc`（.NET 8）、Android `E:\项目\android\GvrcAndroid`（Kotlin/Compose）。
- 逆向分析：`E:\项目\ios\analysis\REPORT.md`（IPA 解包在 `E:\项目\ios\ipa_raw`，原包归档 `E:\项目\ios\ipa\`）。

## 1. 功能范围（与 Android 复刻版对齐）

| 模块 | 实现 |
|---|---|
| 主界面 | 浅色蓝白风格：顶栏 logo + LAN 胶囊 + 刷新；底部四 Tab：设备 / 远程协助 / 收藏 / 设置 |
| 全部设备 | UDP 21118 广播探测（受限广播 + 各网卡子网广播 + 回环），每 7s 自动刷新；设备卡片显示名称、在线/使用中、IP:端口、媒体端口、版本、ID；点击输入 6 位验证码连接；支持手动输入 IP[:端口] |
| 远程协助 | 伙伴设备 ID（9 位，显示 3-3-3）+ 伙伴验证码；局域网按 ID 解析（最多 2 轮扫描）；最近连接（最多 8 条，可清空）；帮助弹窗 |
| 收藏设备 | 添加 / 编辑 / 删除（确认弹窗）/ 一键连接；备注名 + 设备 ID 或 IP + 可选验证码；持久化到 UserDefaults |
| 设置 | 远程画质三档（流畅 30fps·2Mbps / 均衡 30fps·4Mbps / 高清 60fps·8Mbps）；关于信息 |
| 会话页 | 黑底全屏，按远端宽高比适配；顶部悬浮工具栏（返回 / 设备名 / 实时状态行 / 键盘开关）；连接中、失败/断开浮层（返回首页） |
| 鉴权 | TCP 21116：Hello → Challenge(16B nonce) → Auth(HMAC-SHA256(password, nonce)) → AuthResult(HostInfo) |
| 控制消息 | SET_VIDEO / REQUEST_KEYFRAME / MOUSE / KEY / PING-PONG / HOST_STATS / DISCONNECT，帧格式 `[u32 BE 长度][u8 类型][body 小端]` |
| 媒体通道 | UDP 21117：8 字节 BIND（`GVB1`+sessionId，2s 重发），19 字节头 `GVM1` 分片（≤1200B）重组 AU；丢片/跳帧检测 |
| 视频解码 | H.264 Annex-B → AVCC，`AVSampleBufferDisplayLayer` + VideoToolbox 硬解；从关键帧提取 SPS/PPS 建 `CMVideoFormatDescription`；解码器失败自动 flush 并请求关键帧 |
| 关键帧恢复 | 等关键帧门控 + 解码队列上限 48 + 看门狗（3s 无关键帧才请求，3s 节流） |
| 触控转鼠标 | 单指轻点=左键单击；长按 0.52s=右键单击；单指滑动=按住左键拖动；双指上下滑=滚轮（26pt/格，±4 格，±1200） |
| 软键盘 | 输入框按「公共前缀 + 公共后缀」求编辑区间 → Unicode 字符 / 退格 / 回车；支持光标中间插入删除、中文与 emoji（UTF-16 代理对） |

## 2. 目录结构

```
ios/GvrcIOS/
├─ GvrcIOS.xcodeproj/                 # 由 tools/gen_xcodeproj.py 生成（含共享 Scheme）
├─ project.yml                        # 可选：XcodeGen 配置
├─ tools/gen_xcodeproj.py             # 重新生成工程文件（新增 .swift 后执行）
└─ GvrcIOS/
   ├─ GvrcIOSApp.swift                # @main 入口
   ├─ Info.plist                      # 本地网络权限、方向、启动屏等
   ├─ Assets.xcassets/                # AccentColor + AppIcon（自绘 1024 图标）
   ├─ Core/
   │  ├─ Protocol.swift               # Limits/MsgType/Wire/BodyWriter/BodyReader/Msg/HostInfo
   │  ├─ MediaPacket.swift            # UDP 媒体包 + FrameAssembler
   │  ├─ Discovery.swift              # DeviceIds + UDP 21118 局域网发现
   │  ├─ Prefs.swift                  # 收藏/最近/画质（UserDefaults）
   │  ├─ Net.swift                    # POSIX TCP（poll 超时/非阻塞 connect）+ UDP 套接字
   │  ├─ RemoteClient.swift           # 握手、控制循环、UDP 媒体循环、统计、关键帧请求
   │  ├─ VideoDecoder.swift           # Annex-B 解析 + VideoToolbox/AVSampleBufferDisplayLayer
   │  └─ SessionEngine.swift          # 会话状态机、AU 队列、看门狗、Keys 键码
   └─ UI/
      ├─ Theme.swift                  # 配色（与 PC/Android 一致）
      ├─ AppModel.swift               # 主界面状态与动作
      ├─ Components.swift             # Pill / PageHeader / EmptyCard / 按钮样式 / 表单
      ├─ Dialogs.swift                # 输入 / 确认 / 信息弹窗
      ├─ MainScreen.swift             # RootView + 顶栏 + 底部 Tab
      ├─ DevicesPage.swift / AssistPage.swift / FavoritesPage.swift / SettingsPage.swift
      ├─ SessionScreen.swift          # 会话页 + VideoSurface
      ├─ TouchView.swift              # 触控转鼠标（UIKit 多点触控）
      └─ KeyboardBar.swift            # 软键盘输入条（UITextField 差分）
```

## 3. 在 Mac 上构建（Windows 上无法编译 iOS）

前置：macOS + Xcode 15 或更新（工程格式 objectVersion 56，iOS 15.0+ 部署目标，Swift 5）。

```bash
# 方式一：直接用 Xcode 打开
open GvrcIOS.xcodeproj
# 选择 GvrcIOS target → Signing & Capabilities → 选择自己的 Team（或改 bundle id）
# 选真机（推荐，VideoToolbox 硬解完整）或模拟器 → Run

# 方式二：命令行（模拟器）
xcodebuild -project GvrcIOS.xcodeproj -scheme GvrcIOS \
  -destination 'generic/platform=iOS Simulator' \
  -configuration Debug CODE_SIGNING_ALLOWED=NO build

# 方式三：真机安装（需先配置 Team 与唯一 bundle id）
xcodebuild -project GvrcIOS.xcodeproj -scheme GvrcIOS \
  -destination 'generic/platform=iOS' \
  -configuration Debug DEVELOPMENT_TEAM=XXXXXXXXXX \
  PRODUCT_BUNDLE_IDENTIFIER=com.yourname.gvrc build
```

- 首次启动会弹「允许访问本地网络」，必须允许，否则 UDP 广播发现与局域网连接会失败（设置 → 隐私 → 本地网络 里可重开）。
- 被控电脑需运行 `E:\项目\gvrc\scripts\run-host.cmd`（或 GVRC 主界面「允许控制本机」），并放行防火墙 TCP 21116 / UDP 21117 / UDP 21118。
- 同一 Wi-Fi 下打开 App 即可在「设备」页看到电脑；或到「远程协助」输入 9 位设备 ID + 6 位验证码连接。
- 新增 `.swift` 文件后：`python3 tools/gen_xcodeproj.py` 重新生成工程（或在 Xcode 里手动加文件）。

## 4. 与 Android 复刻版的差异

- 网络层用 POSIX socket + poll（iOS 无 `NetworkOnMainThreadException` 限制，后台串行队列读写），协议字节级一致。
- 视频解码由 `MediaCodec + SurfaceView` 换成 `VideoToolbox + AVSampleBufferDisplayLayer`（Annex-B → AVCC 转换）。
- 触控由 `MotionEvent` 换成 UIKit `touchesBegan/Moved/Ended/Cancelled`，逻辑（模式机、长按、双指滚轮）逐条对齐。
- 输入法由 `EditText` TextWatcher 换成 `UITextField` editingChanged + 前缀后缀差分。

## 5. 当前状态与已知限制

- **未在本机编译**：当前是 Windows 环境，无 Xcode / Swift 工具链；已完成的是工程文件结构校验、Swift 括号配平、Info.plist/Assets JSON 解析、协议与 Android/PC 源码逐条对齐。首次在 Mac 上编译若有个别 SDK 签名差异需按 Xcode 报错微调。
- 与 Android/PC MVP 相同：仅主屏、仅视频（无音频）、无文件传输、无剪贴板同步、控制与媒体通道明文（仅可信局域网使用）、无重连自动恢复（断开后返回首页重连）。
- 不支持被控端反向控制 iOS（iOS 端仅作主控端）。
- 未实现 UU 远程 iOS 原包的云电脑、会员、虚拟按键方案、手柄、终端、画中画、批注等联网功能（这些依赖网易账号与云端服务，不属于 GVRC 局域网 MVP）。

## 6. 云端编译：GitHub Actions 出未签名 IPA（无需 Mac）

工作流：`.github/workflows/ios-build.yml`（`macos-15` runner，Xcode 自动打包 `GvrcIOS.xcarchive` → `dist/GvrcIOS-unsigned.ipa`，不走签名，供全能签等工具重签）。

```bash
# 只需推一次：把本目录（ios/GvrcIOS）作为仓库根推到 GitHub
cd ios/GvrcIOS
git init -b main
git add .
git commit -m "init: GvrcIOS + CI"
git remote add origin https://github.com/<你的用户名>/gvrc-ios.git
git push -u origin main
# 之后改代码：git add . && git commit -m "..." && git push，自动触发云端编译
```

- 产物在 Actions 运行页底部 Artifacts → `GvrcIOS-ipa`（zip），解压后即 `GvrcIOS-unsigned.ipa`。
- 仓库设为 Public 时 macOS runner 免费不限量；Private 每月 200 分钟（2000 分钟按 10 倍折算），需绑定支付方式，建议把 spending limit 设成 $1。
- 每次构建约 2–4 分钟。


## 7. 0.4.0 (2) 更新记录（2026-12-21）

- **NACK/ARQ 缺片重传**：`Core/Protocol.swift` 新增 `MsgType.nack = 14`、`Msg.NackEntry`、`nackBatch`（u16 n + [u32 frameId][u16 fragCount][bitmap ceil(fc/8)，1=缺失]，fragCount=0 表示整帧缺失）；`Core/MediaPacket.swift` 新增 `OrderedFrameReceiver`（窗口 400 帧、25ms 一轮补片、每帧最多 12 次、每轮最多 16 帧、对齐保持 500ms、等关键帧 2500ms）；`Core/RemoteClient.swift` 的 `udpLoop` 改为按序重组 + 缺片请求 + 1.5s 无关键帧请求关键帧 + 2s 重发 BIND。
- **版本**：`CFBundleShortVersionString 0.4.0`、`CURRENT_PROJECT_VERSION 2`。
- **CI**：`.github/workflows/ios-build.yml` 修复发布步骤末尾残留的 `retention-days: 30`（曾被 shell 当命令执行导致假失败，实际 Release 已上传）。
  - Actions run 4（id 50658424977，commit `79731f3`）**success**。
  - 产物发布到 GitHub Release 标签 **`ci-latest`**：`GvrcIOS-unsigned.ipa` 264,415 B，digest `sha256:f612583a35a38febf9c32cff2a5a8e570f99d020bbc66d6f9545e409f6abfbd8`；body「版本 0.4.0 (2) · commit 79731f3…」。若 Release 上传失败，工作流会退到 `assets` 分支兜底。
  - 本地归档：`ios/dist/GvrcIOS-0.4.0-unsigned.ipa`（264,415 B，sha256 `a30cba13e60518d1b29c2a3ce23abeed25a09627bdb2c5504e6ea6d120d4af92`，run 3 同代码产物）。
- 说明：本轮主机端（Gvrc.exe）的编码器退避/保温/自适应兜底改动在协议上完全兼容 iOS 0.4.0(2)，无需重发 IPA；iOS 端若在弱网（丢片多）下补片不足，可参考 Android 将每帧补片上限从 12 提到 24。

## 8. 0.4.1 (3) 更新记录（2026-12-21 08:35）

把 Android 端验证过的弱网修复同步到 iOS：

- `Core/Net.swift` UdpSocket：`SO_RCVBUF` 设 4MB（关键帧 100~300 分片连发，默认接收缓冲会被打爆）。
- `Core/MediaPacket.swift` OrderedFrameReceiver：`maxNacksPerFrame 12→24`、`alignedHoldMs 500→1200`、`keyframeWaitMs 2500→3500`（对齐残帧等待上限同步 500ms）。
- `Core/Prefs.swift`：`流畅` 档改为 **24 fps · 1.2 Mbps** 并作为默认档（原默认 `balanced` 30fps/4Mbps）；`均衡`/`高清` 保留。
- `UI/SettingsPage.swift`：关于页版本号改为读取 Bundle（原来硬编码写死 "0.3.0"）。
- 版本：`CFBundleShortVersionString 0.4.1`、`CFBundleVersion 3`（project.pbxproj / project.yml 同步）。
- 主机端（Gvrc.exe 0.4.0，sha256 `d92bece4…71e511`）的编码器退避/保温 20s/弱网自适应兜底对 iOS 同样生效，无需改协议。

验证：
- 提交 `aebd9c5` → Actions run 5（id 50701715245）**success**，全部 7 步通过，耗时约 65 秒。
- Release `ci-latest`：`GvrcIOS-unsigned.ipa` **265,098 B**，digest `sha256:3c9c065f991a339ac2b40c4084d6e63fd035ac5048d3711dae2a87476f702df6`，body「版本 0.4.1 (3) · commit aebd9c5987f06fa9fc81976e4cc4c038ae0b6bfb」。
- 本地归档 `ios/dist/GvrcIOS-0.4.1-unsigned.ipa`（265,098 B，sha256 与 Release digest 一致）。
- 未在真机/签名环境实测：iOS 端构建通过但本机无 iPhone/Xcode，运行期表现（4MB 接收缓冲是否被系统限幅、24fps 档实际解码帧率）待真机确认。
