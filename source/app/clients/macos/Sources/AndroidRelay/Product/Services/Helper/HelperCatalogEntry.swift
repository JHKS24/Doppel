import AndroidRelayCore
import Foundation

struct HelperCatalogEntry: Codable, Sendable, Equatable {
    enum EffortSource: String, Codable, Sendable { case page, guide, none }
    enum Reason: String, Codable, Sendable { case notOpenForKey, priceUnknown, docsUnreadable }
    var id: String
    var pageID: String
    var efforts: [String] = []
    var defaultEffort: String?
    var effortSource: EffortSource = .none
    var context: Int64?
    var maxInput: Int64?
    var maxOutput: Int64?
    var price: HelperPrice?
    var snapshots: [String] = []
    var documentationReadable = false
    var apiSupported = false
    var fetchedAtUtcMs: String
    var shutdownDate: String?

    var unknownLimits: [String] {
        [("context", context), ("maxInput", maxInput), ("maxOutput", maxOutput)].compactMap { $0.1 == nil ? $0.0 : nil }
    }
    func reason(for route: HelperBilling, listed: Bool = true) -> Reason? {
        if route == .chatgptPlan { return nil }
        if !documentationReadable || (route == .apiKey && !apiSupported) { return .docsUnreadable }
        if !listed { return .notOpenForKey }
        if route == .apiKey && price == nil { return .priceUnknown }
        return unknownLimits.isEmpty ? nil : .docsUnreadable
    }
    func metadata(for route: HelperBilling, listed: Bool = true) -> HelperJSON {
        .object([
            "effortSource": .string(effortSource.rawValue), "defaultKnown": .bool(defaultEffort != nil),
            "contextKnown": .bool(context != nil), "maxInputKnown": .bool(maxInput != nil),
            "maxOutputKnown": .bool(maxOutput != nil),
            "pageID": .string(pageID),
            "reason": reason(for: route, listed: listed).map { .string($0.rawValue) } ?? .null,
            "unknownLimits": .array(unknownLimits.map(HelperJSON.string)),
        ])
    }
    func display(for route: HelperBilling, listed: Bool = true, name: String? = nil) throws -> HelperJSON {
        let available = reason(for: route, listed: listed) == nil
        return .object([
            "id": .string(id), "displayName": .string(name ?? id), "efforts": .array(efforts.map(HelperJSON.string)),
            "defaultEffort": defaultEffort.map(HelperJSON.string) ?? .null,
            "context": context.map(HelperJSON.int) ?? .null, "maxInput": maxInput.map(HelperJSON.int) ?? .null,
            "maxOutput": maxOutput.map(HelperJSON.int) ?? .null,
            "price": route == .apiKey ? try price.map(HelperJSON.from) ?? .null : .null,
            "explicitCache": .bool(price?.write30m != nil), "snapshots": .array(snapshots.map(HelperJSON.string)),
            "fetchedAtUtcMs": .string(fetchedAtUtcMs), "shutdownDate": shutdownDate.map(HelperJSON.string) ?? .null,
            "available": .bool(available), "routes": .array(available ? [.string(route.rawValue)] : []),
            "metadata": metadata(for: route, listed: listed),
            "notOfferedReason": reason(for: route, listed: listed).map { .string($0.rawValue) } ?? .null,
        ])
    }
    func keyModel(available: Bool) throws -> HelperModel {
        guard documentationReadable, apiSupported else { throw HelperError.modelUnavailable }
        guard let price else { throw HelperError.priceUnknown }
        guard let context, let maxInput, let maxOutput else { throw HelperError.modelUnavailable }
        return .init(
            id: id, efforts: efforts, defaultEffort: defaultEffort, context: context, maxInput: maxInput,
            maxOutput: maxOutput, explicitCache: price.write30m != nil, price: price, snapshots: snapshots,
            available: available, fetchedAtUtcMs: fetchedAtUtcMs, shutdownDate: shutdownDate)
    }
    func planModel(name: String) -> HelperPlanModel {
        .init(
            id: id, displayName: name, efforts: efforts, defaultEffort: defaultEffort, context: context,
            maxInput: maxInput, maxOutput: maxOutput)
    }
    init(id: String, pageID: String, fetchedAtUtcMs: String, shutdownDate: String? = nil) {
        self.id = id
        self.pageID = pageID
        self.fetchedAtUtcMs = fetchedAtUtcMs
        self.shutdownDate = shutdownDate
    }
    init(_ model: HelperModel) {
        id = model.id
        pageID = URL(string: model.price.source)?.deletingPathExtension().lastPathComponent ?? model.id
        efforts = model.efforts
        defaultEffort = model.defaultEffort
        effortSource = model.efforts.isEmpty ? .none : .page
        context = model.context
        maxInput = model.maxInput
        maxOutput = model.maxOutput
        price = model.price
        snapshots = model.snapshots
        documentationReadable = true
        apiSupported = true
        fetchedAtUtcMs = model.fetchedAtUtcMs
        shutdownDate = model.shutdownDate
    }
}
