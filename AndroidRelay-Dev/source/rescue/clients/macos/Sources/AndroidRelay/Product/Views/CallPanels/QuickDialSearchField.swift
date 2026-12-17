import AndroidRelayCore
import AppKit
import SwiftUI

struct QuickDialSearchField: NSViewRepresentable {
    @Binding var text: String
    var focusRevision: Int
    var move: (Int) -> Void
    var submit: (Bool) -> Void
    var close: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSTextField {
        let field = FocusedDialField()
        field.isBordered = false
        field.drawsBackground = false
        field.font = .preferredFont(forTextStyle: .title2)
        field.placeholderString = L10n.render("이름 또는 전화번호")
        field.setAccessibilityLabel(L10n.render("이름 또는 전화번호"))
        field.delegate = context.coordinator
        return field
    }
    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        field.placeholderString = L10n.render("이름 또는 전화번호")
        if context.coordinator.focusRevision != focusRevision {
            context.coordinator.focusRevision = focusRevision
            DispatchQueue.main.async { [weak field] in
                guard let field, let window = field.window else { return }
                window.makeFirstResponder(field)
            }
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: QuickDialSearchField
        var focusRevision = -1
        init(_ parent: QuickDialSearchField) { self.parent = parent }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.move(-1)
            case #selector(NSResponder.moveDown(_:)): parent.move(1)
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                parent.submit(NSApp.currentEvent?.modifierFlags.contains(.command) == true)
            case #selector(NSResponder.cancelOperation(_:)): parent.close()
            default: return false
            }
            return true
        }
    }
}

@MainActor private final class FocusedDialField: NSTextField {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { window.makeFirstResponder(self) }
    }
}
