import SwiftUI

/// The look of the app: the hub's dark colours (hub/internal/web/static/tokens.css), and the JetBrains Mono font that
/// the desktop app uses. The colours of text meet a contrast of 4.5:1 on `background` and `card`.
enum Look {
    static let background = Color(hex: 0x0D121C)
    static let card = Color(hex: 0x151C2A)
    static let terminal = Color(hex: 0x0D1117)
    static let text = Color(hex: 0xE8EDF6)
    static let muted = Color(hex: 0x9BA7BC)
    static let accent = Color(hex: 0x8F96FF)
    static let onAccent = Color(hex: 0x0D121C)
    static let working = accent
    static let good = Color(hex: 0x4ADE80)
    static let waiting = Color(hex: 0xFBBF24)
    static let blocked = Color(hex: 0xFB923C)
    static let bad = Color(hex: 0xF87171)
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255, opacity: 1)
    }
}

extension Font {
    /// JetBrains Mono at a size that follows the text size of the device. The app carries the files that the hub has.
    static func hub(_ style: Font.TextStyle, bold: Bool = false) -> Font {
        let size: CGFloat
        switch style {
        case .largeTitle: size = 28
        case .title: size = 24
        case .title2: size = 21
        case .title3: size = 19
        case .headline, .body: size = 17
        case .callout: size = 16
        case .subheadline: size = 15
        case .footnote: size = 14
        default: size = 13
        }
        let name = bold || style == .headline ? "JetBrainsMonoNF-Bold" : "JetBrainsMonoNF-Regular"
        return .custom(name, size: size, relativeTo: style)
    }
}
