import Foundation

public enum MacControlContract {
    public static let format = "mac-controls-v1"
    public static let maximumRequestLifetimeMilliseconds: Int64 = 60_000
    public static let phoneOffMaximumSeconds: Double = 604_800

    public static func clampedUnit(_ value: Double) -> Double? {
        guard value.isFinite else { return nil }
        return min(max(value, 0), 1)
    }

    static func localDeadline(now: Int64, lifetimeMilliseconds: Int64) -> Int64 {
        let (deadline, overflow) = now.addingReportingOverflow(lifetimeMilliseconds)
        return overflow ? Int64.max : deadline
    }
}

public enum MacControlAction: String, Codable, CaseIterable, Sendable {
    case doppChat, doppReminders, clipboardHistory
    case helperSync, helperContext, helperApply, helperInference, helperInferenceResult, helperInferenceCancel
    case getState
    case lock
    case setBrightness
    case setVolume
    case getAudioOutputs, setAudioOutput, findMac, stopFindMac, findSound
    case trackpad
    case mediaState, mediaCommand
    case notifications
    case permissionRequest
    case enableAllFeatures
    case checkCompanionUpdate, installCompanionUpdate
    case sendClipboardToPhone, phoneOff
}

public enum MacControlErrorCode: String, Codable, Equatable, Sendable, Error {
    case invalidRequest
    case stale
    case unsupported
    case noInternalDisplay
    case noAudioDevice
    case permissionDenied
    case executionFailed
    case leaseBusy, secureInput, locked
    case clipboardEmpty, sharingOff, clipboardSending
}

public enum MacControlHardwareError: Error, Equatable, Sendable {
    case unsupported
    case noInternalDisplay
    case noAudioDevice
    case permissionDenied
    case executionFailed

    public var code: MacControlErrorCode {
        switch self {
        case .unsupported: .unsupported
        case .noInternalDisplay: .noInternalDisplay
        case .noAudioDevice: .noAudioDevice
        case .permissionDenied: .permissionDenied
        case .executionFailed: .executionFailed
        }
    }
}

public struct MacControlRequest: Codable, Equatable, Sendable {
    public let action: MacControlAction
    public let sequence: Int64
    public let session: String
    public let value: Double?
    public let muted: Bool?
    public let outputID: String?
    public let outputRevision: String?
    public let findToken: String?
    public let findSound: MacFindInput?
    public let input: MacTrackpadInput?
    public let media: MacMediaInput?
    public let artwork: MacArtworkRequest?
    public let notifications: MacNotificationInput?
    public let dopp: DoppChatQuery?
    public let clipboard: ClipboardHistoryQuery?
    public let helper: HelperWireRequest?
    public let permission: PermissionRequestInput?
    public let expiresAtEpochMilliseconds: Int64
    fileprivate var phoneHold = false
    fileprivate var requestID: String?

    public init(
        action: MacControlAction,
        sequence: Int64,
        session: String,
        value: Double? = nil,
        muted: Bool? = nil,
        outputID: String? = nil, outputRevision: String? = nil, findToken: String? = nil,
        expiresAtEpochMilliseconds: Int64, input: MacTrackpadInput? = nil, media: MacMediaInput? = nil,
        artwork: MacArtworkRequest? = nil,
        notifications: MacNotificationInput? = nil, permission: PermissionRequestInput? = nil,
        helper: HelperWireRequest? = nil,
        dopp: DoppChatQuery? = nil, clipboard: ClipboardHistoryQuery? = nil, findSound: MacFindInput? = nil
    ) {
        self.action = action
        self.sequence = sequence
        self.session = session
        self.value = value
        self.muted = muted
        self.outputID = outputID
        self.outputRevision = outputRevision
        self.findToken = findToken
        self.findSound = findSound
        self.input = input
        self.media = media
        self.artwork = artwork
        self.notifications = notifications
        self.permission = permission
        self.helper = helper
        self.dopp = dopp
        self.clipboard = clipboard
        self.expiresAtEpochMilliseconds = expiresAtEpochMilliseconds
    }

