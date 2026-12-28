import Foundation

public enum PhoneNumberFormatting {
    public static func withoutDisplayFormatting(_ value: String) -> String {
        let separators = CharacterSet(
            charactersIn:
                " -().\u{00a0}\u{2007}\u{202f}\u{2010}\u{2011}\u{2012}\u{2013}\u{2014}\u{2212}\u{061c}\u{200e}\u{200f}\u{202a}\u{202b}\u{202c}\u{202d}\u{202e}\u{2066}\u{2067}\u{2068}\u{2069}"
        )
        return String(String.UnicodeScalarView(value.unicodeScalars.filter { !separators.contains($0) }))
    }
    public static func koreanLookupAliases(_ value: String) -> [String] {
        let text = withoutDisplayFormatting(value)
        let domestic: String
        if text.hasPrefix("+82"), (11...13).contains(text.count) {
            domestic = "0" + text.dropFirst(3)
        } else if text.hasPrefix("0082"), (12...14).contains(text.count) {
            domestic = "0" + text.dropFirst(4)
        } else {
            domestic = text
        }
        guard domestic.hasPrefix("0"), (9...11).contains(domestic.count),
            domestic.allSatisfy({ $0 >= "0" && $0 <= "9" })
        else { return [text] }
        return [text, domestic, "+82" + domestic.dropFirst(), "0082" + domestic.dropFirst()]
    }
}

public enum CallDialGrammar {
    public static func normalize(_ value: String) -> String? {
        let number = PhoneNumberFormatting.withoutDisplayFormatting(value)
        guard (3...32).contains(number.utf8.count),
            number.filter({ $0 >= "0" && $0 <= "9" }).count >= 3,
            number.enumerated().allSatisfy({ index, c in
                (c >= "0" && c <= "9") || c == "*" || c == "#" || (c == "+" && index == 0)
            })
        else { return nil }
        return number
    }

    public static func isEmergency(_ normalized: String) -> Bool {
        ["112", "119", "911"].contains(normalized)
    }
}

public struct CallIdentity: Codable, Equatable, Hashable, Sendable {
    public let sourceEpoch: String
    public let generation: String
    public init(sourceEpoch: String, generation: String) {
        self.sourceEpoch = sourceEpoch
        self.generation = generation
    }
}

public enum CallCommandOutcome: Equatable, Sendable {
    public enum Failure: String, Sendable {
        case permission, staleCall, unavailable, invalidNumber, emergencyUnsupported
        case callInProgress, disabled, cancelled
        public init?(refusal code: String) {
            switch code {
            case "permission": self = .permission
            case "stale_call": self = .staleCall
            case "invalid_number": self = .invalidNumber
            case "emergency_unsupported": self = .emergencyUnsupported
            case "call_in_progress": self = .callInProgress
            case "disabled": self = .disabled
            case "cancelled": self = .cancelled
            case "unsupported": self = .unavailable
            default: return nil
            }
        }
    }
    case idle, requested, accepted, confirmed, unknown
    case failed(Failure)
    public var isTerminal: Bool {
        switch self {
        case .idle, .requested, .accepted: false
        default: true
        }
    }
}

public struct CallCapabilities: Codable, Equatable, Sendable {
    public let history: Bool
    public let contacts: Bool
    public let observe: Bool
    public let dial: Bool
    public let control: Bool
    public let headset: Bool
}

