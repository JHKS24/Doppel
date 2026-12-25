import Foundation

public struct ScreenPathSelectionError: LocalizedError, Sendable {
    private let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum MobileScreenTransport: String, Codable, Sendable, CaseIterable {
    case automatic, realtime, directStream, relay

    public var title: String {
        switch self {
        case .automatic: L10n.render("자동")
        case .realtime: L10n.render("실시간 영상")
        case .directStream: L10n.render("일반 영상")
        case .relay: L10n.render("일반 영상(대체)")
        }
    }

    public var tunnelRoute: RelayTunnelRoute {
        .automatic
    }
}

public enum RelayTunnelRoute: Sendable, Equatable {
    case automatic, direct, relay

    public func resolved(directReady: Bool) throws -> Self {
        directReady ? .direct : .relay
    }
}

public struct VideoReceiveInterval: Sendable, Equatable {
    public let bufferMilliseconds: Double?
    public let decodeMilliseconds: Double?

    public init(
        delay: Double?, emitted: Double?, decodeTime: Double?, decoded: Double?,
        previousDelay: Double?, previousEmitted: Double?,
        previousDecodeTime: Double?, previousDecoded: Double?
    ) {
        func average(_ total: Double?, _ count: Double?, _ previousTotal: Double?, _ previousCount: Double?) -> Double?
        {
            guard let total, let count, let previousTotal, let previousCount,
                total.isFinite, count.isFinite, previousTotal.isFinite, previousCount.isFinite,
                total >= previousTotal, count > previousCount
            else { return nil }
            return 1_000 * (total - previousTotal) / (count - previousCount)
        }
        bufferMilliseconds = average(delay, emitted, previousDelay, previousEmitted)
        decodeMilliseconds = average(decodeTime, decoded, previousDecodeTime, previousDecoded)
    }
}
