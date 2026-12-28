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
    /// 0.9.0 声音包 GVA1（host -> viewer）：[0..4)magic [4..8)sessionId [8..10)seq [10..12)len [12..)PCM 48kHz/2ch/16bit
    static let magicAudio: UInt32 = 0x31415647
    /// 0.14.0 麦克风包 GVK1（viewer -> host）：同头，PCM 16kHz/mono/16bit
    static let magicMic: UInt32 = 0x314B5647
    static let audioHeaderSize = 12

    static func encodeMic(sessionId: UInt32, seq: UInt16, pcm: [UInt8]) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: audioHeaderSize + pcm.count)
        let m = magicMic
        b[0] = UInt8(m & 0xFF); b[1] = UInt8((m >> 8) & 0xFF)
        b[2] = UInt8((m >> 16) & 0xFF); b[3] = UInt8((m >> 24) & 0xFF)
        b[4] = UInt8(sessionId & 0xFF); b[5] = UInt8((sessionId >> 8) & 0xFF)
        b[6] = UInt8((sessionId >> 16) & 0xFF); b[7] = UInt8((sessionId >> 24) & 0xFF)
        b[8] = UInt8(seq & 0xFF); b[9] = UInt8((seq >> 8) & 0xFF)
        let n = UInt16(min(pcm.count, 0xFFFF))
        b[10] = UInt8(n & 0xFF); b[11] = UInt8((n >> 8) & 0xFF)
        let len = Int(n)
        if pcm.count >= len {
            b.replaceSubrange(audioHeaderSize..<(audioHeaderSize + len), with: pcm[0..<len])
        }
        return b
    }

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

/// 带乱序缓冲 + 缺片重传（NACK）的帧重组器（Swift 移植自 Gvrc.Protocol.OrderedFrameReceiver）。
/// 缺片时由 collectNacks 输出重传请求（走可靠的 TCP 控制通道），主机补发后再按 frameId
/// 严格递增的顺序交付解码器；未对齐阶段只接受完整关键帧。
final class OrderedFrameReceiver {
    enum PumpResult { case none, frame, gap }

    struct Pumped {
        let result: PumpResult
        let au: [UInt8]?
        let keyframe: Bool
        let frameId: UInt32
    }

    private final class Slot {
        let id: UInt32
        let flags: UInt8
        var frags: [[UInt8]?]
        var have: [Bool]
        var got = 0
        var totalLen = 0
        var firstTicks: UInt64 = 0
        var lastAddTicks: UInt64 = 0   // 0.8.19：最近一次收到新分片的时刻（区分「分片还在路上」与「真丢了」，对齐 Windows 0.25.0）
        var lastNackTicks: UInt64 = 0
        var nackCount = 0
        var complete = false
        var fragCount: Int { frags.count }

        init(id: UInt32, fragCount: Int, flags: UInt8) {
            self.id = id
            self.flags = flags
            self.frags = [[UInt8]?](repeating: nil, count: fragCount)
            self.have = [Bool](repeating: false, count: fragCount)
        }
    }

    private let lock = NSLock()
    private var slots: [UInt32: Slot] = [:]
    private var readyKeyframe: UInt32 = 0
    private let maxBufferedFrames = 150
    private let maxFragments = 8192
    private let fragmentBudget = 24576

    private var nextId: UInt32 = 0          // 0 = 未对齐（等待完整关键帧）
    private var waitSince: UInt64 = 0
    private var missingNackTicks: UInt64 = 0
    private var missingNackCount = 0
    private var missingFrameId: UInt32 = 0
    private var lastPruneTicks: UInt64 = 0

    private(set) var fragmentsReceived: UInt64 = 0
    private(set) var framesEmitted: UInt64 = 0
    private(set) var framesGap: UInt64 = 0

    private let windowSlots = 400
    private var nackIntervalMs: UInt64 = 50
    private let maxNacksPerFrame = 12
    private let maxNacksPerRound = 16
    private let alignedHoldMs: UInt64 = 500
    private let keyframeWaitMs: UInt64 = 3500

    var needKeyframe: Bool {
        lock.lock(); defer { lock.unlock() }
        return nextId == 0
    }

    func resetToKeyframe() {
        lock.lock(); defer { lock.unlock() }
        resetLocked()
        missingNackCount = 0
        missingNackTicks = 0
        missingFrameId = 0
    }

