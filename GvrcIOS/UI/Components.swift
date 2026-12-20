import SwiftUI

struct Pill: View {
    let text: String
    let fg: Color
    let bg: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(fg)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(bg)
            .cornerRadius(6)
    }
}

struct PageHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(Theme.ink)
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundColor(Theme.muted)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CardBackground: ViewModifier {
    var radius: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .background(Theme.card)
            .cornerRadius(radius)
            .overlay(RoundedRectangle(cornerRadius: radius).stroke(Theme.border, lineWidth: 1))
    }
}

extension View {
    func card(radius: CGFloat = 16) -> some View {
        modifier(CardBackground(radius: radius))
    }
}

struct EmptyCard: View {
    let title: String
    let desc: String
    var actionText: String? = nil
    var onAction: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle().fill(Theme.accentSoft).frame(width: 58, height: 58)
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 24))
                    .foregroundColor(Theme.accent)
            }
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(Theme.ink)
                .padding(.top, 14)
            Text(desc)
                .font(.system(size: 12))
                .foregroundColor(Theme.muted)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .padding(.top, 6)
            if let actionText = actionText, let onAction = onAction {
                Button(actionText, action: onAction)
                    .buttonStyle(PrimaryButtonStyle(height: 40, fillWidth: false))
                    .padding(.top, 16)
            }
        }
        .padding(.vertical, 30)
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity)
        .card()
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = 48
    var fillWidth: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, fillWidth ? 0 : 18)
            .frame(maxWidth: fillWidth ? .infinity : nil)
            .frame(height: height)
            .background(Theme.accent.opacity(configuration.isPressed ? 0.85 : 1))
            .cornerRadius(12)
    }
}

struct OutlineButtonStyle: ButtonStyle {
    var height: CGFloat = 46

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundColor(Theme.accent)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(Theme.card)
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border, lineWidth: 1))
            .cornerRadius(12)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct FormField: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    var numeric: Bool = false
    var limit: Int? = nil
    var filter: ((String) -> String)? = nil
    var onChange: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 12))
                .foregroundColor(Theme.muted)
            TextField(placeholder, text: Binding(get: { text }, set: { raw in
                var v = filter?(raw) ?? raw
                if let limit = limit, v.count > limit { v = String(v.prefix(limit)) }
                text = v
                onChange?()
            }))
            .keyboardType(numeric ? .numberPad : .default)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .font(.system(size: 15))
            .foregroundColor(Theme.ink)
            .padding(.horizontal, 12)
            .frame(height: 46)
            .background(Theme.field)
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border, lineWidth: 1))
            .cornerRadius(12)
        }
    }
}

struct IconBox: View {
    let systemName: String
    var size: CGFloat = 44
    var iconSize: CGFloat = 22
    var bg: Color = Theme.accentSoft
    var fg: Color = Theme.accent
    var radius: CGFloat = 12

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: radius).fill(bg).frame(width: size, height: size)
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundColor(fg)
        }
    }
}
