import AndroidRelayCore
import AppKit
import SwiftUI

extension SidebarNowPlaying {
    static func make(
        collection: ProductCollections, service: ProductService, audio: AudioSharingController,
        phoneControl: PhoneControlCoordinator, controls: RelayControlSurfaceModel, preferences: ProductPreferences,
        toggleAudio: @escaping () -> Void
    ) -> Self {
        SidebarNowPlaying(
            collection: collection, service: service, audio: audio, phoneControl: phoneControl,
            controls: controls, toggleAudio: toggleAudio,
            audioMode: preferences.policy.audioCaptureMode, canChangeAudio: preferences.isAuthority,
            selectAudio: preferences.setAudioCaptureMode)
    }
}

extension ProductRoot {
    func nowPlayingCard() -> SidebarNowPlaying {
        .make(
            collection: collections, service: service, audio: audio, phoneControl: phoneControl,
            controls: uiControls.controls, preferences: preferences, toggleAudio: toggleAudio)
    }
}

struct SidebarNowPlaying: View {
    @ObservedObject var collection: ProductCollections
    @ObservedObject var service: ProductService
    @ObservedObject var audio: AudioSharingController
    @ObservedObject var phoneControl: PhoneControlCoordinator
    let controls: RelayControlSurfaceModel
    let toggleAudio: () -> Void
    var audioMode: AudioCaptureMode = .compatible
    var canChangeAudio = false
    var selectAudio: (AudioCaptureMode) -> Void = { _ in }
    @StateObject private var output = MacMediaOutputController()
    @State private var showsPlayer = false
    @State private var showsOutput = false
    @AppStorage(MediaCardPreference.foldedKey, store: MediaCardPreference.store) private var folded = false
    @AppStorage(MediaCardPreference.sizeKey, store: MediaCardPreference.store) private var sizeRaw = MediaCardSize.large
        .rawValue
    @AppStorage(MediaCardPreference.hiddenKey, store: MediaCardPreference.store) private var hidden = false
    @AppStorage(MediaCardPreference.artworkBackgroundKey, store: MediaCardPreference.store) private
        var artworkBackground = true
    private var cardSize: MediaCardSize { MediaCardPreference.size(sizeRaw) }
    private var isLarge: Bool { cardSize == .large }
    private var cardState: MediaCardPreference.State {
        .init(hidden: hidden, folded: folded, size: cardSize, artworkBackground: artworkBackground)
    }
    private func cardAction(_ action: MediaCardAction) {
        MediaCardPreference.apply(action, to: MediaCardPreference.defaults)
    }

