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

  private struct Identity: Hashable {
    let device: String?
    let profile: String?
    let current: Bool?
    let package: String
  }

  var body: some View {
    NotificationSourceIcon(item: item, collection: collection, edge: edge)
      .id(Identity(device: collection.notificationDeviceID, profile: item.sourceProfileID,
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
      collection.$icons.map { _ in () }, collection.$sourceIcons.map { _ in () }, store.$revision.map { _ in () })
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

  init(item: AndroidNotificationSnapshot, collection: ProductCollections, edge: CGFloat) {
    self.edge = edge
    _model = StateObject(wrappedValue: NotificationSourceIconObservation(item: item, collection: collection))
  }

  var body: some View {
    Group {
      if let image = model.image {
        Image(nsImage: image).resizable().scaledToFit()
      } else {
        Image(systemName: "app").resizable().scaledToFit().foregroundStyle(.secondary).padding(RelayMetrics.Spacing.xs)
      }
    }
    .frame(width: edge, height: edge)
    .accessibilityHidden(true)
  }
}