    private enum CodingKeys: String, CodingKey {
        case action, sequence, session, value, muted, outputID, outputRevision, findToken, findSound,
            expiresAtEpochMilliseconds, input, media, artwork, notifications, permission, helper, dopp, clipboard
    }
    public init(from decoder: Decoder) throws {
        try rejectMacControlUnknownFields(
            decoder,
            allowed: [
                "action", "sequence", "session", "value", "muted", "outputID", "outputRevision", "findToken",
                "findSound", "expiresAtEpochMilliseconds", "input", "media", "artwork", "notifications", "permission",
                "helper", "dopp", "clipboard",
            ])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            action: try c.decode(MacControlAction.self, forKey: .action),
            sequence: try c.decode(Int64.self, forKey: .sequence),
            session: try c.decode(String.self, forKey: .session),
            value: try c.decodeIfPresent(Double.self, forKey: .value),
            muted: try c.decodeIfPresent(Bool.self, forKey: .muted),
            outputID: try c.decodeIfPresent(String.self, forKey: .outputID),
            outputRevision: try c.decodeIfPresent(String.self, forKey: .outputRevision),
            findToken: try c.decodeIfPresent(String.self, forKey: .findToken),
            expiresAtEpochMilliseconds: try c.decode(Int64.self, forKey: .expiresAtEpochMilliseconds),
            input: try c.decodeIfPresent(MacTrackpadInput.self, forKey: .input),
            media: try c.decodeIfPresent(MacMediaInput.self, forKey: .media),
            artwork: try c.decodeIfPresent(MacArtworkRequest.self, forKey: .artwork),
            notifications: try c.decodeIfPresent(MacNotificationInput.self, forKey: .notifications),
            permission: try c.decodeIfPresent(PermissionRequestInput.self, forKey: .permission),
            helper: try c.decodeIfPresent(HelperWireRequest.self, forKey: .helper),
            dopp: try c.decodeIfPresent(DoppChatQuery.self, forKey: .dopp),
            clipboard: try c.decodeIfPresent(ClipboardHistoryQuery.self, forKey: .clipboard),
            findSound: try c.decodeIfPresent(MacFindInput.self, forKey: .findSound))
    }

    public func normalized(nowEpochMilliseconds now: Int64, sentAtEpochMilliseconds sentAt: Int64? = nil) throws
        -> MacControlRequest
    {
        guard sequence > 0, UUID(uuidString: session) != nil else { throw MacControlErrorCode.invalidRequest }
        let clockProbe = action == .permissionRequest && permission?.operation == .clock
        if clockProbe, expiresAtEpochMilliseconds != 0 { throw MacControlErrorCode.invalidRequest }
        if !clockProbe, action != .permissionRequest, let sentAt {
            let (declaredLifetime, lifetimeOverflow) = expiresAtEpochMilliseconds.subtractingReportingOverflow(sentAt)
            if !lifetimeOverflow, (0...MacControlContract.maximumRequestLifetimeMilliseconds).contains(declaredLifetime)
            {
                let (localDeadline, deadlineOverflow) = now.addingReportingOverflow(declaredLifetime)
                guard !deadlineOverflow else { throw MacControlErrorCode.invalidRequest }
                return try withDeliveryDeadline(localDeadline).normalized(nowEpochMilliseconds: now)
            }
        }
        let (remaining, overflow) =
            clockProbe ? (Int64(0), false) : expiresAtEpochMilliseconds.subtractingReportingOverflow(now)
        guard !overflow else { throw MacControlErrorCode.invalidRequest }
        if !clockProbe {
            guard remaining >= 0 else { throw MacControlErrorCode.stale }
            guard remaining <= MacControlContract.maximumRequestLifetimeMilliseconds else {
                throw MacControlErrorCode.invalidRequest
            }
        }
        if let artwork {
            guard action == .mediaState || action == .mediaCommand else { throw MacControlErrorCode.invalidRequest }
            try artwork.validate()
        }
        guard action == .setAudioOutput || (outputID == nil && outputRevision == nil),
            action == .trackpad || input == nil,
            action == .mediaCommand || media == nil,
            action == .notifications || notifications == nil,
            action == .doppChat || dopp == nil,
            action == .clipboardHistory || clipboard == nil,
            action == .permissionRequest || permission == nil,
            action == .findSound || action == .findMac || findSound == nil,
            action == .findMac || action == .stopFindMac || findToken == nil
        else { throw MacControlErrorCode.invalidRequest }
        guard HelperWire.actions.contains(action.rawValue) || helper == nil else {
            throw MacControlErrorCode.invalidRequest
        }
        switch action {
        case .doppChat:
            guard let dopp, value == nil, muted == nil else { throw MacControlErrorCode.invalidRequest }
            try dopp.validate()
            return self
        case .clipboardHistory:
            guard let clipboard, value == nil, muted == nil else { throw MacControlErrorCode.invalidRequest }
            try clipboard.validate()
            return self
        case .helperSync, .helperContext, .helperApply, .helperInference, .helperInferenceResult,
            .helperInferenceCancel:
            guard let helper, value == nil, muted == nil,
                action.rawValue == HelperWire.action(helper.value["kind"].string ?? "")
            else { throw MacControlErrorCode.invalidRequest }
            return self
        case .enableAllFeatures, .doppReminders:
            guard value == nil, muted == nil else { throw MacControlErrorCode.invalidRequest }
            return self
        case .permissionRequest:
            guard let permission, !permission.category.isPhone, value == nil, muted == nil else {
                throw MacControlErrorCode.invalidRequest
            }
            try permission.validate()
            return self
        case .notifications:
            guard let notifications, value == nil, muted == nil else { throw MacControlErrorCode.invalidRequest }
            try notifications.validate()
            return self
        case .sendClipboardToPhone:
            guard value == nil, muted == nil else { throw MacControlErrorCode.invalidRequest }
            return self
        case .phoneOff:
            guard let value, value.isFinite, value >= 0, value <= MacControlContract.phoneOffMaximumSeconds,
                muted == nil
            else {
                throw MacControlErrorCode.invalidRequest
            }
            return self
        case .mediaCommand:
            guard let media, value == nil, muted == nil else { throw MacControlErrorCode.invalidRequest }
            try media.validate()
            return self
        case .mediaState:
            guard value == nil, muted == nil else { throw MacControlErrorCode.invalidRequest }
            return self
        case .trackpad:
            guard let input, value == nil, muted == nil else { throw MacControlErrorCode.invalidRequest }
            try input.validate()
            return self
        case .getAudioOutputs, .getState, .lock, .checkCompanionUpdate, .installCompanionUpdate:
            guard value == nil, muted == nil else { throw MacControlErrorCode.invalidRequest }
            return self
        case .setAudioOutput:
            guard value == nil, muted == nil, let outputID, let outputRevision,
                macControlHex(outputID, length: 32), macControlHex(outputRevision, length: 64)
            else { throw MacControlErrorCode.invalidRequest }
            return self
        case .findSound:
            guard let findSound, findSound.valid, !findSound.startsFind, value == nil, muted == nil else {
                throw MacControlErrorCode.invalidRequest
            }
            return self
        case .findMac, .stopFindMac:
            if let findSound, !findSound.valid || !findSound.startsFind { throw MacControlErrorCode.invalidRequest }
            guard value == nil, muted == nil, let findToken, UUID(uuidString: findToken) != nil else {
                throw MacControlErrorCode.invalidRequest
            }
            return self
        case .setBrightness:
            guard let value, muted == nil, let bounded = MacControlContract.clampedUnit(value) else {
                throw MacControlErrorCode.invalidRequest
            }
            return MacControlRequest(
                action: action, sequence: sequence, session: session, value: bounded,
                expiresAtEpochMilliseconds: expiresAtEpochMilliseconds)
        case .setVolume:
            guard value != nil || muted != nil else { throw MacControlErrorCode.invalidRequest }
            let bounded: Double?
            if let value {
                guard let valid = MacControlContract.clampedUnit(value) else {
                    throw MacControlErrorCode.invalidRequest
                }
                bounded = valid
            } else {
                bounded = nil
            }
            return MacControlRequest(
                action: action, sequence: sequence, session: session, value: bounded, muted: muted,
                expiresAtEpochMilliseconds: expiresAtEpochMilliseconds)
        }
    }

    private func withDeliveryDeadline(_ deadline: Int64) -> MacControlRequest {
        MacControlRequest(
            action: action, sequence: sequence, session: session, value: value, muted: muted,
            outputID: outputID, outputRevision: outputRevision, findToken: findToken,
            expiresAtEpochMilliseconds: deadline, input: input, media: media, artwork: artwork,
            notifications: notifications, permission: permission, helper: helper, dopp: dopp, clipboard: clipboard,
            findSound: findSound)
    }
}

public struct MacControlAudioState: Codable, Equatable, Sendable {
    public let volume: Double
    public let muted: Bool?
    public let selectedOutputID: String?

    public init(volume: Double, muted: Bool?, selectedOutputID: String? = nil) {
        self.volume = volume
        self.muted = muted
        self.selectedOutputID = selectedOutputID
    }
}

public struct MacControlOutputDevice: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
    private enum CodingKeys: String, CodingKey { case id, name }
    public init(from decoder: Decoder) throws {
        try rejectMacControlUnknownFields(decoder, allowed: ["id", "name"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), name: try c.decode(String.self, forKey: .name))
    }
}

