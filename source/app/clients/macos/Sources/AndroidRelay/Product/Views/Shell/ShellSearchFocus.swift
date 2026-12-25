import AppKit

@MainActor enum ShellSearchFocus {
    static func focus() -> Bool {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return false }
        if let item = window.toolbar?.items.compactMap({ $0 as? NSSearchToolbarItem }).first(where: { $0.isEnabled }) {
            item.beginSearchInteraction()
            return true
        }
        let roots =
            [window.contentView].compactMap { $0 }
            + (window.toolbar?.items.compactMap(\.view) ?? [])
        guard let field = roots.lazy.compactMap(searchField).first else { return false }
        window.makeFirstResponder(field)
        field.selectText(nil)
        return true
    }
    private static func searchField(in view: NSView) -> NSSearchField? {
        guard !view.isHiddenOrHasHiddenAncestor else { return nil }
        if let field = view as? NSSearchField, field.isEnabled { return field }
        return view.subviews.lazy.compactMap(searchField).first
    }
}
