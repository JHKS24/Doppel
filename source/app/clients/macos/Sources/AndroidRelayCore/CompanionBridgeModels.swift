import Foundation

public struct AndroidNotificationAction: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let kind: String
    public let title: String?
    public init(id: String, kind: String, title: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
    }
}

public struct AndroidNotificationSnapshot: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let packageName: String
    public let appName: String
    public let title: String
    public let body: String
    public let postedAtEpochMilliseconds: Int64
    public let isClearable: Bool
    public let canDismiss: Bool?
    public var isDismissible: Bool { canDismiss ?? isClearable }
    public let canDismissAll: Bool?
    public var isBulkDismissible: Bool { isDismissible && canDismissAll != false }
    public let hasExpandedContent: Bool?
    public let actions: [AndroidNotificationAction]?
    public let isOngoing: Bool?
    public let usesChronometer: Bool?
    public let fieldsV2: V2NotificationFields?
    public let groupAlertBehavior: NotificationGroupAlert?
    public let sourceProfileID: String?
    public let sourceIsCurrentProfile: Bool?
    public let sourceProfileKind: String?
    public let category: String?
    public let hasMessages: Bool?
    public let appPart: String?
    public let hasMediaSession: Bool?
    public let hiddenByAndroid: Bool?
    public let contentHidden: Bool?
    public var ownReply: String?
    public let incomingRevision: String?
    public var isContinuousStatus: Bool { isOngoing == true || usesChronometer == true || !isClearable }
    public var openAction: AndroidNotificationAction? { actions?.first { $0.kind == "open" } }
    public var replyAction: AndroidNotificationAction? { actions?.first { $0.kind == "reply" } }
    public var additionalActions: [AndroidNotificationAction] {
        actions?.filter { $0.kind == "action" && $0.title?.isEmpty == false } ?? []
    }
    public var readAction: AndroidNotificationAction? { actions?.first { $0.kind == "markRead" } }

    public init(
        id: String,
        packageName: String,
        appName: String,
        title: String,
        body: String,
        postedAtEpochMilliseconds: Int64,
        isClearable: Bool,
        actions: [AndroidNotificationAction]? = nil,
        isOngoing: Bool? = nil,
        usesChronometer: Bool? = nil,
        canDismiss: Bool? = nil,
        canDismissAll: Bool? = nil,
        hasExpandedContent: Bool? = nil,
        fieldsV2: V2NotificationFields? = nil,
        groupAlertBehavior: NotificationGroupAlert? = nil,
        sourceProfileID: String? = nil,
        sourceIsCurrentProfile: Bool? = nil,
        sourceProfileKind: String? = nil,
        category: String? = nil,
        hasMessages: Bool? = nil,
        appPart: String? = nil,
        hasMediaSession: Bool? = nil,
        hiddenByAndroid: Bool? = nil,
        contentHidden: Bool? = nil,
        ownReply: String? = nil,
        incomingRevision: String? = nil
    ) {
        self.id = id
        self.packageName = packageName
        self.appName = appName
        self.title = title
        self.body = body
        self.postedAtEpochMilliseconds = postedAtEpochMilliseconds
        self.isClearable = isClearable
        self.canDismiss = canDismiss
        self.canDismissAll = canDismissAll
        self.hasExpandedContent = hasExpandedContent
        self.actions = actions
        self.isOngoing = isOngoing
        self.usesChronometer = usesChronometer
        self.fieldsV2 = fieldsV2
        self.groupAlertBehavior = groupAlertBehavior
        self.sourceProfileKind = sourceProfileKind
        self.category = category
        self.hasMessages = hasMessages
        self.appPart = appPart
        self.hasMediaSession = hasMediaSession
        self.sourceProfileID = sourceProfileID
        self.sourceIsCurrentProfile = sourceIsCurrentProfile
        self.hiddenByAndroid = hiddenByAndroid
        self.contentHidden = contentHidden
        self.ownReply = ownReply
        self.incomingRevision = incomingRevision
    }
}

public struct AndroidNotificationSnapshotResponse: Codable, Equatable, Sendable {
    public let permissionGranted: Bool
    public let notifications: [AndroidNotificationSnapshot]
    public let sourceSession: String?
    public let sequence: UInt64?
    public let complete: Bool?
    public let pagingAvailable: Bool?
    public let listenerHealth: NotificationListenerState?
    public let observation: V2Observation?

    public init(
        permissionGranted: Bool, notifications: [AndroidNotificationSnapshot] = [],
        sourceSession: String? = nil, sequence: UInt64? = nil, complete: Bool? = nil,
        pagingAvailable: Bool? = nil, listenerHealth: NotificationListenerState? = nil,
        observation: V2Observation? = nil
    ) {
        self.permissionGranted = permissionGranted
        self.notifications = notifications
        self.sourceSession = sourceSession
        self.sequence = sequence
        self.complete = complete
        self.pagingAvailable = pagingAvailable
        self.listenerHealth = listenerHealth
        self.observation = observation
    }
}

