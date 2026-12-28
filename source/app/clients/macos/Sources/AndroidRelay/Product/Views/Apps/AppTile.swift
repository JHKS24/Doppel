import AndroidRelayCore
import AppKit
import Combine
import SwiftUI

private enum AppTileAppearance {
    static let selectionOpacity = 0.12
    static let errorOpacity = 0.08
}

struct AppTile: View {
    let app: AndroidApplication
    let collection: ProductCollections
    let deviceID: String?
    let isFavorite: Bool
    let isSelected: Bool
    let isFocused: Bool
    let isOpening: Bool
    let showsError: Bool
    let canLaunch: Bool
    let developer: Bool
    var isConnected = true
    var failureDetail: String? = nil
    var progressDetail: String? = nil
    let select: () -> Void
    let open: () -> Void
    let toggleFavorite: () -> Void

    var body: some View {
        VStack(spacing: RelayMetrics.Spacing.m) {
            AppTileIcon(app: app, deviceID: deviceID, isConnected: isConnected, collection: collection)
                .overlay {
                    if isOpening {
                        RoundedRectangle(cornerRadius: RelayMetrics.Radius.card).fill(.regularMaterial)
                        ProgressView().controlSize(.small).accessibilityLabel(
                            progressDetail ?? L10n.render("폰에서 앱을 여는 중")
                        )
                        .help(progressDetail ?? L10n.render("폰에서 앱을 여는 중"))
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if isFavorite {
                        Image(systemName: "star.fill").font(.caption2).foregroundStyle(Color.accentColor)
                            .background(.background, in: Circle()).accessibilityLabel(L10n.render("즐겨찾기"))
                    }
                }
            Text(app.name).font(.callout).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).help(app.name)
            if showsError {
                Label(L10n.render("열지 못했어요"), systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(RelayStatusColor.danger)
                    .padding(.horizontal, RelayMetrics.Spacing.m).padding(.vertical, RelayMetrics.Spacing.xxs)
                    .background(RelayStatusColor.danger.opacity(AppTileAppearance.errorOpacity), in: Capsule())
                    .help(errorHelp)
            }
            if developer {
                Text(app.packageName).font(.caption2).lineLimit(1).foregroundStyle(.secondary).help(app.packageName)
            }
        }
        .frame(maxWidth: .infinity).frame(minHeight: RelayMetrics.Size.appTileMinimum, alignment: .top)
        .padding(RelayMetrics.Spacing.m)
        .background(
            isSelected ? Color.accentColor.opacity(AppTileAppearance.selectionOpacity) : .clear,
            in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium)
        )
        .overlay {
            RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium)
                .strokeBorder(isSelected && isFocused ? Color.accentColor : .clear, lineWidth: RelayMetrics.Spacing.xxs)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if canLaunch { open() } }
        .onTapGesture(perform: select)
        .contextMenu {
            Button(L10n.render("폰에서 열기"), action: open).disabled(!canLaunch)
            Button(favoriteTitle, action: toggleFavorite)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(app.name)
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(showsError ? errorHelp : canLaunch ? L10n.render("폰에서 열기") : "")
        .accessibilityAction { if canLaunch { open() } else { select() } }
        .accessibilityActions { if canLaunch { Button(L10n.render("폰에서 열기")) { open() } } }
        .accessibilityAction(named: Text(favoriteTitle), toggleFavorite)
    }

    private var favoriteTitle: String { isFavorite ? L10n.render("즐겨찾기 해제") : L10n.render("즐겨찾기") }
    private var errorHelp: String {
        failureDetail ?? L10n.render("폰 연결과 화면 공유 설정을 확인한 뒤 다시 열어 주세요.")
    }
    private var accessibilityValue: String {
        [
            isFavorite ? L10n.render("즐겨찾기") : nil, isOpening ? progressDetail ?? L10n.render("폰에서 앱을 여는 중") : nil,
            showsError ? L10n.render("열지 못했어요") : nil,
        ].compactMap { $0 }.joined(separator: ", ")
    }
}

private struct AppIconIdentity: Hashable {
    let deviceID: String?
    let package: String
    let revision: String?
    let isConnected: Bool
}

struct AppIconPublication: Equatable {
    let image: NSImage?
    let isReset: Bool

    init(images: [String: NSImage], package: String) {
        image = images[package]
        isReset = images.isEmpty
    }

    func retainedImage(previous: NSImage?) -> NSImage? {
        isReset ? nil : image ?? previous
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.image === rhs.image && lhs.isReset == rhs.isReset
    }
}

private struct AppTileIcon: View {
    let app: AndroidApplication
    let deviceID: String?
    let isConnected: Bool
    let collection: ProductCollections
    @State private var icon: NSImage?
    @State private var visible = false
    @State private var publication: AppIconPublication?

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                Image(systemName: "app").resizable().scaledToFit().foregroundStyle(.secondary)
                    .padding(RelayMetrics.Spacing.m)
            }
        }
        .frame(width: RelayMetrics.Size.appIcon, height: RelayMetrics.Size.appIcon)
        .accessibilityHidden(true)
        .onReceive(collection.$icons) { images in
            let next = AppIconPublication(images: images, package: app.packageName)
            guard next != publication else { return }
            publication = next
            if visible { icon = next.retainedImage(previous: icon) }
        }
        .task(
            id: AppIconIdentity(
                deviceID: deviceID, package: app.packageName, revision: app.iconRevision, isConnected: isConnected)
        ) {
            visible = true
            icon = collection.icons[app.packageName]
            guard deviceID != nil else { return }
            await collection.loadVisibleAppIcon(app.packageName)
        }
        .onDisappear {
            visible = false
            icon = nil
            publication = nil
        }
    }
}
