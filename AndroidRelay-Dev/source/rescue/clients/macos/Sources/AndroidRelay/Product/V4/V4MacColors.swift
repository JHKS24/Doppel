import AndroidRelayCore
import AppKit
import SwiftUI

enum V4MacColors {
    static func luminance(_ r: Double, _ g: Double, _ b: Double) -> Double {
        func channel(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
    }

    static func contrastWithWhite(_ r: Double, _ g: Double, _ b: Double) -> Double {
        1.05 / (luminance(r, g, b) + 0.05)
    }

    static func lightFill(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        var step = 0.0
        var fill = (r, g, b)
        while contrastWithWhite(fill.0, fill.1, fill.2) < 4.5 && step < 1 {
            step += 0.025
            fill = (r * (1 - step), g * (1 - step), b * (1 - step))
        }
        return fill
    }

    static func fill(_ accent: ProductAccentColor) -> Color {
        if accent == .blue { return Color(nsColor: RelayStatusColor.nsColor(light: 0x2160E3, dark: 0x2F6FE4)) }
        return Color(
            nsColor: NSColor(name: nil) { appearance in
                let base =
                    NSColor(accent.color).usingColorSpace(.sRGB) ?? NSColor.controlAccentColor.usingColorSpace(.sRGB)
                    ?? .systemBlue
                var resolved = base
                appearance.performAsCurrentDrawingAppearance {
                    resolved = (NSColor(accent.color).usingColorSpace(.sRGB) ?? base)
                }
                let r = Double(resolved.redComponent)
                let g = Double(resolved.greenComponent)
                let b = Double(resolved.blueComponent)
                let light = lightFill(r, g, b)
                return NSColor(srgbRed: light.0, green: light.1, blue: light.2, alpha: 1)
            })
    }
}

extension V4MacColors {
    static func onFill(_ accent: ProductAccentColor) -> Color { .white }

    static func onFillIsWhite(_ r: Double, _ g: Double, _ b: Double) -> Bool { contrastWithWhite(r, g, b) >= 4.5 }
}

extension View {
    func v4Tint(_ prefs: ProductPreferences) -> some View { tint(V4MacColors.fill(prefs.policy.accentColor)) }
}
