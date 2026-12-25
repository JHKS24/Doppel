import AndroidRelayCore
import AppKit
import SwiftUI

enum MediaCardSize: String, CaseIterable, Identifiable {
    case small, large
    var id: String { rawValue }
    var title: String { self == .small ? L10n.render("작게") : L10n.render("크게") }
}

enum MediaCardAction: Equatable {
    case toggleArtworkBackground
    case size(MediaCardSize)
    case toggleFolded
    case setHidden(Bool)
}

enum MediaCardPreference {
    static let suiteName = RelayIdentity.current.scoped("local.androidrelay.product")
    static let sizeKey = "sidebar.mediaCardSize"
    static let hiddenKey = "sidebar.mediaCardHidden"
    static let foldedKey = "sidebar.mediaCardFolded"
    static let artworkBackgroundKey = "nowPlaying.artworkBackground.v1"
    static var store: UserDefaults? { UserDefaults(suiteName: suiteName) }
    static var defaults: UserDefaults { store ?? .standard }
    static func size(_ raw: String) -> MediaCardSize { MediaCardSize(rawValue: raw) ?? .large }

    struct State: Equatable {
        var hidden = false
        var folded = false
        var size = MediaCardSize.large
        var artworkBackground = true
    }

    static func apply(_ action: MediaCardAction, to store: UserDefaults) {
        let state = State(store)
        switch action {
        case .toggleArtworkBackground: store.set(!state.artworkBackground, forKey: artworkBackgroundKey)
        case .size(let size): store.set(size.rawValue, forKey: sizeKey)
        case .toggleFolded: store.set(!state.folded, forKey: foldedKey)
        case .setHidden(let hidden): store.set(hidden, forKey: hiddenKey)
        }
    }

    static func migrateLegacyArtworkBackground(from legacy: UserDefaults, to store: UserDefaults) {
        guard store.object(forKey: artworkBackgroundKey) == nil,
            let value = legacy.object(forKey: artworkBackgroundKey) as? Bool
        else { return }
        store.set(value, forKey: artworkBackgroundKey)
    }

    static func backdrop(_ artwork: NSImage?, state: State) -> NSImage? { state.artworkBackground ? artwork : nil }
}

extension MediaCardPreference.State {
    init(_ store: UserDefaults) {
        hidden = store.bool(forKey: MediaCardPreference.hiddenKey)
        folded = store.bool(forKey: MediaCardPreference.foldedKey)
        size = MediaCardPreference.size(store.string(forKey: MediaCardPreference.sizeKey) ?? "")
        artworkBackground = store.object(forKey: MediaCardPreference.artworkBackgroundKey) as? Bool ?? true
    }
}

enum SidebarMediaSurface: Equatable {
    case none, card, folded, hiddenRow, audio

    static func showsAudioActivity(_ surface: Self, requested: Bool, failed: Bool) -> Bool {
        (surface == .folded || surface == .hiddenRow) && (requested || failed)
    }

    static func resolve(_ presentation: SidebarPlaybackPresentation, state: MediaCardPreference.State) -> Self {
        switch presentation {
        case .media: state.hidden ? .hiddenRow : state.folded ? .folded : .card
        case .audio: .audio
        case .hidden: state.hidden ? .hiddenRow : .none
        }
    }
}

struct MediaCardSettingsSection: View {
    private let store: UserDefaults
    @AppStorage private var sizeRaw: String
    @AppStorage private var hidden: Bool
    @AppStorage private var folded: Bool
    @AppStorage private var artworkBackground: Bool
    init(store: UserDefaults = MediaCardPreference.defaults) {
        self.store = store
        _sizeRaw = AppStorage(wrappedValue: MediaCardSize.large.rawValue, MediaCardPreference.sizeKey, store: store)
        _hidden = AppStorage(wrappedValue: false, MediaCardPreference.hiddenKey, store: store)
        _folded = AppStorage(wrappedValue: false, MediaCardPreference.foldedKey, store: store)
        _artworkBackground = AppStorage(wrappedValue: true, MediaCardPreference.artworkBackgroundKey, store: store)
    }
    var body: some View {
        Section(L10n.render("미디어 카드")) {
            Toggle(
                L10n.render("사이드바에 표시"),
                isOn: Binding(
                    get: { !hidden },
                    set: { MediaCardPreference.apply(.setHidden(!$0), to: store) })
            )
            .accessibilityLabel(L10n.render("사이드바에 표시"))
            Toggle(
                L10n.render("접기"),
                isOn: Binding(
                    get: { folded },
                    set: { value in
                        if value != folded { MediaCardPreference.apply(.toggleFolded, to: store) }
                    })
            ).disabled(hidden)
            Picker(
                L10n.render("크기"),
                selection: Binding(
                    get: { MediaCardPreference.size(sizeRaw) },
                    set: { MediaCardPreference.apply(.size($0), to: store) })
            ) {
                ForEach(MediaCardSize.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).frame(minHeight: RelayMetrics.Size.compactRow).disabled(hidden || folded)
            Toggle(
                L10n.render("썸네일 배경"),
                isOn: Binding(
                    get: { artworkBackground },
                    set: { on in
                        if on != artworkBackground { MediaCardPreference.apply(.toggleArtworkBackground, to: store) }
                    })
            ).accessibilityLabel(L10n.render("썸네일 배경"))
                .disabled(hidden || folded)
            Text(L10n.render("이 Mac의 사이드바에서만 숨겨요. 폰 재생은 그대로예요."))
                .font(.caption).foregroundStyle(.secondary)
        }.settingsSearchTarget("media-card")
    }
}