    var body: some View {
        let item = collection.nowPlayingMedia
        let presentation = SidebarPlaybackPresentation.resolve(
            hasMedia: item != nil,
            notificationsAllowed: service.allows(.notifications), audioRequested: audio.isRequested,
            audioFailed: audioFailed)
        let surface = SidebarMediaSurface.resolve(presentation, state: cardState)
        let activity = SidebarMediaSurface.showsAudioActivity(
            surface, requested: audio.isRequested, failed: audioFailed)
        switch surface {
        case .card, .folded:
            if let item { mediaSection(item, activity: activity) }
        case .hiddenRow: hiddenCardRow(item, activity: activity)
        case .audio:
            VStack(spacing: RelayMetrics.Spacing.xs) {
                if hidden { hiddenCardRow(item, activity: false) }
                audioOnlyRow.task { await output.refresh() }
            }
        case .none: EmptyView()
        }
    }
    private func hiddenCardRow(_ item: ProductMedia?, activity: Bool) -> some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            MediaCardHiddenRow(title: item?.playbackTitle ?? L10n.render("미디어 카드")) {
                settingsMenu(light: false)
            }
            if activity {
                audioActivityRow.padding(.horizontal, 2 * RelayMetrics.Spacing.l)
            }
        }
        .contextMenu { Button(L10n.render("Mac에서 카드 보기")) { cardAction(.setHidden(false)) } }
        .onAppear(perform: migrateArtworkBackground)
    }
    private var audioActivityRow: some View {
        SidebarAudioActivityRow(
            title: audio.reconnectingTitle ?? SidebarPlaybackPresentation.destinationTitle(audio.state),
            failed: audioFailed
        ) {
            audioControls
        }
    }
    private func migrateArtworkBackground() {
        MediaCardPreference.migrateLegacyArtworkBackground(from: .standard, to: MediaCardPreference.defaults)
    }
    private func settingsMenu(light: Bool) -> some View {
        PlaybackSettingsMenu(
            label: L10n.render("재생 카드 설정"), light: light, card: cardState,
            audioMode: audio.effectiveCaptureMode(audioMode),
            canChangeAudio: canChangeAudio, cardAction: cardAction, selectAudio: selectAudio,
            audio: PlaybackAudioMenuAction(
                requested: audio.isRequested,
                enabled: SidebarPlaybackPresentation.canToggleAudio(
                    requested: audio.isRequested,
                    screenAllowed: service.allows(.screen), routeAvailable: service.playbackRoute != nil),
                toggle: toggleAudio)
        )
        .frame(width: MediaCardLayout.accessoryWidth, height: MediaCardLayout.menuHeight)
    }
    private func mediaSection(_ item: ProductMedia, activity: Bool) -> some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            if folded {
                chrome(
                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                        foldedRow(item)
                        if activity { audioActivityRow }
                    })
            } else {
                mediaCard(item)
                if audioFailed {
                    HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.xs) {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary).accessibilityHidden(
                            true)
                        Text(audio.failureDetail).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(2)
                        Button(L10n.render("출력 및 설정")) { showsOutput = true }.buttonStyle(RelayActionButtonStyle())
                    }.padding(.horizontal, RelayMetrics.Spacing.l)
                }
            }
            commandFeedback(for: item).padding(.horizontal, RelayMetrics.Spacing.l)
        }
        .onAppear(perform: migrateArtworkBackground)
        .contextMenu {
            Button(L10n.render("재생 정보 보기")) { showsPlayer = true }
            Button(item.playing ? L10n.render("일시 정지") : L10n.render("재생")) {
                collection.beginMediaAction(item.playing ? "pause" : "play", id: item.id)
            }.disabled(!canPerform(item.playing ? "pause" : "play", item: item))
            Button(L10n.render("다음 곡")) { collection.beginMediaAction("next", id: item.id) }
                .disabled(!canPerform("next", item: item))
            Button(L10n.render("출력 및 설정")) { showsOutput = true }.disabled(folded)
            Button(folded ? L10n.render("펼치기") : L10n.render("접기")) { cardAction(.toggleFolded) }
            Button(isLarge ? L10n.render("작게 보기") : L10n.render("크게 보기")) {
                cardAction(.size(isLarge ? .small : .large))
            }.disabled(folded)
            Button(L10n.render("Mac에서 카드 숨기기")) { cardAction(.setHidden(true)) }
            if MediaSessionChooser.offers(collection.visibleMedia) {
                Menu(L10n.render("플레이어 선택")) {
                    ForEach(collection.visibleMedia) { session in
                        Button {
                            collection.selectMedia(id: session.id)
                        } label: {
                            if session.id == item.id {
                                Label(MediaSessionChooser.title(session), systemImage: "checkmark")
                            } else {
                                Text(MediaSessionChooser.title(session))
                            }
                        }
                    }
                }
            }
        }
        .popover(isPresented: $showsPlayer) { fullPlayer(item) }
        .task(id: item.artworkKey) { await collection.loadMediaArtwork(item) }
        .task { await output.refresh() }
    }
    private func chrome<Content: View>(_ content: Content) -> some View {
        content.padding(RelayMetrics.Spacing.l)
            .background(
                Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.card)
            )
            .padding(RelayMetrics.Spacing.l)
    }
    @ViewBuilder private func commandFeedback(for item: ProductMedia) -> some View {
        if collection.pendingMediaActions.contains(item.id) {
            HStack(spacing: RelayMetrics.Spacing.xs) {
                ProgressView().controlSize(.mini)
                Text(L10n.render("미디어 상태 확인 중")).font(.caption).foregroundStyle(.secondary)
            }
        }
        if let notice = collection.mediaCommandNotice(for: item.id) {
            Text(notice).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button(L10n.render("닫기")) { collection.dismissMediaCommandNotice(id: item.id) }.buttonStyle(
                RelayActionButtonStyle())
        }
    }
    private var audioFailed: Bool { if case .failed = audio.state { true } else { false } }
    private var canStartAudio: Bool {
        SidebarPlaybackPresentation.canToggleAudio(
            requested: false, screenAllowed: service.allows(.screen),
            routeAvailable: service.playbackRoute != nil)
    }

    private func staleIcon() -> some View {
        let stale = MediaStalePresentation.line(collection.mediaReadFailure)
        return Image(systemName: "exclamationmark.circle").font(.caption).foregroundStyle(.secondary)
            .help(stale).accessibilityLabel(stale)
    }
    private func mediaCard(_ item: ProductMedia) -> some View {
        MediaCardView(
            item: item, title: item.playbackTitle,
            artwork: MediaCardPreference.backdrop(collection.mediaArtwork(for: item), state: cardState),
            stale: collection.mediaIsStale, staleLine: MediaStalePresentation.line(collection.mediaReadFailure),
            controllable: service.allows(.notifications), large: isLarge,
            position: { collection.mediaPosition(item) },
            perform: { collection.beginMediaAction($0, id: item.id) },
            seek: { collection.beginMediaSeek(id: item.id, positionMilliseconds: $0) },
            hide: { cardAction(.setHidden(true)) }, showsOutput: $showsOutput,
            settings: { settingsMenu(light: true) }
        ) {
            outputPopover
        }
        .padding(.vertical, RelayMetrics.Spacing.m)
    }
    private func foldedRow(_ item: ProductMedia) -> some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Button {
                showsPlayer.toggle()
            } label: {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    artwork(item, edge: RelayMetrics.Size.avatar)
                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                        HStack(spacing: RelayMetrics.Spacing.xs) {
                            Text(item.playbackTitle).font(.callout.weight(.medium)).lineLimit(1)
                            if collection.mediaIsStale { staleIcon() }
                        }
                        if !item.artist.isEmpty {
                            Text(item.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(L10n.render("재생 정보 보기")).accessibilityHint(L10n.render("재생 정보 보기"))
            mediaButton(item.playing ? "pause" : "play", item: item)
            settingsMenu(light: false)
            foldButton
        }
    }
    private var foldButton: some View {
        let label = folded ? L10n.render("펼치기") : L10n.render("접기")
        return Button {
            cardAction(.toggleFolded)
        } label: {
            RelayDisclosureChevron(open: !folded)
                .frame(width: RelayMetrics.Size.iconLarge, height: RelayMetrics.Size.compactRow).contentShape(
                    Rectangle())
        }.buttonStyle(PlaybackControlStyle()).accessibilityLabel(label).help(label)
    }

    private var outputPopover: some View {
        MediaOutputPopover(
            service: service, audio: audio, output: output,
            audioMode: audioMode, canChangeAudio: canChangeAudio, selectAudio: selectAudio,
            toggleAudio: toggleAudio, phoneControl: phoneControl, controls: controls)
    }

    private var audioOnlyRow: some View {
        chrome(
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Image(systemName: audioFailed ? "exclamationmark.triangle" : "macbook.and.iphone")
                        .foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(L10n.render("폰 소리")).font(.callout.weight(.medium)).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    audioControls
                    Button {
                        showsOutput.toggle()
                    } label: {
                        Image(systemName: "speaker.wave.2")
                    }
                    .buttonStyle(.plain).accessibilityLabel(L10n.render("출력 및 설정"))
                    .help(L10n.render("출력 및 설정"))
                    .popover(isPresented: $showsOutput) { outputPopover }
                }
                if audioFailed {
                    Text(audio.failureDetail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            })
    }

    private var audioControls: some View {
        SidebarAudioControls(
            requested: audio.isRequested, failed: audioFailed, canRetry: canStartAudio,
            stop: { audio.stop() },
            retry: {
                audio.stop()
                toggleAudio()
            })
    }
    private var destinationMenu: some View {
        Menu {
            Button(SidebarPlaybackPresentation.audioActionTitle(requested: audio.isRequested), action: toggleAudio)
                .disabled(
                    !SidebarPlaybackPresentation.canToggleAudio(
                        requested: audio.isRequested,
                        screenAllowed: service.allows(.screen), routeAvailable: service.playbackRoute != nil))
            Divider()
            Picker(
                L10n.render("소리 가져오기 방식"),
                selection: Binding(
                    get: { audio.effectiveCaptureMode(audioMode) },
                    set: { mode in
                        if canChangeAudio { selectAudio(mode) }
                    })
            ) {
                Text(L10n.render("앱 재생 소리")).tag(AudioCaptureMode.compatible)
                Text(L10n.render("폰 전체 소리")).tag(AudioCaptureMode.systemOutput)
            }.pickerStyle(.inline).disabled(!canChangeAudio)
        } label: {
            Text(audio.reconnectingTitle ?? SidebarPlaybackPresentation.destinationTitle(audio.state))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(L10n.render("재생 위치 선택"))
        .help(L10n.render("재생 위치 선택"))
    }
    private var macOutputSelection: Binding<String> {
        Binding(
            get: { output.selectedID ?? "" },
            set: { id in
                guard let device = output.devices.first(where: { $0.id == id }) else { return }
                Task { await output.select(device) }
            })
    }
    private var macOutputMenu: some View {
        let name = L10n.render("Mac 출력 장치")
        return Menu {
            Picker(name, selection: macOutputSelection) {
                ForEach(output.devices) { Text($0.name).tag($0.id) }
            }.pickerStyle(.inline).labelsHidden()
        } label: {
            Label(output.selectedName ?? name, systemImage: output.isSelecting ? "clock" : "hifispeaker")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
        .disabled(output.isSelecting || output.isChangingVolume || output.devices.isEmpty)
        .accessibilityLabel(name).accessibilityValue(output.selectedName ?? "")
        .help(L10n.render("Mac의 기본 소리 출력 장치를 바꿔요."))
    }
    @ViewBuilder private var macOutputFailure: some View {
        if let failure = output.failure {
            Text(failure.message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Button(L10n.render("닫기")) { output.dismissFailure() }.buttonStyle(RelayActionButtonStyle())
        }
    }

    private func artwork(_ item: ProductMedia, edge: CGFloat) -> some View {
        Group {
            if let image = collection.mediaArtwork(for: item) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note").font(.title2).foregroundStyle(.secondary)
            }
        }
        .frame(width: edge, height: edge)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.small))
        .clipShape(RoundedRectangle(cornerRadius: RelayMetrics.Radius.small)).accessibilityHidden(true)
    }

    private func fullPlayer(_ item: ProductMedia) -> some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
            HStack(spacing: RelayMetrics.Spacing.m) {
                if MediaSessionChooser.offers(collection.visibleMedia) {
                    Picker(
                        L10n.render("플레이어 선택"),
                        selection: Binding(
                            get: { item.id },
                            set: { collection.selectMedia(id: $0) })
                    ) {
                        ForEach(collection.visibleMedia) { session in
                            Text(MediaSessionChooser.title(session)).tag(session.id)
                        }
                    }
                }
                Spacer(minLength: 0)
                Button {
                    showsPlayer = false
                } label: {
                    Image(systemName: "xmark").font(.body.weight(.semibold))
                        .frame(width: RelayMetrics.Size.control, height: RelayMetrics.Size.control).contentShape(
                            Rectangle())
                }.buttonStyle(PlaybackControlStyle()).keyboardShortcut(.cancelAction)
                    .accessibilityLabel(L10n.render("닫기")).help(L10n.render("닫기"))
            }
            HStack(spacing: RelayMetrics.Spacing.xl) {
                artwork(item, edge: RelayMetrics.Size.mediaPopoverArtwork)
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    Text(item.playbackTitle).font(.headline).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if !item.artist.isEmpty { Text(item.artist).foregroundStyle(.secondary).lineLimit(1) }
                    if let app = item.playbackAppDetail {
                        Text(app).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if collection.mediaIsStale {
                Label(MediaStalePresentation.line(collection.mediaReadFailure), systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            commandFeedback(for: item)
            if item.hasPlaybackTime {
                NativeMediaTimeline(
                    trackKey: item.trackKey, duration: Double(item.durationMilliseconds ?? 0),
                    playing: item.playing && !collection.mediaIsStale,
                    canSeek: service.allows(.notifications) && item.actions & 256 != 0,
                    compact: false, advancesDuringSeek: true, accessibilityLabel: L10n.render("재생 위치"),
                    position: { collection.mediaPosition(item) },
                    beginSeek: { collection.beginMediaSeek(id: item.id, positionMilliseconds: $0) }
                )
                .frame(height: RelayMetrics.Size.mediaPopoverTimeline)
            }
            HStack(spacing: RelayMetrics.Spacing.xxxl) {
                Spacer()
                mediaButton("previous", item: item, edge: RelayMetrics.Size.mediaPopoverControl)
                mediaButton(
                    item.playing ? "pause" : "play", item: item, edge: RelayMetrics.Size.mediaPopoverControl,
                    font: .title2)
                mediaButton("next", item: item, edge: RelayMetrics.Size.mediaPopoverControl)
                Spacer()
            }
            Divider()
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Image(systemName: "speaker.wave.2").foregroundStyle(.secondary).accessibilityHidden(true)
                    destinationMenu
                    Spacer(minLength: 0)
                    audioControls
                }
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Image(systemName: "hifispeaker").foregroundStyle(.secondary).accessibilityHidden(true)
                    macOutputMenu
                    Spacer(minLength: 0)
                }
                macOutputFailure
                if audioFailed {
                    Text(audio.failureDetail)
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(RelayMetrics.Spacing.xxl)
        .frame(
            minWidth: RelayMetrics.Size.mediaPopoverMinimum, idealWidth: RelayMetrics.Size.mediaPopoverIdeal,
            maxWidth: RelayMetrics.Size.mediaPopoverMaximum)
    }
    private func canPerform(_ action: String, item: ProductMedia) -> Bool {
        service.allows(.notifications) && MediaActionMask.permits(action, actions: item.actions)
    }
    private func mediaButton(
        _ action: String, item: ProductMedia, edge: CGFloat = RelayMetrics.Size.iconLarge,
        font: Font = .body
    ) -> some View {
        let icon =
            action == "previous"
            ? "backward.end.fill"
            : action == "next" ? "forward.end.fill" : action == "pause" ? "pause.fill" : "play.fill"
        let label =
            action == "previous"
            ? L10n.render("이전 곡")
            : action == "next" ? L10n.render("다음 곡") : action == "pause" ? L10n.render("일시 정지") : L10n.render("재생")
        return Button {
            collection.beginMediaAction(action, id: item.id)
        } label: {
            Image(systemName: icon).font(font.weight(.semibold))
                .frame(width: edge, height: edge == RelayMetrics.Size.iconLarge ? RelayMetrics.Size.compactRow : edge)
                .background(
                    Color.accentColor.opacity(collection.pendingMediaActions.contains(item.id) ? 0.15 : 0),
                    in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.small)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(PlaybackControlStyle()).disabled(!canPerform(action, item: item))
        .accessibilityLabel(label).help(label)
    }
}

enum MediaCardControl: CaseIterable, Equatable {
    case previous, back10, playPause, forward10, next
}

enum MediaCardControls {
    static let seekStepMilliseconds: Int64 = 10_000
    private static let seekAction: Int64 = 256

    static func isAvailable(
        _ control: MediaCardControl, actions: Int64, playing: Bool, duration: Int64?,
        allowed: Bool
    ) -> Bool {
        guard allowed else { return false }
        switch control {
        case .previous: return actions & 16 != 0
        case .next: return actions & 32 != 0
        case .playPause: return MediaActionMask.permits(playing ? "pause" : "play", actions: actions)
        case .back10, .forward10: return actions & seekAction != 0
        }
    }

    static func seekTarget(position: Double, delta: Int64, duration: Int64?) -> Int64 {
        let base = position.isFinite ? Int64(max(0, min(position, Double(Int64.max / 2))).rounded()) : 0
        let raw = base + delta
        let upper = (duration ?? 0) > 0 ? duration! : Int64.max
        return min(max(0, raw), upper)
    }
}

enum MediaCardLayout {
    static let barHeight = RelayMetrics.Size.fileCompactTimelineSlider
    static let controlRowHeight: CGFloat = 30
    static let controlRowTop = barHeight + RelayMetrics.Spacing.xxs
    static let timesHeight: CGFloat = 14
    static let timelineHeight = controlRowTop + controlRowHeight + RelayMetrics.Spacing.xxs + timesHeight
    static let horizontalPadding = RelayMetrics.Spacing.l
    static let verticalPadding = RelayMetrics.Spacing.m
    static let buttonWidth: CGFloat = 24, mainButtonWidth: CGFloat = 30, accessoryWidth: CGFloat = 22
    static let menuHeight: CGFloat = 18
    static let controlRowMinimumWidth = 4 * buttonWidth + mainButtonWidth + RelayMetrics.Spacing.xs + 2 * accessoryWidth
    static let largeAspect: CGFloat = 16.0 / 9.0

    static func height(width: CGFloat, content: CGFloat, large: Bool) -> CGFloat {
        large ? max(content, (width / largeAspect).rounded(.up)) : content
    }

    struct Frame: Layout {
        let large: Bool
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            guard let content = subviews.first else { return .zero }
            let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? content.sizeThatFits(.unspecified).width
            let fitted = content.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            return CGSize(width: width, height: MediaCardLayout.height(width: width, content: fitted, large: large))
        }
        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
        }
    }
}

struct MediaCardHiddenRow<Settings: View>: View {
    let title: String
    @ViewBuilder let settings: () -> Settings
    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.xs) {
            Image(systemName: "music.note").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(L10n.render("이 Mac의 사이드바에서만 숨겨요. 폰 재생은 그대로예요."))
            settings()
        }
        .padding(.horizontal, 2 * RelayMetrics.Spacing.l)
        .padding(.vertical, RelayMetrics.Spacing.xs)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.render("Mac에서 숨긴 재생 카드"))
    }
}

