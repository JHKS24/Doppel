import AndroidRelayCore
import AppKit
import Foundation

enum ClipboardLocalRefusalReason: Equatable, Sendable {
    case directionDisabled, disconnected, phoneSharingDisabled, changedDevice, pasteboardChanged
    case empty, oversizedText, oversizedImage, imageUnavailable, busy, cancelled
    case capture(ClipboardCaptureIssue)
}
enum ClipboardDeliveryFailure: Equatable, Sendable {
    case transport, local(ClipboardLocalRefusalReason)
}
enum ClipboardDeliveryResult: Equatable, Sendable {
    case applied, superseded, expired, acceptedUnconfirmed, updatePhone
    case rejected(V2ErrorCode?)
    case failed(ClipboardDeliveryFailure)
    static var rejected: Self { .rejected(nil) }
    static var failed: Self { .failed(.transport) }
    static func locallyRefused(_ reason: ClipboardLocalRefusalReason) -> Self { .failed(.local(reason)) }
    var localRefusalReason: ClipboardLocalRefusalReason? {
        if case .failed(.local(let reason)) = self { return reason }
        return nil
    }
    var phoneRejectionReason: V2ErrorCode? {
        if case .rejected(let reason) = self { return reason }
        return nil
    }
    var confirmedApplied: Bool { self == .applied }
    var retryable: Bool { self == .failed || self == .locallyRefused(.disconnected) }
    static func result(_ value: ProductClipboard, revision: Int64) throws -> Self {
        guard let outcome = value.outcome else { return .acceptedUnconfirmed }
        guard value.revision == revision else { throw V2Error.invalid }
        return switch outcome {
        case .applied: .applied
        case .superseded: .superseded
        case .expired: .expired
        case .rejected: .rejected(value.rejectionReason)
        }
    }
    static func failure(_ error: any Error) -> Self {
        switch error {
        case V2Error.capabilityRequired, ConnectionEngineError.phoneUpdateRequired: return .updatePhone
        case is CancellationError: return .locallyRefused(.cancelled)
        case let issue as ClipboardCaptureIssue: return .locallyRefused(.capture(issue))
        case ProductError.changedDevice: return .locallyRefused(.changedDevice)
        case SharingError.clipboardTooLarge: return .locallyRefused(.oversizedText)
        case ImageClipboardController.ValidationError.oversized: return .locallyRefused(.oversizedImage)
        case ProductError.remote("stale_action"): return .superseded
        case ProductError.remote(let code): return .rejected(V2ErrorCode(rawValue: code))
        default: return .failed
        }
    }
}

@MainActor enum ClipboardTextDelivery {
    static func send(
        _ text: String, revision: Int64, observedAt: Date,
        service: any ImageClipboardTransport, device: String, oneTimeSensitive: Bool = false,
        feature: ProductFeature = .clipboard
    ) async throws -> ClipboardDeliveryResult {
        guard !text.isEmpty, text.utf8.count <= SharingContract.maximumClipboardBytes else {
            throw SharingError.clipboardTooLarge
        }
        var parameters = [
            "text": text, "revision": String(revision),
            "observedAtMacMilliseconds": String(Int64(observedAt.timeIntervalSince1970 * 1_000)),
        ]
        if oneTimeSensitive || ClipboardTextPrivacy.requiresOneTime(text) { parameters["oneTimeSensitive"] = "true" }
        let value: ProductClipboard = try await service.request(
            "clipboardSet", parameters: parameters,
            feature: feature, target: device, as: ProductClipboard.self)
        try Task.checkCancellation()
        return try ClipboardDeliveryResult.result(value, revision: revision)
    }
}

@MainActor extension ProductRoot {
    func sendClipboardOnce() async -> ClipboardDeliveryResult {
        let count = NSPasteboard.relay.changeCount
        return await ClipboardOneTimeDelivery.send(
            service: service, images: imageClipboard,
            isEnabled: { self.preferences.policy.permitsClipboard(.macToPhone) },
            changeCount: { NSPasteboard.relay.changeCount }, sensitive: !ClipboardPrivacy.permits(.relay),
            expectedChangeCount: count
        ) {
            try await ClipboardRepresentationSelector.read(.relay, oneTimeSensitive: true)
        }
    }
}

