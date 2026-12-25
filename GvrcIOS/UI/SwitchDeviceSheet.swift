import SwiftUI
import UIKit

// 0.8.23：「切电脑设备」面板 —— 会话里不用退回首页、不用重新输验证码，点另一台电脑直接切过去。
// 主入口：会话顶部设备名 ▾；副入口：操作面板顶部「切换电脑」行。

/// 切换面板中的一台候选电脑（由收藏 / 局域网在线 / 最近连接统一而来）。
struct SwitchCandidate: Identifiable {
    let id: String
    let name: String
    let detail: String
    let online: Bool
    let busy: Bool
    let host: String?
    let port: UInt16
    let mediaPort: UInt16
    /// 保存/读取验证码用的 key（9 位设备 ID 或 IP 端点原文）。
    let deviceKey: String
    /// 壁纸预览缓存 key。
    let previewKey: String
    /// 收藏里填写的验证码（优先于本机记住的验证码）。
    let favPassword: String
    let isCurrent: Bool
}

enum SwitchCandidateBuilder {
    private static func parseEndpoint(_ raw: String) -> (ip: String, port: UInt16?)? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if DeviceIds.isIPv4Literal(s) { return (s, nil) }
        if let i = s.firstIndex(of: ":") {
            let ip = String(s[..<i])
            let ps = String(s[s.index(after: i)...])
            if DeviceIds.isIPv4Literal(ip), let p = UInt16(ps), p > 0 { return (ip, p) }
        }
        return nil
    }

    static func build(model: AppModel, cfg: RemoteConfig, currentDeviceId: String)
        -> (favorites: [SwitchCandidate], online: [SwitchCandidate], recents: [SwitchCandidate]) {
        let devices = model.devices
        let curRaw = currentDeviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        let curId = DeviceIds.normalize(curRaw)

        func findOnline(key: String) -> DiscoveredDevice? {
            let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if DeviceIds.isValid(k) {
                let id = DeviceIds.normalize(k)
                return devices.first(where: { $0.announce.deviceId == id })
            }
            if let ep = parseEndpoint(k) {
                return devices.first(where: { $0.address == ep.ip && (ep.port == nil || $0.announce.controlPort == ep.port!) })
            }
            return nil
        }

        func matchesCurrent(host: String?, port: UInt16, key: String) -> Bool {
            let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if DeviceIds.isValid(k), DeviceIds.normalize(k) == curId, curId.count == 9 { return true }
            if !curRaw.isEmpty, k == curRaw { return true }
            if let h = host, h == cfg.host, port == cfg.port { return true }
            return false
        }

        func fromOnline(_ d: DiscoveredDevice, nameOverride: String?, keyOverride: String?, favPwd: String) -> SwitchCandidate {
            let id = d.announce.deviceId
            let rawName = (nameOverride?.isEmpty == false ? nameOverride! : d.announce.name)
            let key = keyOverride ?? id
            let cur = (DeviceIds.normalize(id) == curId) || matchesCurrent(host: d.address, port: d.announce.controlPort, key: key)
            // 0.8.24：优先用用户重命名的显示名
            let baseName = rawName.isEmpty ? id : rawName
            let shownName = Prefs.alias(keys: [id, key, d.address]) ?? baseName
            return SwitchCandidate(
                id: "on:" + id + "|" + d.address + ":" + String(d.announce.controlPort),
                name: shownName,
                detail: d.address,
                online: true,
                busy: d.announce.busy,
                host: d.address,
                port: d.announce.controlPort,
                mediaPort: d.announce.mediaPort,
                deviceKey: key,
                previewKey: id,
                favPassword: favPwd,
                isCurrent: cur
            )
        }

        var seenDevIds = Set<String>()
        var seenEndpoints = Set<String>()
        var favoritesOut: [SwitchCandidate] = []

        for fav in model.favorites {
            let raw = fav.deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty { continue }
            let saved = fav.password.isEmpty ? (Prefs.savedCode(keys: [raw]) ?? "") : fav.password
            if let d = findOnline(key: raw) {
                favoritesOut.append(fromOnline(d, nameOverride: fav.name, keyOverride: raw, favPwd: saved))
                seenDevIds.insert(d.announce.deviceId)
                seenEndpoints.insert("\(d.address):\(d.announce.controlPort)")
            } else {
                var host: String? = nil
                var port: UInt16 = Limits.defaultControlPort
                if let ep = parseEndpoint(raw) {
                    host = ep.ip
                    port = ep.port ?? Limits.defaultControlPort
                }
                favoritesOut.append(SwitchCandidate(
                    id: "fav:" + raw,
                    name: Prefs.alias(keys: [raw, host ?? ""]) ?? (fav.name.isEmpty ? raw : fav.name),
                    detail: host ?? raw,
                    online: false,
                    busy: false,
                    host: host,
                    port: port,
                    mediaPort: Limits.defaultMediaPort,
                    deviceKey: raw,
                    previewKey: raw,
                    favPassword: saved,
                    isCurrent: false
                ))
            }
        }

        var onlineOut: [SwitchCandidate] = []
        for d in devices {
            let id = d.announce.deviceId
            let epKey = "\(d.address):\(d.announce.controlPort)"
            if seenDevIds.contains(id) || seenEndpoints.contains(epKey) { continue }
            onlineOut.append(fromOnline(d, nameOverride: nil, keyOverride: nil, favPwd: ""))
            seenDevIds.insert(id)
            seenEndpoints.insert(epKey)
        }

        var recentsOut: [SwitchCandidate] = []
        for r in model.recent {
            let raw = r.deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty { continue }
            if DeviceIds.isValid(raw), seenDevIds.contains(DeviceIds.normalize(raw)) { continue }
            if seenEndpoints.contains(raw) { continue }
            if let d = findOnline(key: raw) {
                if seenDevIds.contains(d.announce.deviceId) { continue }
                recentsOut.append(fromOnline(d, nameOverride: r.name, keyOverride: raw, favPwd: ""))
                seenDevIds.insert(d.announce.deviceId)
                seenEndpoints.insert("\(d.address):\(d.announce.controlPort)")
            } else {
                var host: String? = nil
                var port: UInt16 = Limits.defaultControlPort
                if let ep = parseEndpoint(raw) {
                    host = ep.ip
                    port = ep.port ?? Limits.defaultControlPort
                }
                recentsOut.append(SwitchCandidate(
                    id: "rec:" + raw,
                    name: Prefs.alias(keys: [raw, host ?? ""]) ?? (r.name.isEmpty ? raw : r.name),
                    detail: host ?? raw,
                    online: false,
                    busy: false,
                    host: host,
                    port: port,
                    mediaPort: Limits.defaultMediaPort,
                    deviceKey: raw,
                    previewKey: raw,
                    favPassword: "",
                    isCurrent: false
                ))
            }
        }
        return (favoritesOut, onlineOut, recentsOut)
    }
}

