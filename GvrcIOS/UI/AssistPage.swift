import SwiftUI
import UIKit

/// 远程协助（UI v2：ID + 验证码卡片 + 收藏设备列表）。
struct AssistPage: View {
    @ObservedObject var model: AppModel
    @State private var pid = ""
    @State private var pcode = ""
    @State private var focusCode = 0
    @State private var focusTarget = 0
    @State private var editing: Field?
    @State private var targetError: String?
    private enum Field: Hashable { case target, code }
    @State private var err: String?

    private var canGo: Bool {
        let idOk = DeviceIds.isEndpoint(pid)
        let codeOk = CodeEntry.valid(pcode)
        return idOk && codeOk && !model.connecting
    }

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { scroll in
                ScrollView {
                    page
                }
                .onChange(of: editing) { _ in revealFocused(in: scroll) }
                .onChange(of: viewport.size.height) { _ in revealFocused(in: scroll) }
                .onChange(of: targetError) { _ in revealFocused(in: scroll) }
                .onChange(of: err) { _ in revealFocused(in: scroll) }
            }
        }
        .onAppear {
            // 从会话退回后清掉旧的错误提示
            err = nil
            targetError = nil
        }
    }

    // 仅聚焦、键盘尺寸和提示改变时移动。输入中允许用户自由滚动。
    private func revealFocused(in scroll: ScrollViewProxy) {
        guard let field = editing else { return }
        DispatchQueue.main.async {
            guard editing == field else { return }
            scroll.scrollTo(field, anchor: .center)
        }
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 0) {
            V2Header(title: "远程协助", subtitle: "输入设备 ID 或局域网 IP")
            formCard

            Button {
                model.cancelLookup()
                model.showHelp()
            } label: {
                Text("如何获取 ID 和验证码？")
                    .font(.system(size: 12.5))
                    .foregroundColor(Theme.accent)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PlainButtonStyle())

            SectionLabel(text: "收藏设备", count: model.favorites.count, action: "＋ 添加") {
                model.cancelLookup()
                model.editFavorite(index: -1, initial: nil)
            }
            favoritesCard

            Text(model.recent.isEmpty ? "暂无最近连接" : "最近连接 \(model.recent.count) 台 · 点「最近连接」可一键再次连接")
                .font(.system(size: 11))
                .foregroundColor(Theme.faint)
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
                .padding(.bottom, 16)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: 680)
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private var formCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("设备 ID")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(Theme.ink2)
                Spacer(minLength: 0)
                Button {
                    model.cancelLookup()
                    model.recentOpen = true
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 12, weight: .medium))
                        Text("最近连接")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundColor(Theme.accent)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())
            }
            .padding(.bottom, 7)

            VStack(alignment: .leading, spacing: 0) {
                V2Field(
                    placeholder: "9 位设备 ID 或 IP",
                    text: Binding(get: { pid }, set: { next in
                        if CodeEntry.key(pid) != CodeEntry.key(next) { model.cancelLookup() }
                        pcode = CodeEntry.afterTargetEdit(pid, next, pcode) { key in Prefs.savedCode(keys: [key]) }
                        pid = next
                        err = nil
                        targetError = next.count >= 9 && !DeviceIds.isEndpoint(next) && !next.contains(".")
                            ? "设备 ID 应为 9 位数字" : nil
                    }),
                    filter: { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64)) },
                    invalid: targetError != nil,
                    focusRequest: focusTarget,
                    actionTitle: "下一项",
                    onFocus: { editing = .target },
                    onBlur: { if editing == .target { editing = nil } },
                    onAction: {
                        if DeviceIds.isEndpoint(pid) { focusCode += 1 }
                        else { targetError = "请输入 9 位设备 ID 或完整的局域网 IP 地址" }
                    }
                )
                .frame(maxWidth: .infinity).frame(height: 52)
                if let message = targetError {
                    Text(message).font(.system(size: 12)).foregroundColor(Theme.red)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
                }
            }
            .id(Field.target)

            Text("电脑验证码")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(Theme.ink2)
                .padding(.top, 14)
                .padding(.bottom, 7)

            VStack(alignment: .leading, spacing: 0) {
                V2Field(
                    placeholder: "6 位数字",
                    text: Binding(get: { pcode }, set: {
                        if pcode != $0 { model.cancelLookup() }
                        pcode = $0
                        err = CodeEntry.malformed($0) ? "电脑验证码只能是 6 位数字" : nil
                    }),
                    numeric: true,
                    filter: CodeEntry.compact,
                    invalid: err != nil || CodeEntry.malformed(pcode),
                    focusRequest: focusCode,
                    actionTitle: "连接",
                    onFocus: { editing = .code },
                    onBlur: { if editing == .code { editing = nil } },
                    onAction: { submit() }
                )
                .frame(maxWidth: .infinity).frame(height: 52)

                if let e = err {
                    Text(e)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.red)
                        .padding(.top, 8)
                }

                PrimaryButton(text: model.connecting ? "正在连接…" : "开始远控", enabled: canGo) {
                    submit()
                }
                .padding(.top, 16)
            }
            .id(Field.code)
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }

    @ViewBuilder private var favoritesCard: some View {
        GroupCard {
            if model.favorites.isEmpty {
                VStack(spacing: 4) {
                    Text("还没有收藏设备")
                        .font(.system(size: 14, weight: .semibold))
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
            } else {
                ForEach(model.favorites.indices, id: \.self) { i in
                    let f = model.favorites[i]
                    if i > 0 { RowDivider(leading: 64) }
                    FavoriteRow(fav: f, onOpen: {
                        model.cancelLookup()
                        model.connectFavorite(f)
                    }, onEdit: {
                        model.cancelLookup()
                        model.editFavorite(index: i, initial: f)
                    }, onDelete: {
                        model.cancelLookup()
                        model.confirmDeleteFavorite(index: i)
                    })
                }
            }
        }
    }

    private func submit() {
        err = nil
        let idOk = DeviceIds.isEndpoint(pid)
        if !idOk {
            targetError = "请输入 9 位设备 ID 或完整的局域网 IP 地址"
            focusTarget += 1
        } else if !CodeEntry.valid(pcode) {
            err = "请输入电脑上的 6 位数字验证码"
            focusCode += 1
        } else if model.connecting {
            err = "正在查找设备，请稍候…"
        } else {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            model.connectByTarget(pid, code: pcode)
        }
    }
}

