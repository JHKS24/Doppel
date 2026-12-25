import Foundation

public enum MacControlV2Adapter {
    public static let capability = "macControlV1"
    public static let doppCapability = "doppChatV1"
    public static let featureEnableCapability = "phoneFeatureEnableV1"
    public static let trackpadCapability = "macTrackpadV1"
    public static let mediaCapability = "macMediaV1"
    public static let systemMediaCapability = "macSystemMediaV1"
    public static let mediaArtworkCapability = "macMediaArtworkV1"
    public static let quickControlsCapability = "macQuickControlsV1"
    public static func requiredCapability(for action: MacControlAction) -> String {
        switch action {
        case .findSound: MacFindContract.capability
        case .doppChat: doppCapability
        case .doppReminders: DoppPhoneContract.capability
        case .clipboardHistory: ClipboardHistoryContract.capability
        case .helperSync, .helperContext, .helperApply: HelperWire.capability
        case .helperInference, .helperInferenceResult, .helperInferenceCancel: HelperWire.minorCapability
        case .trackpad: trackpadCapability
        case .mediaState, .mediaCommand: mediaCapability
        case .notifications: MacNotificationContract.capability
        case .permissionRequest: PermissionRequestContract.capability
        case .enableAllFeatures: featureEnableCapability
        case .sendClipboardToPhone, .phoneOff: quickControlsCapability
        case .checkCompanionUpdate, .installCompanionUpdate, .getState, .lock, .setBrightness, .setVolume,
            .getAudioOutputs, .setAudioOutput, .findMac, .stopFindMac:
            capability
        }
    }
    static func canReplyIndependently(_ request: MacControlRequest) -> Bool {
        switch request.action {
        case .findMac, .stopFindMac, .findSound, .sendClipboardToPhone, .clipboardHistory, .doppChat, .helperContext,
            .helperInferenceResult,
            .mediaState, .getState, .getAudioOutputs, .checkCompanionUpdate:
            true
        case .notifications: request.notifications?.operation == .list
        default: false
        }
    }
    public static func validateCapabilities(_ request: MacControlRequest, capabilities: Set<String>) throws {
        guard capabilities.contains(capability), capabilities.contains(requiredCapability(for: request.action)) else {
            throw MacControlErrorCode.unsupported
        }
        if request.findSound != nil, !capabilities.contains(MacFindContract.capability) {
            throw MacControlErrorCode.unsupported
        }
        if let media = request.media, !MacMediaInput.players.contains(media.playerID),
            !capabilities.contains(systemMediaCapability)
        {
            throw MacControlErrorCode.unsupported
        }
        if request.artwork != nil, !capabilities.contains(mediaArtworkCapability) {
            throw MacControlErrorCode.unsupported
        }
        if request.helper != nil, !capabilities.contains(HelperWire.capability) {
            throw MacControlErrorCode.unsupported
        }
        if request.helper?.value["minor"].int == 1, !capabilities.contains(HelperWire.minorCapability) {
            throw MacControlErrorCode.unsupported
        }
        if request.helper?.value["minor"].int == 2, !capabilities.contains(HelperWire.authorityCapability) {
            throw MacControlErrorCode.unsupported
        }
        if request.helper?.value["minor"].int == 3, !capabilities.contains(HelperWire.judgeCapability) {
            throw MacControlErrorCode.unsupported
        }
    }
    public static func project(_ reply: MacControlReply, capabilities: Set<String>) -> MacControlReply {
        if reply.clipboard != nil {
            return capabilities.contains(ClipboardHistoryContract.capability) ? reply : .failure(.unsupported)
        }
        if reply.dopp != nil { return capabilities.contains(doppCapability) ? reply : .failure(.unsupported) }
        if let helper = reply.helper {
            return capabilities.contains(HelperWire.capability)
                && (helper.value["minor"].int == 0
                    || (helper.value["minor"].int == 1 && capabilities.contains(HelperWire.minorCapability))
                    || (helper.value["minor"].int == 2 && capabilities.contains(HelperWire.authorityCapability))
                    || (helper.value["minor"].int == 3 && capabilities.contains(HelperWire.judgeCapability)))
                ? reply : .failure(.unsupported)
        }
        if reply.featureEnable != nil {
            return capabilities.contains(featureEnableCapability) ? reply : .failure(.unsupported)
        }
        if reply.permission != nil {
            return capabilities.contains(PermissionRequestContract.capability) ? reply : .failure(.unsupported)
        }
        guard let s = reply.state else { return reply }
        let modernFind = capabilities.contains(MacFindContract.capability)
        let legacyWindow = modernFind ? nil : s.findReport?.shownToken
        return .init(
            ok: reply.ok, error: reply.error,
            state: .init(
                lockSupported: s.lockSupported,
                brightness: s.brightness, brightnessError: s.brightnessError, volume: s.volume, muted: s.muted,
                volumeError: s.volumeError,
                audioOutputSupported: s.audioOutputSupported, audioOutputs: s.audioOutputs,
                selectedOutputID: s.selectedOutputID,
                outputRevision: s.outputRevision, findMacSupported: s.findMacSupported,
                findMacEnabled: s.findMacEnabled,
                findMacActive: legacyWindow == nil ? s.findMacActive : true,
                findMacToken: legacyWindow ?? s.findMacToken,
                findReport: modernFind ? s.findReport : nil,
                trackpadSupported: capabilities.contains(trackpadCapability) ? s.trackpadSupported : nil,
                trackpadError: capabilities.contains(trackpadCapability) ? s.trackpadError : nil,
                mediaPlayers: capabilities.contains(mediaCapability)
                    ? s.mediaPlayers?.filter {
                        capabilities.contains(systemMediaCapability)
                            || (MacMediaInput.players.contains($0.id) && $0.commands == nil)
                    }.map { capabilities.contains(mediaArtworkCapability) ? $0 : $0.withArtwork(nil) } : nil,
                macNotifications: capabilities.contains(MacNotificationContract.capability) ? s.macNotifications : nil,
                companionUpdateVersion: s.companionUpdateVersion,
                accessibilityGranted: capabilities.contains(V2Capabilities.macPermissionState)
                    ? s.accessibilityGranted : nil,
                screenRecordingGranted: capabilities.contains(V2Capabilities.macPermissionState)
                    ? s.screenRecordingGranted : nil))
    }
    public static let maximumBytes = V2JSON.maximumBytes

