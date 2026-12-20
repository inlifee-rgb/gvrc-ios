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

/// 与 Windows / Android 端 GVRC 主界面同一套蓝白浅色配色。
enum Theme {
    static let accent = Color(hex: 0x2E6BE6)
    static let accentSoft = Color(hex: 0xE8F1FF)
    static let ink = Color(hex: 0x1D2129)
    static let muted = Color(hex: 0x86909C)
    static let border = Color(hex: 0xE2E6EE)
    static let bg = Color(hex: 0xF2F5FB)
    static let card = Color.white
    static let field = Color(hex: 0xF5F7FA)
    static let green = Color(hex: 0x12A150)
    static let greenSoft = Color(hex: 0xE6F7EE)
    static let red = Color(hex: 0xE5484D)
    static let redSoft = Color(hex: 0xFDECEC)
    static let amber = Color(hex: 0xD97706)
    static let amberSoft = Color(hex: 0xFEF3E2)
    static let chevron = Color(hex: 0xC0C6D0)
    static let placeholder = Color(hex: 0xB4BAC5)
    static let toolbarBg = Color(hex: 0x151921)
    static let toolbarSub = Color(hex: 0xB8C0CC)
}