public struct MacControlState: Codable, Equatable, Sendable {
    public let accessibilityGranted: Bool?
    public let screenRecordingGranted: Bool?
    public let companionUpdateVersion: Int64?
    public let macNotifications: MacNotificationSnapshot?
    public let mediaPlayers: [MacMediaPlayer]?
    public let trackpadSupported: Bool?
    public let trackpadError: MacControlErrorCode?
    public let lockSupported: Bool?
    public let brightness: Double?
    public let brightnessError: MacControlErrorCode?
    public let volume: Double?
    public let muted: Bool?
    public let volumeError: MacControlErrorCode?

    public let audioOutputSupported: Bool?
    public let audioOutputs: [MacControlOutputDevice]?
    public let selectedOutputID: String?
    public let outputRevision: String?
    public let findMacSupported: Bool?
    public let findMacEnabled: Bool?
    public let findMacActive: Bool?
    public let findMacToken: String?
    public let findReport: MacFindReport?

    public init(
        lockSupported: Bool? = nil,
        brightness: Double? = nil,
        brightnessError: MacControlErrorCode? = nil,
        volume: Double? = nil,
        muted: Bool? = nil,
        volumeError: MacControlErrorCode? = nil,
        audioOutputSupported: Bool? = nil,
        audioOutputs: [MacControlOutputDevice]? = nil,
        selectedOutputID: String? = nil,
        outputRevision: String? = nil,
        findMacSupported: Bool? = nil,
        findMacEnabled: Bool? = nil,
        findMacActive: Bool? = nil,
        findMacToken: String? = nil, findReport: MacFindReport? = nil, trackpadSupported: Bool? = nil,
        trackpadError: MacControlErrorCode? = nil, mediaPlayers: [MacMediaPlayer]? = nil,
        macNotifications: MacNotificationSnapshot? = nil, companionUpdateVersion: Int64? = nil,
        accessibilityGranted: Bool? = nil, screenRecordingGranted: Bool? = nil
    ) {
        self.lockSupported = lockSupported
        self.brightness = brightness
        self.brightnessError = brightnessError
        self.volume = volume
        self.muted = muted
        self.volumeError = volumeError
        self.audioOutputSupported = audioOutputSupported
        self.audioOutputs = audioOutputs
        self.selectedOutputID = selectedOutputID
        self.outputRevision = outputRevision
        self.findMacSupported = findMacSupported
        self.findMacEnabled = findMacEnabled
        self.findMacActive = findMacActive
        self.findMacToken = findMacToken
        self.findReport = findReport
        self.trackpadSupported = trackpadSupported
        self.trackpadError = trackpadError
        self.mediaPlayers = mediaPlayers
        self.macNotifications = macNotifications
        self.companionUpdateVersion = companionUpdateVersion
        self.accessibilityGranted = accessibilityGranted
        self.screenRecordingGranted = screenRecordingGranted
    }
    private enum CodingKeys: String, CodingKey {
        case lockSupported, brightness, brightnessError, volume, muted, volumeError, audioOutputSupported, audioOutputs,
            selectedOutputID, outputRevision, findMacSupported, findMacEnabled, findMacActive, findMacToken, findReport,
            trackpadSupported, trackpadError, mediaPlayers, macNotifications, companionUpdateVersion,
            accessibilityGranted, screenRecordingGranted
    }
    public init(from decoder: Decoder) throws {
        try rejectMacControlUnknownFields(
            decoder,
            allowed: [
                "lockSupported", "brightness", "brightnessError", "volume", "muted", "volumeError",
                "audioOutputSupported", "audioOutputs", "selectedOutputID", "outputRevision", "findMacSupported",
                "findMacEnabled", "findMacActive", "findMacToken", "findReport", "trackpadSupported", "trackpadError",
                "mediaPlayers", "macNotifications", "companionUpdateVersion", "accessibilityGranted",
                "screenRecordingGranted",
            ])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            lockSupported: try c.decodeIfPresent(Bool.self, forKey: .lockSupported),
            brightness: try c.decodeIfPresent(Double.self, forKey: .brightness),
            brightnessError: try c.decodeIfPresent(MacControlErrorCode.self, forKey: .brightnessError),
            volume: try c.decodeIfPresent(Double.self, forKey: .volume),
            muted: try c.decodeIfPresent(Bool.self, forKey: .muted),
            volumeError: try c.decodeIfPresent(MacControlErrorCode.self, forKey: .volumeError),
            audioOutputSupported: try c.decodeIfPresent(Bool.self, forKey: .audioOutputSupported),
            audioOutputs: try c.decodeIfPresent([MacControlOutputDevice].self, forKey: .audioOutputs),
            selectedOutputID: try c.decodeIfPresent(String.self, forKey: .selectedOutputID),
            outputRevision: try c.decodeIfPresent(String.self, forKey: .outputRevision),
            findMacSupported: try c.decodeIfPresent(Bool.self, forKey: .findMacSupported),
            findMacEnabled: try c.decodeIfPresent(Bool.self, forKey: .findMacEnabled),
            findMacActive: try c.decodeIfPresent(Bool.self, forKey: .findMacActive),
            findMacToken: try c.decodeIfPresent(String.self, forKey: .findMacToken),
            findReport: try c.decodeIfPresent(MacFindReport.self, forKey: .findReport),
            trackpadSupported: try c.decodeIfPresent(Bool.self, forKey: .trackpadSupported),
            trackpadError: try c.decodeIfPresent(MacControlErrorCode.self, forKey: .trackpadError),
            mediaPlayers: try c.decodeIfPresent([MacMediaPlayer].self, forKey: .mediaPlayers),
            macNotifications: try c.decodeIfPresent(MacNotificationSnapshot.self, forKey: .macNotifications),
            companionUpdateVersion: try c.decodeIfPresent(Int64.self, forKey: .companionUpdateVersion),
            accessibilityGranted: c.contains(.accessibilityGranted)
                ? try c.decode(Bool.self, forKey: .accessibilityGranted) : nil,
            screenRecordingGranted: c.contains(.screenRecordingGranted)
                ? try c.decode(Bool.self, forKey: .screenRecordingGranted) : nil
        )
        try validate()
    }
    public func validate() throws {
        try macNotifications?.validate()
        if let mediaPlayers {
            guard mediaPlayers.count <= 3, mediaPlayers.filter({ $0.commands != nil }).count <= 1,
                mediaPlayers.filter({ $0.artwork != nil }).count <= 1,
                Set(mediaPlayers.map(\.id)).count == mediaPlayers.count
            else { throw V2Error.invalid }
            try mediaPlayers.forEach { try $0.validate() }
        }
        if let audioOutputs {
            guard Set(audioOutputs.map(\.id)).count == audioOutputs.count,
                audioOutputs.allSatisfy({
                    macControlHex($0.id, length: 32) && !$0.name.isEmpty && $0.name.utf8.count <= 96
                })
            else { throw V2Error.invalid }
            if let selectedOutputID, !audioOutputs.contains(where: { $0.id == selectedOutputID }) {
                throw V2Error.invalid
            }
        }
        if let selectedOutputID, !macControlHex(selectedOutputID, length: 32) { throw V2Error.invalid }
        if let outputRevision, !macControlHex(outputRevision, length: 64) { throw V2Error.invalid }
        try findReport?.validate(active: findMacActive, token: findMacToken)
        if let findMacToken, UUID(uuidString: findMacToken) == nil || findMacActive != true { throw V2Error.invalid }
        if findMacActive == true && findMacToken == nil { throw V2Error.invalid }
    }
}

