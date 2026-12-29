import SwiftUI

struct InputDialogView: View {
    let state: InputDialogState
    let onClose: () -> Void

    @State private var values: [String: String] = [:]
    @State private var error: String?
    @State private var focusedKey: String?
    @State private var requests: [String: Int] = [:]

    private func focus(_ key: String) {
        focusedKey = key
        requests[key, default: 0] += 1
    }

    private func binding(_ f: DlgField) -> Binding<String> {
        Binding(get: { values[f.key] ?? f.initial }, set: { raw in
            let isCode = f.key == "code" || f.key == "password"
            let text = isCode ? CodeEntry.compact(raw) : raw
            if (f.key == "id" || f.key == "ip") && CodeEntry.key(values[f.key] ?? f.initial) != CodeEntry.key(text) {
                for field in state.fields where field.key == "code" || field.key == "password" {
                    values[field.key] = ""
                }
            }
            values[f.key] = text
            error = isCode && CodeEntry.malformed(text) ? "验证码只能是 6 位数字" : nil
        })
    }

    private func editor(_ f: DlgField) -> some View {
        let code = f.key == "code" || f.key == "password"
        let index = state.fields.firstIndex(where: { $0.key == f.key }) ?? 0
        let next = index + 1 < state.fields.count ? state.fields[index + 1].key : nil
        return V2Field(
            placeholder: f.placeholder,
            text: binding(f),
            numeric: code,
            filter: { value in code ? CodeEntry.compact(value) : value },
            invalid: code && CodeEntry.malformed(values[f.key] ?? f.initial),
            focusRequest: requests[f.key, default: 0],
            actionTitle: next == nil ? state.confirmText : "下一项",
            dialogLabel: f.label,
            plainKeyboard: !code && f.key != "id" && f.key != "ip",
            onFocus: { focusedKey = f.key },
            onAction: {
                if let target = next { focus(target) }
                else { submit() }
            }
        )
        .frame(maxWidth: .infinity).frame(height: 48)
    }

    private func submit() {
        var merged = values
        for f in state.fields where merged[f.key] == nil { merged[f.key] = f.initial }
        for field in state.fields where field.key == "password" || field.key == "code" {
            let value = merged[field.key] ?? ""
            if field.key == "password" && value.isEmpty { continue }
            guard CodeEntry.valid(value) else {
                error = "请输入 6 位数字验证码"
                focus(field.key)
                return
            }
        }
        if let err = state.onConfirm(merged) {
            error = err
            if let field = state.fields.first(where: { err.contains($0.label) ||
                ($0.numeric && err.contains("验证码")) || ($0.key == "id" && (err.contains("ID") || err.contains("收藏"))) }) {
                focus(field.key)
            }
        } else { onClose() }
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            GeometryReader { geo in
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(state.title)
                                .font(.system(size: 18, weight: .bold))
                                .foregroundColor(Theme.ink)
                            if let sub = state.subtitle {
                                Text(sub)
                                    .font(.system(size: 12))
                                    .foregroundColor(Theme.muted)
                                    .lineSpacing(4)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            ForEach(state.fields) { f in
                                VStack(alignment: .leading, spacing: 7) {
                                    Text(f.label)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundColor(Theme.ink2)
                                    editor(f)
                                        .id(f.key)
                                }
                            }
                            if let e = error {
                                Text(e)
                                    .font(.system(size: 12))
                                    .foregroundColor(Theme.red)
                            }
                            HStack(spacing: 10) {
                                Button("取消") { onClose() }
                                    .buttonStyle(OutlineButtonStyle(height: 46))
                                Button(state.confirmText, action: submit)
                                    .buttonStyle(PrimaryButtonStyle(height: 46))
                            }
                            .padding(.top, 4)
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 22)
                        .padding(.bottom, 18)
                        .background(Theme.card)
                        .cornerRadius(22)
                        .frame(maxWidth: 560)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 10)
                        .frame(minHeight: geo.size.height, alignment: .center)
                        .background(Color.clear.contentShape(Rectangle()).onTapGesture { onClose() })
                    }
                    .onChange(of: focusedKey) { key in
                        if let key = key { withAnimation(.easeOut(duration: 0.18)) { scroll.scrollTo(key, anchor: .center) } }
                    }
                }
            }
        }
        .onChange(of: state.id) { _ in values = [:]; error = nil; focusedKey = nil; requests = [:] }
    }
}

struct ConfirmDialogView: View {
    let state: ConfirmDialogState
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .onTapGesture { onClose() }
            VStack(alignment: .leading, spacing: 12) {
                Text(state.title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(Theme.ink)
                Text(state.message)
                    .font(.system(size: 14))
                    .foregroundColor(Theme.ink2)
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("取消") { onClose() }
                        .buttonStyle(OutlineButtonStyle(height: 46))
                    Button(state.confirmText) {
                        state.onConfirm()
                        onClose()
                    }
                    .buttonStyle(PrimaryButtonStyle(height: 46))
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 18)
            .background(Theme.card)
            .cornerRadius(22)
            .padding(.horizontal, 24)
        }
    }
}

struct InfoDialogView: View {
    let state: InfoDialogState
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .onTapGesture { onClose() }
            VStack(alignment: .leading, spacing: 12) {
                Text(state.title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(Theme.ink)
                ScrollView {
                    Text(state.message)
                        .font(.system(size: 13))
                        .foregroundColor(Theme.ink)
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 320)
                Button("知道了") { onClose() }
                    .buttonStyle(PrimaryButtonStyle(height: 46))
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 18)
            .background(Theme.card)
            .cornerRadius(22)
            .padding(.horizontal, 24)
        }
    }
}
