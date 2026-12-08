import AppKit
import SwiftUI

enum RelayStatusColor {
  static let success = dynamic(light: 0x16794A, dark: 0x57D392)
  static let warning = dynamic(light: 0x9D5A00, dark: 0xF0B75A)
  static let danger = dynamic(light: 0xC62828, dark: 0xFF8A80)

  static func nsColor(light: Int, dark: Int) -> NSColor {
    NSColor(name: nil) { appearance in
      let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
      return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
        blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
  }

  private static func dynamic(light: Int, dark: Int) -> Color { Color(nsColor: nsColor(light: light, dark: dark)) }

  static let values: [(light: Int, dark: Int)] = [(0x16794A, 0x57D392), (0x9D5A00, 0xF0B75A), (0xC62828, 0xFF8A80)]
}
