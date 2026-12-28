import Foundation
import CryptoKit

/// GVRC 控制协议（与 Windows Gvrc.Protocol / Android GvrcAndroid 完全一致）：
/// 控制通道 TCP 帧格式 [u32 BE 长度][u8 类型][body]，body 为小端序。
enum Limits {
    static let defaultControlPort: UInt16 = 21116
    static let defaultMediaPort: UInt16 = 21117
    /// 被控端桌面缩略图服务（TCP，发 "GVP1" 回 JPEG），用于设备卡片 / 详情页预览屏。
    static let defaultPreviewPort: UInt16 = 21119
    static let protocolVersion: UInt32 = 1
    static let maxControlFrame = 16 * 1024 * 1024
    static let nonceSize = 16
    static let macSize = 32
}

enum MsgType: UInt8 {
    case hello = 1
    case challenge = 2
    case auth = 3
    case authResult = 4
    case setVideo = 5
    case requestKeyframe = 6
    case mouse = 7
    case key = 8
    case clipboard = 9
    case ping = 10
    case pong = 11
    case disconnect = 12
    case hostStats = 13
    case nack = 14
    case fileOffer = 15
    case fileAccept = 16
    case fileReject = 17
    case fileChunk = 18
    case fileFinish = 19
    case fileDone = 20
    case requestWindows = 21
    case windowList = 22
    case switchWindow = 23
    case systemAction = 24
    case hostConfig = 25
    case listDisplays = 26
    case displayList = 27
    case setDisplay = 28
    case hostNotice = 29
    case cursorShape = 30
    case audio = 31          // viewer -> host [u8 enabled]；被控端声音经 UDP GVA1 推流
    case dirListReq = 32     // viewer -> host [u32 reqId][str path]
    case dirList = 33        // host -> viewer [u32 reqId][u8 ok][str msg][str path][u16 count]{...}
    case downloadReq = 34    // viewer -> host [u32 id][u64 fromOffset][str path]
    case setCodec = 35
    case mic = 36            // viewer -> host [u8 enabled]；主控麦克风经 UDP GVK1 推流
    case keyLockState = 37
    case privacyScreen = 38
    case privacyState = 39
    case fileCancel = 40     // viewer -> host [u32 id]
    case mouseHWheel = 41
    case draw = 42
    case desktopState = 43   // 0.29.1 对齐：host -> viewer [u8 state] 0=正常桌面 1=锁屏/登录界面 2=其他
    case filePause = 44      // viewer -> host [u32 id][u8 paused] 下载流控
    case dirOp = 45          // viewer -> host [u32 reqId][u8 op][str path][str newName]
    case clipboardSync = 47   // 仅订阅之后的新文本
    case autoUnlock = 46     // viewer -> host (0.8.15): 手动解锁 [str password]；仅 Winlogon 安全桌面才注入，结果回 HostNotice
}

enum GvrcError: LocalizedError {
    case connect(String)
    case auth(String)
    case protocolError(String)
    case io(String)

    var errorDescription: String? {
        switch self {
        case .connect(let m), .auth(let m), .protocolError(let m), .io(let m):
            return m
        }
    }
}

/// 小端序 body 写入器。
final class BodyWriter {
    private(set) var bytes: [UInt8] = []

    init(capacity: Int = 64) {
        bytes.reserveCapacity(capacity)
    }

    @discardableResult
    func u8(_ v: UInt8) -> BodyWriter {
        bytes.append(v)
        return self
    }

    @discardableResult
    func u16(_ v: UInt16) -> BodyWriter {
        bytes.append(UInt8(v & 0xFF))
        bytes.append(UInt8((v >> 8) & 0xFF))
        return self
    }

    @discardableResult
    func i16(_ v: Int16) -> BodyWriter {
        u16(UInt16(bitPattern: v))
    }

    @discardableResult
    func u32(_ v: UInt32) -> BodyWriter {
        bytes.append(UInt8(v & 0xFF))
        bytes.append(UInt8((v >> 8) & 0xFF))
        bytes.append(UInt8((v >> 16) & 0xFF))
        bytes.append(UInt8((v >> 24) & 0xFF))
        return self
    }

