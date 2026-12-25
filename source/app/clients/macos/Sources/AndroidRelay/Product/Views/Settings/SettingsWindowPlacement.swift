import CoreGraphics
import Foundation

enum SettingsWindowPlacement {
    static let savedFrameKey = "ui.settings.windowFrame"
    static let settleTime: TimeInterval = 1

    static func recentresOnResize(userPlaced: Bool, settlingUntil: Date?, now: Date) -> Bool {
        guard !userPlaced, let settlingUntil else { return false }
        return now < settlingUntil
    }

    static func frame(size: CGSize, saved: CGRect?, anchor: CGRect?, screens: [CGRect]) -> CGRect? {
        guard let fallback = screens.first else { return nil }
        if let saved, let screen = screen(for: saved, in: screens) { return clamp(saved, into: screen) }
        return centered(size, in: anchor.flatMap { screen(for: $0, in: screens) } ?? fallback)
    }

    static func centered(_ size: CGSize, in screen: CGRect) -> CGRect {
        let width = min(size.width, screen.width)
        let height = min(size.height, screen.height)
        return CGRect(
            x: (screen.midX - width / 2).rounded(), y: (screen.minY + (screen.height - height) * 2 / 3).rounded(),
            width: width, height: height)
    }

    static func clamp(_ frame: CGRect, into screen: CGRect) -> CGRect {
        let width = min(frame.width, screen.width)
        let height = min(frame.height, screen.height)
        return CGRect(
            x: min(max(frame.minX, screen.minX), screen.maxX - width),
            y: min(max(frame.minY, screen.minY), screen.maxY - height), width: width, height: height)
    }

    static func screen(for frame: CGRect, in screens: [CGRect]) -> CGRect? {
        let covering = screens.map { ($0, $0.intersection(frame)) }.filter { !$0.1.isNull }
        return covering.max { $0.1.width * $0.1.height < $1.1.width * $1.1.height }?.0
    }

    static func saved(in defaults: UserDefaults) -> CGRect? {
        guard let text = defaults.string(forKey: savedFrameKey) else { return nil }
        let frame = NSRectFromString(text)
        return frame.width > 0 && frame.height > 0 ? frame : nil
    }

    static func save(_ frame: CGRect, in defaults: UserDefaults) {
        defaults.set(NSStringFromRect(frame), forKey: savedFrameKey)
    }
}
