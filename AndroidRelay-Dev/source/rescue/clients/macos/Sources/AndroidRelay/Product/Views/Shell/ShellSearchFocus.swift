import AppKit

@MainActor enum ShellSearchFocus {
    static func focus() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        if let item = window.toolbar?.items.compactMap({ $0 as? NSSearchToolbarItem }).first(where: { $0.isEnabled }) {
            item.beginSearchInteraction()
            return
        }
        let roots =
            [window.contentView].compactMap { $0 }
            + (window.toolbar?.items.compactMap(\.view) ?? [])
        if let field = roots.lazy.compactMap(searchField).first {
            window.makeFirstResponder(field)
            field.selectText(nil)
        }
    }
    private static func searchField(in view: NSView) -> NSSearchField? {
        guard !view.isHiddenOrHasHiddenAncestor else { return nil }
        if let field = view as? NSSearchField, field.isEnabled { return field }
        return view.subviews.lazy.compactMap(searchField).first
    }
}
