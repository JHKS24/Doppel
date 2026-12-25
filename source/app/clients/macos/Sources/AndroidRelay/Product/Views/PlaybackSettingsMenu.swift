import AndroidRelayCore
import AppKit
import SwiftUI

struct PlaybackAudioMenuAction {
    let requested: Bool
    let enabled: Bool
    let toggle: () -> Void
}

struct PlaybackSettingsMenu: NSViewRepresentable {
    var label: String
    var light: Bool
    var card: MediaCardPreference.State
    var audioMode: AudioCaptureMode
    var canChangeAudio: Bool
    var cardAction: (MediaCardAction) -> Void
    var selectAudio: (AudioCaptureMode) -> Void
    var audio: PlaybackAudioMenuAction? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.imagePosition = .imageOnly
        (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        button.menu = context.coordinator.menu
        context.coordinator.rebuild()
        updateNSView(button, context: context)
        return button
    }
    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.configuration = self
        guard !context.coordinator.tracking else { return }
        button.contentTintColor = light ? .white.withAlphaComponent(0.75) : .secondaryLabelColor
        button.setAccessibilityLabel(label)
        button.toolTip = label
    }
    @MainActor final class Coordinator: NSObject, NSMenuDelegate {
        var configuration: PlaybackSettingsMenu
        let menu = NSMenu()
        private(set) var tracking = false
        private var cardActions: [MediaCardAction] = []
        init(_ configuration: PlaybackSettingsMenu) {
            self.configuration = configuration
            super.init()
            menu.autoenablesItems = false
            menu.delegate = self
        }
        func menuNeedsUpdate(_ menu: NSMenu) { if !tracking { rebuild() } }
        func menuWillOpen(_ menu: NSMenu) { tracking = true }
        func menuDidClose(_ menu: NSMenu) { tracking = false }
        func rebuild() {
            guard !tracking else { return }
            menu.removeAllItems()
            let title = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            title.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: configuration.label)
            menu.addItem(title)
            let card = configuration.card
            cardActions = []
            addCardItem(L10n.render("썸네일 배경"), .toggleArtworkBackground, on: card.artworkBackground)
            let size = NSMenuItem(title: L10n.render("크기"), action: nil, keyEquivalent: "")
            size.isEnabled = false
            menu.addItem(size)
            for choice in MediaCardSize.allCases {
                addCardItem(choice.title, .size(choice), on: card.size == choice, indentation: 1)
            }
            addCardItem(card.folded ? L10n.render("펼치기") : L10n.render("접기"), .toggleFolded)
            addCardItem(
                card.hidden ? L10n.render("Mac에서 카드 보기") : L10n.render("Mac에서 카드 숨기기"),
                .setHidden(!card.hidden))
            menu.addItem(.separator())
            if let action = configuration.audio {
                let item = NSMenuItem(
                    title: SidebarPlaybackPresentation.audioActionTitle(requested: action.requested),
                    action: #selector(toggleAudio(_:)), keyEquivalent: "")
                item.target = self
                item.isEnabled = action.enabled
                menu.addItem(item)
            }
            let audio = NSMenuItem(title: L10n.render("소리 가져오기 방식"), action: nil, keyEquivalent: "")
            audio.isEnabled = false
            menu.addItem(audio)
            for mode in AudioCaptureMode.allCases {
                let item = NSMenuItem(title: mode.title, action: #selector(selectAudio(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = mode.rawValue
                item.state = configuration.audioMode == mode ? .on : .off
                item.isEnabled = configuration.canChangeAudio
                item.indentationLevel = 1
                menu.addItem(item)
            }
        }
        private func addCardItem(_ title: String, _ action: MediaCardAction, on: Bool? = nil, indentation: Int = 0) {
            let item = NSMenuItem(title: title, action: #selector(performCardAction(_:)), keyEquivalent: "")
            item.target = self
            item.tag = cardActions.count
            item.indentationLevel = indentation
            if let on { item.state = on ? .on : .off }
            cardActions.append(action)
            menu.addItem(item)
        }
        @objc func performCardAction(_ sender: NSMenuItem) {
            guard cardActions.indices.contains(sender.tag) else { return }
            configuration.cardAction(cardActions[sender.tag])
        }
        @objc func selectAudio(_ sender: NSMenuItem) {
            guard configuration.canChangeAudio, let raw = sender.representedObject as? String,
                let mode = AudioCaptureMode(rawValue: raw)
            else { return }
            configuration.selectAudio(mode)
        }
        @objc func toggleAudio(_ sender: NSMenuItem) {
            guard let action = configuration.audio, action.enabled else { return }
            action.toggle()
        }
    }
}