public struct AndroidMessageThread: Codable, Equatable, Identifiable, Sendable {
    public var phoneNumberIdentity: V2PhoneNumberIdentity? = nil
    public var providerBox: V2MessageBox? = nil
    public let id: String
    public let displayName: String
    public let address: String
    public let lastMessage: String
    public var lastMessageKind: String? = nil
    public let updatedAtEpochMilliseconds: Int64
    public let unreadCount: Int
    public let newestIncomingAtEpochMilliseconds: Int64?
    public let newestOutgoingAtEpochMilliseconds: Int64?
    public let fieldsV2: V2MessageFields?
    public let participantsResolved: Bool?

    public init(
        id: String,
        displayName: String,
        address: String,
        lastMessage: String,
        updatedAtEpochMilliseconds: Int64,
        unreadCount: Int,
        fieldsV2: V2MessageFields? = nil,
        newestIncomingAtEpochMilliseconds: Int64? = nil,
        newestOutgoingAtEpochMilliseconds: Int64? = nil,
        participantsResolved: Bool? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.address = address
        self.lastMessage = lastMessage
        self.updatedAtEpochMilliseconds = updatedAtEpochMilliseconds
        self.fieldsV2 = fieldsV2
        self.unreadCount = max(0, unreadCount)
        self.newestIncomingAtEpochMilliseconds = newestIncomingAtEpochMilliseconds
        self.newestOutgoingAtEpochMilliseconds = newestOutgoingAtEpochMilliseconds
        self.participantsResolved = participantsResolved
    }
}

public struct AndroidMessageThreadResponse: Codable, Equatable, Sendable {
    public let permissionGranted: Bool
    public let requiredPermission: String?
    public let threads: [AndroidMessageThread]
    public var pagingAvailable: Bool? = nil
    public var mmsLimitsAvailable: Bool? = nil
    public var complete: Bool? = nil
    private enum CodingKeys: String, CodingKey {
        case permissionGranted, requiredPermission, threads, pagingAvailable, mmsLimitsAvailable, complete
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        permissionGranted = try values.decode(Bool.self, forKey: .permissionGranted)
        requiredPermission = try values.decodeIfPresent(String.self, forKey: .requiredPermission)
        pagingAvailable = try values.decodeIfPresent(Bool.self, forKey: .pagingAvailable)
        mmsLimitsAvailable = try values.decodeIfPresent(Bool.self, forKey: .mmsLimitsAvailable)
        complete = try values.decodeIfPresent(Bool.self, forKey: .complete)
        threads =
            permissionGranted
            ? try values.decode([AndroidMessageThread].self, forKey: .threads)
            : try values.decodeIfPresent([AndroidMessageThread].self, forKey: .threads) ?? []
    }

    public init(
        permissionGranted: Bool,
        requiredPermission: String? = nil,
        threads: [AndroidMessageThread] = []
    ) {
        self.permissionGranted = permissionGranted
        self.requiredPermission = requiredPermission
        self.threads = threads
    }
}

public struct AndroidTextMessage: Codable, Equatable, Identifiable, Sendable {
    public var phoneNumberIdentity: V2PhoneNumberIdentity? = nil
    public var unavailableRCS: [String]? = nil
    public var isUnread: Bool? = nil
    public let kind: String?
    public let subscriptionID: Int?
    public let attachments: [AndroidMessageAttachment]?
    public let id: String
    public let threadID: String
    public let address: String
    public let body: String
    public let sentAtEpochMilliseconds: Int64
    public let isOutgoing: Bool
    public let fieldsV2: V2MessageFields?
    public let partial: Bool?
    public let participantsResolved: Bool?
    public let providerBox: V2MessageBox?
    public let providerStatus: V2MessageStatus?

    public init(
        id: String,
        threadID: String,
        address: String,
        body: String,
        sentAtEpochMilliseconds: Int64,
        isOutgoing: Bool,
        kind: String? = nil,
        subscriptionID: Int? = nil,
        attachments: [AndroidMessageAttachment]? = nil,
        fieldsV2: V2MessageFields? = nil,
        partial: Bool? = nil,
        participantsResolved: Bool? = nil,
        providerBox: V2MessageBox? = nil,
        providerStatus: V2MessageStatus? = nil
    ) {
        self.id = id
        self.threadID = threadID
        self.address = address
        self.body = body
        self.sentAtEpochMilliseconds = sentAtEpochMilliseconds
        self.isOutgoing = isOutgoing
        self.kind = kind
        self.subscriptionID = subscriptionID
        self.attachments = attachments
        self.fieldsV2 = fieldsV2
        self.partial = partial
        self.participantsResolved = participantsResolved
        self.providerBox = providerBox
        self.providerStatus = providerStatus
    }
}
public struct AndroidMessageAttachment: Codable, Equatable, Identifiable, Sendable {
    public var unavailable: Bool? = nil
    public var unavailableReason: String? = nil
    public var fileTransfer: Bool? = nil
    public var thumbnailOnly: Bool? = nil
    public let id: String
    public let name: String
    public let mime: String
}

