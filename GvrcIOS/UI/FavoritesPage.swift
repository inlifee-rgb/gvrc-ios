import SwiftUI

private let recentDialogTimeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "MM-dd HH:mm"
    return f
}()

/// 最近连接弹窗（在「远程协助」页点击「最近连接」弹出）。
struct RecentDialogView: View {
    @ObservedObject var model: AppModel
    @State private var confirmClear = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .onTapGesture { model.recentOpen = false }

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 8) {
                    Text("最近连接")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(Theme.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !model.recent.isEmpty {
                        Button {
                            confirmClear = true
                        } label: {
                            Text("清空")
                                .font(.system(size: 13))
                                .foregroundColor(Theme.muted)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PlainButtonStyle())
                        .alert("清空最近连接？", isPresented: $confirmClear) {
                            Button("取消", role: .cancel) {}
                            Button("清空", role: .destructive) {
                                model.clearRecent()
                                model.recentOpen = false
                            }
                        } message: {
                            Text("将移除本机的全部最近连接记录。收藏设备和保存的验证码会保留。")
                        }
                    }
                }
                .padding(.bottom, 8)

                if model.recent.isEmpty {
                    Text("暂无最近连接。发起远控后，这里会保留最近 8 台设备的记录。")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.muted)
                        .lineSpacing(5)
                        .padding(.vertical, 12)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(model.recent) { rec in
                                Button {
                                    model.pickRecent(rec)
                                } label: {
                                    HStack(spacing: 10) {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 10)
                                                .fill(Theme.field)
                                                .frame(width: 36, height: 36)
                                            Image(systemName: "clock.arrow.circlepath")
                                                .font(.system(size: 15, weight: .medium))
                                                .foregroundColor(Theme.muted)
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(rec.name.isEmpty ? rec.deviceId : rec.name)
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundColor(Theme.ink)
                                                .lineLimit(1)
                                            Text(subtitle(rec))
                                                .font(.system(size: 11))
                                                .foregroundColor(Theme.muted)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 4)
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundColor(Theme.chevron)
                                    }
                                    .padding(.vertical, 10)
                                    .padding(.horizontal, 4)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(PlainButtonStyle())
                            }
                        }
                    }
                    .frame(maxHeight: 320)
                }

                PrimaryButton(text: "关闭", enabled: true, height: 44) {
                    model.recentOpen = false
                }
                .padding(.top, 8)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .background(Theme.card)
            .cornerRadius(20)
            .frame(maxWidth: 540)
            .padding(.horizontal, 24)
        }
    }

    private func subtitle(_ rec: RecentDevice) -> String {
        let idPart = DeviceIds.isValid(rec.deviceId) ? "ID \(DeviceIds.format(rec.deviceId))" : rec.deviceId
        if rec.timeUnix <= 0 { return idPart }
        return idPart + " · " + recentDialogTimeFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(rec.timeUnix)))
    }
}