struct MediaCardView<Settings: View, Output: View>: View {
    let item: ProductMedia
    let title: String
    let artwork: NSImage?
    let stale: Bool
    let staleLine: String
    let controllable: Bool
    let large: Bool
    let position: @MainActor () -> Double
    let perform: (String) -> Void
    let seek: @MainActor (Int64) -> Task<Void, Never>
    let hide: () -> Void
    @Binding var showsOutput: Bool
    @ViewBuilder let settings: () -> Settings
    @ViewBuilder let output: () -> Output

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: RelayMetrics.Radius.card) }

    var body: some View {
        MediaCardLayout.Frame(large: large) { content }
            .background { backdrop }
            .clipShape(shape)
            .accessibilityElement(children: .contain)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: RelayMetrics.Spacing.xs) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                    if !item.artist.isEmpty {
                        Text(item.artist).font(.caption2).opacity(0.8).lineLimit(1).truncationMode(.tail)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if stale {
                    Image(systemName: "exclamationmark.circle").font(.caption).help(staleLine).accessibilityLabel(
                        staleLine)
                }
                settings()
            }
            Spacer(minLength: RelayMetrics.Spacing.xs)
            ZStack(alignment: .top) {
                NativeMediaTimeline(
                    trackKey: item.trackKey, duration: Double(item.durationMilliseconds ?? 0),
                    playing: item.playing && !stale, canSeek: controllable && item.actions & 256 != 0,
                    compact: true, advancesDuringSeek: true, timesAtBottom: true,
                    accessibilityLabel: L10n.render("재생 위치"),
                    position: position, beginSeek: seek
                )
                .frame(height: MediaCardLayout.timelineHeight)
                HStack(spacing: 0) {
                    ForEach(Array(MediaCardControl.allCases.enumerated()), id: \.offset) { index, control in
                        if index > 0 { Spacer(minLength: 0) }
                        button(control)
                    }
                    Spacer(minLength: RelayMetrics.Spacing.xs)
                    let outputLabel = L10n.render("출력 및 설정")
                    Button {
                        showsOutput.toggle()
                    } label: {
                        glyph("speaker.wave.2.fill", size: 12, width: MediaCardLayout.accessoryWidth, height: 26)
                    }
                    .buttonStyle(PlaybackControlStyle()).accessibilityLabel(outputLabel).help(outputLabel)
                    .popover(isPresented: $showsOutput) { output() }
                    let hideLabel = L10n.render("Mac에서 카드 숨기기")
                    Button(action: hide) { glyph("xmark", size: 11, width: MediaCardLayout.accessoryWidth, height: 26) }
                        .buttonStyle(PlaybackControlStyle()).accessibilityLabel(hideLabel)
                        .help(hideLabel + ". " + L10n.render("이 Mac의 사이드바에서만 숨겨요. 폰 재생은 그대로예요."))
                }
                .frame(height: MediaCardLayout.controlRowHeight)
                .padding(.top, MediaCardLayout.controlRowTop)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, MediaCardLayout.horizontalPadding)
        .padding(.vertical, MediaCardLayout.verticalPadding)
    }

    private func glyph(_ name: String, size: CGFloat, width: CGFloat, height: CGFloat) -> some View {
        Image(systemName: name).font(.system(size: size, weight: .semibold))
            .frame(width: width, height: height).contentShape(Rectangle())
    }

    private var backdrop: some View {
        ZStack {
            if let artwork {
                Image(nsImage: artwork).resizable().scaledToFill()
            } else {
                LinearGradient(colors: [Color(white: 0.28), Color(white: 0.14)], startPoint: .top, endPoint: .bottom)
                Image(systemName: "music.note").font(.system(size: RelayMetrics.Size.symbolHero)).foregroundStyle(
                    .white.opacity(0.18))
            }
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.55), location: 0), .init(color: .black.opacity(0.3), location: 0.4),
                    .init(color: .black.opacity(0.8), location: 1),
                ], startPoint: .top, endPoint: .bottom)
        }.clipped().accessibilityHidden(true)
    }

    private func button(_ control: MediaCardControl) -> some View {
        let spec: (icon: String, label: String) =
            switch control {
            case .previous: ("backward.end.fill", L10n.render("이전 곡"))
            case .back10: ("gobackward.10", L10n.render("10초 뒤로"))
            case .playPause: item.playing ? ("pause.fill", L10n.render("일시 정지")) : ("play.fill", L10n.render("재생"))
            case .forward10: ("goforward.10", L10n.render("10초 앞으로"))
            case .next: ("forward.end.fill", L10n.render("다음 곡"))
            }
        let enabled = MediaCardControls.isAvailable(
            control, actions: item.actions, playing: item.playing,
            duration: item.durationMilliseconds, allowed: controllable)
        let main = control == .playPause
        return Button {
            activate(control)
        } label: {
            glyph(
                spec.icon, size: main ? 18 : 13,
                width: main ? MediaCardLayout.mainButtonWidth : MediaCardLayout.buttonWidth,
                height: main ? MediaCardLayout.controlRowHeight : 26)
        }
        .buttonStyle(PlaybackControlStyle()).disabled(!enabled)
        .accessibilityLabel(spec.label).help(spec.label)
    }

    private func activate(_ control: MediaCardControl) {
        switch control {
        case .previous: perform("previous")
        case .next: perform("next")
        case .playPause: perform(item.playing ? "pause" : "play")
        case .back10, .forward10:
            let delta =
                control == .back10 ? -MediaCardControls.seekStepMilliseconds : MediaCardControls.seekStepMilliseconds
            _ = seek(
                MediaCardControls.seekTarget(position: position(), delta: delta, duration: item.durationMilliseconds))
        }
    }
}

