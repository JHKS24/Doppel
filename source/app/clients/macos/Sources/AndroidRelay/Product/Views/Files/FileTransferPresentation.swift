import AndroidRelayCore
import Foundation

enum FileTransferDirection: Equatable, Sendable { case receive, send }

enum FileTransferIssue: Hashable, Sendable {
    case phoneStorage
    case stagingSpace
    case macStorage
    case destination
    case fileName(tooLong: Bool)
    case nameTaken, phoneFolderMissing
    case missingRoute
    case sourceChanged
    case expired
    case permission
    case busy
    case notFound
    case verification
    case disabled
    case disconnected
    case connectionChanged
    case unreadable
    case stalled
    case provider
    case outcomeUnknown
    case damagedRecord
    case notRegularFile
    case other

    static func classify(_ error: Error, direction: FileTransferDirection, name: String? = nil) -> FileTransferIssue {
        if error as? FileTransferJournal.Failure == .damagedRecord { return .damagedRecord }
        if case TransferContractError.notRegularFile? = error as? TransferContractError { return .notRegularFile }
        if let bulk = error as? BulkTransferError {
            switch bulk {
            case .remote(let code): return remote(code.rawValue, direction)
            case .sourceChanged: return .sourceChanged
            case .timedOut, .paused: return .stalled
            case .invalidAcknowledgement, .checking, .cancellationPending, .cancelled: return .other
            }
        }
        if let product = error as? ProductError {
            switch product {
            case .remote(let code): return remote(code, direction)
            case .changedDevice: return .connectionChanged
            case .notConnected: return .disconnected
            case .invalidFile: return direction == .send ? .unreadable : .destination
            case .hashMismatch: return .verification
            }
        }
        if let sharing = error as? SharingError {
            switch sharing {
            case .disabled: return .disabled
            case .disconnected: return .disconnected
            case .invalidFileName:
                return name.flatMap { FileNamePolicy.issue($0, direction: direction) } ?? .fileName(tooLong: false)
            case .fileChanged: return .sourceChanged
            case .verificationFailed: return .verification
            default: return .other
            }
        }
        if let cocoa = error as? CocoaError { return local(cocoa, direction) }
        let value = error as NSError
        if value.domain == NSPOSIXErrorDomain, let code = POSIXErrorCode(rawValue: Int32(value.code)) {
            return local(code, direction)
        }
        return .other
    }

    private static func remote(_ code: String, _ direction: FileTransferDirection) -> FileTransferIssue {
        switch code {
        case "space": direction == .send ? .phoneStorage : .stagingSpace
        case "expired": .expired
        case "permission": .permission
        case "busy": .busy
        case "not_found": .notFound
        case "corrupt": .verification
        case "source_changed": .sourceChanged
        case "disabled": .disabled
        case "name_taken": .nameTaken
        case "folder_missing": .phoneFolderMissing
        case "name": .fileName(tooLong: false)
        default: .other
        }
    }

    private static func local(_ code: POSIXErrorCode, _ direction: FileTransferDirection) -> FileTransferIssue {
        switch code {
        case .ENOSPC, .EDQUOT: direction == .receive ? .macStorage : .other
        case .EACCES, .EPERM, .EROFS, .ENOTSUP, .EOPNOTSUPP, .EXDEV, .ENOENT, .ENOTDIR:
            direction == .receive ? .destination : .unreadable
        default: .other
        }
    }

    private static func local(_ error: CocoaError, _ direction: FileTransferDirection) -> FileTransferIssue {
        switch error.code {
        case .fileWriteFileExists: .nameTaken
        case .fileWriteOutOfSpace: direction == .receive ? .macStorage : .other
        case .fileWriteNoPermission, .fileWriteVolumeReadOnly, .fileWriteUnknown, .fileNoSuchFile:
            direction == .receive ? .destination : .unreadable
        case .fileReadNoPermission, .fileReadNoSuchFile, .fileReadUnknown: .unreadable
        default: .other
        }
    }

