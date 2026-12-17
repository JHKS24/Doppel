import CoreGraphics

enum RelayMetrics {
    enum Spacing {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 6
        static let m: CGFloat = 8
        static let l: CGFloat = 12
        static let xl: CGFloat = 16
        static let xxl: CGFloat = 20
        static let xxxl: CGFloat = 24
    }

    enum Radius {
        static let small: CGFloat = 6
        static let medium: CGFloat = 8
        static let large: CGFloat = 10
        static let card: CGFloat = 12
        static let panel: CGFloat = 16
    }

    enum Size {
        static let compactRow: CGFloat = 28
        static let control: CGFloat = 32
        static let largeRow: CGFloat = 40
        static let iconSmall: CGFloat = 16
        static let iconMedium: CGFloat = 20
        static let iconLarge: CGFloat = 24
        static let avatar: CGFloat = 32
        static let thumbnail: CGFloat = 48
        static let sidebarMinWidth: CGFloat = 220
        static let inspectorMinWidth: CGFloat = 300
    }
}