    @discardableResult
    func i32(_ v: Int32) -> BodyWriter {
        u32(UInt32(bitPattern: v))
    }

    @discardableResult
    func u64(_ v: UInt64) -> BodyWriter {
        u32(UInt32(truncatingIfNeeded: v))
        u32(UInt32(truncatingIfNeeded: v >> 32))
        return self
    }

    @discardableResult
    func i64(_ v: Int64) -> BodyWriter {
        u64(UInt64(bitPattern: v))
    }

    @discardableResult
    func f32(_ v: Float) -> BodyWriter {
        u32(v.bitPattern)
    }

    @discardableResult
    func str(_ s: String?) -> BodyWriter {
        var b = Array((s ?? "").utf8)
        if b.count > 0xFFFF {
            b = Array(b.prefix(0xFFFF))
        }
        u16(UInt16(b.count))
        bytes.append(contentsOf: b)
        return self
    }

    @discardableResult
    func raw(_ b: [UInt8]) -> BodyWriter {
        bytes.append(contentsOf: b)
        return self
    }

    func toBytes() -> [UInt8] { bytes }
}

/// 小端序 body 读取器。
struct BodyReader {
    private let b: [UInt8]
    private var p = 0

    init(_ b: [UInt8]) {
        self.b = b
    }

    var hasMore: Bool { p < b.count }

    private func ensure(_ n: Int) throws {
        if n < 0 || p + n > b.count {
            throw GvrcError.protocolError("消息体长度不足")
        }
    }

    mutating func u8() throws -> UInt8 {
        try ensure(1)
        defer { p += 1 }
        return b[p]
    }

    mutating func u16() throws -> UInt16 {
        try ensure(2)
        defer { p += 2 }
        return UInt16(b[p]) | (UInt16(b[p + 1]) << 8)
    }

    mutating func i16() throws -> Int16 {
        Int16(bitPattern: try u16())
    }

    mutating func u32() throws -> UInt32 {
        try ensure(4)
        defer { p += 4 }
        return UInt32(b[p])
            | (UInt32(b[p + 1]) << 8)
            | (UInt32(b[p + 2]) << 16)
            | (UInt32(b[p + 3]) << 24)
    }

    mutating func i32() throws -> Int32 {
        Int32(bitPattern: try u32())
    }

    mutating func u64() throws -> UInt64 {
        let lo = UInt64(try u32())
        let hi = UInt64(try u32())
        return lo | (hi << 32)
    }

    mutating func i64() throws -> Int64 {
        Int64(bitPattern: try u64())
    }

    mutating func f32() throws -> Float {
        Float(bitPattern: try u32())
    }

    mutating func str() throws -> String {
        let n = Int(try u16())
        try ensure(n)
        defer { p += n }
        return String(decoding: b[p..<(p + n)], as: UTF8.self)
    }

    mutating func rest() -> [UInt8] {
        let r = Array(b[p..<b.count])
        p = b.count
        return r
    }
}

struct Frame {
    let type: UInt8
    let body: [UInt8]
}

struct HostInfo {
    var deviceId = ""
    func matchesDevice(_ expected: String) -> Bool {
        deviceId.isEmpty || !DeviceIds.isValid(expected) || deviceId == DeviceIds.normalize(expected)
    }

    var hostName = ""
    var sessionId: UInt32 = 0
    var screenX: Int32 = 0
    var screenY: Int32 = 0
    var screenW: Int32 = 0
    var screenH: Int32 = 0
    var videoW: UInt16 = 0
    var videoH: UInt16 = 0
    var fps: UInt16 = 0
    var bitrateKbps: UInt32 = 0
    var codecSupported = false
}

struct HostStats {
    var videoPaused = false
    var fps: UInt16 = 0
    var kbps: UInt32 = 0
    var frameId: UInt32 = 0
    var viewers: UInt8 = 0
}

