import SwiftUI

extension FileBrowserGridLayout {
    static func items(columns: Int) -> [GridItem] {
        Array(
            repeating: GridItem(.flexible(minimum: minimumTileWidth, maximum: maximumTileWidth), spacing: spacing),
            count: columns)
    }
}

struct FileBrowserKeyboard<ID: Hashable>: ViewModifier {
    @Binding var selection: FileSelectionState<ID>
    let ordered: [ID]
    let columns: Int
    let isGrid: Bool
    let proxy: ScrollViewProxy
    var order: FileSelectionOrder<ID>? = nil

    func body(content: Content) -> some View {
        content
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { key in
                guard key.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
                let direction: FileSelectionDirection
                switch key.key {
                case .upArrow: direction = .up
                case .downArrow: direction = .down
                case .leftArrow where isGrid: direction = .left
                case .rightArrow where isGrid: direction = .right
                default: return .ignored
                }
                if let id = selection.move(
                    direction, order: order ?? FileSelectionOrder(ordered), columns: columns,
                    extending: key.modifiers.contains(.shift))
                {
                    proxy.scrollTo(id)
                }
                return .handled
            }
    }
}

struct FileItemFocusRing: ViewModifier {
    let active: Bool
    var onAccent = false

    func body(content: Content) -> some View {
        content.overlay {
            RoundedRectangle(cornerRadius: RelayMetrics.Radius.small).inset(by: 3)
                .strokeBorder(
                    active ? (onAccent ? Color.white : Color.accentColor) : .clear,
                    style: StrokeStyle(lineWidth: 2, dash: [4, 2])
                )
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}
