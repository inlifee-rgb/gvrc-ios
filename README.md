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

## 9. 0.4.2 (4) 更新记录（2026-12-21 10:35）

对照原版 UU 远程 iOS 截图重做界面，并补齐与 Android 0.4.1 对齐的会话内功能：

- 界面（`UI/Theme.swift` / `Components.swift` / `AppModel.swift` / `MainScreen.swift` / `DevicesPage.swift` / `AssistPage.swift` /
  `FavoritesPage.swift` / `SettingsPage.swift` / `Dialogs.swift`）：
  - 配色改为 UU 蓝白系（Accent `#2E7CF6`、Bg `#F4F6FA`、Green `#22C55E`、Red `#F04438`、Amber `#F59E0B` 等）。
  - 底部四 Tab：我的设备 / 云设备 / 远程协助 / 我（去掉旧顶栏）。
  - 我的设备：「可控设备」大标题 + 「全部设备」胶囊；在线设备卡（缩略图 + 在线角标 + 名称 + 「电脑」/ID 蓝 chip + 箭头）；
    离线设备卡（最近访问，取前 5 个）；底部「每 7 秒自动刷新局域网设备 · 最近扫描 HH:mm:ss」。
  - 设备详情页：返回 + 状态胶囊/在线角标 + 名称；16:9 壁纸预览卡叠「进入桌面 / 重新连接 >」；「文件传输 / 更多」两列；
    「快速启动」三宫格（远程桌面蓝 / 发送文件绿 / 收藏设备橙）；「设备信息」6 行；底部主按钮。
  - 远程协助：「远控伙伴设备」卡片（副标题“通过其他设备的【设备ID】及【设备验证码】启动远程控制”、伙伴设备 ID 行 +「最近连接」按钮 →
    `RecentDialogView` 弹窗、灰底输入框输入设备 ID/验证码、禁用态浅蓝「开始远控」）；「如何获取 ID 和验证码？」；收藏设备 + 添加。
  - 我：本机卡片（头像 + 型号 + 版本 + 「主控端」绿胶囊）、远程画质三档、关于（版本读 Bundle）；关于/帮助文案改为“开始远控/可控设备”表述。
  - 会话页：顶部渐变遮罩（返回圆钮 + 状态胶囊 + 设备名 + 状态行）；底部黑条四项（显示桌面 / 键盘 / 适应·填充 / 操作）；
    操作面板（画质三档、同步剪贴板开关、发送本机剪贴板、发送文件、断开远控）；顶部提示条（3.2s）。
- 协议/网络（`Core/Protocol.swift` / `RemoteClient.swift` / `SessionEngine.swift`）：
  - 新增 `MsgType` 15~20 与 `fileOffer/fileChunk/fileFinish` 编码、`parseFileReject/parseFileDone`；`BodyWriter/Reader.u64`。
  - `RemoteClient`：控制循环处理 `clipboard`（≤1,000,000 字符）、`fileReject`、`fileDone`；新增 `sendVideo(fps:kbps:)`、`sendClipboard(text:)`、
    `sendFile(id:name:size:data:progress:)`（Offer → 16KB Chunk 每块 1ms 间隔、每 16 块报进度 → Finish）。
  - `SessionEngine`：`onClipboard/onFileResult/onFileProgress` 回调（主线程）、`setVideo/sendClipboard/sendFile`、
    `Keys.winD`（Win 键 extended down → D down/up → Win up）。
  - 会话页文件发送用 `.fileImporter(allowedContentTypes: [.item])`，`startAccessingSecurityScopedResource` 后在后台读入 `Data` 再发。
- 版本：`CFBundleShortVersionString 0.4.2`、`CFBundleVersion 4`（`Info.plist`、`project.pbxproj`、`project.yml` 同步）。
- 构建：commit `2f7265c` → Actions run 50712282684 **success**（7 步全过，约 40s）；
  Release `ci-latest`：`GvrcIOS-unsigned.ipa` **350,051 B**，digest `sha256:7d5ffec5bcdab7967fc90c9e80b48251c030fcc87f98ee6d11fe4e9751359aa9`；
  本地归档 `ios/dist/GvrcIOS-0.4.2-unsigned.ipa`（解包核对版本 0.4.2 / build 4，可执行文件 795,448 B）。
- 限制：本机无 Mac/iPhone，仅验证到“云端编译通过 + 代码与 Android 已实测路径逐条对齐”，真机 UI 细节与实际剪贴板/文件写入需 iPhone 实测确认。

## 10. 0.4.3 (5) 更新记录（2026-12-21 11:25）

对照原版 UU 远程截图继续细修界面，并接入与 Windows 0.4.2 / Android 0.4.2 相同的窗口列表协议：