public struct MacControlReply: Codable, Equatable, Sendable {
    public let ok: Bool
    public let error: MacControlErrorCode?
    public let state: MacControlState?
    public let permission: PermissionRequestSnapshot?
    public let dopp: DoppChatPage?
    public let clipboard: ClipboardHistoryPage?
    public let helper: HelperWireReply?
    public let featureEnable: PhoneFeatureEnableResult?

    public init(
        ok: Bool, error: MacControlErrorCode? = nil, state: MacControlState? = nil,
        permission: PermissionRequestSnapshot? = nil, featureEnable: PhoneFeatureEnableResult? = nil,
        helper: HelperWireReply? = nil, dopp: DoppChatPage? = nil, clipboard: ClipboardHistoryPage? = nil
    ) {
        self.ok = ok
        self.error = error
        self.state = state
        self.permission = permission
        self.featureEnable = featureEnable
        self.helper = helper
        self.dopp = dopp
        self.clipboard = clipboard
    }

    public static func failure(_ error: MacControlErrorCode) -> Self {
        Self(ok: false, error: error)
    }
    public static var acknowledged: Self { Self(ok: true, state: MacControlState()) }
}

public struct RelayMacControlRequestPayload: Codable, Equatable, Sendable {
    public let format: String
    public let request: MacControlRequest
    public let macClockDeadline: Bool?
    public let phoneHold: Bool?

    public init(
        format: String = MacControlContract.format, request: MacControlRequest, macClockDeadline: Bool? = nil,
        phoneHold: Bool? = nil
    ) {
        self.format = format
        self.request = request
        self.macClockDeadline = macClockDeadline
        self.phoneHold = phoneHold
    }

    public func normalized(
        nowEpochMilliseconds now: Int64, sentAtEpochMilliseconds sentAt: Int64, requestID: String? = nil
    ) throws -> MacControlRequest {
        var result = try request.normalized(
            nowEpochMilliseconds: now, sentAtEpochMilliseconds: macClockDeadline == true ? nil : sentAt)
        result.phoneHold = phoneHold == true
        result.requestID = requestID
        return result
    }
}

public struct RelayMacControlReplyPayload: Codable, Equatable, Sendable {
    public let format: String
    public let reply: MacControlReply

    public init(format: String = MacControlContract.format, reply: MacControlReply) {
        self.format = format
        self.reply = reply
    }
}

public struct MacControlSequenceGate: Sendable {
    private var latest: [MacControlAction: Int64] = [:]
    private var session: String?

    public init() {}

    public mutating func beginSession(_ value: String?) {
        guard value != session else { return }
        reset()
        session = value.flatMap { UUID(uuidString: $0) == nil ? nil : $0 }
    }

    public mutating func accept(_ request: MacControlRequest) -> Bool {
        guard let session, request.session == session, request.sequence > 0 else { return false }
        guard request.action != .getState && request.action != .getAudioOutputs else { return true }
        let family: MacControlAction = request.action == .stopFindMac ? .findMac : request.action
        guard request.sequence > (latest[family] ?? 0) else { return false }
        latest[family] = request.sequence
        return true
    }

    public mutating func reset() {
        latest.removeAll()
        session = nil
    }
}

