import AndroidRelayCore
import SwiftUI
import UniformTypeIdentifiers

extension MacFindTone {
    var title: String {
        switch self {
        case .bell: L10n.render("벨")
        case .drop: L10n.render("물방울")
        case .signal: L10n.render("신호음")
        case .whistle: L10n.render("휘파람")
        }
    }
}

struct MacFindSettings: View {
    private let prefs: ProductPreferences
    @ObservedObject private var service: ProductService

    init(root: ProductRoot) {
        prefs = root.preferences
        service = root.service
    }

    var body: some View {
        MacFindOptions(
            prefs: prefs,
            allowsLibrary:
                service.session?.channel.negotiatedCapabilities.contains(MacFindContract.capability) != false)
    }
}

struct MacFindOptions: View {
    @ObservedObject var prefs: ProductPreferences
    let allowsLibrary: Bool
    @ObservedObject private var preview = MacFindPreview.shared
    @AppStorage(MacFindPreferences.enabledKey) private var macFindEnabled = true
    @AppStorage(MacFindPreferences.soundEnabledKey) private var macFindSoundEnabled = true
    @State private var library = MacFindLibrary()
    @State private var active = false
    @State private var busy = false
    @State private var importing = false
    @State private var error: String?

    private var showsLibrary: Bool { macFindEnabled && macFindSoundEnabled && allowsLibrary }

    var body: some View {
        Section {
            Toggle(L10n.render("폰에서 찾기 허용"), isOn: $macFindEnabled).disabled(!prefs.isAuthority)
                .settingsSwitch()
            Toggle(L10n.render("소리"), isOn: $macFindSoundEnabled).disabled(!prefs.isAuthority || !macFindEnabled)
                .settingsSwitch()
            if showsLibrary {
                MacFindSoundRow(
                    library: library, playing: preview.playing != nil,
                    select: { change(.init(.select, id: $0)) },
                    listen: { preview.toggle(library.selected) { error = L10n.render("이 파일은 소리로 쓸 수 없어요") } },
                    add: {
                        preview.stop()
                        importing = true
                    },
                    remove: { change(.init(.delete, id: library.selected)) }
                )
                .disabled(!prefs.isAuthority || busy || active)
            }
        } header: {
            Text(L10n.render("폰에서 Mac 찾기"))
        } footer: {
            if showsLibrary {
                SettingsExplanation(title: "", detail: error ?? L10n.render("미리 듣기는 작게 나요. 찾을 때는 가장 크게 울려요."))
            }
        }
        .settingsSearchTarget("mac-find")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { selection in
            guard case .success(let url) = selection else { return }
            change { try MacFindSoundStore.application.prepare(url) }
        }
        .task {
            for await value in await MacFinderController.shared.changes(principal: nil) {
                guard let report = value.findReport else { continue }
                if report.library.selected != library.selected { preview.stop() }
                library = report.library
                active = report.shownToken != nil
            }
        }
        .onChange(of: macFindEnabled) { _, _ in settingsChanged() }
        .onChange(of: macFindSoundEnabled) { _, _ in settingsChanged() }
        .onChange(of: showsLibrary) { _, visible in if !visible { preview.stop() } }
        .onDisappear { preview.stop() }
    }

    private func settingsChanged() {
        error = nil
        Task { await MacFinderController.shared.preferencesChanged() }
    }

    private func change(_ input: MacFindInput) { change { input } }

    private func change(_ make: @escaping @Sendable () throws -> MacFindInput) {
        guard prefs.isAuthority, !busy, showsLibrary else { return }
        preview.stop()
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let input = try await Task.detached(operation: make).value
                guard prefs.isAuthority, showsLibrary else { return }
                _ = try await MacFinderController.shared.sound(input, principal: "", authorized: { true })
            } catch {
                self.error = L10n.render("이 파일은 소리로 쓸 수 없어요")
            }
        }
    }
}

struct MacFindSoundRow: View {
    let library: MacFindLibrary
    let playing: Bool
    let select: (String) -> Void
    let listen: () -> Void
    let add: () -> Void
    let remove: () -> Void

    private static let addTag = "add"

    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.xl) {
            Text(L10n.render("울릴 소리"))
            Spacer(minLength: 0)
            controls
        }
    }

    private var controls: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Picker(
                L10n.render("소리"),
                selection: Binding(
                    get: { library.selected }, set: { $0 == Self.addTag ? add() : select($0) })
            ) {
                ForEach(MacFindTone.allCases, id: \.self) { tone in
                    Text(tone.title).tag(tone.rawValue)
                }
                if !library.sounds.isEmpty {
                    Divider()
                    ForEach(library.sounds) { sound in
                        Text(verbatim: sound.name).tag(sound.id)
                    }
                }
                if library.sounds.count < MacFindContract.maximumSounds {
                    Divider()
                    Text(L10n.render("다른 소리 넣기")).tag(Self.addTag)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .lineLimit(1)
            .frame(maxWidth: RelayMetrics.Size.settingsExplanationMinWidth, alignment: .trailing)
            let title = playing ? L10n.render("소리 끄기") : L10n.render("미리 듣기")
            Button(action: listen) {
                Label(title, systemImage: playing ? "stop.fill" : "play.fill")
            }
            .buttonStyle(RelayActionButtonStyle(iconOnly: true))
            .help(title)
            if MacFindContract.custom(library.selected) {
                Button(action: remove) {
                    Label(L10n.render("소리 지우기"), systemImage: "trash")
                }
                .buttonStyle(RelayActionButtonStyle(iconOnly: true))
                .help(L10n.render("소리 지우기"))
            }
        }
    }
}
