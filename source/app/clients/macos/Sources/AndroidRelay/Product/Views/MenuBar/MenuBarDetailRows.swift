import AndroidRelayCore
import SwiftUI

struct MenuBarNotificationRow: View {
    let item: AndroidNotificationSnapshot
    let preview: MenuBarNotificationPreview
    let collection: ProductCollections
    var identityEpoch = 0

    private struct IconIdentity: Hashable {
        let device: Int
        let package: String
        let profile: String?
        let current: Bool?
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
            MenuBarNotificationIcon(item: item, collection: collection)
                .id(
                    IconIdentity(
                        device: identityEpoch, package: item.packageName,
                        profile: item.sourceProfileID, current: item.sourceIsCurrentProfile)
                )
                .relayOnFirstLine(.callout)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                Text(preview.appName).font(.callout.weight(.semibold)).lineLimit(1)
                if let title = preview.title { Text(title).font(.callout).lineLimit(1) }
                if let body = preview.body {
                    Text(body).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(RelayFormat.listDate(Date(timeIntervalSince1970: Double(item.postedAtEpochMilliseconds) / 1_000)))
                .font(.caption2).foregroundStyle(.secondary).fixedSize()
        }
        .padding(.horizontal, RelayMetrics.Size.menuInset).padding(.vertical, RelayMetrics.Spacing.m)
        .frame(maxWidth: .infinity, minHeight: RelayMetrics.Size.menuNotificationMinimumHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct MenuBarPlayerRow: View {
    let item: ProductMedia
    @ObservedObject var collection: ProductCollections
    @ObservedObject var service: ProductService
    @ObservedObject var audio: AudioSharingController
    var focus: FocusState<MenuBarFocus?>.Binding
    let failure: String?

    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Group {
                if let image = collection.mediaArtwork(for: item) {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "music.note").frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.quaternary)
                }
            }.frame(width: RelayMetrics.Size.avatar, height: RelayMetrics.Size.avatar).clipShape(
                RoundedRectangle(cornerRadius: RelayMetrics.Radius.small)
            ).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                Text(verbatim: title)
                    .font(.callout.weight(.semibold)).lineLimit(2).help(title)
                Text(state)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .help(failure ?? state)
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: .zero) {
                ForEach(presentation.controls, id: \.focus) { control($0) }
            }
        }
        .padding(.horizontal, RelayMetrics.Size.menuInset).padding(.vertical, RelayMetrics.Spacing.m)
        .background(MenuBarSurface.fill, in: MenuBarSurface.shape)
        .task(id: item.artworkKey) { await collection.loadMediaArtwork(item) }
    }

    private var title: String { item.title.isEmpty ? item.appName ?? L10n.render("미디어") : item.title }

    private var state: String {
        if failure != nil { return L10n.render("폰 플레이어에서 눌러 주세요") }
        if collection.mediaIsStale { return MediaStalePresentation.line(collection.mediaReadFailure) }
        if !item.playing { return L10n.render("일시 정지됨") }
        return audio.reconnectingTitle
            ?? (audio.state == .sharing ? L10n.render("Mac에서 재생 중") : L10n.render("폰에서 재생 중"))
    }

    private var presentation: MenuBarPlayerPresentation {
        MenuBarPlayerPresentation(
            item: item, allowed: service.allows(.notifications),
            stale: collection.mediaIsStale, pending: collection.pendingMediaActions.contains(item.id))
    }

    private func control(_ control: MenuBarMediaControl) -> some View {
        Button {
            Task { await collection.mediaAction(control.action, id: item.id) }
        } label: {
            Image(systemName: control.symbol).font(.callout).frame(
                width: RelayMetrics.Size.compactRow, height: RelayMetrics.Size.compactRow)
        }
        .buttonStyle(MenuBarButtonStyle())
        .disabled(!presentation.isEnabled(control))
        .menuBarFocus(focus, equals: control.focus)
        .accessibilityLabel(control.title).help(control.title)
    }
}
