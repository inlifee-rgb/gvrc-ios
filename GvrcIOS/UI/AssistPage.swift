import SwiftUI

private let recentTimeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "MM-dd HH:mm"
    return f
}()

struct AssistPage: View {
    @ObservedObject var model: AppModel
    @State private var pid = ""
    @State private var pcode = ""
    @State private var err: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                PageHeader(
                    title: "远程协助",
                    subtitle: "输入对方电脑「开始协助」页显示的设备 ID 和验证码，即可在手机上远程控制。"
                )
                .padding(.bottom, 2)

                VStack(alignment: .leading, spacing: 0) {
                    FormField(
                        label: "伙伴设备 ID",
                        placeholder: "例如 678 432 400",
                        text: $pid,
                        limit: 15,
                        filter: { raw in
                            String(raw.filter { $0.isNumber || $0 == " " || $0 == "." })
                        },
                        onChange: { err = nil }
                    )
                    FormField(
                        label: "伙伴验证码",
                        placeholder: "6 位验证码",
                        text: $pcode,
                        numeric: true,
                        limit: 6,
                        filter: { raw in
                            String(raw.filter { $0.isNumber })
                        },
                        onChange: { err = nil }
                    )
                    .padding(.top, 14)

                    if let e = err {
                        Text(e)
                            .font(.system(size: 12))
                            .foregroundColor(Theme.red)
                            .padding(.top, 10)
                    }

                    Button {
                        submit()
                    } label: {
                        HStack(spacing: 8) {
                            if model.connecting {
                                ProgressView()
                                    .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                    .scaleEffect(0.75)
                            }
                            Text("远程协助伙伴")
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle(height: 48))
                    .disabled(model.connecting)
                    .padding(.top, 18)

                    Button("如何获取 ID 和验证码？") {
                        model.showHelp()
                    }
                    .font(.system(size: 13))
                    .foregroundColor(Theme.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
                    .padding(.bottom, 2)
                }
                .padding(16)
                .card()

                HStack {
                    Text("最近连接")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Theme.ink)
                    Spacer()
                    if !model.recent.isEmpty {
                        Button("清空") {
                            model.clearRecent()
                        }
                        .font(.system(size: 13))
                        .foregroundColor(Theme.muted)
                    }
                }
                .padding(.top, 10)

                if model.recent.isEmpty {
                    Text("暂无最近连接。发起连接后，这里会保留最近 8 台设备的记录，点一下即可再次连接。")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.muted)
                        .lineSpacing(4)
                        .padding(.top, 2)
                } else {
                    ForEach(model.recent) { rec in
                        Button {
                            model.askCode(
                                title: "连接到 \(rec.name.isEmpty ? rec.deviceId : rec.name)",
                                subtitle: "请输入对方被控端当前显示的 6 位验证码。"
                            ) { code in
                                model.connectByTarget(rec.deviceId, code: code)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                IconBox(systemName: "clock.arrow.circlepath", size: 38, iconSize: 18, bg: Theme.field, fg: Theme.muted, radius: 10)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rec.name.isEmpty ? rec.deviceId : rec.name)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(Theme.ink)
                                        .lineLimit(1)
                                    Text(recentSubtitle(rec))
                                        .font(.system(size: 11))
                                        .foregroundColor(Theme.muted)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(Theme.chevron)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .card(radius: 14)
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
    }

    private func recentSubtitle(_ rec: RecentDevice) -> String {
        let idPart = DeviceIds.isValid(rec.deviceId) ? "ID \(DeviceIds.format(rec.deviceId))" : rec.deviceId
        if rec.timeUnix <= 0 { return idPart }
        let date = Date(timeIntervalSince1970: TimeInterval(rec.timeUnix))
        return idPart + " · " + recentTimeFormatter.string(from: date)
    }

    private func submit() {
        err = nil
        let idOk = DeviceIds.isValid(pid) || DeviceIds.isIPv4Literal(pid.trimmingCharacters(in: .whitespacesAndNewlines))
        if !idOk {
            err = "请输入 9 位设备 ID（或局域网 IP 地址）"
        } else if pcode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            err = "请输入验证码"
        } else if model.connecting {
            err = "正在查找设备，请稍候…"
        } else {
            model.connectByTarget(pid, code: pcode)
        }
    }
}
