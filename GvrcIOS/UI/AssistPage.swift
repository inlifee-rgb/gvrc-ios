import SwiftUI

struct AssistPage: View {
    @ObservedObject var model: AppModel
    @State private var pid = ""
    @State private var pcode = ""
    @State private var err: String?

    private var canGo: Bool {
        let idOk = DeviceIds.isEndpoint(pid)
        let codeOk = !pcode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return idOk && codeOk && !model.connecting
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageTitle(title: "远程协助")

                // 远控伙伴设备卡片
                WhiteCardBox {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("远控伙伴设备")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(Theme.ink)
                        Text("通过其他设备的【设备ID】及【设备验证码】启动远程控制")
                            .font(.system(size: 13))
                            .foregroundColor(Theme.muted)
                            .lineSpacing(4)
                            .padding(.top, 6)

                        HStack(alignment: .center, spacing: 8) {
                            Text("伙伴的设备ID")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(Theme.ink)
                            Spacer(minLength: 0)
                            Button {
                                model.recentOpen = true
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "clock.arrow.circlepath")
                                        .font(.system(size: 12, weight: .medium))
                                    Text("最近连接")
                                        .font(.system(size: 13, weight: .medium))
                                }
                                .foregroundColor(Theme.accent)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PlainButtonStyle())
                        }
                        .padding(.top, 16)

                        UuField(
                            placeholder: "请输入设备ID",
                            text: $pid,
                            limit: 21,
                            filter: { raw in
                                String(raw.filter { $0.isNumber || $0 == " " || $0 == "." || $0 == ":" })
                            }
                        )
                        .padding(.top, 8)

                        Text("伙伴的设备验证码")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(Theme.ink)
                            .padding(.top, 14)

                        UuField(
                            placeholder: "请输入设备验证码",
                            text: $pcode,
                            numeric: true,
                            limit: 6,
                            filter: { raw in
                                String(raw.filter { $0.isNumber })
                            }
                        )
                        .padding(.top, 8)

                        if let e = err {
                            Text(e)
                                .font(.system(size: 12))
                                .foregroundColor(Theme.red)
                                .padding(.top, 8)
                        }

                        PrimaryButton(text: "开始远控", enabled: canGo) {
                            submit()
                        }
                        .padding(.top, 18)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Button {
                    model.showHelp()
                } label: {
                    Text("如何获取 ID 和验证码？")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.accent)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PlainButtonStyle())

                // 收藏设备
                HStack(alignment: .center, spacing: 8) {
                    Text("收藏设备")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Theme.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    PillButton(text: "添加", icon: "plus") {
                        model.editFavorite(index: -1, initial: nil)
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 10)

                if model.favorites.isEmpty {
                    WhiteCardBox {
                        VStack(spacing: 4) {
                            Text("还没有收藏设备")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(Theme.ink)
                            Text("把常连接的电脑收藏起来，保存备注名、设备 ID 与验证码，下次一键连接。")
                                .font(.system(size: 12))
                                .foregroundColor(Theme.muted)
                                .multilineTextAlignment(.center)
                                .lineSpacing(4)
                        }
                        .padding(.vertical, 20)
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    ForEach(model.favorites.indices, id: \.self) { i in
                        let f = model.favorites[i]
                        FavoriteRow(fav: f, onOpen: {
                            model.connectFavorite(f)
                        }, onEdit: {
                            model.editFavorite(index: i, initial: f)
                        }, onDelete: {
                            model.confirmDeleteFavorite(index: i)
                        })
                        Spacer().frame(height: 8)
                    }
                }

                Spacer().frame(height: 10)
                Text(model.recent.isEmpty ? "暂无最近连接" : "最近连接 \(model.recent.count) 台 · 在「最近连接」中可一键再次连接")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.muted)
                    .padding(.bottom, 16)
            }
            .padding(.horizontal, 20)
        }
        .onChange(of: pid) { v in
            // 0.8.3：输入的设备 ID/IP 曾连接过时，自动带出已记住的验证码
            if pcode.isEmpty {
                let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = DeviceIds.isValid(t) ? DeviceIds.normalize(t) : t
                if let c = Prefs.savedCode(keys: [key]) { pcode = c }
            }
        }
        .onAppear {
            // 从会话退回后清掉旧的错误提示
            if err != nil { err = nil }
        }
    }

    private func submit() {
        err = nil
        let idOk = DeviceIds.isEndpoint(pid)
        if !idOk {
            err = "请输入 9 位设备 ID（或局域网 IP，可加 :端口）"
        } else if pcode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            err = "请输入设备验证码"
        } else if model.connecting {
            err = "正在查找设备，请稍候…"
        } else {
            model.connectByTarget(pid, code: pcode)
        }
    }
}

private struct FavoriteRow: View {
    let fav: FavoriteDevice
    let onOpen: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Theme.accentSoft)
                            .frame(width: 40, height: 40)
                        Image(systemName: "star.fill")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(Theme.accent)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(fav.name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(Theme.ink)
                            .lineLimit(1)
                        Text((DeviceIds.isValid(fav.deviceId) ? DeviceIds.format(fav.deviceId) : fav.deviceId) + (fav.password.isEmpty ? " · 未保存验证码" : " · 已保存验证码"))
                            .font(.system(size: 11))
                            .foregroundColor(Theme.muted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())

            Button(action: onEdit) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 15))
                    .foregroundColor(Theme.muted)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(.system(size: 15))
                    .foregroundColor(Theme.muted)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 12)
        .background(Theme.card)
        .cornerRadius(16)
    }
}
