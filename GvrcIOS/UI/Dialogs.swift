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
                    VStack(alignment: .leading, spacing: 7) {
                        Text(f.label)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(Theme.ink2)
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
                        .padding(.horizontal, 14)
                        .frame(height: 48)
                        .background(Theme.field)
                        .cornerRadius(12)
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