public struct BluetoothProfileEvidence: Codable, Equatable, Sendable {
    public enum Readiness: String, Codable, Sendable { case ready, pending, unavailable, unsupported, permission }
    public enum Diagnosis: String, Codable, Sendable {
        case unknown, none, settling, mediaOnly, callAvailable, callAudioActive, leAudioAvailable
    }
    public struct Profile: Codable, Equatable, Sendable {
        public let profile: String
        public let readiness: Readiness
        public let ageMs: Int64
        public let connectedCount: Int
    }
    public let sourceEpoch: String
    public let revision: String
    public let profiles: [Profile]
    public let diagnosis: Diagnosis
    public let externalAddresses: [String]
    public let audioAddresses: [String]?
    public let selfPresent: Bool?
    public let requestID: String?
    public func validate() throws {
        guard sourceEpoch.utf8.count == 32, sourceEpoch.allSatisfy({ $0.isHexDigit && !$0.isUppercase }),
            let number = Int64(revision), number >= 0, String(number) == revision,
            (2...3).contains(profiles.count), Set(profiles.map(\.profile)).count == profiles.count,
            Set(profiles.map(\.profile)).isSubset(of: ["hfp", "a2dp", "le_audio"]),
            profiles.allSatisfy({ (0...604_800_000).contains($0.ageMs) && (0...64).contains($0.connectedCount) }),
            externalAddresses.count <= 64, (audioAddresses?.count ?? 0) <= 64,
            (externalAddresses + (audioAddresses ?? [])).allSatisfy({ $0.utf8.count <= 32 }),
            requestID == nil || (requestID?.utf8.count == 36 && UUID(uuidString: requestID!) != nil)
        else { throw V2Error.invalid }
    }
    public func confirms(_ name: String) -> Bool {
        (try? validate()) != nil
            && profiles.contains {
                $0.profile == name && $0.readiness == .ready && (0...5_000).contains($0.ageMs)
            }
    }
    public var isFresh: Bool {
        (try? validate()) != nil && profiles.contains { $0.profile == "hfp" }
            && profiles.contains { $0.profile == "a2dp" }
            && profiles.allSatisfy {
                $0.readiness == .unsupported || ($0.readiness == .ready && (0...5_000).contains($0.ageMs))
            }
    }
}

public enum CallWireRequest {
    public static func requiresShortLease(_ action: String) -> Bool {
        action.hasPrefix("call") || action == "bluetoothSettings"
    }
    public static let actions = [
        "callAnswer": V2CallAction.answer, "callReject": .reject, "callEnd": .end, "callDial": .dial,
    ]
    public static func make(
        _ request: ProductRequest, requestID: String, leaseID: String,
        capabilities: Set<String>
    ) throws -> V2ProductRequest {
        if [PhoneWirelessAdbRestoreConsent.stateAction, PhoneWirelessAdbRestoreConsent.setAction].contains(
            request.action)
        {
            guard capabilities.contains(PhoneWirelessAdbRestoreConsent.capability) else {
                throw V2Error.capabilityRequired
            }
            if request.action == PhoneWirelessAdbRestoreConsent.stateAction {
                guard request.parameters.isEmpty else { throw V2Error.invalid }
            } else {
                guard
                    [true, false].contains(where: {
                        request.parameters == PhoneWirelessAdbRestoreConsent.parameters(allowed: $0)
                    })
                else { throw V2Error.invalid }
            }
        }
        if request.action == PhoneConnectionDebugging.stateAction {
            guard capabilities.contains(PhoneConnectionDebugging.capability) else { throw V2Error.capabilityRequired }
            guard request.parameters.isEmpty else { throw V2Error.invalid }
        }
        if request.action == PhoneConnectionDebugging.action {
            guard capabilities.contains(PhoneConnectionDebugging.capability) else { throw V2Error.capabilityRequired }
            guard
                PhoneConnectionDebugging.Scope.allCases.contains(where: { scope in
                    [true, false].contains(where: {
                        request.parameters == PhoneConnectionDebugging.parameters(enabled: $0, scope: scope)
                    })
                })
            else { throw V2Error.invalid }
        }
        if request.action == PhoneADBUserEnable.action {
            guard capabilities.contains(PhoneADBUserEnable.capability) else { throw V2Error.capabilityRequired }
            guard
                PhoneADBUserEnable.Feature.allCases.contains(where: {
                    request.parameters == PhoneADBUserEnable.parameters(for: $0)
                })
            else { throw V2Error.invalid }
        }
        if request.action == PermissionRequestContract.action,
            !capabilities.contains(PermissionRequestContract.capability)
        {
            throw V2Error.capabilityRequired
        }
        if request.action == NativeLANPromotion.capabilityAction, !capabilities.contains(NativeLANPromotion.capability)
        {
            throw V2Error.capabilityRequired
        }
        if request.action == "contentSyncSettings", !capabilities.contains(ContentSyncPolicy.capability) {
            throw V2Error.capabilityRequired
        }
        if [PhoneControlContract.stateAction, PhoneControlContract.commandAction].contains(request.action),
            !capabilities.contains(PhoneControlContract.capability)
        {
            throw V2Error.capabilityRequired
        }
        if request.parameters["automaticContentRead"] != nil {
            guard capabilities.contains(ContentSyncPolicy.capability),
                AutomaticContentReadIntent.actions.contains(request.action),
                ["true", "false"].contains(request.parameters["automaticContentRead"]!)
            else { throw V2Error.invalid }
        }
        if request.action == "bluetoothSettings", !capabilities.contains("bluetoothAudioV2") {
            throw V2Error.capabilityRequired
        }
        if let sensitive = request.parameters["oneTimeSensitive"] {
            guard capabilities.contains("clipboardResultsV2") else { throw V2Error.capabilityRequired }
            guard sensitive == "true",
                ["clipboardSet", "clipboardImageBegin", "clipboardAck", "clipboardImageAck"].contains(request.action)
            else { throw V2Error.invalid }
        }
        if request.action == PhoneNumberIdentityContract.action,
            !capabilities.contains(PhoneNumberIdentityContract.capability)
        {
            throw V2Error.capabilityRequired
        }
        var parameters =
            try MessageWireRequest.parameters(request, requestID: requestID, capabilities: capabilities)
            ?? CatalogWireRequest.parameters(request, requestID: requestID, capabilities: capabilities)
            ?? NotificationWireRequest.parameters(request, requestID: requestID, capabilities: capabilities)
            ?? request.parameters.mapValues { V2JSONValue.string($0) }
        if let automatic = request.parameters["automaticContentRead"] {
            parameters["automaticContentRead"] = .string(automatic)
        }
        if request.action == "clipboardSet", capabilities.contains("clipboardResultsV2"), parameters["revision"] == nil
        {
            parameters["revision"] = .string("0")
        }
        if let action = actions[request.action], capabilities.contains("callFieldsV2") {
            guard let source = request.parameters["sourceEpoch"],
                let generation = request.parameters["expectedGeneration"]
            else {
                throw ProductError.remote("stale_call")
            }
            let body = try V2CallActionRequest(
                requestID: requestID, action: action,
                sourceEpoch: source, expectedGeneration: generation, leaseID: leaseID,
                number: action == .dial ? request.parameters["number"] : nil)
            parameters = ["body": try JSONDecoder().decode(V2JSONValue.self, from: V2JSON.encode(body))]
        }
        return try V2ProductRequest(
            requestID: requestID, action: request.action == "watch" ? "status" : request.action,
            leaseID: leaseID, parameters: parameters)
    }
}

