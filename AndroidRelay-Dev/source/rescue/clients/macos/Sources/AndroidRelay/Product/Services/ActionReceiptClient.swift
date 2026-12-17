import AndroidRelayCore
import Foundation

struct ActionReceiptLookup: Sendable {
    let result: ActionReceiptResult
    let receipt: RelayActionReceipt?
}

extension PhoneDataTransport {
    func lookupActionReceipt(
        requestID: String, action: String, device: String,
        feature: ProductFeature
    ) async -> ActionReceiptLookup {
        guard status?.deviceID == device else { return .init(result: .unknown, receipt: nil) }
        guard status?.actionReceiptsAvailable == true else { return .init(result: .unavailable, receipt: nil) }
        do {
            let receipt: RelayActionReceipt = try await phoneRequest(
                "relayActionReceipt",
                parameters: ["requestID": requestID], feature: feature, target: device)
            guard status?.deviceID == device, receipt.requestID == requestID, receipt.action == action,
                receipt.reply == nil || receipt.reply?.requestID == requestID
            else { return .init(result: .unknown, receipt: nil) }
            if receipt.state == .replyAvailable, let reply = receipt.reply, !reply.ok, let reason = reply.code {
                return .init(result: reason == .unavailable ? .unknown : .failed(.remote(reason)), receipt: receipt)
            }
            return .init(result: .unknown, receipt: receipt.state == .replyAvailable ? receipt : nil)
        } catch { return .init(result: .unknown, receipt: nil) }
    }
}