extension ProductMedia {
    var hasPlaybackTime: Bool { positionMilliseconds != nil || (durationMilliseconds ?? 0) > 0 }

    var playbackTitle: String {
        if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return title }
        let app = appName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return app.isEmpty ? L10n.render("미디어") : app
    }

    var playbackAppDetail: String? {
        guard let app = appName?.trimmingCharacters(in: .whitespacesAndNewlines), !app.isEmpty,
            app != playbackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        else { return nil }
        return app
    }
}

enum MediaSessionChooser {
    static func offers(_ visible: [ProductMedia]) -> Bool { visible.count > 1 }
    static func title(_ item: ProductMedia) -> String {
        let app = item.appName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let source = app.isEmpty ? item.packageName : app
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? source : source + ", " + title
    }
}

enum SidebarPlaybackPresentation: Equatable {
    case hidden, media, audio

    static func resolve(hasMedia: Bool, notificationsAllowed: Bool, audioRequested: Bool, audioFailed: Bool = false)
        -> Self
    {
        if hasMedia && notificationsAllowed { return .media }
        if audioRequested || audioFailed { return .audio }
        return .hidden
    }

    static func canToggleAudio(requested: Bool, screenAllowed: Bool, routeAvailable: Bool) -> Bool {
        requested || (screenAllowed && routeAvailable)
    }

    static func audioActionTitle(requested: Bool) -> String {
        L10n.render(requested ? "오디오 공유 끄기" : "이 Mac에서 듣기")
    }

    static func destinationTitle(_ state: AudioSharingController.State) -> String {
        switch state {
        case .sharing: L10n.render("이 Mac")
        case .connecting: L10n.render("폰 오디오를 준비하는 중이에요")
        case .failed: L10n.render("폰 오디오를 받을 수 없어요")
        case .off: L10n.render("폰")
        }
    }
}

private struct PlaybackControlStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(!isEnabled ? 0.35 : configuration.isPressed ? 0.6 : 1)
    }
}