public enum CallWireObservation {
    public static func validate(_ payload: [String: V2JSONValue], observation: V2Observation) throws {
        if payload["fieldsV2"] != nil, payload["state"] != nil, observation.domain == .calls {
            let state = try JSONDecoder().decode(ProductCallState.self, from: JSONEncoder().encode(payload))
            guard let identity = state.identity, identity.sourceEpoch == observation.sourceEpoch,
                identity.generation == observation.callGeneration
            else { throw V2Error.invalid }
            try state.fieldsV2?.validate()
        }
        if case .object(let audio) = payload["bluetoothAudio"], let fields = audio["fieldsV2"] {
            let evidence = try JSONDecoder().decode(BluetoothProfileEvidence.self, from: JSONEncoder().encode(fields))
            guard evidence.sourceEpoch == observation.sourceEpoch else { throw V2Error.invalid }
            try evidence.validate()
        }
        if let value = payload["contactsRevisionV2"] {
            let revision = try V2JSON.decode(V2ContactsRevision.self, from: JSONEncoder().encode(value))
            guard revision.observation.domain == .contacts,
                revision.observation.sourceEpoch == observation.sourceEpoch
            else { throw V2Error.invalid }
        }
    }
}

public struct PhoneBluetoothSettingsResult: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case awaitingPhoneTap, permission, unavailable, updatePhone }
    public let state: State
    public let confirmed: Bool
    public init(state: State, confirmed: Bool) {
        self.state = state
        self.confirmed = confirmed
    }
}
