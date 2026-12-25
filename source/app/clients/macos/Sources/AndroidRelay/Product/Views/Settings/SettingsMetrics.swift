import Foundation

extension RelayMetrics.Size {
    static let settingsWindowMinWidth: CGFloat = 760
    static let settingsWindowIdealWidth: CGFloat = 860
    static let settingsWindowMinHeight: CGFloat = 560
    static let settingsWindowIdealHeight: CGFloat = 680
    static let settingsSidebarIdealWidth: CGFloat = 240
    static let settingsSidebarMaxWidth: CGFloat = 320
    static let settingsSectionTitle: CGFloat = 16
    static let settingsExplanationMinWidth: CGFloat = 220
    static let settingsSheetMinWidth: CGFloat = 570
    static let settingsSheetIdealWidth: CGFloat = 640
    static let settingsSheetMinHeight: CGFloat = 480
    static let settingsSheetIdealHeight: CGFloat = 620
}

enum SettingsTiming {
    static let diagnosticsRefreshSeconds: TimeInterval = 5
    static let findPhoneExpiryGraceSeconds: TimeInterval = 0.2
}

enum SettingsControlChoices {
    static let sensitivityStep = 0.05
    static func clipboardRetention(including current: Int) -> [Int] {
        ClipboardRetentionChoices.choices(including: current)
    }
}
