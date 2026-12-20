import SwiftUI

struct InputDialogView: View {
    let state: InputDialogState
    let onClose: () -> Void

    @State private var values: [String: String] = [:]
    @State private var error: String?

    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .onTapGesture { onClose() }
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
                    VStack(alignment: .leading, spacing: 6) {
                        Text(f.label)
                            .font(.system(size: 12))
                            .foregroundColor(Theme.muted)
                        TextField(f.placeholder, text: Binding(get: {
                            values[f.key] ?? f.initial
                        }, set: { newValue in
                            values[f.key] = newValue
                            error = nil
                        }))
                        .keyboardType(f.numeric ? .numberPad : .default)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(size: 15))
                        .foregroundColor(Theme.ink)
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .background(Theme.field)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 1))
                        .cornerRadius(10)
                    }
                }
                if let e = error {
                    Text(e)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.red)
                }
                HStack(spacing: 10) {
                    Button("取消") { onClose() }
                        .buttonStyle(OutlineButtonStyle(height: 44))
                    Button(state.confirmText) {
                        var merged = values
                        for f in state.fields where merged[f.key] == nil {
                            merged[f.key] = f.initial
                        }
                        if let err = state.onConfirm(merged) {
                            error = err
                        } else {
                            onClose()
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle(height: 44))
                }
                .padding(.top, 4)
            }
            .padding(18)
            .background(Theme.card)
            .cornerRadius(18)
            .shadow(color: Color.black.opacity(0.18), radius: 24, x: 0, y: 10)
            .padding(.horizontal, 26)
        }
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
                    .font(.system(size: 13))
                    .foregroundColor(Theme.muted)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("取消") { onClose() }
                        .buttonStyle(OutlineButtonStyle(height: 44))
                    Button(state.confirmText) {
                        state.onConfirm()
                        onClose()
                    }
                    .buttonStyle(PrimaryButtonStyle(height: 44))
                }
                .padding(.top, 4)
            }
            .padding(18)
            .background(Theme.card)
            .cornerRadius(18)
            .shadow(color: Color.black.opacity(0.18), radius: 24, x: 0, y: 10)
            .padding(.horizontal, 26)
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
                    .buttonStyle(PrimaryButtonStyle(height: 44))
            }
            .padding(18)
            .background(Theme.card)
            .cornerRadius(18)
            .shadow(color: Color.black.opacity(0.18), radius: 24, x: 0, y: 10)
            .padding(.horizontal, 26)
        }
    }
}