    func message(_ direction: FileTransferDirection, shared: Bool = false, phone: String? = nil) -> String {
        if let phone, let named = named(phone, direction) { return named }
        return switch self {
        case .phoneStorage: L10n.render("폰에 파일을 저장할 공간이 부족해요.")
        case .stagingSpace: L10n.render("전송에 쓸 임시 공간이 부족해요. 다른 전송을 마친 뒤 다시 시도해 주세요.")
        case .macStorage: L10n.render("Mac의 저장 공간이 부족해요. 공간을 비운 뒤 다시 받아 주세요.")
        case .destination: L10n.render("이 폴더에 안전하게 저장할 수 없어요. 다른 폴더를 선택해 주세요.")
        case .fileName(let tooLong):
            switch (direction, tooLong) {
            case (.send, true): L10n.render("파일 이름을 줄여 주세요. 이름은 240바이트까지 쓸 수 있고, 한글은 한 글자가 3바이트예요.")
            case (.receive, true): L10n.render("폰에서 파일 이름을 줄인 뒤 다시 받아 주세요. 이름은 240바이트까지 쓸 수 있고, 한글은 한 글자가 3바이트예요.")
            case (.send, false): L10n.render("파일 이름에 쓸 수 없는 문자가 있어요. 이름을 바꾼 뒤 다시 보내 주세요.")
            case (.receive, false): L10n.render("파일 이름에 Mac에서 쓸 수 없는 문자가 있어요. 폰에서 이름을 바꾼 뒤 다시 받아 주세요.")
            }
        case .sourceChanged:
            if direction == .send {
                L10n.render("보내는 동안 파일이 바뀌었어요. 다시 보내 주세요.")
            } else if shared {
                L10n.render("이 파일은 이어서 받을 수 없어요. 폰에서 다시 보내 주세요.")
            } else {
                L10n.render("받는 동안 폰의 원본 파일이 바뀌었어요. 다시 받아 주세요.")
            }
        case .expired: L10n.render("전송 준비 시간이 지났어요. 다시 시도해 주세요.")
        case .missingRoute: L10n.render("전송 경로 기록이 없어 이어갈 수 없어요.")
        case .nameTaken:
            direction == .send
                ? L10n.render("폰에 같은 이름의 항목이 있어요. Mac에서 이름을 바꾼 뒤 다시 보내 주세요.")
                : L10n.render("같은 이름의 항목이 있어요. 다른 이름을 입력해 주세요.")
        case .phoneFolderMissing: L10n.render("폰에서 폴더를 찾지 못했어요. 목록을 새로고침하고 폴더를 다시 선택해 주세요.")
        case .permission: L10n.render("폰에서 파일 접근 권한을 확인해 주세요.")
        case .busy: L10n.render("폰이 다른 전송을 처리하고 있어요. 잠시 뒤 다시 시도해 주세요.")
        case .notFound: L10n.render("폰에서 파일을 찾지 못했어요. 목록을 새로 고친 뒤 다시 시도해 주세요.")
        case .verification:
            direction == .receive
                ? L10n.render("받은 내용이 원본과 달라 저장하지 않았어요. 다시 받아 주세요.")
                : L10n.render("폰이 받은 내용이 원본과 달라 저장하지 않았어요. 다시 보내 주세요.")
        case .disabled: L10n.render("파일 공유가 꺼져 있어요. 두 기기의 설정에서 켜 주세요.")
        case .disconnected: L10n.render("폰 연결이 끊겼어요. 다시 연결되면 다시 시도해 주세요.")
        case .connectionChanged: L10n.render("연결된 폰이나 연결 방식이 바뀌어 멈췄어요. 다시 시도해 주세요.")
        case .unreadable: L10n.render("파일을 읽지 못했어요. 파일 접근 권한을 확인해 주세요.")
        case .stalled:
            direction == .receive
                ? L10n.render("한동안 전송이 진행되지 않았어요. 다시 받아 주세요.") : L10n.render("한동안 전송이 진행되지 않았어요. 다시 보내 주세요.")
        case .provider: L10n.render("파일을 준비하지 못했어요. 다시 끌어 놓아 주세요.")
        case .notRegularFile: L10n.render("파일만 보낼 수 있어요. 폴더는 안의 파일을 골라 보내 주세요.")
        case .damagedRecord: L10n.render("전송 기록이 손상돼 이어 갈 수 없어요. 손상된 기록을 따로 보관한 뒤 새로 받을 수 있어요.")
        case .outcomeUnknown:
            direction == .receive
                ? L10n.render("결과를 확인할 수 없어요. 저장 폴더를 확인해 주세요.")
                : L10n.render("결과를 확인할 수 없어요. 폰의 다운로드 폴더를 확인해 주세요.")
        case .other:
            direction == .receive
                ? L10n.render("받지 못했어요. 연결과 저장 폴더를 확인한 뒤 다시 시도해 주세요.")
                : L10n.render("보내지 못했어요. 연결과 파일 접근 권한을 확인해 주세요.")
        }
    }

