import AndroidRelayCore
import AppKit

@MainActor
extension ProductRoot {
    func sendCurrentClipboard() async -> ClipboardManualSendOutcome {
        if let blocked = ClipboardManualSendOutcome.preflight(
            directionOn: preferences.policy.permitsClipboard(.macToPhone),
            connected: service.isConnected && service.status?.deviceID != nil,
            phoneSharingOn: service.allows(.clipboard))
        {
            return blocked
        }
        guard ClipboardManualContent.hasContent(.relay) else { return .empty }
        return .delivered(await sendClipboardOnce())
    }
}

extension ClipboardManualSendOutcome {
    var quickControlError: MacControlErrorCode? {
        switch self {
        case .empty: .clipboardEmpty
        case .directionOff, .phoneSharingOff: .sharingOff
        case .disconnected: .stale
        case .delivered(.applied), .delivered(.acceptedUnconfirmed), .delivered(.superseded): nil
        case .delivered: .executionFailed
        }
    }
}

@MainActor
enum ClipboardManualContent {
    static func hasContent(_ board: NSPasteboard) -> Bool {
        (board.types ?? []).contains(.string) || ClipboardImageSender.hasImage(board)
    }
}

@MainActor
enum ClipboardManualTextSender {
    @discardableResult
    static func send(
        _ text: String, service: any ImageClipboardTransport, deviceID: String,
        observedAt: Date = Date(), isEnabled: () -> Bool
    ) async throws -> ClipboardDeliveryResult {
        guard !text.isEmpty else { throw ClipboardManualError.empty }
        guard text.utf8.count <= SharingContract.maximumClipboardBytes else { throw ClipboardManualError.tooLarge }
        func checkCurrent() throws {
            try Task.checkCancellation()
            guard isEnabled(), service.allows(.clipboard), service.status?.deviceID == deviceID else {
                throw ClipboardManualError.unavailable
            }
        }
        try checkCurrent()
        return try await ClipboardTextDelivery.send(
            text, revision: Int64(observedAt.timeIntervalSince1970 * 1_000),
            observedAt: observedAt, service: service, device: deviceID)
    }

    static func result(for error: any Error) -> ClipboardDeliveryResult {
        switch error {
        case ClipboardManualError.empty: .locallyRefused(.empty)
        case ClipboardManualError.tooLarge: .locallyRefused(.oversizedText)
        case ClipboardManualError.unavailable: .failed
        default: ClipboardDeliveryResult.failure(error)
        }
    }
}

enum ClipboardManualError: LocalizedError {
    case unavailable, empty, tooLarge
    var errorDescription: String? {
        switch self {
        case .unavailable: L10n.render("클립보드를 전송하지 못했어요. 연결과 공유 설정을 확인해 주세요.")
        case .empty: L10n.render("먼저 텍스트나 이미지를 복사해 주세요")
        case .tooLarge: L10n.render("복사 내용이 너무 커요. 내용을 줄여 다시 보내 주세요.")
        }
    }
}