- 协议/网络（`Core/Protocol.swift` / `RemoteClient.swift` / `SessionEngine.swift`）：
  - `MsgType` 新增 `requestWindows = 21`（空 body）、`windowList = 22`（`[u16 count]{[u64 hwnd][str title]}`，最多 64 条）、
    `switchWindow = 23`（`[u64 hwnd]`）；新增 `HostWindow: Identifiable`（`hwnd` / `title`）。
  - `RemoteClient.Listener` 增 `onWindows` 回调，控制循环处理 `windowList`；新增 `requestWindows()`、`switchWindow(hwnd:)`。
  - `SessionEngine` 增 `onWindows`（主线程派发）、`requestWindows()`、`switchWindow(hwnd:)`。
- 会话页（`UI/SessionScreen.swift`）：
  - 底部黑条四项改为「显示桌面 / 键盘 / 展开所有窗口 / 操作」（原「适应·填充」移入操作面板）。
  - 操作面板在「画质」之后新增「显示方式」两段（适应·完整显示画面 / 填充·裁切铺满屏幕），切换时给提示条。
  - 新增窗口列表底部弹层：把手条 + 标题「展开所有窗口」+ 副标题「被控电脑上打开的窗口 · 点击切到前台」+ 右侧「刷新」胶囊；
    `windows == nil` 显示「正在读取被控端窗口…」，空列表显示「被控端当前没有可切换的窗口」，否则 `ScrollView`（最大高 340）列出各窗口
    （蓝底圆角图标 + 标题 + chevron），点击 `switchWindow(hwnd:)` 并关闭弹层、提示「已切换到「…」」；点遮罩关闭。
- 可控设备 / 详情页（`UI/DevicesPage.swift` 重写、`UI/Components.swift`、`UI/AppModel.swift`）：
  - `DevicesPage` 用 `GroupHeader` 做「在线设备 N ⌃ / 离线设备 N」折叠分组，空态文案改为同一 Wi-Fi 提示。
  - `DeviceRow` / `OfflineRow`：92pt 贴边矩形缩略图（`DeviceThumb` 蓝渐变 / `OfflineThumb` 灰蓝渐变）+ 左上角「在线/使用中」角标 +
    名称 16pt + 蓝色「电脑」chip + 右箭头，整卡 92pt 高、16pt 圆角。
  - `DeviceDetailPage`：返回 + 深色状态胶囊（灰点离线 / 琥珀使用中 / 绿点在线，白字 11pt）+ 名称；预览卡居中白色 18pt「进入桌面 / 重新连接 ›」；
    快速启动四列（远程桌面蓝 / 发送文件绿 / 收藏设备琥珀 / 添加收藏灰底圆形），`AppModel.addFavoriteFromDetail` 去重后写入收藏并 toast。
- 版本：`CFBundleShortVersionString 0.4.3`、`CFBundleVersion 5`（`Info.plist`、`project.pbxproj`、`project.yml` 同步）。
- 构建：commit `fcc683d` → Actions run **50720451147**（job 156511216278）**success**（7 个业务步骤全过，03:20:17Z 起约 59s）；
  Release `ci-latest` body「版本 0.4.3 (5) · commit fcc683d5017307189b92afc35e09e575287a3ba0」，
  附件 `GvrcIOS-unsigned.ipa` **369,599 B**，digest `sha256:993101d2dc994d444020290ee8d740c99899dbbb295a578d80b4f94dcf4f4c82`；
  本地归档 `ios/dist/GvrcIOS-0.4.3-unsigned.ipa`（sha256 与 Release 一致；解包核对 `Info.plist` 0.4.3 / build 5，可执行文件 844,776 B）。
- 限制：本机无 Mac/iPhone，iOS 侧仅验证到“云端编译通过 + 代码与 Android 0.4.2 已实测路径逐条对齐”，真机 UI 细节与窗口切换交互需 iPhone 实测确认。

## 11. 0.4.4 (6) 更新记录（2026-12-21 11:55）

补齐「真实桌面预览屏」（对照原版 UU 设备卡片 / 详情页的预览），并回答 IPA 体积疑问：

- 预览屏（`Core/PreviewStore.swift` 新增，已加入 `GvrcIOS.xcodeproj` 与 `project.yml`）：
  - 被控端（Windows 0.4.3+）在 TCP 21119 提供缩略图：客户端发 4 字节 `GVP1`，服务端回 `GVP1` + `[u32 BE len]` + JPEG（宽 480，0.7s 缓存）。
  - `PreviewStore`：POSIX socket 客户端，4 秒节流，成功后写 `Documents/previews/<安全化设备ID>.jpg` 并缓存到内存，主线程回调。