/// 底部浮层：切换电脑（标题 + 收藏 / 局域网在线 / 最近连接；当前设备打勾；离线置灰；
/// 没存验证码的就地面板内输入；有文件在传时先确认）。
struct SwitchDeviceSheet: View {
    @ObservedObject var model: AppModel
    @ObservedObject var transfer: FileTransferManager
    let cfg: RemoteConfig
    let currentDeviceId: String
    let currentName: String
    /// 选定目标后回调（host、控制端口、媒体端口、显示名、设备 key、验证码）。
    let onPick: (_ host: String, _ port: UInt16, _ mediaPort: UInt16, _ name: String, _ deviceKey: String, _ code: String) -> Void
    let onClose: () -> Void

    @State private var codeTarget: SwitchCandidate?
    @State private var codeInput: String = ""
    @State private var codeError: String = ""
    @State private var confirmTarget: SwitchCandidate?
    @State private var confirmCode: String = ""
    @FocusState private var codeFocused: Bool

    private var activeTransferCount: Int {
        transfer.records.filter { $0.state == .waiting || $0.state == .running || $0.state == .paused }.count
    }

    var body: some View {
        GeometryReader { pg in
            let h = min(pg.size.height * 0.62, max(pg.size.height - 70, 220))
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                VStack(spacing: 0) {
                    header
                    if let t = codeTarget {
                        codeEntry(t)
                    } else {
                        listContent
                    }
                    footer
                }
                .frame(width: pg.size.width, height: h)
                .background(Glass.bg)
                .clipShape(RoundedRectangle(cornerRadius: 18))
            }
            .frame(width: pg.size.width, height: pg.size.height)
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .onAppear {
            // 打开面板时补一次静默扫描（会话期间首页自动扫描会停）
            model.scan(silent: true)
        }
        .alert("正在传输文件", isPresented: Binding(
            get: { confirmTarget != nil },
            set: { if !$0 { confirmTarget = nil } }
        )) {
            Button("继续切换", role: .destructive) {
                if let t = confirmTarget {
                    let c = confirmCode
                    confirmTarget = nil
                    commit(t, c)
                }
            }
            Button("取消", role: .cancel) { confirmTarget = nil }
        } message: {
            Text("有 \(activeTransferCount) 个文件正在传输，切换会中断传输，继续？")
        }
    }