    /// 喂入一个媒体包（调用方已校验 magic 与 sessionId）。
    func add(_ data: [UInt8], now: UInt64) {
        guard data.count >= MediaPacket.headerSize else { return }
        let frameId = MediaPacket.le32(data, 8)
        let fragIndex = Int(MediaPacket.le16(data, 12))
        let fragCount = Int(MediaPacket.le16(data, 14))
        let flags = data[16]
        let payloadLen = Int(MediaPacket.le16(data, 17))
        guard frameId != 0, fragCount > 0, fragCount <= maxFragments, fragIndex < fragCount,
              data.count >= MediaPacket.headerSize + payloadLen,
              payloadLen > 0, payloadLen <= MediaPacket.maxPayload else { return }
        let key = (flags & MediaPacket.flagKeyframe) != 0

        lock.lock(); defer { lock.unlock() }
        fragmentsReceived += 1
        if nextId != 0 {
            if frameId < nextId { return }
            if !key && UInt64(frameId) - UInt64(nextId) > UInt64(windowSlots) { return }
        }
        var slot = slots[frameId]
        if slot == nil {
            // 预留每个未完成帧的分片空间，等待首帧时也限制总量。
            let reserved = slots.values.reduce(fragCount) { $0 + $1.fragCount }
            if slots.count >= maxBufferedFrames || reserved > fragmentBudget {
                if !key || (readyKeyframe != 0 && frameId < readyKeyframe) { return }
                resetLocked()
            }
            let s = Slot(id: frameId, fragCount: fragCount, flags: flags)
            s.firstTicks = now
            s.lastAddTicks = now
            slots[frameId] = s
            slot = s
            if nextId == 0 && (flags & MediaPacket.flagKeyframe) != 0 && waitSince == 0 { waitSince = now }
        }
        guard let cur = slot else { return }
        if cur.complete || cur.fragCount != fragCount || cur.have[fragIndex] { return }
        let frag = Array(data[MediaPacket.headerSize..<(MediaPacket.headerSize + payloadLen)])
        cur.frags[fragIndex] = frag
        cur.have[fragIndex] = true
        cur.lastAddTicks = now
        cur.got += 1
        cur.totalLen += payloadLen
        if cur.got == cur.fragCount {
            cur.complete = true
            if (cur.flags & MediaPacket.flagKeyframe) != 0 && cur.id > readyKeyframe {
                readyKeyframe = cur.id
            }
        }
    }

    private func retryDelay(_ sent: Int) -> UInt64 {
        sent == 1 && nackIntervalMs >= 102 ? 50 : nackIntervalMs
    }

    private func firstNewerTick() -> UInt64? {
        var first: UInt64?
        for slot in slots.values where slot.id > nextId {
            first = min(first ?? slot.firstTicks, slot.firstTicks)
        }
        return first
    }

    /// 收集这一轮需要请求主机重发的缺失分片。
    func collectNacks(now: UInt64, into output: inout [Msg.NackEntry], rttMs: Int = 0) {
        lock.lock(); defer { lock.unlock() }
        nackIntervalMs = UInt64(min(max(38, rttMs), 188) + 12)
        pruneLocked(now)
        if !slots.isEmpty {
            var ids: [UInt32] = []
            ids.reserveCapacity(slots.count)
            for s in slots.values {
                if s.complete { continue }
                if nextId == 0 && (s.flags & MediaPacket.flagKeyframe) == 0 { continue }
                if s.nackCount >= maxNacksPerFrame { continue }
                if s.nackCount > 0 && now &- s.lastNackTicks < retryDelay(s.nackCount) { continue }
                let grace: UInt64 = (s.id == nextId && firstNewerTick() != nil) ? 16 : 20
                if now &- s.firstTicks < grace || now &- s.lastAddTicks < grace { continue }
                ids.append(s.id)
            }
            ids.sort()
            var sent = 0
            var k = 0
            while k < ids.count && sent < maxNacksPerRound {
                guard let s = slots[ids[k]], !s.complete else { k += 1; continue }
                let bmLen = (s.fragCount + 7) / 8
                var bm = [UInt8](repeating: 0, count: bmLen)
                var missing = 0
                for i in 0..<s.fragCount where !s.have[i] {
                    bm[i >> 3] |= UInt8(1 << (i & 7))
                    missing += 1
                }
                if missing > 0 {
                    s.lastNackTicks = now
                    s.nackCount += 1
                    output.append(Msg.NackEntry(frameId: s.id, fragCount: s.fragCount, bitmap: bm))
                    sent += 1
                }
                k += 1
            }
        }
        // Only newer packets prove that an entire frame is missing.
        if nextId != 0 && !slots.isEmpty && slots[nextId] == nil,
           let first = firstNewerTick(), now >= first, now - first >= 16 {
            if missingFrameId != nextId {
                missingFrameId = nextId
                missingNackTicks = 0
                missingNackCount = 0
            }
            if missingNackCount < 8 && (missingNackCount == 0 || now &- missingNackTicks >= retryDelay(missingNackCount)) {
                missingNackTicks = now
                missingNackCount += 1
                output.append(Msg.NackEntry(frameId: nextId, fragCount: 0, bitmap: []))
            }
        }
    }

