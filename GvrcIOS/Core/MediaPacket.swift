import Foundation

/// UDP 媒体包（小端）：
/// [0..4) magic 'G','V','M','1' | [4..8) sessionId | [8..12) frameId | [12..14) fragIndex | [14..16) fragCount
/// [16] flags(bit0=关键帧) | [17..19) payloadLen | [19..) payload
/// 另有 8 字节 BIND 控制包：'G','V','B','1' + sessionId（host 原样回显 BIND_ACK）。
enum MediaPacket {
    static let headerSize = 19
    static let maxPayload = 1200
    static let magicMedia: UInt32 = 0x314D5647   // 内存字节序 G V M 1
    static let magicBind: UInt32 = 0x31425647    // 内存字节序 G V B 1
    static let bindSize = 8
    static let flagKeyframe: UInt8 = 1

    static func le32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
    }

    static func le16(_ b: [UInt8], _ o: Int) -> UInt16 {
        UInt16(b[o]) | (UInt16(b[o + 1]) << 8)
    }

    static func encodeBind(sessionId: UInt32) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: bindSize)
        b[0] = UInt8(magicBind & 0xFF)
        b[1] = UInt8((magicBind >> 8) & 0xFF)
        b[2] = UInt8((magicBind >> 16) & 0xFF)
        b[3] = UInt8((magicBind >> 24) & 0xFF)
        b[4] = UInt8(sessionId & 0xFF)
        b[5] = UInt8((sessionId >> 8) & 0xFF)
        b[6] = UInt8((sessionId >> 16) & 0xFF)
        b[7] = UInt8((sessionId >> 24) & 0xFF)
        return b
    }

    static func isBindAck(_ data: [UInt8]) -> Bool {
        data.count == bindSize && le32(data, 0) == magicBind
    }
}

struct AssembledAu {
    let data: [UInt8]
    let keyframe: Bool
}

/// 把分片拼回完整访问单元（AU）的组装器，逻辑与 C# FrameAssembler / Kotlin FrameAssembler 一致。
struct FrameAssembler {
    private var curId: UInt32 = 0
    private var active = false
    private var completed = false
    private var frags: [[UInt8]?] = []
    private var have: [Bool] = []
    private var got = 0
    private var totalLen = 0
    private var flags: UInt8 = 0
    private var lastFrameId: UInt32 = 0

    private(set) var gapDetected = false

    var incomplete: Bool { active && !completed }

    mutating func reset() {
        active = false
        completed = false
        frags = []
        have = []
        got = 0
        gapDetected = false
    }

    mutating func onPacket(_ data: [UInt8]) -> (au: AssembledAu?, gap: Bool) {
        gapDetected = false
        guard data.count >= MediaPacket.headerSize else { return (nil, false) }
        guard MediaPacket.le32(data, 0) == MediaPacket.magicMedia else { return (nil, false) }
        let frameId = MediaPacket.le32(data, 8)
        let fragIndex = Int(MediaPacket.le16(data, 12))
        let fragCount = Int(MediaPacket.le16(data, 14))
        let pflags = data[16]
        let payloadLen = Int(MediaPacket.le16(data, 17))
        guard fragCount > 0, fragIndex < fragCount,
              data.count >= MediaPacket.headerSize + payloadLen,
              payloadLen <= MediaPacket.maxPayload else { return (nil, false) }

        let signedId = UInt64(frameId)
        let curSigned = UInt64(curId)
        let lastSigned = UInt64(lastFrameId)

        if !active || frameId != curId {
            if active && !completed { gapDetected = true }
            if active && signedId > curSigned + 1 {
                gapDetected = true
            } else if !active && signedId > 1 && lastFrameId != 0 && signedId > lastSigned + 1 {
                gapDetected = true
            }
            curId = frameId
            active = true
            completed = false
            frags = [[UInt8]?](repeating: nil, count: fragCount)
            have = [Bool](repeating: false, count: fragCount)
            got = 0
            totalLen = 0
            flags = pflags
        } else if completed {
            return (nil, false)
        }

        if have[fragIndex] { return (nil, gapDetected) }
        let frag = Array(data[MediaPacket.headerSize..<(MediaPacket.headerSize + payloadLen)])
        frags[fragIndex] = frag
        have[fragIndex] = true
        got += 1
        totalLen += payloadLen
        if got < fragCount { return (nil, gapDetected) }

        var au = [UInt8]()
        au.reserveCapacity(totalLen)
        for i in 0..<fragCount {
            if let f = frags[i] { au.append(contentsOf: f) }
        }
        completed = true
        lastFrameId = frameId
        return (AssembledAu(data: au, keyframe: (flags & MediaPacket.flagKeyframe) != 0), gapDetected)
    }
}