private let avatarPalette: [(Color, Color)] = [
    (Theme.accentSoft, Theme.accent),
    (Color(hex: 0xE7F6F3), Color(hex: 0x0F766E)),
    (Color(hex: 0xFEF4E2), Color(hex: 0xB45309)),
    (Color(hex: 0xE8F0FE), Color(hex: 0x2F5BD3))
]

/// 收藏行：首字头像 + 名称 / ID + 「连接」+ 「⋯」菜单（编辑 / 删除）。
private struct FavoriteRow: View {
    let fav: FavoriteDevice
    let onOpen: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    private var palette: (Color, Color) {
        let sum = fav.name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return avatarPalette[abs(sum) % avatarPalette.count]
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    Text(fav.name.trimmingCharacters(in: .whitespaces).prefix(1).isEmpty ? "★" : String(fav.name.trimmingCharacters(in: .whitespaces).prefix(1)))
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(palette.1)
                        .frame(width: 38, height: 38)
                        .background(RoundedRectangle(cornerRadius: 11).fill(palette.0))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(fav.name)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundColor(Theme.ink)
                            .lineLimit(1)
                        HStack(spacing: 0) {
                            Text(DeviceIds.isValid(fav.deviceId) ? DeviceIds.format(fav.deviceId) : fav.deviceId)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(Theme.muted)
                                .lineLimit(1)
                            Text(fav.password.isEmpty ? " · 未存验证码" : " · 已存验证码")
                                .font(.system(size: 11.5))
                                .foregroundColor(fav.password.isEmpty ? Theme.muted : Theme.greenText)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())

            Button(action: onOpen) {
                Text("连接")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 13)
                    .frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Theme.accent))
            }
            .buttonStyle(PlainButtonStyle())

            Menu {
                Button(action: onEdit) {
                    Label("编辑", systemImage: "pencil")
                }
                Button(role: .destructive, action: onDelete) {
                    Label("删除", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .rotationEffect(.degrees(90))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Theme.faint)
                    .frame(width: 30, height: 34)
                    .contentShape(Rectangle())
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 11)
    }
}