    /// 按序取下一个可解码帧。gap 表示有序帧补不回来，调用方应回到等关键帧状态。
    func pump(now: UInt64) -> Pumped {
        lock.lock(); defer { lock.unlock() }
        // 直接从最新的完整 IDR 继续，保留其后的分片，避免丢弃已经到达的恢复帧。
        if readyKeyframe != 0, let pick = slots[readyKeyframe] {
            readyKeyframe = 0
            missingNackTicks = 0
            let au = build(pick)
            let id = pick.id
            nextId = id &+ 1
            waitSince = now
            missingFrameId = nextId
            missingNackCount = 0
            let stale = slots.keys.filter { $0 <= id }
            for key in stale { slots.removeValue(forKey: key) }
            framesEmitted += 1
            return Pumped(result: .frame, au: au, keyframe: true, frameId: id)
        }

        if nextId == 0 {
            if waitSince != 0 && now &- waitSince > keyframeWaitMs { resetLocked() }
            return Pumped(result: .none, au: nil, keyframe: false, frameId: 0)
        }
        if let cur = slots[nextId] {
            if cur.complete {
                let au = build(cur)
                let key = (cur.flags & MediaPacket.flagKeyframe) != 0
                slots.removeValue(forKey: cur.id)
                nextId = nextId &+ 1
                waitSince = now
                missingFrameId = nextId
                missingNackCount = 0
                framesEmitted += 1
                return Pumped(result: .frame, au: au, keyframe: key, frameId: cur.id)
            }
            if (cur.nackCount >= maxNacksPerFrame && now &- cur.lastNackTicks >= nackIntervalMs) ||
               now &- max(waitSince, cur.firstTicks) > alignedHoldMs + 400 {
                resetLocked()
                framesGap += 1
                return Pumped(result: .gap, au: nil, keyframe: false, frameId: 0)
            }
            return Pumped(result: .none, au: nil, keyframe: false, frameId: 0)
        }

        guard let newerAt = firstNewerTick() else {
            return Pumped(result: .none, au: nil, keyframe: false, frameId: 0)
        }
        if now &- max(waitSince, newerAt) > alignedHoldMs ||
            (missingNackCount >= 8 && now &- missingNackTicks >= nackIntervalMs) {
            resetLocked()
            framesGap += 1
            return Pumped(result: .gap, au: nil, keyframe: false, frameId: 0)
        }
        return Pumped(result: .none, au: nil, keyframe: false, frameId: 0)
    }

    private func resetLocked() {
        nextId = 0
        waitSince = 0
        missingNackCount = 0
        missingFrameId = 0
        slots.removeAll()
        readyKeyframe = 0
        missingNackTicks = 0
    }

    private func build(_ s: Slot) -> [UInt8] {
        var au = [UInt8]()
        au.reserveCapacity(s.totalLen)
        for i in 0..<s.fragCount {
            if let f = s.frags[i] { au.append(contentsOf: f) }
        }
        return au
    }

    private func pruneLocked(_ now: UInt64) {
        if now &- lastPruneTicks < 200 { return }
        lastPruneTicks = now
        guard nextId == 0, !slots.isEmpty else { return }
        let dead = slots.values.filter { slot in
            let key = (slot.flags & MediaPacket.flagKeyframe) != 0
            return !(key && slot.complete) && now &- slot.firstTicks > (key ? keyframeWaitMs : 1200)
        }
        for slot in dead { slots.removeValue(forKey: slot.id) }
    }
}
