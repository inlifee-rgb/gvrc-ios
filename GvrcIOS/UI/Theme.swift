import SwiftUI
import UIKit

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha
        )
    }
}

/// 网易 UU 远控同款浅色规范（与 Windows / Android 端 GVRC 保持同一套配色）。
enum Theme {
    static let accent = Color(hex: 0x2E7CF6)
    static let accentSoft = Color(hex: 0xEAF2FF)
    static let accentDisabled = Color(hex: 0xA9C8F8)
    static let ink = Color(hex: 0x171A20)
    static let muted = Color(hex: 0x8C93A0)
    static let border = Color(hex: 0xEDF0F5)
    static let bg = Color(hex: 0xF4F6FA)
    static let card = Color.white
    static let field = Color(hex: 0xEEF0F4)
    static let green = Color(hex: 0x22C55E)
    static let greenSoft = Color(hex: 0xE9F9EF)
    static let greenText = Color(hex: 0x16A34A)
    static let red = Color(hex: 0xF04438)
    static let redSoft = Color(hex: 0xFEECEB)
    static let amber = Color(hex: 0xF59E0B)
    static let amberSoft = Color(hex: 0xFEF4E2)
    static let chevron = Color(hex: 0xC8CDD6)
    static let placeholder = Color(hex: 0xA0A6B1)
    static let tabIdle = Color(hex: 0x9AA1AD)
    static let toolbarBg = Color(hex: 0x151921)
    static let toolbarSub = Color(hex: 0xB8C0CC)
}