- 界面（`UI/AppModel.swift` / `UI/DevicesPage.swift` / `UI/MainScreen.swift` / `UI/SessionScreen.swift`）：
  - `AppModel` 增 `@Published previews: [String: UIImage]`、`refreshPreviews()`（扫描完成 / 会话退出）、`loadPreview(target)`（进详情）。
  - `DeviceRow` / `OfflineRow` 有预览时显示真实桌面缩略图（92×92 `scaledToFill().clipped()`），无预览回退渐变占位；
    详情页预览卡有图时 16:9 裁切显示真桌面并叠「进入桌面 / 重新连接 ›」，离线态叠 40% 黑遮罩。
  - 会话页每 5 秒 `Timer` 刷新一次预览缓存：断开后「离线设备 / 最近连接」仍保留最后画面；冷启动从磁盘恢复。
  - 手动添加与最近连接支持 `IP:端口`（校验、`fromOffline` 解析、详情显示真实 IP/控制端口）。
- 版本：`CFBundleShortVersionString 0.4.4`、`CFBundleVersion 6`（Info.plist / project.pbxproj / project.yml 同步）。
- 构建：commit `994e41e` → run 50722920213 success；commit `15d87dc` → run **50723602744 success**；
  Release `ci-latest` body「版本 0.4.4 (6) · commit 15d87dc617513a484db898d9380f2d93f9d7d1b3」，
  附件 `GvrcIOS-unsigned.ipa` **386,078 B**，digest `sha256:a59490c5e04067e14447172baed2ab213ecbb9b14d9770d439bfc105f8b1de94`；
  本地 `ios/dist/GvrcIOS-0.4.4-unsigned.ipa`（解包 `Info.plist` 0.4.4 / build 6，可执行文件 879,944 B）。
- 体积说明：IPA 解包仅 6 个文件（可执行文件 879,944 B、Assets.car 79,007 B、两个图标、Info.plist、PkgInfo）；21 个 Swift 源文件 5,400+ 行，
  纯原生 SwiftUI、无三方 SDK/大资源，未签名压缩后 386KB 属正常。原版 75MB IPA 主要是 47.3MB 主二进制 + 25.8MB Assets.car + 约 6MB 推送/账号/支付 SDK。
- 边界：Windows 无法运行 iOS，客户端验证到“云端编译通过 + 与 Android 0.4.3 已实测路径逐条一致”；iOS 端离线缓存/预览更新待真机确认。

## 12. 0.4.5 (7) 更新记录（2026-12-21 13:05）

对应 Android 0.4.4 的实测修正（Android 端全界面逐项点击验证，问题与修复同步两端）：

- **后台定时扫描静默化**（`UI/AppModel.swift` / `UI/MainScreen.swift` / `UI/DevicesPage.swift`）：
  `scan(silent:)` 增加 `scanBusy` 互斥与 `silent` 参数，7 秒定时刷新不再切换 `scanning`（不闪「正在扫描… / 扫描中…」、
  页面不跳动）；手动「重新扫描」保持扫描中反馈，详情「刷新状态」改用静默刷新 + toast。
- **剪贴板提示与开关一致**（`UI/SessionScreen.swift`）：`handleClipboard` 仅在 `clipEnabled` 时写 `UIPasteboard` 并提示
  「已同步被控端剪贴板：…」；关闭时提示「被控端复制了新内容（同步剪贴板已关闭）：…」。
- **设备卡片预览裁切圆角**（`UI/DevicesPage.swift`）：`DeviceRow` / `OfflineRow` 改为 `.clipShape(RoundedRectangle(cornerRadius: 16))`，
  修复真实预览图不随卡片圆角裁切的问题。
- **详情页「收藏设备」快捷项**：由引导 toast 改为 `model.openFavoritesTab()` 跳转「远程协助」页。
- **`IP:端口` 全链路一致**：`DeviceIds.isEndpoint`（`Core/Discovery.swift`）统一校验 9 位 ID / IPv4 / IP:端口；
  远程协助输入框允许 `:`（上限 21）、`canGo`/`submit` 使用新校验；收藏设备可保存 `IP:端口` 并一键直连。
- 版本：`CFBundleShortVersionString 0.4.5`、`CFBundleVersion 7`（`Info.plist` / `project.pbxproj` / `project.yml` 同步）。
- 构建：commit `9d3d0f2` → Actions run **50732035169** success（job 156547932180，05:00:54Z–05:01:56Z）；
  Release `ci-latest` body「版本 0.4.5 (7) · commit 9d3d0f2274b8ac7997cc4fef42b25a52ffa3c04f」，附件 `GvrcIOS-unsigned.ipa`
  **386,978 B**，digest `sha256:c2e842e75dcc99ed700c20148535f7f35e32dbb4fec38f3e0a470af41212dddc`；
  本地 `ios/dist/GvrcIOS-0.4.5-unsigned.ipa`（解包 `Info.plist` 0.4.5 / build 7，可执行文件 879,952 B）。
- 边界：无 Mac/iPhone，无法真机逐屏点击；Android 端 34 个界面状态/按钮已在模拟器实测（见 `gvrc/README.md` §15），
  iOS 侧为与 Android 逐条对齐 + 云端编译通过。