public protocol MacControlHardware: Sendable {
    func findSound(
        _ input: MacFindInput, principal: String, session: String, token: String?,
        authorized: @escaping @Sendable () -> Bool
    ) async throws -> MacControlState
    func findChanges(principal: String) async -> AsyncStream<MacControlState>
    func notifications(
        _ input: MacNotificationInput, owner: MacNotificationOwner, authorized: @escaping @Sendable () -> Bool
    ) async throws -> MacControlState
    func releaseNotifications(route: String) async
    func mediaState(includeSystem: Bool, artwork: MacArtworkRequest?, authorized: @escaping @Sendable () -> Bool)
        async throws -> MacControlState
    func mediaCommand(
        _ input: MacMediaInput, includeSystem: Bool, artwork: MacArtworkRequest?,
        authorized: @escaping @Sendable () -> Bool
    ) async throws -> MacControlState
    func trackpad(
        _ input: MacTrackpadInput, owner: MacTrackpadOwner, expiresAtEpochMilliseconds: Int64,
        authorized: @escaping @Sendable () -> Bool
    ) async throws -> MacControlState
    func releaseTrackpad(route: String) async
    func lockSupported() async -> Bool
    func lock() async throws
    func lock(authorized: @escaping @Sendable () -> Bool) async throws
    func brightness() async throws -> Double
    func setBrightness(_ value: Double) async throws -> Double
    func audioState() async throws -> MacControlAudioState
    func selectedOutput() async -> String?
    func setVolume(_ value: Double?, muted: Bool?) async throws -> MacControlAudioState
    func remoteCapabilities() async -> MacControlState
    func remoteCapabilities(pairedPrincipal: String) async -> MacControlState
    func audioOutputs() async throws -> MacControlState
    func setAudioOutput(id: String, revision: String) async throws -> MacControlState
    func setAudioOutput(id: String, revision: String, authorized: @escaping @Sendable () -> Bool) async throws
        -> MacControlState
    func findMac(session: String, token: String) async throws -> MacControlState
    func findMac(pairedPrincipal: String, session: String, token: String) async throws -> MacControlState
    func findMac(pairedPrincipal: String, session: String, token: String, authorized: @escaping @Sendable () -> Bool)
        async throws -> MacControlState
    func stopFindMac(session: String, token: String) async throws -> MacControlState
    func stopFindMac(pairedPrincipal: String, session: String, token: String) async throws -> MacControlState
}
extension MacControlHardware {
    public func findSound(
        _ input: MacFindInput, principal: String, session: String, token: String?,
        authorized: @escaping @Sendable () -> Bool
    ) async throws -> MacControlState { throw MacControlHardwareError.unsupported }
    public func findChanges(principal: String) async -> AsyncStream<MacControlState> { AsyncStream { $0.finish() } }
    public func lock(authorized: @escaping @Sendable () -> Bool) async throws {
        guard authorized() else { throw MacControlErrorCode.stale }
        try await lock()
    }
    public func notifications(
        _ input: MacNotificationInput, owner: MacNotificationOwner, authorized: @escaping @Sendable () -> Bool
    ) async throws -> MacControlState { throw MacControlHardwareError.unsupported }
    public func releaseNotifications(route: String) async {}
    public func mediaState(includeSystem: Bool, artwork: MacArtworkRequest?, authorized: @escaping @Sendable () -> Bool)
        async throws -> MacControlState
    { throw MacControlHardwareError.unsupported }
    public func mediaCommand(
        _ input: MacMediaInput, includeSystem: Bool, artwork: MacArtworkRequest?,
        authorized: @escaping @Sendable () -> Bool
    ) async throws -> MacControlState { throw MacControlHardwareError.unsupported }
    public func trackpad(
        _ input: MacTrackpadInput, owner: MacTrackpadOwner, expiresAtEpochMilliseconds: Int64,
        authorized: @escaping @Sendable () -> Bool
    ) async throws -> MacControlState { throw MacControlHardwareError.unsupported }
    public func releaseTrackpad(route: String) async {}
    public func remoteCapabilities(pairedPrincipal: String) async -> MacControlState { await remoteCapabilities() }
    public func findMac(pairedPrincipal: String, session: String, token: String) async throws -> MacControlState {
        try await findMac(session: session, token: token)
    }
    public func stopFindMac(pairedPrincipal: String, session: String, token: String) async throws -> MacControlState {
        try await stopFindMac(session: session, token: token)
    }
    public func remoteCapabilities() async -> MacControlState { MacControlState() }
    public func selectedOutput() async -> String? { nil }
    public func audioOutputs() async throws -> MacControlState { throw MacControlHardwareError.unsupported }
    public func setAudioOutput(id: String, revision: String) async throws -> MacControlState {
        throw MacControlHardwareError.unsupported
    }
    public func setAudioOutput(id: String, revision: String, authorized: @escaping @Sendable () -> Bool) async throws
        -> MacControlState
    {
        guard authorized() else { throw MacControlErrorCode.stale }
        return try await setAudioOutput(id: id, revision: revision)
    }
    public func findMac(
        pairedPrincipal: String, session: String, token: String, authorized: @escaping @Sendable () -> Bool
    ) async throws -> MacControlState {
        guard authorized() else { throw MacControlErrorCode.stale }
        return try await findMac(pairedPrincipal: pairedPrincipal, session: session, token: token)
    }
    public func findMac(session: String, token: String) async throws -> MacControlState {
        throw MacControlHardwareError.unsupported
    }
    public func stopFindMac(session: String, token: String) async throws -> MacControlState {
        throw MacControlHardwareError.unsupported
    }
}

public protocol MacControlRequestHandling: Sendable {
    func lockReply(requestID: String, pairedPrincipal: String) async -> MacControlReply?
    func findChanges(principal: String) async -> AsyncStream<MacControlState>
    func handle(
        _ request: MacControlRequest, nowEpochMilliseconds: Int64, pairedPrincipal: String, deviceID: String?,
        capabilities: Set<String>, route: String, sessionLive: @escaping @Sendable () -> Bool,
        authorized: @escaping @Sendable () -> Bool
    ) async -> MacControlReply
    func handle(
        _ request: MacControlRequest, nowEpochMilliseconds: Int64, pairedPrincipal: String, deviceID: String?,
        route: String, authorized: @escaping @Sendable () -> Bool
    ) async -> MacControlReply
    func releaseNotifications(route: String) async
    func handle(
        _ request: MacControlRequest, nowEpochMilliseconds: Int64, pairedPrincipal: String, route: String,
        authorized: @escaping @Sendable () -> Bool
    ) async -> MacControlReply
    func releaseTrackpad(route: String) async
    func handle(_ request: MacControlRequest, nowEpochMilliseconds: Int64) async -> MacControlReply
    func handle(_ request: MacControlRequest, nowEpochMilliseconds: Int64, pairedPrincipal: String) async
        -> MacControlReply
}
extension MacControlRequestHandling {
    public func lockReply(requestID: String, pairedPrincipal: String) async -> MacControlReply? { nil }
    public func findChanges(principal: String) async -> AsyncStream<MacControlState> { AsyncStream { $0.finish() } }
    public func handle(
        _ request: MacControlRequest, nowEpochMilliseconds: Int64, pairedPrincipal: String, deviceID: String?,
        capabilities: Set<String> = [], route: String, sessionLive: @escaping @Sendable () -> Bool,
        authorized: @escaping @Sendable () -> Bool
    ) async -> MacControlReply {
        await handle(
            request, nowEpochMilliseconds: nowEpochMilliseconds, pairedPrincipal: pairedPrincipal, deviceID: deviceID,
            route: route, authorized: authorized)
    }
    public func handle(
        _ request: MacControlRequest, nowEpochMilliseconds: Int64, pairedPrincipal: String, deviceID: String?,
        route: String, authorized: @escaping @Sendable () -> Bool
    ) async -> MacControlReply {
        await handle(
            request, nowEpochMilliseconds: nowEpochMilliseconds, pairedPrincipal: pairedPrincipal, route: route,
            authorized: authorized)
    }
    public func releaseNotifications(route: String) async {}
    public func handle(
        _ request: MacControlRequest, nowEpochMilliseconds: Int64, pairedPrincipal: String, route: String,
        authorized: @escaping @Sendable () -> Bool
    ) async -> MacControlReply {
        guard authorized() else { return .failure(.stale) }
        return await handle(request, nowEpochMilliseconds: nowEpochMilliseconds, pairedPrincipal: pairedPrincipal)
    }
    public func releaseTrackpad(route: String) async {}
    public func handle(_ request: MacControlRequest, nowEpochMilliseconds: Int64, pairedPrincipal: String) async
        -> MacControlReply
    {
        await handle(request, nowEpochMilliseconds: nowEpochMilliseconds)
    }
}