/// 被控端可见窗口（「展开所有窗口」列表）。
struct HostWindow: Identifiable, Equatable {
    let hwnd: UInt64
    let title: String
    var id: UInt64 { hwnd }
}

/// 被控端显示器（屏幕页列表）。
struct HostDisplay: Identifiable, Equatable {
    let index: Int
    let name: String
    let x: Int32
    let y: Int32
    let w: Int32
    let h: Int32
    let primary: Bool
    let active: Bool
    var id: Int { index }
}

struct AuthResult {
    let ok: Bool
    let message: String
    let info: HostInfo?
}

enum Wire {
    static func frameBytes(type: UInt8, body: [UInt8]) -> [UInt8] {
        let len = 1 + body.count
        var out = [UInt8](repeating: 0, count: 4 + len)
        out[0] = UInt8((len >> 24) & 0xFF)
        out[1] = UInt8((len >> 16) & 0xFF)
        out[2] = UInt8((len >> 8) & 0xFF)
        out[3] = UInt8(len & 0xFF)
        out[4] = type
        out.replaceSubrange(5..<(5 + body.count), with: body)
        return out
    }

    /// 读一帧；对端正常关闭 / 超时返回 nil。
    static func readFrame(_ conn: TcpConnection, deadline: Date?) throws -> Frame? {
        guard let hdr = conn.readExact(4, deadline: deadline) else { return nil }
        let len = (Int(hdr[0]) << 24) | (Int(hdr[1]) << 16) | (Int(hdr[2]) << 8) | Int(hdr[3])
        if len < 1 || len > Limits.maxControlFrame {
            throw GvrcError.protocolError("非法控制帧长度 \(len)")
        }
        guard let buf = conn.readExact(len, deadline: deadline) else { return nil }
        let bytes = [UInt8](buf)
        return Frame(type: bytes[0], body: Array(bytes[1..<len]))
    }
}

enum Msg {
    static let keyDown: UInt8 = 1
    static let keyExtended: UInt8 = 2
    static let keyUnicode: UInt8 = 4

    static func hello(clientName: String, protoVersion: UInt32 = Limits.protocolVersion) -> [UInt8] {
        BodyWriter().str(clientName).u32(protoVersion).toBytes()
    }

    static func parseAuthResult(_ body: [UInt8]) throws -> AuthResult {
        var r = BodyReader(body)
        let ok = try r.u8() != 0
        let msg = try r.str()
        if !ok { return AuthResult(ok: false, message: msg, info: nil) }
        var info = HostInfo()
        info.hostName = try r.str()
        info.sessionId = try r.u32()
        info.screenX = try r.i32()
        info.screenY = try r.i32()
        info.screenW = try r.i32()
        info.screenH = try r.i32()
        info.videoW = try r.u16()
        info.videoH = try r.u16()
        info.fps = try r.u16()
        info.bitrateKbps = try r.u32()
        info.codecSupported = r.hasMore
        if r.hasMore { _ = try r.u8() }
        if r.hasMore, try r.u32() == 0x31485647 { // optional GVH1
            let id = try r.str()
            guard id.utf8.count == 9, DeviceIds.isValid(id) else {
                throw GvrcError.protocolError("主机标识无效")
            }
            info.deviceId = id
        }
        return AuthResult(ok: true, message: msg, info: info)
    }

    static func setVideo(fps: Int, kbps: Int) -> [UInt8] {
        BodyWriter().u16(UInt16(max(0, min(fps, 240)))).u32(UInt32(max(0, kbps))).toBytes()
    }

    static func setCodec(_ codec: UInt8) -> [UInt8] {
        BodyWriter().u8(codec).toBytes()
    }

    static func horizontalWheel(nx: Float, ny: Float, delta: Int16) -> [UInt8] {
        BodyWriter().f32(nx).f32(ny).i16(delta).toBytes()
    }

    static func mouse(nx: Float, ny: Float, buttons: UInt8, wheel: Int16) -> [UInt8] {
        BodyWriter().f32(nx).f32(ny).u8(buttons).i16(wheel).toBytes()
    }

