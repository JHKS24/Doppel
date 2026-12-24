import AndroidRelayCore
import Foundation

enum MessageReceiptCheckResult: Equatable, Sendable {
    case confirmedSent, confirmedDelivered, stillUnknown, phoneUnreachable
    case partiallySent(sent: Int64?, total: Int64?)
    case failed(MessageSendDetail.Failure)
}

extension ProductPhoneModel {
    func receiptCheckResult(for id: String) -> MessageReceiptCheckResult {
        guard let detail = sendDetails[id] else { return .failed(.identity) }
        switch detail.phase {
        case .sent: return .confirmedSent
        case .delivered: return .confirmedDelivered
        case .partial: return .partiallySent(sent: detail.partsSent, total: detail.partsTotal)
        case .failed: return .failed(detail.failure ?? .unavailable)
        default: return .stillUnknown
        }
    }
    func finishReceiptChecking(_ id: String) {
        if receiptTasks[id] == nil && receiptCheckTasks[id] == nil && actionReceiptCheckTasks[id] == nil {
            checkingMessageIDs.remove(id)
        }
    }
    @discardableResult
    func checkMessageAgain(_ id: String, resumeWatching: Bool = true) async -> MessageReceiptCheckResult {
        guard outgoingMessages.contains(where: { $0.id == id }) else { return .failed(.identity) }
        guard !messageRecordCleanupInProgress else { return .failed(.unavailable) }
        let context = contextGeneration
        if let existing = receiptCheckTasks[id] {
            let result = await existing.value
            if resumeWatching, context == contextGeneration { watchReceipt(id: id) }
            return result
        }
        guard service.isConnected else {
            messageReceiptCheckResults[id] = .phoneUnreachable
            return .phoneUnreachable
        }
        guard let device = journalDevice, device == service.status?.deviceID else {
            let result: MessageReceiptCheckResult = journalDevice == nil ? .phoneUnreachable : .failed(.deviceChanged)
            messageReceiptCheckResults[id] = result
            return result
        }
        guard service.allows(.messages) else {
            messageReceiptCheckResults[id] = .failed(.disabled)
            return .failed(.disabled)
        }
        checkingMessageIDs.insert(id)
        let task = Task { [weak self] () -> MessageReceiptCheckResult in
            guard let self else { return .failed(.cancelled) }
            defer {
                if context == contextGeneration {
                    receiptCheckTasks.removeValue(forKey: id)
                    finishReceiptChecking(id)
                }
            }
            let result: MessageReceiptCheckResult
            do {
                let receipt: MessageSendReceipt = try await service.phoneRequest(
                    sendDetails[id]?.receiptAction ?? "smsReceipt",
                    parameters: ["id": id], feature: .messages, target: device)
                guard !Task.isCancelled, context == contextGeneration, journalDevice == device,
                    service.status?.deviceID == device, outgoingMessages.contains(where: { $0.id == id })
                else { return .failed(.cancelled) }
                guard receipt.id == id else { throw ProductError.remote("identity") }
                applyMessageReceipt(receipt)
                result = receiptCheckResult(for: id)
            } catch {
                guard !Task.isCancelled, context == contextGeneration, journalDevice == device,
                    service.status?.deviceID == device
                else { return .failed(.cancelled) }
                if Self.receiptRequestIsUnreachable(error) {
                    result = .phoneUnreachable
                } else if let error = error as? URLError,
                    [.timedOut, .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost]
                        .contains(error.code)
                {
                    result = .phoneUnreachable
                } else if case ProductError.remote(let code) = error, ["unavailable", "timeout"].contains(code) {
                    result = .phoneUnreachable
                } else {
                    result = .failed(.init(error))
                }
            }
            if messageReceiptCheckResults[id] != result { messageReceiptCheckResults[id] = result }
            return result
        }
        receiptCheckTasks[id] = task
        let result = await task.value
        if resumeWatching, context == contextGeneration { watchReceipt(id: id) }
        return result
    }
    private static func receiptRequestIsUnreachable(_ error: Error) -> Bool {
        if case ProductError.notConnected = error { return true }
        if case RelayWebSocketError.notConnected = error { return true }
        if case RelayWebSocketError.peerUnavailable = error { return true }
        if case ConnectionEngineError.waiting = error { return true }
        if case CommandRunnerError.timeout = error { return true }
        if case V2Error.closed = error { return true }
        if case V2Error.handshakeTimeout = error { return true }
        return MobileDataController.phoneRequestIsUnreachable(error)
    }
}
