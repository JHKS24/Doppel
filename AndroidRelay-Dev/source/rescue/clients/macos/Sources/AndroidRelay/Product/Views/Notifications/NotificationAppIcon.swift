import AndroidRelayCore
import AppKit
import Combine
import SwiftUI

extension AndroidNotificationSnapshot {
    var isSeparateProfileSource: Bool {
        sourceIsCurrentProfile == false || (sourceProfileID != nil && sourceIsCurrentProfile != true)
    }
}

struct NotificationAppIcon: View {
    let source: NotificationSource
    let collection: ProductCollections
    let edge: CGFloat
    let loadOnDemand: Bool
    let missing: Binding<Bool>?

    init(
        item: AndroidNotificationSnapshot, collection: ProductCollections, edge: CGFloat, missing: Binding<Bool>? = nil
    ) {
        source = NotificationSource(item)
        self.collection = collection
        self.edge = edge
        self.missing = missing
        loadOnDemand = false
    }

    init(source: NotificationSource, collection: ProductCollections, edge: CGFloat) {
        self.source = source
        self.collection = collection
        self.edge = edge
        missing = nil
        loadOnDemand = true
    }

    static func placeholder(edge: CGFloat, package: String = "") -> some View {
        Image(systemName: NotificationSource.isWebApp(package) ? "globe" : "square.grid.2x2.fill").resizable()
            .scaledToFit().foregroundStyle(.secondary)
            .padding(RelayMetrics.Spacing.xs).frame(width: edge, height: edge)
    }

    var body: some View {
        NotificationSourceIcon(icon: self)
            .id([
                collection.notificationDeviceID, source.sourceProfileID, source.sourceIsCurrentProfile.map(String.init),
                source.packageName,
            ])
    }
}

@MainActor final class NotificationSourceIconObservation: ObservableObject {
    @Published private(set) var image: NSImage?
    private let item: NotificationSource
    private let collection: ProductCollections
    private var token: Token
    private var observation: AnyCancellable?

    private struct Token: Equatable {
        let device: String?
        let revision: UInt64
        let iconRevision: String?
    }

    struct Request: Equatable {
        let device: String?
        let revision: String?
        let digest: String?
    }

    @Published private(set) var request: Request?

    init(item: NotificationSource, collection: ProductCollections, loadOnDemand: Bool) {
        self.item = item
        self.collection = collection
        token = Self.token(collection, item: item)
        image = collection.notificationImage(item)
        if loadOnDemand {
            collection.applicationAccess.combineLatest(
                collection.$applicationReadRevision, collection.notificationCustomizations.$revision
            )
            .map { [weak collection] access, _, _ -> Request? in
                let digest = collection?.customization(for: item).iconDigest
                guard access.isConnected, let device = access.deviceID else {
                    return digest.map { Request(device: access.deviceID, revision: nil, digest: $0) }
                }
                return Request(
                    device: device, revision: collection?.iconRevision(item.iconID ?? item.packageName), digest: digest)
            }
            .removeDuplicates().assign(to: &$request)
        }
        let store = collection.notificationCustomizations
        observation = Publishers.Merge3(
            collection.$icons.map { _ in () }, collection.$sourceIcons.map { _ in () }, store.$revision.map { _ in () }
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] in self?.refresh() }
    }

    private static func token(_ collection: ProductCollections, item: NotificationSource) -> Token {
        Token(
            device: collection.notificationDeviceID, revision: collection.notificationCustomizations.revision,
            iconRevision: item.iconID.map(collection.iconRevision))
    }

    private func refresh() {
        let current = Self.token(collection, item: item)
        let next = collection.notificationImage(item)
        defer { token = current }
        if let next {
            if image !== next { image = next }
        } else if current != token, image != nil {
            image = nil
        }
    }
}

private struct NotificationSourceIcon: View {
    let icon: NotificationAppIcon
    @StateObject private var model: NotificationSourceIconObservation

    init(icon: NotificationAppIcon) {
        self.icon = icon
        _model = StateObject(
            wrappedValue: NotificationSourceIconObservation(
                item: icon.source,
                collection: icon.collection, loadOnDemand: icon.loadOnDemand))
    }

    var body: some View {
        Group {
            if let image = model.image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                NotificationAppIcon.placeholder(edge: icon.edge, package: icon.source.packageName)
            }
        }
        .frame(width: icon.edge, height: icon.edge)
        .accessibilityHidden(true)
        .onChange(of: model.image == nil, initial: true) { _, missing in icon.missing?.wrappedValue = missing }
        .task(id: model.request) {
            guard icon.loadOnDemand, !icon.source.packageName.isEmpty else { return }
            let profile = icon.source.iconID?.contains("@") == true
            if model.request == nil && !profile {
                if model.image == nil { await icon.collection.loadIcon(icon.source.iconID ?? icon.source.packageName) }
            } else {
                _ = await icon.collection.notificationIcon(for: icon.source, retryProfile: model.request != nil)
            }
        }
    }
}