    static func key(vk: UInt16, scan: UInt16, flags: UInt8) -> [UInt8] {
        BodyWriter().u16(vk).u16(scan).u8(flags).toBytes()
    }

    // 一次提交只占一个待写位置。每个按键仍是独立的旧协议帧。
    static func textEdit(previous: String, current: String) -> Data? {
        guard previous.utf16.count <= 256, current.utf16.count <= 1280, !current.utf16.contains(0) else { return nil }
        var old = previous[...], new = current[...]
        while let first = old.first, new.first == first {
            old = old.dropFirst()
            new = new.dropFirst()
        }
        var bytes = Data()
        func tap(_ vk: UInt16, _ scan: UInt16, _ flags: UInt8 = 0) {
            for flag in [flags | keyDown, flags] {
                bytes.append(contentsOf: Wire.frameBytes(type: MsgType.key.rawValue, body: key(vk: vk, scan: scan, flags: flag)))
            }
        }
        // 远端光标一直在末尾。编辑中间时从差异处重写后半段，不会把末尾错删。
        for _ in old { tap(8, 14) }
        for character in new {
            switch character {
            case "\r", "\n", "\r\n": tap(13, 28)
            case "\t": tap(9, 15)
            default: for unit in String(character).utf16 { tap(0, unit, keyUnicode) }
            }
        }
        return bytes
    }

    static func clipboardSync(_ enabled: Bool) -> [UInt8] { [enabled ? 1 : 0] }
    static func clipboardFits(_ text: String) -> Bool {
        text.utf8.count <= Int(UInt16.max) && !text.utf8.contains(0)
    }

    static func clipboard(text: String) -> [UInt8] {
        BodyWriter().str(text).toBytes()
    }

    static func parseClipboard(_ body: [UInt8]) throws -> String {
        var r = BodyReader(body)
        return try r.str()
    }

    // MARK: - 文件传输（双向，与 Windows Host / Viewer 协议 100% 一致）

    static let fileChunkMax = 64 * 1024
    static let filePolicyRename: UInt8 = 0
    static let filePolicyOverwrite: UInt8 = 1
    static let filePolicySkip: UInt8 = 2

    /// FileOffer：body = [u32 id][u64 size][str name][str dir][u8 policy]
    static func fileOffer(id: UInt32, size: UInt64, name: String, dir: String = "", policy: UInt8 = filePolicyRename) -> [UInt8] {
        BodyWriter().u32(id).u64(size).str(name).str(dir).u8(policy).raw(Array("GVF1".utf8)).toBytes()
    }

    /// FileAccept：上传方向 [u32 id][u64 resumeFrom]；下载方向 resumeFrom = 文件总大小
    static func parseFileAccept(_ body: [UInt8]) throws -> (UInt32, UInt64) {
        var r = BodyReader(body)
        let id = try r.u32()
        var resume: UInt64 = 0
        if r.hasMore { resume = try r.u64() }
        return (id, resume)
    }

    /// 文件分片：body = [u32 id][u32 seq][raw bytes]（不带长度，剩余字节即分片数据）
    static func fileChunk(id: UInt32, seq: UInt32, data: [UInt8]) -> [UInt8] {
        let w = BodyWriter(capacity: 8 + data.count)
        w.u32(id)
        w.u32(seq)
        w.raw(data)
        return w.toBytes()
    }

    /// 解析来自被控端的下载分片。
    static func parseFileChunk(_ body: [UInt8]) throws -> (UInt32, UInt32, [UInt8]) {
        var r = BodyReader(body)
        let id = try r.u32()
        let seq = try r.u32()
        return (id, seq, r.rest())
    }

    /// 文件发送结束：body = [u32 id]
    static func fileFinish(id: UInt32, prefix: [UInt8] = []) -> [UInt8] {
        BodyWriter().u32(id).raw(prefix).toBytes()
    }

    static func parseFileFinish(_ body: [UInt8]) throws -> UInt32 {
        var r = BodyReader(body)
        return try r.u32()
    }

