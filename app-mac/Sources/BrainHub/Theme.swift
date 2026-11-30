import AppKit
import SwiftUI

/// The shared look (docs/design.md): JetBrains Mono for the app text, the session list's attention colour, and how
/// ended sessions fade. build-app.sh bundles the font; without it SwiftUI falls back to the system font.
extension Font {
    static let appFamily = "JetBrainsMono Nerd Font"
    static func app(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .custom(appFamily, size: size).weight(weight) }
    static let appBody = app(13)
    static let appCaption = app(11)
    static let appCaption2 = app(10)
}

/// A hub token (hub/internal/web/static/tokens.css) as a colour that follows the light or dark appearance.
private func token(_ light: UInt32, _ dark: UInt32) -> Color {
    func ns(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 0xff) / 255, green: CGFloat(v >> 8 & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }
    return Color(nsColor: NSColor(name: nil) { a in a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? ns(dark) : ns(light) })
}

/// The status colours of the hub's pages, so the Mac app, the web and the phone apps show one visual language.
enum SessionStyle {
    /// --acc: the selection bar, a working dot and the context bar.
    static let accent = token(0x4f46e5, 0x8f96ff)
    /// --ok: an idle dot.
    static let ok = token(0x15803d, 0x4ade80)
    /// --warn: context from 75 % and quota marks.
    static let warn = token(0xb45309, 0xfbbf24)
    /// --bad: context from 85 % and errors.
    static let bad = token(0xc2261b, 0xf87171)
    /// --st-blocked: the machine shows a prompt the hub cannot answer.
    static let blocked = token(0xc2410c, 0xfb923c)
    /// "Finished its turn" or waiting for you: the dot and the title, never the row background (--st-waiting).
    static let attention = warn
    /// --st-failed: the slow red pulse of a session that waits for you.
    static let needsYou = bad
    static let endedOpacity = 0.55
    /// A row moving to its new place in the list: short and calm; none with Reduce Motion.
    static var move: Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeInOut(duration: 0.2)
    }
}
