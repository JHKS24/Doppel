import AndroidRelayCore
import Foundation

enum RecentPreparation: Decodable, Equatable, Sendable {
    case ready(ProductFile)
    case preparing(done: Int64, size: Int64)
    case cancelled

    private enum Key: String, CodingKey { case preparing, done, size, cancelled }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        if values.contains(.cancelled) {
            self = .cancelled
            return
        }
        guard values.contains(.preparing) else {
            self = .ready(try ProductFile(from: decoder))
            return
        }
        self = .preparing(
            done: try values.decode(Int64.self, forKey: .done), size: try values.decode(Int64.self, forKey: .size))
    }
}

@MainActor enum RecentPreparationFollower {
    static let maximumMisses = 3
    static let stallSeconds = 300.0

    static func file(
        id: String, progress: (Int64, Int64) -> Void,
        wait: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        ask: @escaping @MainActor (_ parameters: [String: String]) async throws -> RecentPreparation
    ) async throws -> ProductFile {
        var misses = 0
        var pause = 0.5
        var last: Int64 = 0
        var still = 0.0
        do {
            while true {
                do {
                    switch try await ask(["preparation": id]) {
                    case .ready(let file):
                        try Task.checkCancellation()
                        return file
                    case .preparing(let done, let size):
                        misses = 0
                        if done != last {
                            last = done
                            still = 0
                        }
                        guard done == 0 || still < stallSeconds else { throw BulkTransferError.timedOut }
                        progress(done, size)
                    case .cancelled: throw ProductError.remote("cancelled")
                    }
                } catch CommandRunnerError.timeout where misses + 1 < maximumMisses { misses += 1 }
                try await wait(.seconds(pause))
                still += pause
                pause = min(2, pause * 1.5)
            }
        } catch  where error is CancellationError || error as? BulkTransferError == .timedOut {
            Task { _ = try? await ask(["preparation": id, "cancel": "true"]) }
            throw error
        }
    }
}

extension RecentContentRequesting {
    func prepareRecent(
        _ id: String, kind: ProductRecentKind, target: String, preview: Bool = false,
        preparation: String = UUID().uuidString.lowercased(),
        progress: @MainActor (Int64, Int64) -> Void = { _, _ in }
    ) async throws -> ProductFile {
        let base = ["kind": kind.rawValue, "id": id].merging(preview ? ["preview": "true"] : [:]) { $1 }
        let feature: ProductFeature = kind == .photos ? .photos : .files
        guard status?.filePreparationSupported == true else {
            return try await request("prepareRecent", parameters: base, feature: feature, target: target)
        }
        return try await RecentPreparationFollower.file(id: preparation, progress: progress) { [weak self] extra in
            guard let self else { throw CancellationError() }
            return try await self.request(
                "prepareRecent", parameters: base.merging(extra) { $1 }, feature: feature, target: target)
        }
    }
}