    public static func sessionUUID(_ sessionID: String) throws -> String {
        guard sessionID.utf8.count == 32, try V2Bytes.unhex(sessionID).count == 16 else { throw V2Error.invalid }
        let hex = Array(sessionID)
        return [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(hex[$0]) }.joined(separator: "-")
    }

    public static func envelope(_ bytes: Data, kind: V2RecordKind) throws -> RelayEnvelope {
        guard (1...maximumBytes).contains(bytes.count) else { throw V2Error.size }
        let envelope = try V2JSON.decode(ControlEnvelope.self, from: bytes).value
        switch kind {
        case .macControlRequest:
            guard envelope.kind == .macControlRequest, envelope.replyTo == nil else { throw V2Error.invalid }
            let value = try V2JSON.decode(ControlRequest.self, from: envelope.payload).value
            guard value.format == MacControlContract.format, value.request.sequence > 0,
                UUID(uuidString: value.request.session) != nil
            else { throw V2Error.invalid }
            guard (try? value.request.normalized(nowEpochMilliseconds: value.request.expiresAtEpochMilliseconds)) != nil
            else { throw V2Error.invalid }
        case .macControlReply:
            guard envelope.kind == .macControlReply, envelope.replyTo != nil else { throw V2Error.invalid }
            let value = try V2JSON.decode(ControlReply.self, from: envelope.payload).value
            guard value.format == MacControlContract.format,
                value.reply.ok == (value.reply.error == nil),
                !value.reply.ok || value.reply.state != nil || value.reply.permission != nil
                    || value.reply.featureEnable != nil || value.reply.helper != nil || value.reply.dopp != nil
                    || value.reply.clipboard != nil
            else { throw V2Error.invalid }
            if let clipboard = value.reply.clipboard {
                guard value.reply.ok, value.reply.state == nil, value.reply.permission == nil, value.reply.dopp == nil,
                    value.reply.helper == nil, value.reply.featureEnable == nil
                else { throw V2Error.invalid }
                try clipboard.validate()
            }
            if value.reply.dopp != nil {
                guard value.reply.ok, value.reply.state == nil, value.reply.permission == nil,
                    value.reply.helper == nil, value.reply.featureEnable == nil
                else { throw V2Error.invalid }
            }
            if value.reply.helper != nil {
                guard value.reply.ok, value.reply.state == nil, value.reply.permission == nil,
                    value.reply.featureEnable == nil
                else { throw V2Error.invalid }
                let raw = try HelperJSON.decode(envelope.payload)["reply"]
                try HelperWire.closed(raw, ["ok", "helper"])
            }
            try value.reply.state?.validate()
            try value.reply.permission?.validate()
            if let result = value.reply.featureEnable {
                guard value.reply.ok, value.reply.state == nil, value.reply.permission == nil else {
                    throw V2Error.invalid
                }
                try result.validate()
            }
            if let permission = value.reply.permission {
                guard value.reply.ok, value.reply.state == nil, !permission.category.isPhone else {
                    throw V2Error.invalid
                }
            }
        default: throw V2Error.invalid
        }
        return envelope
    }
}

private struct ControlEnvelope: V2Wire {
    let value: RelayEnvelope
    init(from decoder: Decoder) throws { value = try RelayEnvelope(from: decoder) }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
    func validate() throws { guard value.isValid else { throw V2Error.invalid } }
}
private struct ControlRequest: V2Wire {
    let value: RelayMacControlRequestPayload
    init(from decoder: Decoder) throws { value = try RelayMacControlRequestPayload(from: decoder) }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
    func validate() throws {}
}
private struct ControlReply: V2Wire {
    let value: RelayMacControlReplyPayload
    init(from decoder: Decoder) throws { value = try RelayMacControlReplyPayload(from: decoder) }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
    func validate() throws {}
}
