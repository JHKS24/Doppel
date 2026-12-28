import AndroidRelayCore
import Foundation

extension ProductCollections {
    nonisolated static func notificationMutationFailure(_ error: Error) -> ActionReceiptResult {
        guard case ProductError.remote(let code) = error,
            [
                "permission", "disabled", "paused", "notifications_paused_cellular", "stale_action",
                "unsupported_operation", "expired", "busy", "size", "invalid", "unsupported", "identity", "storage",
            ].contains(code)
        else { return .unknown }
        return .failed(V2ErrorCode(rawValue: code).map(ActionReceiptResult.Failure.remote) ?? .rejected)
    }
    struct NotificationClearResult: Identifiable, Equatable {
        let id: String
        let outcome: V2ClearOutcome?
    }
    struct NotificationOperationKey: Hashable, Sendable {
        let notificationID: String
        let requestID: String
    }
    struct NotificationActionOperation: Equatable {
        let key: NotificationOperationKey
        let deviceID: String?
        let action: String
        var transportRequestID: String?
        var logicalRevision: String?
        var removalRequested = false
        var clearSelectionIDs: Set<String>? = nil
        var issue: ActionIssue?
        var receiptResult: ActionReceiptResult = .unknown
        var terminalAt: Date?
        var buttonState: NotificationButtonResponses.State?
        var sourceRevision: String? = nil

        mutating func finish(issue: ActionIssue?, receipt: ActionReceiptResult, at date: @autoclosure () -> Date) {
            guard receiptResult != .confirmed || receipt == .confirmed else { return }
            self.issue = issue
            receiptResult = receipt
            switch receipt {
            case .confirmed, .failed: terminalAt = terminalAt ?? date()
            case .unknown, .unavailable: terminalAt = nil
            }
        }
    }
}

extension ProductService {
    func clearSelection(
        _ selection: V2ClearAllRequest, ids: Set<String>, epoch: String,
        device: String?
    ) async throws -> V2ClearAllResult {
        let action = "notificationClearAll"
        let id = selection.requestID
        let parameters = [
            "requestID": id, "sourceEpoch": epoch,
            "body": String(decoding: try V2JSON.encode(selection), as: UTF8.self),
        ]
        return try await withThrowingTaskGroup(of: V2ClearAllResult?.self) { group in
            defer { group.cancelAll() }
            group.addTask { [self] in
                let direct: V2ClearAllResult = try await request(
                    action, parameters: parameters, feature: .notifications,
                    target: device, requestID: id)
                guard direct.matches(id, ids) else { throw V2Error.invalid }
                return direct
            }
            if let device, status?.actionReceiptsAvailable == true {
                group.addTask { [self] in
                    try await Task.sleep(for: .milliseconds(500))
                    let lookup = await lookupActionReceipt(
                        requestID: id, action: action, device: device, feature: .notifications)
                    guard lookup.receipt?.reply?.ok == true,
                        let receipt = try? lookup.receipt?.decodeReply(V2ClearAllResult.self),
                        receipt.matches(id, ids)
                    else { return nil }
                    return receipt
                }
            }
            var failure: Error?
            while let next = await group.nextResult() {
                try Task.checkCancellation()
                switch next {
                case .success(let result):
                    if let result { return result }
                case .failure(let error):
                    guard ProductCollections.notificationMutationFailure(error) == .unknown else { throw error }
                    failure = error
                }
            }
            throw failure ?? CancellationError()
        }
    }
}

extension V2ClearAllResult {
    func matches(_ id: String, _ selection: Set<String>) -> Bool {
        requestID == id && results.count == selection.count && Set(results.map(\.id)) == selection
    }
}
