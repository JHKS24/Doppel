import Foundation

public enum SharingContract {
    public static let schemaVersion = 1
    public static let maximumClipboardBytes = ProtocolLimits.maxClipboardBytes

    public static func transferName(_ name: String) throws -> String {
        let normalized = name.precomposedStringWithCanonicalMapping
        try validateName(normalized)
        return normalized
    }

    public static func validateName(_ name: String) throws {
        guard name.utf8.count <= 240 else { throw SharingError.invalidFileName }
        try validateLocalName(name)
    }

    public static func validateLocalName(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..",
            !name.contains("/"), !name.contains("\\"), !name.contains(":"),
            !name.unicodeScalars.contains(where: { $0.value < 32 || (127...159).contains($0.value) })
        else { throw SharingError.invalidFileName }
    }
}

public enum SharingError: LocalizedError, Sendable {
    case disabled, disconnected, invalidFileName, invalidManifest, clipboardTooLarge
    case fileChanged, verificationFailed, clipboardChanged, unavailable, requestRejected, commitUncertain

    public var errorDescription: String? {
        switch self {
        case .requestRejected: L10n.render("폰에서 요청을 처리하지 못했어요. 공유 설정, 권한, 저장 공간을 확인한 뒤 다시 시도해 주세요.")
        case .commitUncertain: L10n.render("폰의 저장 결과를 확인하지 못했어요. 중복 전송을 피하려면 내려받기 폴더를 먼저 확인해 주세요.")
        case .disabled: L10n.render("공유가 꺼져 있어요. 양쪽 기기의 설정에서 켜 주세요.")
        case .disconnected: L10n.render("폰에 연결되지 않았어요. 연결을 확인한 뒤 다시 시도해 주세요.")
        case .invalidFileName: L10n.render("이 파일 이름으로 저장할 수 없어요. 이름을 바꾼 뒤 다시 보내 주세요.")
        case .invalidManifest: L10n.render("파일 정보를 확인할 수 없어요. 목록을 새로고침한 뒤 다시 시도해 주세요.")
        case .clipboardTooLarge: L10n.render("복사한 내용이 너무 커요. 텍스트 파일로 저장해 보내 주세요.")
        case .fileChanged: L10n.render("전송 중에 원본 파일이 바뀌었어요. 파일을 닫고 다시 보내 주세요.")
        case .verificationFailed: L10n.render("받은 파일이 원본과 달라요. 원본은 그대로 두었으니 다시 보내 주세요.")
        case .clipboardChanged: L10n.render("새로 복사한 내용을 지키려고 가져오기를 멈췄어요. 다시 눌러 주세요.")
        case .unavailable: L10n.render("아직 받을 내용이 없어요. 폰에서 공유한 뒤 다시 시도해 주세요.")
        }
    }
}

public struct SharedFileManifest: Codable, Equatable, Sendable, Identifiable {
    public let schemaVersion: Int
    public let transferID: String
    public let name: String
    public let byteCount: Int64
    public let sha256: String
    public let mimeType: String
    public var id: String { transferID }

    public init(
        transferID: String, name: String, byteCount: Int64, sha256: String,
        mimeType: String = "application/octet-stream"
    ) throws {
        self.schemaVersion = SharingContract.schemaVersion
        self.transferID = transferID
        self.name = name
        self.byteCount = byteCount
        self.sha256 = sha256
        self.mimeType = mimeType
        try validate()
    }

    public func validate() throws {
        try SharingContract.validateName(name)
        guard schemaVersion == SharingContract.schemaVersion,
            UUID(uuidString: transferID)?.uuidString.caseInsensitiveCompare(transferID) == .orderedSame,
            byteCount >= 0,
            sha256.utf8.count == 64,
            sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
            !mimeType.isEmpty, mimeType.utf8.count <= 255,
            !mimeType.contains("\n"), !mimeType.contains("\r")
        else { throw SharingError.invalidManifest }
    }
}

public struct SharedClipboard: Codable, Sendable {
    public var oneTimeSensitive: Bool? = nil
    public let schemaVersion: Int
    public let eventID: String
    public let revision: Int64?
    public let text: String
    public let createdAtMilliseconds: Int64
    public var createdAtMacMilliseconds: Int64? = nil

    public init(text: String, observedAt: Date = Date()) throws {
        self.schemaVersion = SharingContract.schemaVersion
        self.eventID = UUID().uuidString.lowercased()
        self.revision = nil
        self.text = text
        self.createdAtMilliseconds = Int64(observedAt.timeIntervalSince1970 * 1_000)
        try validate()
    }

    public func validate() throws {
        guard schemaVersion == SharingContract.schemaVersion,
            UUID(uuidString: eventID)?.uuidString.caseInsensitiveCompare(eventID) == .orderedSame,
            createdAtMilliseconds > 0
        else { throw SharingError.invalidManifest }
        guard text.utf8.count <= SharingContract.maximumClipboardBytes else {
            throw SharingError.clipboardTooLarge
        }
    }
}

public struct SharedClipboardSnapshot: Codable, Sendable {
    public let schemaVersion: Int
    public let clipboard: SharedClipboard?
}
