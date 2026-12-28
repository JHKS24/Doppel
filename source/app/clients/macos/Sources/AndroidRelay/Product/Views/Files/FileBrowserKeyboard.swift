import SwiftUI

extension FileBrowserGridLayout {
    static func items(columns: Int) -> [GridItem] {
        Array(
            repeating: GridItem(.flexible(minimum: minimumTileWidth, maximum: maximumTileWidth), spacing: spacing),
            count: columns)
    }
}

@MainActor final class FileBrowserKeyHandler {
    typealias Press = @MainActor (KeyEquivalent, EventModifiers) -> KeyPress.Result
    private var current: Press = { _, _ in .ignored }

    func bind<ID: Hashable>(
        selection: Kept<FileSelectionState<ID>>, order: FileSelectionOrder<ID>, gridColumns: Int?,
        scroll: @escaping (ID) -> Void, open: @escaping (ID) -> Void, preview: @escaping (ID) -> Void,
        cancelSelectAll: (() -> Void)? = nil, selectAll: (() -> Void)? = nil
    ) -> Press {
        current = { key, modifiers in
            if key == .return || key == .space {
                let state = selection.wrappedValue
                let focused = state.focused.flatMap {
                    state.selected.contains($0) && order.positions[$0] != nil ? $0 : nil
                }
                if let id = focused ?? order.ids.first(where: state.selected.contains) {
                    if key == .return { open(id) } else { preview(id) }
                }
                return .handled
            }
            if key == "a" {
                guard modifiers.contains(.command) else { return .ignored }
                if let selectAll { selectAll() } else { selection.wrappedValue.selectAll(order.ids) }
                return .handled
            }
            guard modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
            let direction: FileSelectionDirection
            switch key {
            case .upArrow: direction = .up
            case .downArrow: direction = .down
            case .leftArrow where gridColumns != nil: direction = .left
            case .rightArrow where gridColumns != nil: direction = .right
            default: return .ignored
            }
            let previous = selection.wrappedValue
            var next = previous
            let id = next.move(
                direction, order: order, columns: gridColumns ?? 1, extending: modifiers.contains(.shift))
            if next != previous {
                cancelSelectAll?()
                selection.wrappedValue = next
            }
            if let id {
                scroll(id)
            }
            return .handled
        }
        return { [self] in current($0, $1) }
    }
}

struct FileBrowserKeyboard<ID: Hashable>: ViewModifier {
    let selection: Kept<FileSelectionState<ID>>
    let order: FileSelectionOrder<ID>
    let gridColumns: Int?
    let proxy: ScrollViewProxy
    let open: (ID) -> Void
    let preview: (ID) -> Void
    var cancelSelectAll: (() -> Void)? = nil
    var selectAll: (() -> Void)? = nil
    @State private var keys = FileBrowserKeyHandler()

    func body(content: Content) -> some View {
        let press = keys.bind(
            selection: selection, order: order, gridColumns: gridColumns,
            scroll: { [proxy] in proxy.scrollTo($0) }, open: open, preview: preview,
            cancelSelectAll: cancelSelectAll, selectAll: selectAll)
        return
            content
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { press($0.key, $0.modifiers) }
            .onKeyPress(.return) { press(.return, []) }
            .onKeyPress(.space) { press(.space, []) }
            .onKeyPress(characters: CharacterSet(charactersIn: "a")) { press("a", $0.modifiers) }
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
