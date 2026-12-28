import AndroidRelayCore
import Foundation

enum ClipboardRetentionLabel {
    static func title(_ limit: Int, language: AppLanguage = L10n.language) -> String {
        limit == 0 ? L10n.render("무제한", language: language) : L10n.render("\(limit)개", language: language)
    }
}

enum ClipboardRowAction: Equatable, Sendable { case copy, edit, send, togglePin, delete, preview }
enum ClipboardRowTrigger: Sendable { case click, doubleClick, returnKey, deleteKey }
enum ClipboardRowPolicy {
    static func action(for trigger: ClipboardRowTrigger, previewOpen: Bool = false) -> ClipboardRowAction {
        switch trigger {
        case .click: previewOpen ? .preview : .copy
        case .doubleClick, .returnKey: .edit
        case .deleteKey: .delete
        }
    }
}

struct ClipboardEditorDraft {
    var isOpen = false
    var text = ""
    var note: String?
    private(set) var item: ClipboardHistoryItem?

    mutating func open(_ item: ClipboardHistoryItem?) {
        self = Self(isOpen: true, text: item?.text ?? "", item: item)
    }

    mutating func finished(_ result: ClipboardDeliveryResult, sent: String) {
        if result.confirmedApplied && sent == text {
            isOpen = false
        } else {
            note = ClipboardDeliveryPresentation.message(result)
        }
    }
}

struct ClipboardCopyFeedback: Equatable, Sendable {
    private(set) var itemID: String?
    private(set) var expiresAt: Date?
    mutating func record(id: String, succeeded: Bool, at now: Date) {
        itemID = succeeded ? id : nil
        expiresAt = succeeded ? now.addingTimeInterval(ClipboardTuning.copiedFeedbackSeconds) : nil
    }
    func isVisible(for id: String, at now: Date) -> Bool {
        itemID == id && expiresAt.map { now < $0 } == true
    }
    mutating func clear() {
        itemID = nil
        expiresAt = nil
    }
}

extension ClipboardHistorySource {
    var title: String {
        switch self {
        case .mac: L10n.render("Mac에서")
        case .phone: L10n.render("폰에서")
        case .unknown: L10n.render("이전 기록")
        }
    }
}
extension ClipboardHistoryFilter {
    var title: String {
        switch self {
        case .all: L10n.render("전체")
        case .pinned: L10n.render("고정됨")
        case .images: L10n.render("이미지|list")
        }
    }
}

struct ClipboardNoticeState: Equatable, Sendable {
    private(set) var text = ""
    private(set) var revision = 0

    var expiration: Int? { text.isEmpty ? nil : revision }

    func showing(_ value: String) -> Self? {
        guard value != text else { return nil }
        return Self(text: value, revision: revision &+ 1)
    }

    func cleared() -> Self? { showing("") }

    func withdrawn(_ value: String) -> Self? { !value.isEmpty && value == text ? cleared() : nil }

    func expired(revision expired: Int) -> Self? {
        expired == revision ? cleared() : nil
    }
}

enum ClipboardReceiveResult: Equatable, Sendable {
    case progress, copied, directionOff, sharingOff, disconnected, nothingToReceive, changedOnMac, timeout, cancelled
    case failed

    init?(message: String, messageID: ProductConnectionMessage? = nil) {
        switch messageID {
        case .directNotConnected?:
            self = .disconnected
            return
        case .noSharedClipboard?:
            self = .nothingToReceive
            return
        case nil: break
        }
        switch message {
        case L10n.render("텍스트 가져오는 중"), L10n.render("가져오는 중"): self = .progress
        case L10n.render("Mac에 복사했어요."), L10n.render("Mac에 복사됨"), L10n.render("이미 가져온 내용이에요"): self = .copied
        case L10n.render("폰 → Mac 공유가 꺼져 있어요"), L10n.render("클립보드 공유 방향이 꺼져 있어요."): self = .directionOff
        case L10n.render("공유가 꺼져 있어요. 양쪽 기기의 설정에서 켜 주세요."): self = .sharingOff
        case L10n.render("폰에 연결되지 않았어요. 연결을 확인한 뒤 다시 시도해 주세요."),
            L10n.render(ProductConnectionMessage.directNotConnected.content()):
            self = .disconnected
        case L10n.render(ProductConnectionMessage.noSharedClipboard.content()),
            L10n.render("아직 받을 내용이 없어요. 폰에서 공유한 뒤 다시 시도해 주세요."):
            self = .nothingToReceive
        case L10n.render("작업 중 Mac 클립보드가 바뀌어 덮어쓰지 않았어요."),
            L10n.render("새로 복사한 내용을 지키려고 가져오기를 멈췄어요. 다시 눌러 주세요."):
            self = .changedOnMac
        case L10n.render("폰 응답 시간이 초과됐어요. 연결을 확인해 주세요."): self = .timeout
        case L10n.render("취소했어요."), L10n.render("취소됨"): self = .cancelled
        default: return nil
        }
    }

