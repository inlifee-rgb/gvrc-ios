import SwiftUI

struct InputDialogView: View {
    let state: InputDialogState
    let onClose: () -> Void

    @State private var values: [String: String] = [:]
    @State private var error: String?
    @FocusState private var focusedKey: String?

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

    @ViewBuilder private func editor(_ f: DlgField) -> some View {
        let active = focusedKey == f.key
        Group {
            if f.key == "password" {
                SecureField(active ? "" : f.placeholder, text: binding(f))
            } else {
                TextField(active ? "" : f.placeholder, text: binding(f))
            }
        }
        .focused($focusedKey, equals: f.key)
        .accessibilityLabel(Text(f.label))
        .keyboardType(f.numeric ? .numberPad : (f.key == "id" || f.key == "ip" ? .numbersAndPunctuation : .default))
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .tint(Theme.accent)
        .font(.system(size: 15))
        .foregroundColor(Theme.ink)
        .padding(.horizontal, 14)
        .frame(height: 48)
        .background(active ? Theme.card : Theme.field)
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(active ? Theme.accent : Color.clear, lineWidth: 1.5)
            .allowsHitTesting(false))
        .contentShape(Rectangle())
        .onTapGesture { focusedKey = f.key }
        .onSubmit {
            if let index = state.fields.firstIndex(where: { $0.key == f.key }), index + 1 < state.fields.count {
                focusedKey = state.fields[index + 1].key
            } else { submit() }
        }
    }

    private func submit() {
        var merged = values
        for f in state.fields where merged[f.key] == nil { merged[f.key] = f.initial }
        for field in state.fields where field.key == "password" || field.key == "code" {
            let value = merged[field.key] ?? ""
            if field.key == "password" && value.isEmpty { continue }
            guard CodeEntry.valid(value) else {
                error = "请输入 6 位数字验证码"
                focusedKey = field.key
                return
            }
        }
        if let err = state.onConfirm(merged) {
            error = err
            if let field = state.fields.first(where: { err.contains($0.label) ||
                ($0.numeric && err.contains("验证码")) || ($0.key == "id" && (err.contains("ID") || err.contains("收藏"))) }) {
                focusedKey = field.key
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
        .onChange(of: state.id) { _ in values = [:]; error = nil; focusedKey = nil }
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