@MainActor enum ClipboardOneTimeDelivery {
    static func send(
        service: any ImageClipboardTransport, images: ImageClipboardController?,
        isEnabled: @escaping @MainActor () -> Bool, changeCount: @escaping @MainActor () -> Int,
        sensitive: Bool, expectedChangeCount: Int? = nil,
        read: @MainActor () async throws -> ClipboardCapturedContent
    ) async -> ClipboardDeliveryResult {
        guard isEnabled() else { return .locallyRefused(.directionDisabled) }
        guard let status = service.status, status.connected else { return .locallyRefused(.disconnected) }
        guard service.allows(.clipboard) else { return .locallyRefused(.phoneSharingDisabled) }
        let device = status.deviceID
        let count = expectedChangeCount ?? changeCount()
        let epoch = service.identityEpoch
        func refusal() -> ClipboardLocalRefusalReason? {
            if Task.isCancelled { return .cancelled }
            if service.identityEpoch != epoch || service.status?.deviceID != device { return .changedDevice }
            if changeCount() != count { return .pasteboardChanged }
            if !isEnabled() { return .directionDisabled }
            if service.status?.connected != true { return .disconnected }
            if !service.allows(.clipboard) { return .phoneSharingDisabled }
            return nil
        }
        do {
            if let reason = refusal() { return .locallyRefused(reason) }
            let content = try await read()
            if let reason = refusal() { return .locallyRefused(reason) }
            switch content {
            case .text(let text):
                guard !text.isEmpty else { return .locallyRefused(.empty) }
                guard text.utf8.count <= SharingContract.maximumClipboardBytes else {
                    return .locallyRefused(.oversizedText)
                }
                let result = try await ClipboardTextDelivery.send(
                    text, revision: Int64(max(0, count)),
                    observedAt: Date(), service: service, device: device, oneTimeSensitive: sensitive)
                if !result.confirmedApplied, let reason = refusal() { return .locallyRefused(reason) }
                return result
            case .image(let image):
                guard !image.data.isEmpty else { return .locallyRefused(.imageUnavailable) }
                guard image.data.count <= ClipboardTuning.maximumImageBytes else {
                    return .locallyRefused(.oversizedImage)
                }
                if sensitive {
                    let png = try await Task.detached(priority: .utility) {
                        try ImageClipboardController.validatedPNG(image.data)
                    }.value
                    if let reason = refusal() { return .locallyRefused(reason) }
                    guard png.count <= ClipboardTuning.maximumTransferImageBytes else {
                        return .locallyRefused(.oversizedImage)
                    }
                    let sender = ClipboardImageSender(service: service)
                    let id = UUID().uuidString.lowercased()
                    do {
                        let result = try await sender.send(png, id: id, device: device, oneTimeSensitive: true) {
                            try Task.checkCancellation()
                            guard refusal() == nil else { throw CancellationError() }
                        }
                        if !result.confirmedApplied, let reason = refusal() { return .locallyRefused(reason) }
                        return result
                    } catch {
                        Task { await sender.cancel(id: id, device: device) }
                        throw error
                    }
                }
                guard let images else { return .locallyRefused(.disconnected) }
                let result = await images.deliverImage(read: { image.data }, isCurrent: { refusal() == nil })
                if !result.confirmedApplied, let reason = refusal() { return .locallyRefused(reason) }
                return result
            case .empty, .unsupported: return .locallyRefused(.empty)
            case .protected: return .locallyRefused(.imageUnavailable)
            }
        } catch {
            if let reason = refusal() { return .locallyRefused(reason) }
            if case ProductError.invalidFile = error { return .locallyRefused(.imageUnavailable) }
            return ClipboardDeliveryResult.failure(error)
        }
    }
}