    var text: String {
        switch self {
        case .progress, .cancelled: ""
        case .copied: L10n.render("폰 내용을 Mac에 복사했어요")
        case .directionOff: L10n.render("폰 → Mac 공유가 꺼져 있어요")
        case .sharingOff: L10n.render("폰에서 클립보드 공유를 켜 주세요")
        case .disconnected: L10n.render("폰이 연결되면 가져올 수 있어요")
        case .nothingToReceive: L10n.render("새 내용을 받지 못했어요")
        case .changedOnMac: L10n.render("가져오는 사이 Mac에서 새로 복사해 덮어쓰지 않았어요")
        case .timeout: L10n.render("폰이 응답하지 않아 가져오지 못했어요")
        case .failed: L10n.render("폰 클립보드를 가져오지 못했어요")
        }
    }
}

extension ClipboardReceiveResult {
    init?(_ completion: ClipboardReceiveCompletion) {
        switch completion {
        case .copied: self = .copied
        case .directionOff: self = .directionOff
        case .sharingOff: self = .sharingOff
        case .disconnected: self = .disconnected
        case .nothingToReceive: self = .nothingToReceive
        case .changedOnMac: self = .changedOnMac
        case .timeout: self = .timeout
        case .cancelled: self = .cancelled
        case .failed: self = .failed
        case .busy: return nil
        }
    }
}

enum ClipboardReceiveStart: Equatable, Sendable { case started, refused(ClipboardReceiveResult), busy }

struct ClipboardReceiveTracker: Equatable, Sendable {
    enum Phase: Equatable, Sendable { case idle, requested, running }
    private(set) var phase = Phase.idle
    var isActive: Bool { phase != .idle }
    var isRunning: Bool { phase == .running }

    private var requestID: UUID?
    mutating func requestIfIdle(receiving: Bool) -> UUID? {
        guard !receiving, !isActive else { return nil }
        return request()
    }
    @discardableResult mutating func request() -> UUID {
        let id = UUID()
        requestID = id
        phase = .requested
        return id
    }
    mutating func reset() { phase = .idle }
    func tracks(_ request: UUID) -> Bool { isActive && requestID == request }

    mutating func started(_ start: ClipboardReceiveStart) -> String? {
        guard phase != .idle else { return nil }
        switch start {
        case .started: return nil
        case .refused(let result):
            phase = .idle
            return result.text
        case .busy:
            phase = .idle
            return nil
        }
    }

    mutating func finished(_ completion: ClipboardReceiveCompletion, request: UUID) -> String? {
        guard tracks(request) else { return nil }
        phase = .idle
        return ClipboardReceiveResult(completion)?.text
    }

    mutating func messageChanged(_ message: String, messageID: ProductConnectionMessage? = nil) -> String? {
        guard phase != .idle, let result = ClipboardReceiveResult(message: message, messageID: messageID) else {
            return nil
        }
        if result == .progress {
            phase = .running
            return nil
        }
        phase = .idle
        return result.text
    }

    mutating func busyChanged(_ busy: Bool, message: String, messageID: ProductConnectionMessage? = nil) -> String? {
        guard phase == .running, !busy else { return nil }
        phase = .idle
        guard let result = ClipboardReceiveResult(message: message, messageID: messageID), result != .progress else {
            return ClipboardReceiveResult.failed.text
        }
        return result.text
    }
}