    private var header: some View {
        HStack {
            Text("切换电脑")
                .font(.system(size: 17, weight: .bold))
                .foregroundColor(Glass.ink)
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Glass.ink)
                    .frame(width: 32, height: 32)
                    .background(Glass.field)
                    .clipShape(Circle())
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var footer: some View {
        Text("切换后当前电脑会断开连接，约 1 秒完成")
            .font(.system(size: 11))
            .foregroundColor(Glass.muted)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
    }

    private var listContent: some View {
        let lists = SwitchCandidateBuilder.build(model: model, cfg: cfg, currentDeviceId: currentDeviceId)
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                section("收藏", lists.favorites)
                section("局域网在线（\(lists.online.count)）", lists.online)
                section("最近连接", lists.recents)
                if lists.favorites.isEmpty && lists.online.isEmpty && lists.recents.isEmpty {
                    Text("没有找到其他电脑，请确认被控端已启动并在同一网络")
                        .font(.system(size: 13))
                        .foregroundColor(Glass.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 30)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [SwitchCandidate]) -> some View {
        if !items.isEmpty {
            Text(title)
                .font(.system(size: 12))
                .foregroundColor(Glass.muted)
                .padding(.top, 6)
                .padding(.leading, 4)
            ForEach(items) { c in
                row(c)
            }
        }
    }

    private func row(_ c: SwitchCandidate) -> some View {
        Button {
            tap(c)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    if let img = model.previews[c.previewKey] {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Glass.accentSoft
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundColor(Glass.accent)
                    }
                }
                .frame(width: 96, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 4) {
                    Text(c.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(c.online ? Glass.ink : Glass.muted)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Circle()
                            .fill(c.online ? (c.busy ? opsOrange : Glass.green) : Glass.chevron)
                            .frame(width: 6, height: 6)
                        Text(c.online ? (c.busy ? "使用中" : "在线") : "离线")
                            .font(.system(size: 11))
                            .foregroundColor(c.online ? Glass.muted : Glass.muted.opacity(0.8))
                        if c.online, let host = c.host, !c.isCurrent {
                            Text("· \(host)")
                                .font(.system(size: 11))
                                .foregroundColor(Glass.muted)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 4)
                if c.isCurrent {
                    HStack(spacing: 3) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                        Text("当前")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(Glass.accent)
                } else if c.online {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Glass.chevron)
                        .padding(.trailing, 6)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Glass.card)
            .cornerRadius(12)
            .opacity(c.online ? 1.0 : 0.55)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(!c.online || c.isCurrent)
    }

    private func codeEntry(_ t: SwitchCandidate) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("连接到 \(t.name)")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(Glass.ink)
            Text("请输入被控电脑上显示的 6 位验证码；切换成功后会自动记住，下次直接切。")
                .font(.system(size: 12))
                .foregroundColor(Glass.muted)
                .lineSpacing(3)
            TextField("6 位验证码", text: $codeInput)
                .keyboardType(.numberPad)
                .focused($codeFocused)
                .font(.system(size: 20, weight: .semibold))
                .multilineTextAlignment(.center)
                .foregroundColor(.white)
                .frame(height: 46)
                .background(Glass.field)
                .cornerRadius(10)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Glass.border, lineWidth: 1))
            if !codeError.isEmpty {
                Text(codeError)
                    .font(.system(size: 12))
                    .foregroundColor(Glass.red)
            }
            HStack(spacing: 10) {
                Button {
                    codeTarget = nil
                    codeInput = ""
                    codeError = ""
                    hideKeyboard()
                } label: {
                    Text("取消")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(Glass.ink)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(Glass.field)
                        .cornerRadius(10)
                }
                .buttonStyle(PlainButtonStyle())
                Button {
                    let code = codeInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    if code.isEmpty {
                        codeError = "请输入验证码"
                        return
                    }
                    codeError = ""
                    hideKeyboard()
                    proceed(t, code)
                } label: {
                    Text("切换")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(Glass.accent)
                        .cornerRadius(10)
                }
                .buttonStyle(PlainButtonStyle())
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .onAppear { codeFocused = true }
    }

    private func tap(_ c: SwitchCandidate) {
        guard c.online, !c.isCurrent else { return }
        let saved = Prefs.savedCode(keys: [c.deviceKey, c.host ?? ""]) ?? ""
        let code = c.favPassword.isEmpty ? saved : c.favPassword
        if code.isEmpty {
            codeError = ""
            codeInput = ""
            codeTarget = c
            return
        }
        proceed(c, code)
    }

    private func proceed(_ c: SwitchCandidate, _ code: String) {
        if activeTransferCount > 0 {
            confirmCode = code
            confirmTarget = c
            return
        }
        commit(c, code)
    }

    private func commit(_ c: SwitchCandidate, _ code: String) {
        guard let host = c.host, !host.isEmpty else { return }
        hideKeyboard()
        onPick(host, c.port, c.mediaPort, c.name, c.deviceKey, code)
    }

    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}