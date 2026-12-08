import AndroidRelayCore
import Foundation

struct RecentThumbnailPipelineCounters: Equatable, Sendable {
  var cacheInsertCount = 0
  var cacheEvictionCount = 0
  var cachedItemCount = 0
  var cachedEncodedBytes = 0
  var cachedDecodedBytes = 0
}

struct RecentThumbnailPipeline: Sendable {
  static let defaultMaximumTrackedItems = 256
  static let defaultMaximumEncodedBytes = 32 * 1_024 * 1_024

  private let maximumTrackedItems: Int
  private let maximumEncodedBytes: Int
  private let maximumDecodedBytes: Int
  private var decodedSizes: [String: Int] = [:]
  private var cacheOrder: [String] = []
  private var cacheSizes: [String: Int] = [:]
  private(set) var counters = RecentThumbnailPipelineCounters()

  init(
    maximumTrackedItems: Int = Self.defaultMaximumTrackedItems,
    maximumEncodedBytes: Int = Self.defaultMaximumEncodedBytes,
    maximumDecodedBytes: Int = FileThumbnailDecoder.maximumCacheBytes
  ) {
    self.maximumTrackedItems = max(1, maximumTrackedItems)
    self.maximumEncodedBytes = max(1, maximumEncodedBytes)
    self.maximumDecodedBytes = max(1, maximumDecodedBytes)
  }

  var cachedIDs: Set<String> { Set(cacheSizes.keys) }

  private static let viewportStride = 64
  private static let viewportCount = 128

  static func viewportWindow(containing id: String, in items: [ProductRecentItem]) -> [ProductRecentItem] {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return [] }
    let start = (index / viewportStride) * viewportStride
    return Array(items[start..<min(items.count, start + viewportCount)])
  }

  mutating func insert(id: String, encodedByteCount: Int, decodedByteCount: Int = 0) -> [String] {
    guard !id.isEmpty, encodedByteCount > 0,
      encodedByteCount <= maximumEncodedBytes, decodedByteCount >= 0, decodedByteCount <= maximumDecodedBytes
    else { return [] }

    if let previous = cacheSizes.removeValue(forKey: id) {
      counters.cachedEncodedBytes -= previous
      cacheOrder.removeAll { $0 == id }
    }
    counters.cachedDecodedBytes -= decodedSizes.removeValue(forKey: id) ?? 0
    decodedSizes[id] = decodedByteCount
    counters.cachedDecodedBytes += decodedByteCount
    cacheSizes[id] = encodedByteCount
    cacheOrder.append(id)
    counters.cachedEncodedBytes += encodedByteCount
    counters.cacheInsertCount += 1

    var evicted: [String] = []
    while cacheOrder.count > maximumTrackedItems ||
      counters.cachedEncodedBytes > maximumEncodedBytes || counters.cachedDecodedBytes > maximumDecodedBytes
    {
      let oldest = cacheOrder.removeFirst()
      guard let size = cacheSizes.removeValue(forKey: oldest) else { continue }
      counters.cachedEncodedBytes -= size
      counters.cachedDecodedBytes -= decodedSizes.removeValue(forKey: oldest) ?? 0
      counters.cacheEvictionCount += 1
      evicted.append(oldest)
    }
    counters.cachedItemCount = cacheSizes.count
    return evicted
  }

  mutating func reset() {
    cacheOrder.removeAll(keepingCapacity: false)
    cacheSizes.removeAll(keepingCapacity: false)
    decodedSizes.removeAll(keepingCapacity: false)
    counters = RecentThumbnailPipelineCounters()
  }
}