    private func named(_ phone: String, _ direction: FileTransferDirection) -> String? {
        switch self {
        case .phoneStorage: L10n.render("\(phone)에 파일을 저장할 공간이 부족해요.")
        case .permission: L10n.render("\(phone)에서 파일 접근 권한을 확인해 주세요.")
        case .disconnected: L10n.render("\(phone) 연결이 끊겼어요. 다시 연결되면 다시 시도해 주세요.")
        case .connectionChanged: L10n.render("연결된 폰이나 연결 방식이 바뀌어 멈췄어요. \(phone)에 다시 연결한 뒤 시도해 주세요.")
        case .outcomeUnknown where direction == .send: L10n.render("결과를 확인할 수 없어요. \(phone)의 다운로드 폴더를 확인해 주세요.")
        default: nil
        }
    }

    var continues: Bool {
        switch self {
        case .busy, .disconnected, .connectionChanged, .disabled, .stalled, .other: true
        default: false
        }
    }

    var allowsRetry: Bool {
        switch self {
        case .fileName, .provider, .disabled, .destination, .outcomeUnknown, .damagedRecord, .notRegularFile,
            .nameTaken, .phoneFolderMissing, .missingRoute:
            false
        default: true
        }
    }
}

enum FileNamePolicy {
    static let maximumBytes = 240
    static func phoneFolderName(_ input: String) -> String? {
        try? SharingContract.transferName(input.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func issue(_ name: String, direction: FileTransferDirection = .receive) -> FileTransferIssue? {
        do {
            if direction == .send {
                _ = try SharingContract.transferName(name)
            } else {
                try SharingContract.validateName(name)
            }
            return nil
        } catch {
            let checked = direction == .send ? name.precomposedStringWithCanonicalMapping : name
            return .fileName(tooLong: checked.utf8.count > maximumBytes)
        }
    }
}

enum FileTransferRowStatus: Equatable {
    case preparing
    case queued
    case transferring(confirmed: Int64, total: Int64?)
    case confirming
    case rechecking
    case checking
    case paused
    case cancelling
    case completed
    case cancelled
    case failed(FileTransferIssue)

    static func current(
        phase: FileTransferPhase, resolved: Bool, reconciling: Bool, moving: Bool, confirming: Bool,
        total: Int64?, confirmed: Int64, issue: FileTransferIssue?
    ) -> FileTransferRowStatus {
        switch phase {
        case .preparing: return resolved ? (reconciling ? .rechecking : .queued) : .preparing
        case .transferring:
            if reconciling { return .rechecking }
            if confirming { return .confirming }
            if let total, total > 0, confirmed >= total { return .confirming }
            if total == nil && !moving { return .preparing }
            return .transferring(confirmed: confirmed, total: total)
        case .checking: return .checking
        case .paused: return .paused
        case .cancelling: return .cancelling
        case .completed: return .completed
        case .cancelled: return .cancelled
        case .failed: return .failed(issue ?? .other)
        }
    }

    var isSettled: Bool {
        switch self {
        case .preparing, .queued, .transferring, .confirming, .rechecking: false
        default: true
        }
    }

    var canCancel: Bool { !isSettled && self != .rechecking }

    var isOver: Bool {
        switch self {
        case .completed, .cancelled, .failed: true
        default: false
        }
    }

    var needsAttention: Bool {
        switch self {
        case .checking, .paused, .cancelling, .failed: true
        default: false
        }
    }
}

enum FileTransferRowAction: Hashable {
    case cancel, resume, recheck, retry, chooseFolder, reveal, recoverRecords

    static func available(
        for status: FileTransferRowStatus, direction: FileTransferDirection,
        resumable: Bool, reachable: Bool, saved: Bool, retryable: Bool = true
    ) -> [FileTransferRowAction] {
        let actions = allActions(
            for: status, direction: direction, resumable: resumable, reachable: reachable, saved: saved)
        return retryable ? actions : actions.filter { $0 != .retry && $0 != .chooseFolder }
    }

    private static func allActions(
        for status: FileTransferRowStatus, direction: FileTransferDirection,
        resumable: Bool, reachable: Bool, saved: Bool
    ) -> [FileTransferRowAction] {
        switch status {
        case .preparing, .queued, .transferring, .confirming: return [.cancel]
        case .rechecking: return []
        case .checking: return reachable ? [.recheck] : []
        case .cancelling: return reachable ? [.recheck] : []
        case .paused:
            guard reachable else { return [] }
            return resumable ? [.resume, .cancel] : [.retry]
        case .completed: return direction == .receive && saved ? [.reveal] : []
        case .cancelled: return reachable ? [.retry] : []
        case .failed(let issue):
            if issue == .destination { return reachable ? [.chooseFolder] : [] }
            if issue == .damagedRecord { return [.recoverRecords] }
            return reachable && issue.allowsRetry ? [.retry] : []
        }
    }

    func title(_ direction: FileTransferDirection) -> String {
        switch self {
        case .cancel: L10n.render("취소")
        case .resume: L10n.render("이어서 전송")
        case .recheck: L10n.render("다시 확인")
        case .recoverRecords: L10n.render("손상된 전송 기록 복구")
        case .retry: direction == .receive ? L10n.render("다시 받기") : L10n.render("다시 보내기")
        case .chooseFolder: L10n.render("다른 폴더 선택")
        case .reveal: L10n.render("Finder에서 보기")
        }
    }
}

@MainActor enum FileTransferRowText {
    static func phoneNames(_ transfers: [FileReceiveTransfer], devices: [PairedDevice]) -> [String: String] {
        guard Set(transfers.map(\.deviceID)).count > 1 else { return [:] }
        return Dictionary(
            devices.compactMap { device in device.deviceID.map { ($0, device.name) } },
            uniquingKeysWith: { first, _ in first })
    }

    static func detail(
        _ status: FileTransferRowStatus, direction: FileTransferDirection,
        remainingSeconds: Int?, phone: String? = nil
    ) -> String {
        if let phone {
            switch (status, direction) {
            case (.completed, .send): return L10n.render("\(phone)에 저장됨")
            case (.checking, .send): return L10n.render("\(phone)에 저장됐는지 확인하는 중이에요")
            case (.paused, .send): return L10n.render("\(phone)에 보내다가 멈춤")
            case (.paused, .receive): return L10n.render("\(phone)에서 받다가 멈춤")
            default: break
            }
        }
        switch status {
        case .preparing: return L10n.render("파일 준비 중")
        case .queued: return L10n.render("대기 중")
        case .transferring(let confirmed, let total):
            guard let total, total > 0 else {
                return direction == .receive ? L10n.render("받는 중") : L10n.render("보내는 중")
            }
            let bytes = L10n.render("\(RelayFormat.byteCount(confirmed)) / \(RelayFormat.byteCount(total))")
            if let remainingSeconds, remainingSeconds > 60 {
                return L10n.render("\(bytes), 약 \((remainingSeconds + 59) / 60)분 남음")
            }
            if let remainingSeconds { return L10n.render("\(bytes), 약 \(remainingSeconds)초 남음") }
            return direction == .receive ? L10n.render("\(bytes) 받는 중") : L10n.render("\(bytes) 보내는 중")
        case .confirming: return L10n.render("저장 결과 확인 중")
        case .rechecking: return L10n.render("전송 상태 확인 중")
        case .checking:
            return direction == .receive
                ? L10n.render("받은 파일이 저장됐는지 확인하는 중이에요")
                : L10n.render("폰에 저장됐는지 확인하는 중이에요")
        case .paused: return L10n.render("멈춤")
        case .cancelling: return L10n.render("취소 확인 중")
        case .completed: return direction == .receive ? L10n.render("Mac에 저장됨") : L10n.render("폰에 저장됨")
        case .cancelled: return L10n.render("취소됨")
        case .failed(let issue): return issue.message(direction, phone: phone)
        }
    }
}

struct FileTransferPace: Equatable, Sendable {
    private(set) var startBytes: Int64?
    private(set) var startTime: TimeInterval = 0
    private(set) var lastBytes: Int64 = 0
    private(set) var lastTime: TimeInterval = 0

    mutating func reset() { self = FileTransferPace() }

    mutating func record(_ bytes: Int64, at time: TimeInterval) {
        if startBytes == nil {
            startBytes = bytes
            startTime = time
        }
        lastBytes = bytes
        lastTime = time
    }

    func remainingSeconds(total: Int64?) -> Int? {
        guard let total, let startBytes, lastBytes < total else { return nil }
        let elapsed = lastTime - startTime
        let moved = lastBytes - startBytes
        guard elapsed >= 0.5, moved > 0 else { return nil }
        let estimate = elapsed * Double(total - lastBytes) / Double(moved)
        guard estimate.isFinite, estimate < Double(Int.max) else { return nil }
        return max(1, Int(estimate.rounded(.up)))
    }
}

enum FileSendAdmission {
    static func issue(_ url: URL) -> FileTransferIssue? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return nil }
        return values.isRegularFile == true && values.isSymbolicLink != true ? nil : .notRegularFile
    }
}
