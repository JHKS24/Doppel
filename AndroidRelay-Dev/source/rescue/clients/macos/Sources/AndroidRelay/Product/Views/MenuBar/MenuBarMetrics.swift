import AndroidRelayCore
import CoreGraphics
import Foundation

extension RelayMetrics.Size {
    static let menuPopoverKorean: CGFloat = 360
    static let menuPopoverEnglish: CGFloat = 420
    static let menuPopoverInitialHeight: CGFloat = 480
    static let menuPopoverFallbackHeight: CGFloat = 640
    static let menuNotificationMinimumHeight: CGFloat = 36
    static let menuConnectionDot: CGFloat = 6
    static let menuStatusBadge: CGFloat = 4
    static let menuFocusStroke: CGFloat = 1.5
    static let menuLine: CGFloat = 36
    static let menuInset: CGFloat = RelayMetrics.Spacing.l
}

enum MenuBarPolicy {
    static let recentLimit = 2
    static let feedbackDuration: Duration = .seconds(4)

    static func preferredWidth(language: AppLanguage) -> CGFloat {
        language == .english ? RelayMetrics.Size.menuPopoverEnglish : RelayMetrics.Size.menuPopoverKorean
    }
}
