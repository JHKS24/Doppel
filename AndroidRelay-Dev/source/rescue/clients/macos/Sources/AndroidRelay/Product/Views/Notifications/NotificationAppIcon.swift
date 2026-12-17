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
    let item: AndroidNotificationSnapshot
    let collection: ProductCollections
    let edge: CGFloat
    var showNameIfMissing = false

    private struct Identity: Hashable {
        let device: String?
        let profile: String?
        let current: Bool?
        let package: String
    }

    var body: some View {
        NotificationSourceIcon(item: item, collection: collection, edge: edge, showNameIfMissing: showNameIfMissing)
            .id(
                Identity(
                    device: collection.notificationDeviceID, profile: item.sourceProfileID,
                    current: item.sourceIsCurrentProfile, package: item.packageName))
    }
}

@MainActor final class NotificationSourceIconObservation: ObservableObject {
    @Published private(set) var image: NSImage?
    private let item: AndroidNotificationSnapshot
    private let collection: ProductCollections
    private var token: Token
    private var observation: AnyCancellable?

    private struct Token: Equatable {
        let device: String?
        let revision: UInt64
    }

    init(item: AndroidNotificationSnapshot, collection: ProductCollections) {
        self.item = item
        self.collection = collection
        token = Self.token(collection)
        image = collection.notificationImage(item)
        let store = collection.notificationCustomizations
        observation = Publishers.Merge3(
            collection.$icons.map { _ in () }, collection.$sourceIcons.map { _ in () }, store.$revision.map { _ in () }
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] in self?.refresh() }
    }

    private static func token(_ collection: ProductCollections) -> Token {
        Token(device: collection.notificationDeviceID, revision: collection.notificationCustomizations.revision)
    }

    private func refresh() {
        let current = Self.token(collection)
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
    let edge: CGFloat
    @StateObject private var model: NotificationSourceIconObservation

    private let fallback: String?

    init(item: AndroidNotificationSnapshot, collection: ProductCollections, edge: CGFloat, showNameIfMissing: Bool) {
        self.edge = edge
        fallback = showNameIfMissing ? item.appName : nil
        _model = StateObject(wrappedValue: NotificationSourceIconObservation(item: item, collection: collection))
    }

    var body: some View {
        Group {
            if let image = model.image {
                Image(nsImage: image).resizable().scaledToFit().frame(width: edge, height: edge)
            } else if let fallback {
                Text(fallback).font(.body.bold()).lineLimit(1)
                    .frame(minWidth: edge, maxWidth: 96, alignment: .leading).fixedSize()
            } else {
                Image(systemName: "app").resizable().scaledToFit().foregroundStyle(.secondary)
                    .padding(RelayMetrics.Spacing.xs).frame(width: edge, height: edge)
            }
        }
        .accessibilityHidden(true)
    }
}
