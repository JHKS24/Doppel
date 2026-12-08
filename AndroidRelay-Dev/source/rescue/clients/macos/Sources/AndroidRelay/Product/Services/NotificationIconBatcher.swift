import AndroidRelayCore
import Foundation

@MainActor final class NotificationIconBatcher {
  struct Key: Hashable {
    let device: String
    let generation: UUID
    let package: String
    let revision: String
  }
  private let fetch: @MainActor ([Key]) async -> [ProductPreviewEntry]
  private var waiting: [Key: [CheckedContinuation<Data?, Never>]] = [:]
  private var queue: [Key] = []
  private var active: [UUID: Task<Void, Never>] = [:]
  init(fetch: @escaping @MainActor ([Key]) async -> [ProductPreviewEntry]) { self.fetch = fetch }

  func data(for key: Key) async -> Data? {
    guard !Task.isCancelled else { return nil }
    return await withCheckedContinuation { continuation in
      let first = waiting[key] == nil
      waiting[key, default: []].append(continuation)
      if first { queue.append(key) }
      Task { await Task.yield(); pump() }
    }
  }
  func reset() {
    active.values.forEach { $0.cancel() }
    active = [:]; queue = []
    let old = waiting; waiting = [:]
    old.values.flatMap { $0 }.forEach { $0.resume(returning: nil) }
  }
  private func pump() {
    while active.count < 2, let first = queue.first {
      let keys = Array(queue.filter { $0.device == first.device && $0.generation == first.generation }
        .prefix(NotificationCollectionLimits.iconBatchSize))
      let selected = Set(keys), id = UUID()
      queue.removeAll { selected.contains($0) }
      active[id] = Task {
        let entries = await fetch(keys)
        guard active.removeValue(forKey: id) != nil else { return }
        for key in keys {
          let bytes = entries.first { $0.id == key.package }?.data
          let value = bytes.flatMap { $0.count <= NotificationCollectionLimits.iconBytes ? $0 : nil }
          waiting.removeValue(forKey: key)?.forEach { $0.resume(returning: value) }
        }
        pump()
      }
    }
  }
}