public actor MacControlRequestHandler: MacControlRequestHandling {
    public typealias FeatureEnableHandler =
        @MainActor @Sendable (PermissionRequestOwner, @escaping @Sendable () -> Bool) async throws ->
        PhoneFeatureEnableResult
    public typealias HelperHandler =
        @Sendable (HelperWireRequest, String, String?, @escaping @Sendable () -> Bool) async throws -> HelperWireReply
    public typealias DoppHandler =
        @MainActor @Sendable (DoppChatQuery, String, @escaping @Sendable () -> Bool) throws -> DoppChatPage
    private var doppHandler: DoppHandler?
    public func setDopp(_ handler: @escaping DoppHandler) { doppHandler = handler }
    public typealias ClipboardHistoryHandler =
        @MainActor @Sendable (ClipboardHistoryQuery, String, @escaping @Sendable () -> Bool) async throws ->
        ClipboardHistoryPage
    private var clipboardHistory: ClipboardHistoryHandler?
    public func setClipboardHistory(_ handler: @escaping ClipboardHistoryHandler) { clipboardHistory = handler }
    private var doppReminders: (@MainActor @Sendable (String) -> Void)?
    public func setDoppReminders(_ handler: @escaping @MainActor @Sendable (String) -> Void) { doppReminders = handler }
    private var helperHandler: HelperHandler?
    public func setHelper(_ handler: @escaping HelperHandler) { helperHandler = handler }
    private var featureEnable: FeatureEnableHandler?
    public func setFeatureEnable(_ handler: @escaping FeatureEnableHandler) { featureEnable = handler }
    private var companionUpdates: (@MainActor @Sendable (Bool, String?) throws -> MacControlState)?
    public func setCompanionUpdates(_ handler: @escaping @MainActor @Sendable (Bool, String?) throws -> MacControlState)
    {
        companionUpdates = handler
    }
    public typealias PermissionHandler =
        @Sendable (
            PermissionRequestInput, PermissionRequestOwner, Int64, @escaping @Sendable () -> Bool,
            @escaping @Sendable () -> Bool
        ) async throws -> PermissionRequestSnapshot
    private var sendClipboardToPhone: (@MainActor @Sendable (String) async -> MacControlErrorCode?)?
    private var phoneOff: (@MainActor @Sendable (String, Double, Bool) -> Void)?
    public func setPhoneQuickControls(
        sendClipboard: @escaping @MainActor @Sendable (String) async -> MacControlErrorCode?,
        phoneOff: @escaping @MainActor @Sendable (String, Double, Bool) -> Void
    ) {
        sendClipboardToPhone = sendClipboard
        self.phoneOff = phoneOff
    }
    public func handle(
        _ request: MacControlRequest, nowEpochMilliseconds: Int64, pairedPrincipal: String, deviceID: String?,
        capabilities: Set<String> = [], route: String, sessionLive: @escaping @Sendable () -> Bool,
        authorized: @escaping @Sendable () -> Bool
    ) async -> MacControlReply {
        guard !pairedPrincipal.isEmpty, pairedPrincipal.utf8.count <= 256, deviceID == nil || !deviceID!.isEmpty,
            !route.isEmpty, sessionLive(), authorized()
        else { return .failure(.permissionDenied) }
        if request.action == .lock, let id = request.requestID {
            return await lockOnce(id, pairedPrincipal: pairedPrincipal) {
                await self.execute(
                    request, nowEpochMilliseconds: nowEpochMilliseconds, pairedPrincipal: pairedPrincipal, route: route,
                    deviceID: deviceID, capabilities: capabilities, sessionLive: sessionLive, authorized: authorized)
            }
        }
        return await execute(
            request, nowEpochMilliseconds: nowEpochMilliseconds, pairedPrincipal: pairedPrincipal, route: route,
            deviceID: deviceID, capabilities: capabilities, sessionLive: sessionLive, authorized: authorized)
    }
    private var locks: [String: (id: String, reply: Task<MacControlReply, Never>)] = [:]
    public func lockReply(requestID: String, pairedPrincipal: String) async -> MacControlReply? {
        guard let last = locks[pairedPrincipal], last.id == requestID else { return nil }
        let reply = await last.reply.value
        return reply.ok ? reply : nil
    }
    private func lockOnce(
        _ id: String, pairedPrincipal: String, _ lock: @escaping @Sendable () async -> MacControlReply
    ) async -> MacControlReply {
        while let last = locks[pairedPrincipal], last.id == id {
            let reply = await last.reply.value
            guard !reply.ok else { return reply }
            if locks[pairedPrincipal]?.reply == last.reply { locks[pairedPrincipal] = nil }
        }
        let reply = Task { await lock() }
        locks[pairedPrincipal] = (id, reply)
        return await reply.value
    }
    public func handle(
        _ request: MacControlRequest, nowEpochMilliseconds: Int64, pairedPrincipal: String, deviceID: String?,
        route: String, authorized: @escaping @Sendable () -> Bool
    ) async -> MacControlReply {
        guard !pairedPrincipal.isEmpty, pairedPrincipal.utf8.count <= 256, deviceID == nil || !deviceID!.isEmpty,
            !route.isEmpty, authorized()
        else { return .failure(.permissionDenied) }
        return await execute(
            request, nowEpochMilliseconds: nowEpochMilliseconds, pairedPrincipal: pairedPrincipal, route: route,
            deviceID: deviceID, authorized: authorized)
    }
    private let hardware: any MacControlHardware
    private let permissionRequests: PermissionHandler?
    private var inputTails: [String: (UUID, Task<MacControlReply, Never>)] = [:]
    private var inputCounts: [String: Int] = [:]

    public init(hardware: any MacControlHardware, permissionRequests: PermissionHandler? = nil) {
        self.hardware = hardware
        self.permissionRequests = permissionRequests
    }
    public func findChanges(principal: String) async -> AsyncStream<MacControlState> {
        await hardware.findChanges(principal: principal)
    }
    public func releaseTrackpad(route: String) async { await hardware.releaseTrackpad(route: route) }
    public func releaseNotifications(route: String) async { await hardware.releaseNotifications(route: route) }
    public func handle(
        _ request: MacControlRequest, nowEpochMilliseconds: Int64, pairedPrincipal: String, route: String,
        authorized: @escaping @Sendable () -> Bool
    ) async -> MacControlReply {
        guard !pairedPrincipal.isEmpty, pairedPrincipal.utf8.count <= 256, !route.isEmpty, authorized() else {
            return .failure(.permissionDenied)
        }
        return await execute(
            request, nowEpochMilliseconds: nowEpochMilliseconds, pairedPrincipal: pairedPrincipal, route: route,
            authorized: authorized)
    }

    public func handle(
        _ request: MacControlRequest,
        nowEpochMilliseconds: Int64
    ) async -> MacControlReply {
        await execute(request, nowEpochMilliseconds: nowEpochMilliseconds, pairedPrincipal: nil)
    }
    public func handle(_ request: MacControlRequest, nowEpochMilliseconds: Int64, pairedPrincipal: String) async
        -> MacControlReply
    {
        guard !pairedPrincipal.isEmpty, pairedPrincipal.utf8.count <= 256 else { return .failure(.permissionDenied) }
        return await execute(request, nowEpochMilliseconds: nowEpochMilliseconds, pairedPrincipal: pairedPrincipal)
    }
    private func execute(
        _ request: MacControlRequest, nowEpochMilliseconds: Int64, pairedPrincipal: String?, route: String? = nil,
        deviceID: String? = nil, capabilities: Set<String> = [], sessionLive: (@Sendable () -> Bool)? = nil,
        authorized: @escaping @Sendable () -> Bool = { false }
    ) async -> MacControlReply {
        let hardwareMutation = [
            MacControlAction.lock, .setBrightness, .setVolume, .setAudioOutput, .findMac, .stopFindMac, .findSound,
        ].contains(request.action)
        let normalized: MacControlRequest
        do {
            normalized = try request.normalized(nowEpochMilliseconds: nowEpochMilliseconds)
        } catch let error as MacControlErrorCode {
            return .failure(error)
        } catch {
            return .failure(.invalidRequest)
        }

        let findDeadline =
            normalized.action == .findMac
            ? ContinuousClock.now + .milliseconds(normalized.expiresAtEpochMilliseconds - nowEpochMilliseconds) : nil
        let executionLive: @Sendable () -> Bool = {
            if let findDeadline, ContinuousClock.now >= findDeadline { return false }
            return route == nil || (authorized() && (sessionLive?() ?? true))
        }
        do {
            guard !hardwareMutation || executionLive() else { return .failure(.stale) }
            switch normalized.action {
            case .doppChat:
                guard pairedPrincipal != nil, let deviceID, let query = normalized.dopp, route != nil,
                    sessionLive?() == true, authorized()
                else { return .failure(.permissionDenied) }
                guard let doppHandler else { return .failure(.unsupported) }
                let page = try await doppHandler(query, deviceID, executionLive)
                guard executionLive() else { return .failure(.stale) }
                return .init(ok: true, dopp: page)
            case .clipboardHistory:
                guard let pairedPrincipal, let query = normalized.clipboard, route != nil, authorized() else {
                    return .failure(.permissionDenied)
                }
                guard let clipboardHistory else { return .failure(.unsupported) }
                let page = try await clipboardHistory(query, pairedPrincipal, executionLive)
                guard executionLive() else { return .failure(.stale) }
                return .init(ok: true, clipboard: page)
            case .helperSync, .helperContext, .helperApply, .helperInference, .helperInferenceResult,
                .helperInferenceCancel:
                guard let pairedPrincipal, let helper = normalized.helper, authorized() else {
                    return .failure(.permissionDenied)
                }
                guard let helperHandler else { return .failure(.unsupported) }
                let result = try await helperHandler(helper, pairedPrincipal, deviceID, authorized)
                guard authorized() else { return .failure(.stale) }
                return .init(ok: true, helper: result)
            case .checkCompanionUpdate, .installCompanionUpdate:
                guard pairedPrincipal != nil, authorized() else { return .failure(.permissionDenied) }
                guard let companionUpdates else { return .failure(.unsupported) }
                return .init(
                    ok: true, state: try await companionUpdates(normalized.action == .installCompanionUpdate, deviceID))
            case .sendClipboardToPhone:
                guard let pairedPrincipal, route != nil, authorized() else { return .failure(.permissionDenied) }
                guard let sendClipboardToPhone else { return .failure(.unsupported) }
                if let error = await sendClipboardToPhone(pairedPrincipal) { return .failure(error) }
                return .acknowledged
            case .doppReminders:
                guard pairedPrincipal != nil, route != nil, let deviceID, authorized() else {
                    return .failure(.permissionDenied)
                }
                guard let doppReminders else { return .failure(.unsupported) }
                await doppReminders(deviceID)
                return .acknowledged
            case .phoneOff:
                guard let pairedPrincipal, route != nil, authorized() else { return .failure(.permissionDenied) }
                guard let phoneOff, let seconds = normalized.value else { return .failure(.unsupported) }
                await phoneOff(pairedPrincipal, seconds, normalized.phoneHold)
                return .acknowledged
            case .enableAllFeatures:
                guard let pairedPrincipal, let route, let deviceID, let sessionLive, sessionLive(), authorized() else {
                    return .failure(.permissionDenied)
                }
                guard let featureEnable else { return .failure(.unsupported) }
                let live: @Sendable () -> Bool = { sessionLive() && authorized() }
                let result = try await featureEnable(
                    .init(pairingID: pairedPrincipal, session: normalized.session, route: route, deviceID: deviceID),
                    live)
                guard live() else { return .failure(.stale) }
                try result.validate()
                return .init(ok: true, featureEnable: result)
            case .permissionRequest:
                guard let pairedPrincipal, let route, let deviceID, authorized() else {
                    return .failure(.permissionDenied)
                }
                guard let permissionRequests else { return .failure(.unsupported) }
                let input = normalized.permission!
                let deadline =
                    switch input.operation {
                    case .clock:
                        MacControlContract.localDeadline(now: nowEpochMilliseconds, lifetimeMilliseconds: 5_000)
                    case .request: input.expiresAtEpochMilliseconds
                    case .status, .cancel: normalized.expiresAtEpochMilliseconds
                    }
                let result = try await permissionRequests(
                    input,
                    .init(pairingID: pairedPrincipal, session: normalized.session, route: route, deviceID: deviceID),
                    deadline, sessionLive ?? { true }, authorized)
                guard authorized() else { return .failure(.stale) }
                try result.validate()
                return .init(ok: true, permission: result)
            case .notifications:
                guard let pairedPrincipal, let route, authorized() else { return .failure(.permissionDenied) }
                return .init(
                    ok: true,
                    state: try await hardware.notifications(
                        normalized.notifications!,
                        owner: .init(principal: pairedPrincipal, session: normalized.session, route: route),
                        authorized: {
                            authorized()
                        }))
            case .mediaState, .mediaCommand:
                guard pairedPrincipal != nil, route != nil, authorized() else { return .failure(.permissionDenied) }
                let includeSystem = capabilities.contains(MacControlV2Adapter.systemMediaCapability)
                if normalized.artwork != nil,
                    !includeSystem || !capabilities.contains(MacControlV2Adapter.mediaArtworkCapability)
                {
                    return .failure(.unsupported)
                }
                if normalized.action == .mediaState {
                    return .init(
                        ok: true,
                        state: try await hardware.mediaState(
                            includeSystem: includeSystem, artwork: normalized.artwork, authorized: executionLive))
                }
                guard let media = normalized.media, includeSystem || MacMediaInput.players.contains(media.playerID)
                else {
                    return .failure(.unsupported)
                }
                return .init(
                    ok: true,
                    state: try await hardware.mediaCommand(
                        media, includeSystem: includeSystem, artwork: normalized.artwork, authorized: executionLive))
            case .trackpad:
                guard let input = normalized.input, let pairedPrincipal, let route, authorized() else {
                    return .failure(.permissionDenied)
                }
                let count = inputCounts[route, default: 0]
                guard count < ((input.operation == .end || input.operation == .cancel) ? 66 : 64) else {
                    return .failure(.leaseBusy)
                }
                let previous = inputTails[route]?.1
                let ticket = UUID()
                let hardware = self.hardware
                inputCounts[route] = count + 1
                let task = Task<MacControlReply, Never> {
                    _ = await previous?.value
                    guard authorized() else { return .failure(.stale) }
                    do {
                        return .init(
                            ok: true,
                            state: try await hardware.trackpad(
                                input,
                                owner: .init(
                                    principal: pairedPrincipal, session: normalized.session, route: route,
                                    token: input.token),
                                expiresAtEpochMilliseconds: MacControlContract.localDeadline(
                                    now: nowEpochMilliseconds, lifetimeMilliseconds: 3_000),
                                authorized: authorized))
                    } catch let code as MacControlErrorCode { return .failure(code) } catch let error
                        as MacControlHardwareError
                    { return .failure(error.code) } catch { return .failure(.executionFailed) }
                }
                inputTails[route] = (ticket, task)
                let reply = await task.value
                inputCounts[route, default: 1] -= 1
                if inputCounts[route] == 0 { inputCounts.removeValue(forKey: route) }
                if inputTails[route]?.0 == ticket { inputTails.removeValue(forKey: route) }
                return reply
            case .getState:
                return await snapshot(pairedPrincipal: pairedPrincipal)
            case .getAudioOutputs:
                return MacControlReply(ok: true, state: try await hardware.audioOutputs())
            case .setAudioOutput:
                return MacControlReply(
                    ok: true,
                    state: try await hardware.setAudioOutput(
                        id: normalized.outputID!, revision: normalized.outputRevision!, authorized: executionLive))
            case .findSound, .findMac:
                guard let pairedPrincipal else { return .failure(.permissionDenied) }
                if let input = normalized.findSound {
                    return MacControlReply(
                        ok: true,
                        state: try await hardware.findSound(
                            input, principal: pairedPrincipal,
                            session: normalized.session, token: normalized.findToken, authorized: executionLive))
                }
                return MacControlReply(
                    ok: true,
                    state: try await hardware.findMac(
                        pairedPrincipal: pairedPrincipal, session: normalized.session, token: normalized.findToken!,
                        authorized: executionLive))
            case .stopFindMac:
                guard let pairedPrincipal else { return .failure(.permissionDenied) }
                return MacControlReply(
                    ok: true,
                    state: try await hardware.stopFindMac(
                        pairedPrincipal: pairedPrincipal, session: normalized.session, token: normalized.findToken!))
            case .lock:
                guard await hardware.lockSupported() else { return .failure(.unsupported) }
                guard executionLive() else { return .failure(.stale) }
                try await hardware.lock(authorized: executionLive)
                return MacControlReply(ok: true, state: MacControlState(lockSupported: true))
            case .setBrightness:
                guard let value = normalized.value else { return .failure(.invalidRequest) }
                let actual = try await hardware.setBrightness(value)
                guard let bounded = MacControlContract.clampedUnit(actual) else {
                    return .failure(.executionFailed)
                }
                return MacControlReply(ok: true, state: MacControlState(brightness: bounded))
            case .setVolume:
                let actual = try await hardware.setVolume(normalized.value, muted: normalized.muted)
                guard let bounded = MacControlContract.clampedUnit(actual.volume) else {
                    return .failure(.executionFailed)
                }
                return MacControlReply(
                    ok: true,
                    state: MacControlState(
                        volume: bounded, muted: actual.muted, selectedOutputID: actual.selectedOutputID))
            }
        } catch let error as MacControlHardwareError {
            return .failure(error.code)
        } catch let error as MacControlErrorCode {
            return .failure(error)
        } catch {
            return .failure(.executionFailed)
        }
    }

    private func snapshot(pairedPrincipal: String?) async -> MacControlReply {
        let lockSupported = await hardware.lockSupported()
        var brightness: Double?
        var brightnessError: MacControlErrorCode?
        do {
            let value = try await hardware.brightness()
            if let bounded = MacControlContract.clampedUnit(value) {
                brightness = bounded
            } else {
                brightnessError = .executionFailed
            }
        } catch let error as MacControlHardwareError {
            brightnessError = error.code
        } catch {
            brightnessError = .executionFailed
        }

        var audio: MacControlAudioState?
        var volumeError: MacControlErrorCode?
        do {
            let value = try await hardware.audioState()
            if let bounded = MacControlContract.clampedUnit(value.volume) {
                audio = MacControlAudioState(
                    volume: bounded, muted: value.muted, selectedOutputID: value.selectedOutputID)
            } else {
                volumeError = .executionFailed
            }
        } catch let error as MacControlHardwareError {
            volumeError = error.code
        } catch {
            volumeError = .executionFailed
        }

        let selectedOutput = if let audio { audio.selectedOutputID } else { await hardware.selectedOutput() }
        let capabilities =
            if let pairedPrincipal { await hardware.remoteCapabilities(pairedPrincipal: pairedPrincipal) } else {
                await hardware.remoteCapabilities()
            }
        return MacControlReply(
            ok: true,
            state: MacControlState(
                lockSupported: lockSupported,
                brightness: brightness,
                brightnessError: brightnessError,
                volume: audio?.volume,
                muted: audio?.muted,
                volumeError: volumeError, audioOutputSupported: capabilities.audioOutputSupported,
                selectedOutputID: selectedOutput,
                findMacSupported: capabilities.findMacSupported, findMacEnabled: capabilities.findMacEnabled,
                findMacActive: capabilities.findMacActive, findMacToken: capabilities.findMacToken,
                findReport: capabilities.findReport,
                trackpadSupported: capabilities.trackpadSupported, trackpadError: capabilities.trackpadError,
                accessibilityGranted: capabilities.accessibilityGranted,
                screenRecordingGranted: capabilities.screenRecordingGranted))
    }
}

func macControlHex(_ value: String, length: Int) -> Bool {
    value.utf8.count == length && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}
private struct MacControlFieldKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}
func rejectMacControlUnknownFields(_ decoder: Decoder, allowed: Set<String>) throws {
    let c = try decoder.container(keyedBy: MacControlFieldKey.self)
    guard c.allKeys.allSatisfy({ allowed.contains($0.stringValue) }) else { throw V2Error.invalid }
}
