import SwiftUI

extension RelayMetrics.Size {
    static let appTileMinimum: CGFloat = 112
    static let appTileMaximum: CGFloat = 150
    static let appIcon: CGFloat = 52
}

enum AppGridLayout {
    static let spacing = RelayMetrics.Spacing.xl
    static let columns = [
        GridItem(
            .adaptive(
                minimum: RelayMetrics.Size.appTileMinimum,
                maximum: RelayMetrics.Size.appTileMaximum), spacing: spacing, alignment: .top)
    ]

    static func columnCount(width: CGFloat) -> Int {
        max(1, Int((max(0, width) + spacing) / (RelayMetrics.Size.appTileMinimum + spacing)))
    }
}

extension RelayFormat {
    static func appCount(_ count: Int) -> String {
        let style: IntegerFormatStyle<Int> = cached("apps.count") { .number.locale($0) }
        return count.formatted(style)
    }
}
