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
        for u in s.unicodeScalars {
            if (48...57).contains(u.value) { out.unicodeScalars.append(u) }
            else if u.value != 45 && !CharacterSet.whitespacesAndNewlines.contains(u) { return "" }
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
    private static let probe: [UInt8] = Array("INFCAT-DISCOV-P1".utf8)
    private static let probeLegacy: [UInt8] = Array("GVRC-DISCOV-PRB1".utf8)
    private static let announceMagic: [UInt8] = Array("INFCAT-DISCOV-A1".utf8)
    private static let announceLegacy: [UInt8] = Array("GVRC-DISCOV-ANN1".utf8)

    /// 0.28+ 新魔数 + 旧宿主兼容：探测同时发新/旧两个包（新主机回新 ANN，旧主机只认旧探测回旧 ANN）。
    static func encodeProbes() -> [[UInt8]] { [probe, probeLegacy] }
    static func encodeProbe() -> [UInt8] { probe }

    static func tryParseAnnounce(_ d: [UInt8]) -> DeviceAnnounce? {
        if d.count < announceMagic.count + 2 { return nil }
        let head = Array(d[0..<announceMagic.count])
        guard head == announceMagic || head == announceLegacy else { return nil }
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

    /// 把「扫描网段 / 地址」写法展开成单播候选地址（与 Android / Windows 端规则一致）：
    /// - `192.168.0.0/24`（或 /16~/30）
    /// - `192.168.0.`（末尾带点，按 /24 处理）
    /// - `192.168.0`（三段，按 /24 处理）
    /// - `192.168.0.100`（单个地址）
    static func expandSpec(_ spec: String, limit: Int = 1024) -> [String] {
        let s = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return [] }
        var out: [String] = []
        var ipPart = s
        var prefix = 24
        var hasSlash = false
        if let slash = s.firstIndex(of: "/") {
            ipPart = String(s[..<slash]).trimmingCharacters(in: .whitespaces)
            let p = String(s[s.index(after: slash)...]).trimmingCharacters(in: .whitespaces)
            prefix = Int(p) ?? 24
            hasSlash = true
        }
        if ipPart.hasSuffix(".") { ipPart.removeLast() }
        let segs = ipPart.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        for v in segs {
            guard let n = v, n >= 0, n <= 255 else { return [] }
        }
        let v = segs.map { UInt32($0!) }
        if segs.count == 3 {
            let base = (v[0] << 24) | (v[1] << 16) | (v[2] << 8)
            for h in 1...254 { out.append(ipString(base | UInt32(h))) }
            return out
        }
        if segs.count != 4 { return [] }
        let ip = (v[0] << 24) | (v[1] << 16) | (v[2] << 8) | v[3]
        if !hasSlash {
            out.append(ipString(ip))
            return out
        }
        if prefix < 16 || prefix > 30 { prefix = 24 }
        let mask: UInt32 = ~UInt32(0) << UInt32(32 - prefix)
        let net = ip & mask
        let count = UInt32(1) << UInt32(32 - prefix)
        let last = count - 2
        var i: UInt32 = 1
        while i <= last && out.count < limit {
            out.append(ipString(net | i))
            i += 1
        }
        return out
    }

    private static func ipString(_ v: UInt32) -> String {
        "\((v >> 24) & 0xFF).\((v >> 16) & 0xFF).\((v >> 8) & 0xFF).\(v & 0xFF)"
    }

    /// 把多个网段/地址配置展开、去重成单播目标列表。
    static func unicastTargets(_ specs: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for spec in specs {
            for a in expandSpec(spec) where !seen.contains(a) {
                seen.insert(a)
                out.append(a)
            }
        }
        return out
    }

    /// 0.8.42：判断某个 IPv4 是否与手机当前 Wi-Fi/局域网网卡同网段（按 /24 比较）。
    /// Windows 可能有多张网卡（如 192.168.31.13 以太网 + 192.168.0.104 Wi-Fi），
    /// 旧发现记录或云端上报的 lanIp 可能不是手机能到达的地址，不能直接拿来直连。
    static func isSameSubnetAsLocal(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ $0 >= 0 && $0 <= 255 }) else { return false }
        let target = (UInt32(parts[0]) << 24) | (UInt32(parts[1]) << 16) | (UInt32(parts[2]) << 8) | UInt32(parts[3])
        let targetNet = target & 0xFFFFFF00
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let first = ifaddr {
            defer { freeifaddrs(first) }
            var ptr: UnsafeMutablePointer<ifaddrs>? = first
            while let cur = ptr {
                let flags = Int32(bitPattern: cur.pointee.ifa_flags)
                let name = String(cString: cur.pointee.ifa_name)
                let isLan = name.hasPrefix("en") || name.hasPrefix("bridge")
                if isLan && (flags & IFF_UP) != 0 && (flags & IFF_LOOPBACK) == 0,
                   let sa = cur.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                    let local = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                        UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
                    }
                    if (local & 0xFFFFFF00) == targetNet { return true }
                }
                ptr = cur.pointee.ifa_next
            }
        }
        return false
    }

    /// 本机活动网卡的 IPv4 网段（/24），供「自动」扫描兜底；模拟器 NAT 下附加宿主机别名 10.0.2.2。
    static func localSubnetSpecs() -> [String] {
        var specs: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let first = ifaddr {
            var ptr: UnsafeMutablePointer<ifaddrs>? = first
            while let cur = ptr {
                let flags = Int32(bitPattern: cur.pointee.ifa_flags)
                if (flags & IFF_UP) != 0 && (flags & IFF_LOOPBACK) == 0,
                   let sa = cur.pointee.ifa_addr,
                   sa.pointee.sa_family == UInt8(AF_INET) {
                    let ip = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                        UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
                    }
                    let base = ip & 0xFFFFFF00
                    let spec = "\(ipString(base))/24"
                    if !specs.contains(spec) { specs.append(spec) }
                    if (ip >> 24) == 10 && ((ip >> 16) & 0xFF) == 0 && ((ip >> 8) & 0xFF) == 2 {
                        if !specs.contains("10.0.2.2") { specs.append("10.0.2.2") }
                    }
                }
                ptr = cur.pointee.ifa_next
            }
            freeifaddrs(first)
        }
        return specs
    }

    /// 广播探测 + 单播探测并收集应答，windowMs 内返回发现的设备（按名称排序）。
    static func scan(windowMs: Int = 1200, unicast: [String] = []) -> [DiscoveredDevice] {
        guard let sock = try? UdpSocket(broadcast: true) else { return [] }
        defer { sock.close() }
        var found: [String: DiscoveredDevice] = [:]
        let targets = broadcastTargets()
        let deadline = Date().addingTimeInterval(Double(windowMs) / 1000.0)
        var nextProbe = Date.distantPast
        var round = 0
        while Date() < deadline {
            let now = Date()
            if now >= nextProbe {
                for t in targets {
                    for p in encodeProbes() { sock.send(p, to: t, port: port) }
                }
                // 单播候选：首轮全发 + 第二轮补一次（NAT 下广播到不了真实局域网，单播是唯一通路）
                if round < 2 {
                    for t in unicast {
                        for p in encodeProbes() { sock.send(p, to: t, port: port) }
                    }
                }
                round += 1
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
        return found.values.sorted {
            let a = $0.announce.name.lowercased(), b = $1.announce.name.lowercased()
            return a == b ? $0.announce.deviceId < $1.announce.deviceId : a < b
        }
    }

    /// 按 9 位设备 ID 在局域网内解析地址，最多重试 attempts 次。
    static func resolve(deviceId: String, windowMs: Int = 1200, attempts: Int = 2, unicast: [String] = []) -> DiscoveredDevice? {
        for _ in 0..<max(attempts, 1) {
            let list = scan(windowMs: windowMs, unicast: unicast)
            if let hit = list.first(where: { $0.announce.deviceId == deviceId }) {
                return hit
            }
        }
        return nil
    }
}
