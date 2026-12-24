import AppKit
import SwiftUI

@MainActor enum ChoicePopUpMenu {
    struct Choice {
        let title: String
        let checked: Bool
        let run: @MainActor () -> Void
    }

    @MainActor private final class Item: NSMenuItem {
        var run: (@MainActor () -> Void)?
        @objc func runChoice(_ sender: Any?) { run?() }
    }

    static func menu(_ choices: [Choice]) -> NSMenu {
        let menu = NSMenu()
        for choice in choices {
            let item = Item(title: choice.title, action: #selector(Item.runChoice(_:)), keyEquivalent: "")
            item.target = item
            item.run = choice.run
            item.state = choice.checked ? NSControl.StateValue.on : .off
            menu.addItem(item)
        }
        return menu
    }

    static func popUp(_ choices: [Choice]) {
        let mouse = [.leftMouseDown, .leftMouseUp].contains(NSApp.currentEvent?.type)
        let window = mouse ? nil : NSApp.keyWindow?.frame
        menu(choices).popUp(
            positioning: nil, at: window.map { NSPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation, in: nil)
    }
}
