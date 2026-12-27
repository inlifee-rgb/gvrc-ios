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

/// 无限猫远程 InfinityCat · UI v2（与 Windows / Android 端 v2 同一套配色：背景 #F4F3F8、墨色 #17171F、主色 #5530CE）。
enum Theme {
    static let accent = Color(hex: 0x5530CE)
    static let accentSoft = Color(hex: 0xF1EDFF)
    static let accentLine = Color(hex: 0xDCD3FF)
    static let accentDisabled = Color(hex: 0xB9A8EE)
    static let ink = Color(hex: 0x17171F)
    static let ink2 = Color(hex: 0x4A4A5A)
    static let muted = Color(hex: 0x8B8A99)
    static let faint = Color(hex: 0xB4B3C0)
    static let border = Color(hex: 0xECEAF2)
    static let line2 = Color(hex: 0xF3F2F7)
    static let bg = Color(hex: 0xF4F3F8)
    static let card = Color.white
    static let field = Color(hex: 0xF2F1F7)
    static let green = Color(hex: 0x22C55E)
    static let greenSoft = Color(hex: 0xE8F7EE)
    static let greenText = Color(hex: 0x16A34A)
    static let red = Color(hex: 0xDC3B3B)
    static let redSoft = Color(hex: 0xFDEEEE)
    static let amber = Color(hex: 0xF59E0B)
    static let amberText = Color(hex: 0xD97706)
    static let amberSoft = Color(hex: 0xFEF4E2)
    static let chevron = Color(hex: 0xC5C4D0)
    static let placeholder = Color(hex: 0xB4B3C0)
    static let tabIdle = Color(hex: 0x9C9BAA)
    static let toolbarBg = Color(hex: 0x151921)
    static let toolbarSub = Color(hex: 0xB8C0CC)
}
