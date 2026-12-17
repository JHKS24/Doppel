import AndroidRelayCore
import Foundation

@MainActor final class BulkEnableModel: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var summary: BulkEnableSummary?
    private let features: () -> [any BulkEnableFeature]
    init(features: @escaping () -> [any BulkEnableFeature] = { [] }) { self.features = features }

    var hasFeatures: Bool { !features().isEmpty }

    func enableAll(authorized: () -> Bool = { true }) async {
        guard !running else { return }
        running = true
        summary = await BulkFeatureEnabler.run(features(), authorized: authorized)
        running = false
    }
}
