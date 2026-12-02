import SwiftUI
import UIKit

/// The Toneflix look shared by every screen: the cyan of the logo, the gold of its backgrounds, and warm neutrals.
/// Each color has a light and a dark value, matching the Android app.
enum Theme {
    static let cyan = Color(rgb: 0x00AFFF)
    static let cyanLight = Color(rgb: 0x00EAFF)
    static let gold = Color(rgb: 0xF6C101)
    static let goldDeep = Color(rgb: 0xBB8C01)

    /// The gold behind the connected device.
    static let hero = LinearGradient(colors: [gold, goldDeep], startPoint: .topLeading, endPoint: .bottomTrailing)

    /// Text and icons on the gold hero.
    static let onHero = Color(rgb: 0x2A1E00)

    static let accent = dynamic(light: 0x0086C9, dark: 0x3CC8FF)
    static let background = dynamic(light: 0xFFFBF2, dark: 0x13120F)
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x1E1C18)
    static let surfaceVariant = dynamic(light: 0xF1ECE0, dark: 0x2E2B24)
    static let onSurfaceVariant = dynamic(light: 0x5E5A50, dark: 0xB1AB9C)
    static let outline = dynamic(light: 0xE2DCCD, dark: 0x3B3830)
    /// The cyan chip behind tile icons.
    static let tint = dynamic(light: 0xD9F3FF, dark: 0x003B55)
    static let onTint = dynamic(light: 0x004C70, dark: 0xC4EDFF)
    static let ok = dynamic(light: 0x0B7A4B, dark: 0x4FD39A)
    static let warn = dynamic(light: 0x9A5B00, dark: 0xFFC46B)
    /// The cyan cards that ask the user to allow something.
    static let setup = dynamic(light: 0xE3F6FF, dark: 0x0F2C3B)
    static let onSetup = dynamic(light: 0x00466A, dark: 0xC4EDFF)
    static let deviceBody = Color(rgb: 0x0B1428)
    static let deviceScreen = dynamic(light: 0xD9F3FF, dark: 0xC4EDFF)
    static let deviceBase = dynamic(light: 0x26355A, dark: 0x3A4B75)

    static let radius: CGFloat = 22
    static let radiusLarge: CGFloat = 28
    static let radiusSmall: CGFloat = 14
    static let gutter: CGFloat = 16

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

extension Color {
    init(rgb: UInt32) {
        self.init(uiColor: UIColor(hex: rgb))
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension View {
    /// The rounded surface most sections sit on.
    func card(padding: CGFloat = 16, radius: CGFloat = Theme.radius) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}
