import Foundation

public enum ProductAccentColor: String, Codable, CaseIterable, Sendable {
    case system, blue, purple, pink, red, orange, green, teal, graphite
    public var title: String {
        switch self {
        case .system: L10n.render("시스템 설정")
        case .blue: L10n.render("파랑")
        case .purple: L10n.render("보라")
        case .pink: L10n.render("분홍")
        case .red: L10n.render("빨강")
        case .orange: L10n.render("주황")
        case .green: L10n.render("초록")
        case .teal: L10n.render("청록")
        case .graphite: L10n.render("회색")
        }
    }

    public func rgb(dark: Bool) -> UInt32? {
        switch self {
        case .system: nil
        case .blue: dark ? 0x78A6FF : 0x2160E3
        case .purple: dark ? 0xA78BFA : 0x6D28D9
        case .pink: dark ? 0xF472B6 : 0xC2185B
        case .red: dark ? 0xFF8A80 : 0xC62828
        case .orange: dark ? 0xFB923C : 0xC2410C
        case .green: dark ? 0x57D392 : 0x1B7F4B
        case .teal: dark ? 0x2DD4BF : 0x0F766E
        case .graphite: dark ? 0xB4BDCB : 0x4B5563
        }
    }

    public static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let x = luminance(a)
        let y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    private static func luminance(_ rgb: UInt32) -> Double {
        func channel(_ shift: UInt32) -> Double {
            let c = Double((rgb >> shift) & 0xFF) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }

    public static func onAccent(_ accent: UInt32) -> UInt32 {
        contrast(0xFFFFFF, accent) >= 3 ? 0xFFFFFF : 0x171B22
    }
}
