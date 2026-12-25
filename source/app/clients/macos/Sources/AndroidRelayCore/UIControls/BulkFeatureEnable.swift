import Foundation

public enum BulkFeatureOutcome: Equatable, Sendable {
    case enabled
    case pending
    case blocked(String)
    case permissionRequired(String)
}

public struct BulkFeatureResult: Equatable, Sendable {
    public let featureID: String
    public let title: String
    public let outcome: BulkFeatureOutcome
    public init(featureID: String, title: String, outcome: BulkFeatureOutcome) {
        self.featureID = featureID
        self.title = title
        self.outcome = outcome
    }
}

@MainActor public protocol BulkEnableFeature: Sendable {
    var id: String { get }
    var title: String { get }
    func enable() async -> BulkFeatureOutcome
}

public struct BulkEnableSummary: Equatable, Sendable {
    public let results: [BulkFeatureResult]
    public init(results: [BulkFeatureResult]) { self.results = results }
    public var enabled: [BulkFeatureResult] { results.filter { $0.outcome == .enabled } }
    public var pending: [BulkFeatureResult] { results.filter { $0.outcome == .pending } }
    public var blocked: [BulkFeatureResult] { results.filter { if case .blocked = $0.outcome { true } else { false } } }
    public var permissionRequired: [BulkFeatureResult] {
        results.filter { if case .permissionRequired = $0.outcome { true } else { false } }
    }
    public var allEnabled: Bool { !results.isEmpty && enabled.count == results.count }
}

@MainActor public enum BulkFeatureEnabler {
    public static func run(_ features: [any BulkEnableFeature], authorized: () -> Bool = { true }) async
        -> BulkEnableSummary
    {
        var results: [BulkFeatureResult] = []
        for feature in features {
            guard authorized(), !Task.isCancelled else { break }
            results.append(
                BulkFeatureResult(featureID: feature.id, title: feature.title, outcome: await feature.enable()))
        }
        return BulkEnableSummary(results: results)
    }
}