    /// FileDone：body = [u32 id][u8 ok][str message]
    static func fileDone(id: UInt32, ok: Bool, message: String) -> [UInt8] {
        BodyWriter().u32(id).u8(ok ? 1 : 0).str(message).toBytes()
    }

    static func parseFileDone(_ body: [UInt8]) throws -> (UInt32, Bool, String) {
        var r = BodyReader(body)
        let id = try r.u32()
        let ok = try r.u8() != 0
        let msg = try r.str()
        return (id, ok, msg)
    }

    /// FileReject：body = [u32 id][str reason]
    static func parseFileReject(_ body: [UInt8]) throws -> (UInt32, String) {
        var r = BodyReader(body)
        let id = try r.u32()
        let reason = try r.str()
        return (id, reason)
    }

    static func fileCancel(id: UInt32) -> [UInt8] { BodyWriter().u32(id).toBytes() }
    static func parseFileCancel(_ body: [UInt8]) throws -> UInt32 {
        var r = BodyReader(body)
        return try r.u32()
    }
    static func filePause(id: UInt32, paused: Bool) -> [UInt8] {
        BodyWriter().u32(id).u8(paused ? 1 : 0).toBytes()
    }

    // MARK: - 远程目录浏览 / 目录管理 / 下载（被控端 -> 主控）

    struct RemoteDirEntry {
        var isDir = false
        var size: UInt64 = 0
        var mtime: Int64 = 0
        var name = ""
    }

    static func dirListReq(reqId: UInt32, path: String) -> [UInt8] {
        BodyWriter().u32(reqId).str(path).toBytes()
    }

    static func parseDirList(_ body: [UInt8]) throws -> (UInt32, Bool, String, String, [RemoteDirEntry]) {
        var r = BodyReader(body)
        let reqId = try r.u32()
        let ok = try r.u8() != 0
        let msg = try r.str()
        let path = try r.str()
        let n = Int(try r.u16())
        var list: [RemoteDirEntry] = []
        list.reserveCapacity(min(n, 2000))
        for _ in 0..<min(n, 2000) {
            var e = RemoteDirEntry()
            e.isDir = try r.u8() != 0
            e.size = try r.u64()
            e.mtime = try r.i64() // 注意：body 为小端有符号 64 位
            e.name = try r.str()
            list.append(e)
        }
        return (reqId, ok, msg, path, list)
    }

    static let dirOpMkdir: UInt8 = 1
    static let dirOpRename: UInt8 = 2
    static let dirOpDelete: UInt8 = 3

    static func dirOp(reqId: UInt32, op: UInt8, path: String, newName: String = "") -> [UInt8] {
        BodyWriter().u32(reqId).u8(op).str(path).str(newName).toBytes()
    }

    static func downloadReq(id: UInt32, fromOffset: UInt64, path: String, prefix: [UInt8] = []) -> [UInt8] {
        BodyWriter().u32(id).u64(fromOffset).str(path).raw(prefix).toBytes()
    }

    // MARK: - 声音 / 麦克风通道开关

    static func audio(_ enabled: Bool) -> [UInt8] { BodyWriter().u8(enabled ? 1 : 0).toBytes() }
    static func mic(_ enabled: Bool) -> [UInt8] { BodyWriter().u8(enabled ? 1 : 0).toBytes() }

    // MARK: - 窗口列表 / 切换（移动端「展开所有窗口」，与 Windows / Android 端一致）

    static let maxWindows = 64

    /// 请求窗口列表：空 body。
    static func requestWindows() -> [UInt8] { [] }

    /// WindowList：body = [u16 count]{[u64 hwnd][str title]}
    static func parseWindowList(_ body: [UInt8]) throws -> [HostWindow] {
        var r = BodyReader(body)
        let n = min(Int(try r.u16()), maxWindows)
        var list: [HostWindow] = []
        list.reserveCapacity(n)
        for _ in 0..<n {
            let hwnd = try r.u64()
            let title = try r.str()
            list.append(HostWindow(hwnd: hwnd, title: title))
        }
        return list
    }