public struct AndroidTextMessageResponse: Codable, Equatable, Sendable {
    public let permissionGranted: Bool
    public let requiredPermission: String?
    public let messages: [AndroidTextMessage]
    private enum CodingKeys: String, CodingKey { case permissionGranted, requiredPermission, messages }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        permissionGranted = try values.decode(Bool.self, forKey: .permissionGranted)
        requiredPermission = try values.decodeIfPresent(String.self, forKey: .requiredPermission)
        messages =
            permissionGranted
            ? try values.decode([AndroidTextMessage].self, forKey: .messages)
            : try values.decodeIfPresent([AndroidTextMessage].self, forKey: .messages) ?? []
    }

    public init(
        permissionGranted: Bool,
        requiredPermission: String? = nil,
        messages: [AndroidTextMessage] = []
    ) {
        self.permissionGranted = permissionGranted
        self.requiredPermission = requiredPermission
        self.messages = messages
    }
}

public struct OutgoingSMSCommand: Codable, Equatable, Sendable {
    public let address: String
    public let body: String

    public init(address: String, body: String) {
        self.address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        self.body = body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isValid: Bool { !address.isEmpty && !body.isEmpty && body.count <= 10_000 }
}

public struct AndroidCallHistoryResponse: Codable, Equatable, Sendable {
    public let permissionGranted: Bool
    public let requiredPermission: String?
    public let calls: [CallHistoryPayload]

    public init(
        permissionGranted: Bool,
        requiredPermission: String? = nil,
        calls: [CallHistoryPayload] = []
    ) {
        self.permissionGranted = permissionGranted
        self.requiredPermission = requiredPermission
        self.calls = calls
    }
}

public struct CompanionSyncStatus: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let notificationRevision: Int64
    public let latestSmsTimestamp: Int64
    public let latestCallTimestamp: Int64
    public let clipboardRevision: Int64

    public init(
        schemaVersion: Int = 1,
        notificationRevision: Int64,
        latestSmsTimestamp: Int64,
        latestCallTimestamp: Int64,
        clipboardRevision: Int64
    ) {
        self.schemaVersion = schemaVersion
        self.notificationRevision = notificationRevision
        self.latestSmsTimestamp = latestSmsTimestamp
        self.latestCallTimestamp = latestCallTimestamp
        self.clipboardRevision = clipboardRevision
    }
}

public struct AndroidClipboardSnapshot: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let revision: Int64
    public let available: Bool
    public let text: String?
    public let source: String?
    public let updatedAtEpochMilliseconds: Int64?

    public init(
        schemaVersion: Int = 1,
        revision: Int64,
        available: Bool,
        text: String? = nil,
        source: String? = nil,
        updatedAtEpochMilliseconds: Int64? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.revision = revision
        self.available = available
        self.text = text
        self.source = source
        self.updatedAtEpochMilliseconds = updatedAtEpochMilliseconds
    }
}

public struct AndroidOutboundFile: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let fileName: String
    public let mimeType: String
    public let byteCount: Int64
    public let sha256: String
    public let offeredAtEpochMilliseconds: Int64

    public init(
        id: String,
        fileName: String,
        mimeType: String,
        byteCount: Int64,
        sha256: String,
        offeredAtEpochMilliseconds: Int64
    ) {
        self.id = id
        self.fileName = fileName
        self.mimeType = mimeType
        self.byteCount = max(byteCount, 0)
        self.sha256 = sha256.lowercased()
        self.offeredAtEpochMilliseconds = offeredAtEpochMilliseconds
    }

    public var isValid: Bool {
        TransferContract.isValidTransferID(id) && !fileName.isEmpty && byteCount >= 0
            && TransferContract.isValidSHA256(sha256)
    }
}

public struct AndroidOutboundFileListResponse: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let files: [AndroidOutboundFile]

    public init(schemaVersion: Int = 1, files: [AndroidOutboundFile]) {
        self.schemaVersion = schemaVersion
        self.files = files
    }
}

public struct AndroidFileUploadReceipt: Equatable, Sendable {
    public let localURL: URL
    public let remotePath: String
    public let byteCount: Int64
    public let sha256: String

    public init(localURL: URL, remotePath: String, byteCount: Int64, sha256: String) {
        self.localURL = localURL
        self.remotePath = remotePath
        self.byteCount = byteCount
        self.sha256 = sha256
    }
}

public enum CompanionBridgeError: LocalizedError, Sendable {
    case invalidPayload(String)
    case commandRejected(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPayload(let feature):
            L10n.render("Android 동반 앱의 \(feature) 응답을 읽지 못했어요. APK 버전을 확인해 주세요.")
        case .commandRejected(let command):
            L10n.render("Android 동반 앱이 \(command) 명령을 거부했어요. 권한과 연결 상태를 확인해 주세요.")
        }
    }
}
