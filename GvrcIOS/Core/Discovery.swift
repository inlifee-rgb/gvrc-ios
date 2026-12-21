import Foundation
import Darwin

struct DeviceAnnounce {
    var deviceId = ""
    var name = ""
    var controlPort: UInt16 = Limits.defaultControlPort
    var mediaPort: UInt16 = Limits.defaultMediaPort
    var busy = false
    var version = ""
}

struct DiscoveredDevice: Identifiable {
    let announce: DeviceAnnounce
    let address: String
    let seenAtMs: Int64

    var id: String { announce.deviceId + "@" + address }

    init(announce: DeviceAnnounce, address: String) {
        self.announce = announce
        self.address = address
        self.seenAtMs = Int64(Date().timeIntervalSince1970 * 1000)
    }
}

/// 设备 ID 工具：9 位数字，显示为 3-3-3（如 678 432 400）。与 Windows / Android 端规则一致。
enum DeviceIds {
    static func normalize(_ s: String?) -> String {
        guard let s = s else { return "" }
        var out = ""
        for u in s.unicodeScalars where u.value >= 48 && u.value <= 57 {
            out.unicodeScalars.append(u)
        }
        return out
    }

    static func format(_ id: String?) -> String {
        let d = normalize(id)
        guard d.count == 9 else { return id ?? "" }
        return "\(d.prefix(3)) \(d.dropFirst(3).prefix(3)) \(d.dropFirst(6).prefix(3))"
    }

    static func isValid(_ s: String?) -> Bool {
        normalize(s).count == 9
    }

    /// 严格点分十进制 IPv4 字面量（a.b.c.d），避免 9 位设备 ID 被当整数 IP。
    static func isIPv4Literal(_ s: String?) -> Bool {
        guard let s = s, !s.isEmpty else { return false }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count != 4 { return false }
        for p in parts {
            if p.isEmpty || p.count > 3 { return false }
            for c in p where !(c >= "0" && c <= "9") { return false }
            guard let v = Int(p), v <= 255 else { return false }
        }
        return true
    }

    /// 合法连接目标：9 位设备 ID、IPv4 地址，或 IP:端口（非默认控制端口时使用）。
    static func isEndpoint(_ s: String?) -> Bool {
        guard let raw = s?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return false }
        if isValid(raw) || isIPv4Literal(raw) { return true }
        guard let i = raw.firstIndex(of: ":") else { return false }
        let host = String(raw[..<i])
        let portStr = String(raw[raw.index(after: i)...])
        return isIPv4Literal(host) && (UInt16(portStr) ?? 0) > 0
    }
}

/// 局域网发现（UDP 21118）：Viewer 广播 "GVRC-DISCOV-PRB1"（16 字节），
/// Host 单播回 "GVRC-DISCOV-ANN1" + [str DeviceId][str Name][u16 ControlPort][u16 MediaPort][u8 Busy][str Version]。
enum Discovery {
    static let port: UInt16 = 21118
    private static let probe: [UInt8] = Array("GVRC-DISCOV-PRB1".utf8)
    private static let announceMagic: [UInt8] = Array("GVRC-DISCOV-ANN1".utf8)

    static func encodeProbe() -> [UInt8] { probe }

    static func tryParseAnnounce(_ d: [UInt8]) -> DeviceAnnounce? {
        if d.count < announceMagic.count + 2 { return nil }
        for i in 0..<announceMagic.count where d[i] != announceMagic[i] { return nil }
        do {
            var r = BodyReader(Array(d[announceMagic.count...]))
            var a = DeviceAnnounce()
            a.deviceId = try r.str()
            a.name = try r.str()
            a.controlPort = try r.u16()
            a.mediaPort = try r.u16()
            a.busy = try r.u8() != 0
            a.version = r.hasMore ? ((try? r.str()) ?? "") : ""
            if a.deviceId.isEmpty || a.controlPort == 0 || a.mediaPort == 0 { return nil }
            return a
        } catch {
            return nil
        }
    }

    /// 受限广播 + 每个活动网卡的子网广播地址（+ 本机回环，便于模拟器/本机自测）。
    static func broadcastTargets() -> [String] {
        var list = ["255.255.255.255"]
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let first = ifaddr {
            var ptr: UnsafeMutablePointer<ifaddrs>? = first
            while let cur = ptr {
                let flags = Int32(bitPattern: cur.pointee.ifa_flags)
                if (flags & IFF_UP) != 0 && (flags & IFF_LOOPBACK) == 0,
                   let sa = cur.pointee.ifa_addr,
                   sa.pointee.sa_family == UInt8(AF_INET),
                   let nm = cur.pointee.ifa_netmask {
                    let ip = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                        UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
                    }
                    let mask = nm.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                        UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
                    }
                    let bcast = (ip & mask) | ~mask
                    var b = in_addr()
                    b.s_addr = bcast.bigEndian
                    var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    if inet_ntop(AF_INET, &b, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                        let s = String(cString: buf)
                        if !list.contains(s) { list.append(s) }
                    }
                }
                ptr = cur.pointee.ifa_next
            }
            freeifaddrs(first)
        }
        if !list.contains("127.0.0.1") { list.append("127.0.0.1") }
        return list
    }

    /// 广播探测并收集应答，windowMs 内返回发现的设备（按名称排序）。
    static func scan(windowMs: Int = 1200) -> [DiscoveredDevice] {
        guard let sock = try? UdpSocket(broadcast: true) else { return [] }
        defer { sock.close() }
        var found: [String: DiscoveredDevice] = [:]
        let targets = broadcastTargets()
        let deadline = Date().addingTimeInterval(Double(windowMs) / 1000.0)
        var nextProbe = Date.distantPast
        while Date() < deadline {
            let now = Date()
            if now >= nextProbe {
                for t in targets {
                    sock.send(probe, to: t, port: port)
                }
                nextProbe = now.addingTimeInterval(0.25)
            }
            let remain = deadline.timeIntervalSinceNow
            if remain <= 0 { break }
            let waitMs = Int32(min(100.0, max(1.0, remain * 1000.0)))
            guard let (data, host) = sock.receive(timeoutMs: waitMs) else { continue }
            guard let ann = tryParseAnnounce(data) else { continue }
            if let old = found[ann.deviceId], old.address == host { continue }
            found[ann.deviceId] = DiscoveredDevice(announce: ann, address: host)
        }
        return found.values.sorted { $0.announce.name.lowercased() < $1.announce.name.lowercased() }
    }

    /// 按 9 位设备 ID 在局域网内解析地址，最多重试 attempts 次。
    static func resolve(deviceId: String, windowMs: Int = 1200, attempts: Int = 2) -> DiscoveredDevice? {
        for _ in 0..<max(attempts, 1) {
            let list = scan(windowMs: windowMs)
            if let hit = list.first(where: { $0.announce.deviceId == deviceId }) {
                return hit
            }
        }
        return nil
    }
}