    /// SwitchWindow：body = [u64 hwnd]
    static func switchWindow(hwnd: UInt64) -> [UInt8] {
        BodyWriter().u64(hwnd).toBytes()
    }

    // MARK: - 系统快捷操作 / 主机设置 / 显示器管理（与 Windows Host 0.4.5+ 一致）

    static let sysLock: UInt8 = 1
    static let sysReboot: UInt8 = 2
    static let sysShutdown: UInt8 = 3

    /// SystemAction：body = [u8 action] 1=锁定桌面 2=重启电脑 3=关机
    static func systemAction(_ action: UInt8) -> [UInt8] {
        BodyWriter().u8(action).toBytes()
    }

    static let cfgLockOnEnd: UInt8 = 1
    static let cfgMute: UInt8 = 2
    static let cfgPrivacy: UInt8 = 3
    static let cfgAutoUnlock: UInt8 = 4

    /// HostConfig：body = [u8 key][u8 value]
    static func hostConfig(key: UInt8, value: Bool) -> [UInt8] {
        BodyWriter().u8(key).u8(value ? 1 : 0).toBytes()
    }

    /// AutoUnlock：body = [str password]（由用户主动点击触发，不自动发送）
    static func autoUnlock(_ password: String) -> [UInt8] {
        BodyWriter().str(String(password.prefix(256))).toBytes()
    }

    /// ListDisplays：空 body。
    static func listDisplays() -> [UInt8] { [] }

    /// SetDisplay：body = [u8 index]
    static func setDisplay(index: Int) -> [UInt8] {
        BodyWriter().u8(UInt8(max(0, min(index, 15)))).toBytes()
    }

    /// DisplayList：body = [u8 count]{[u8 index][str name][i32 x][i32 y][i32 w][i32 h][u8 primary][u8 active]}
    static func parseDisplayList(_ body: [UInt8]) throws -> [HostDisplay] {
        var r = BodyReader(body)
        let n = min(Int(try r.u8()), 16)
        var list: [HostDisplay] = []
        for _ in 0..<n {
            let index = Int(try r.u8())
            let name = try r.str()
            let x = try r.i32()
            let y = try r.i32()
            let w = try r.i32()
            let h = try r.i32()
            let primary = try r.u8() != 0
            let active = try r.u8() != 0
            list.append(HostDisplay(index: index, name: name, x: x, y: y, w: w, h: h, primary: primary, active: active))
        }
        return list
    }

    static func pingPong(ts: UInt32) -> [UInt8] {
        BodyWriter().u32(ts).toBytes()
    }

    static func parsePingPong(_ body: [UInt8]) throws -> UInt32 {
        var r = BodyReader(body)
        return try r.u32()
    }

    static func parseHostStats(_ body: [UInt8]) throws -> HostStats {
        var r = BodyReader(body)
        var s = HostStats()
        s.fps = try r.u16()
        s.kbps = try r.u32()
        s.frameId = try r.u32()
        s.viewers = try r.u8()
        if r.hasMore { s.videoPaused = try r.u8() == 1 }
        return s
    }

    /// 一次缺片重传请求：fragCount == 0 表示整帧缺失，请主机重发全部分片。
    struct NackEntry {
        let frameId: UInt32
        let fragCount: Int
        let bitmap: [UInt8]
    }

    static let maxNackEntries = 96

    /// 批量缺片重传请求（viewer -> host）：
    /// body = [u16 count] { [u32 frameId][u16 fragCount][bitmap ceil(fragCount/8) 字节，1=缺失] }
    static func nackBatch(_ list: [NackEntry]) -> [UInt8] {
        let w = BodyWriter(capacity: 64)
        let n = min(list.count, maxNackEntries)
        w.u16(UInt16(n))
        for i in 0..<n {
            let e = list[i]
            w.u32(e.frameId)
            w.u16(UInt16(max(0, min(e.fragCount, 0xFFFF))))
            if e.fragCount > 0 && !e.bitmap.isEmpty {
                w.raw(e.bitmap)
            }
        }
        return w.toBytes()
    }
}
