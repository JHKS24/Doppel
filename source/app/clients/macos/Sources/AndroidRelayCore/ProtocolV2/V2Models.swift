import Foundation

public enum V2Role: String, Codable, Sendable {
    case `mac`
    case `phone`
}

public enum V2Domain: String, Codable, Sendable {
    case `device`
    case `calls`
    case `messages`
    case `contacts`
    case `notifications`
    case `media`
    case `apps`
    case `files`
    case `photos`
    case `clipboard`
}

public enum V2Delivery: String, Codable, Sendable {
    case `live`
    case `cache`
}

public enum V2TransferPurpose: String, Codable, Sendable {
    case `file`
    case `mmsAttachment`
    case `clipboardImage`
    case `notificationImage`
    case `companionUpdate`
}

public enum V2Transport: String, Codable, Sendable {
    case `relay`
    case `native`
    case `local`
}

public enum V2TransferState: String, Codable, Sendable {
    case `offered`
    case `receiving`
    case `paused`
    case `committing`
    case `completed`
    case `cancelled`
    case `expired`
    case `failed`
}

public enum V2ErrorCode: String, Codable, Sendable {
    case `invalid`
    case `unsupported_version`
    case `capability_required`
    case `update_phone`
    case `downgrade_refused`
    case `authentication`
    case `replay`
    case `handshake_required`
    case `handshake_timeout`
    case `rekey_required`
    case `expired`
    case `size`
    case `cursor_expired`
    case `source_changed`
    case `busy`
    case `space`
    case `corrupt`
    case `not_found`
    case `cancelled`
    case `permission`
    case `stale_call`
    case `group_reply_unsupported`
    case `unsupported_operation`
    case `unavailable`
    case `folder_permission_lost`
    case `folder_missing`
    case `folder_provider_error`
    case `shell_bootstrap_required`
    case `name_taken`
    case `emergency_unsupported`
    case `call_in_progress`
    case `invalid_number`
    case `sim`
    case `stale_action`
    case `unsupported`
    case `identity`
    case `storage`
    case `clipboard_storage_failed`
    case `clipboard_write_unverified`
}

public enum V2DiagnosticCategory: String, Codable, Sendable {
    case `authentication`
    case `replay`
    case `format`
    case `clock`
    case `transport`
    case `bridge`
    case `bluetooth`
    case `storage`
    case `permission`
    case `timeout`
    case `lifecycle`
}

public enum V2DiagnosticEvent: String, Codable, Sendable {
    case `failure`
    case `recovered`
    case `retry`
    case `dropped`
    case `closed`
    case `counter`
}

public enum V2CleanupOwner: String, Codable, Sendable {
    case `connections`
    case `credentials`
    case `previews`
    case `clipboard`
    case `drafts`
    case `receipts`
    case `diagnostics`
    case `transfers`
}

public enum V2CleanupResult: String, Codable, Sendable {
    case `complete`
    case `retryable`
    case `blocked`
}

public enum V2MessageBox: String, Codable, Sendable {
    case `inbox`
    case `sent`
    case `draft`
    case `outbox`
    case `failed`
    case `queued`
    case `unknown`
}

public enum V2MessageStatus: String, Codable, Sendable {
    case `received`
    case `pending`
    case `sending`
    case `sent`
    case `delivered`
    case `partially_sent`
    case `failed`
    case `unknown`
}

public enum V2ReceiptState: String, Codable, Sendable {
    case `accepted`
    case `submitted`
    case `sent`
    case `delivered`
    case `partially_sent`
    case `failed`
    case `unknown`
}

public enum V2Visibility: String, Codable, Sendable {
    case `public`
    case `private`
    case `secret`
}

public enum V2ImageStatus: String, Codable, Sendable {
    case `absent`
    case `available`
    case `loading`
    case `failed`
    case `restricted`
}

public enum V2ClearOutcome: String, Codable, Sendable {
    case `dismissed`
    case `already_absent`
    case `not_clearable`
    case `stale`
    case `permission`
    case `failed`
}

public enum V2ClipboardOutcome: String, Codable, Sendable {
    case `applied`
    case `superseded`
    case `expired`
    case `rejected`
}

public enum V2CallDisposition: String, Codable, Sendable {
    case `unknown`
    case `ringing`
    case `dialing`
    case `active`
    case `held`
    case `ended`
    case `answered_elsewhere`
    case `rejected`
    case `missed`
    case `busy`
}

public enum V2CallAction: String, Codable, Sendable {
    case `answer`
    case `reject`
    case `end`
    case `dial`
}

public enum V2HelperOperation: String, Codable, Sendable {
    case `screenStart`
    case `screenStop`
    case `screenControl`
    case `audioStart`
    case `audioStop`
    case `companionUpdate`
    case `provision`
    case `guardAcquire`
    case `guardRenew`
    case `guardRelease`
    case `screenQuality`
    case `updateCleanup`
}

public enum V2GuardPhase: String, Codable, Sendable {
    case `probe_visible`
    case `probe_physical`
    case `probe_hidden`
    case `active`
    case `released`
}

public enum V2InputCommitState: String, Codable, Sendable {
    case `dispatched`
    case `selectionUpdated`
}

public enum V2PresenceState: String, Codable, Sendable {
    case `present`
    case `absent`
}

public enum V2DepartureReason: String, Codable, Sendable {
    case `none`
    case `closed`
    case `replaced`
    case `idle`
    case `overloaded`
    case `revoked`
    case `server_shutdown`
}

public struct V2VersionRange: V2Wire, Equatable {
    public let `min`: Int64
    public let `max`: Int64
    public init(`min`: Int64, `max`: Int64) throws {
        self.min = `min`
        self.max = `max`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `min`, `max` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.min = try c.decode(Int64.self, forKey: .min)
        self.max = try c.decode(Int64.self, forKey: .max)
        try validate()
    }
    public func validate() throws {
        try v2Require((1...65535).contains(`min`))
        try v2Require((1...65535).contains(`max`))
        try v2Require(min <= max)
    }
}

public struct V2Hello: V2Wire, Equatable {
    public let `type`: String
    public let `role`: V2Role
    public let `pairingID`: String
    public let `versions`: V2VersionRange
    public let `capabilities`: [String]
    public let `nonce`: String
    public let `sourceEpoch`: String
    public let `extendedCapabilities`: [String]?
    public init(
        `type`: String = "hello", `role`: V2Role, `pairingID`: String, `versions`: V2VersionRange,
        `capabilities`: [String], `nonce`: String, `sourceEpoch`: String, `extendedCapabilities`: [String]? = nil
    ) throws {
        self.type = `type`
        self.role = `role`
        self.pairingID = `pairingID`
        self.versions = `versions`
        self.capabilities = `capabilities`
        self.nonce = `nonce`
        self.sourceEpoch = `sourceEpoch`
        self.extendedCapabilities = `extendedCapabilities`
        try validate()
    }
    private enum CodingKeys: String, CodingKey {
        case `type`, `role`, `pairingID`, `versions`, `capabilities`, `nonce`, `sourceEpoch`, `extendedCapabilities`
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.role = try c.decode(V2Role.self, forKey: .role)
        self.pairingID = try c.decode(String.self, forKey: .pairingID)
        self.versions = try c.decode(V2VersionRange.self, forKey: .versions)
        self.capabilities = try c.decode([String].self, forKey: .capabilities)
        self.nonce = try c.decode(String.self, forKey: .nonce)
        self.sourceEpoch = try c.decode(String.self, forKey: .sourceEpoch)
        self.extendedCapabilities = try c.decodeIfPresent([String].self, forKey: .extendedCapabilities)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "hello")
        try v2Require((36...36).contains(`pairingID`.utf8.count))
        try v2Require(
            `pairingID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `pairingID`.startIndex..<`pairingID`.endIndex)
        try `versions`.validate()
        try v2Require((1...32).contains(`capabilities`.count))
        try v2Require(Set(`capabilities`).count == `capabilities`.count)
        for item in `capabilities` {
            try v2Require((1...48).contains(item.utf8.count))
            try v2Require(
                item.range(of: #"^[a-z][A-Za-z0-9.]*$"#, options: .regularExpression) == item.startIndex..<item.endIndex
            )
        }
        try v2Require((64...64).contains(`nonce`.utf8.count))
        try v2Require(
            `nonce`.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) == `nonce`.startIndex..<`nonce`.endIndex)
        try v2Require((32...32).contains(`sourceEpoch`.utf8.count))
        try v2Require(
            `sourceEpoch`.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) == `sourceEpoch`
                .startIndex..<`sourceEpoch`.endIndex)
        if let `extendedCapabilities` {
            try v2Require((0...64).contains(`extendedCapabilities`.count))
            try v2Require(Set(`extendedCapabilities`).count == `extendedCapabilities`.count)
            for item in `extendedCapabilities` {
                try v2Require((1...48).contains(item.utf8.count))
                try v2Require(
                    item.range(of: #"^[a-z][A-Za-z0-9.]*$"#, options: .regularExpression) == item
                        .startIndex..<item.endIndex)
            }
        }
        try v2Require(capabilities == capabilities.sorted())
        try v2Require(capabilities.contains("capabilityExtensionsV1") == (extendedCapabilities != nil))
        try v2Require((extendedCapabilities ?? []) == (extendedCapabilities ?? []).sorted())
        try v2Require(Set(capabilities).isDisjoint(with: extendedCapabilities ?? []))
        try v2Require(capabilities.count + (extendedCapabilities?.count ?? 0) <= 96)
        try v2Require(Set(capabilities).isDisjoint(with: V2CapabilityOffer.extensionOnly))
        try v2Require(
            Set(extendedCapabilities ?? []).isDisjoint(
                with: V2Capabilities.known.subtracting(V2CapabilityOffer.extensionOnly).union([V2CapabilityOffer.marker]
                )))
    }
}

public struct V2Finished: V2Wire, Equatable {
    public let `type`: String
    public let `role`: V2Role
    public let `sessionID`: String
    public let `proof`: String
    public init(`type`: String = "finished", `role`: V2Role, `sessionID`: String, `proof`: String) throws {
        self.type = `type`
        self.role = `role`
        self.sessionID = `sessionID`
        self.proof = `proof`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `role`, `sessionID`, `proof` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.role = try c.decode(V2Role.self, forKey: .role)
        self.sessionID = try c.decode(String.self, forKey: .sessionID)
        self.proof = try c.decode(String.self, forKey: .proof)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "finished")
        try v2Require((32...32).contains(`sessionID`.utf8.count))
        try v2Require(
            `sessionID`.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) == `sessionID`
                .startIndex..<`sessionID`.endIndex)
        try v2Require((64...64).contains(`proof`.utf8.count))
        try v2Require(
            `proof`.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) == `proof`.startIndex..<`proof`.endIndex)
    }
}

public struct V2Ready: V2Wire, Equatable {
    public let `type`: String
    public let `sessionID`: String
    public init(`type`: String = "ready", `sessionID`: String) throws {
        self.type = `type`
        self.sessionID = `sessionID`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `sessionID` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.sessionID = try c.decode(String.self, forKey: .sessionID)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "ready")
        try v2Require((32...32).contains(`sessionID`.utf8.count))
        try v2Require(
            `sessionID`.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) == `sessionID`
                .startIndex..<`sessionID`.endIndex)
    }
}

public struct V2ReadyAck: V2Wire, Equatable {
    public let `type`: String
    public let `sessionID`: String
    public init(`type`: String = "readyAck", `sessionID`: String) throws {
        self.type = `type`
        self.sessionID = `sessionID`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `sessionID` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.sessionID = try c.decode(String.self, forKey: .sessionID)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "readyAck")
        try v2Require((32...32).contains(`sessionID`.utf8.count))
        try v2Require(
            `sessionID`.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) == `sessionID`
                .startIndex..<`sessionID`.endIndex)
    }
}

public struct V2Ping: V2Wire, Equatable {
    public let `type`: String
    public let `sequence`: String
    public let `leaseForMs`: Int64?
    public init(`type`: String = "ping", `sequence`: String, `leaseForMs`: Int64? = nil) throws {
        self.type = `type`
        self.sequence = `sequence`
        self.leaseForMs = `leaseForMs`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `sequence`, `leaseForMs` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.sequence = try c.decode(String.self, forKey: .sequence)
        self.leaseForMs = try c.decodeIfPresent(Int64.self, forKey: .leaseForMs)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "ping")
        try v2Require((1...19).contains(`sequence`.utf8.count))
        try v2Require(
            `sequence`.range(of: #"^(0|[1-9][0-9]{0,18})$"#, options: .regularExpression) == `sequence`
                .startIndex..<`sequence`.endIndex)
        try v2Require(Int64(`sequence`) != nil)
        if let `leaseForMs` { try v2Require((1000...30000).contains(`leaseForMs`)) }
    }
}

public struct V2Pong: V2Wire, Equatable {
    public let `type`: String
    public let `sequence`: String
    public let `leaseID`: String?
    public let `leaseForMs`: Int64?
    public init(`type`: String = "pong", `sequence`: String, `leaseID`: String? = nil, `leaseForMs`: Int64? = nil)
        throws
    {
        self.type = `type`
        self.sequence = `sequence`
        self.leaseID = `leaseID`
        self.leaseForMs = `leaseForMs`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `sequence`, `leaseID`, `leaseForMs` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.sequence = try c.decode(String.self, forKey: .sequence)
        self.leaseID = try c.decodeIfPresent(String.self, forKey: .leaseID)
        self.leaseForMs = try c.decodeIfPresent(Int64.self, forKey: .leaseForMs)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "pong")
        try v2Require((1...19).contains(`sequence`.utf8.count))
        try v2Require(
            `sequence`.range(of: #"^(0|[1-9][0-9]{0,18})$"#, options: .regularExpression) == `sequence`
                .startIndex..<`sequence`.endIndex)
        try v2Require(Int64(`sequence`) != nil)
        if let `leaseID` {
            try v2Require((32...32).contains(`leaseID`.utf8.count))
            try v2Require(
                `leaseID`.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) == `leaseID`
                    .startIndex..<`leaseID`.endIndex)
        }
        if let `leaseForMs` { try v2Require((1000...30000).contains(`leaseForMs`)) }
        try v2Require((leaseID == nil) == (leaseForMs == nil))
    }
}

public enum V2RekeyReason: String, Codable, Sendable {
    case `records`
    case `bytes`
    case `route_reset`
}

public struct V2Rekey: V2Wire, Equatable {
    public let `type`: String
    public let `reason`: V2RekeyReason
    public init(`type`: String = "rekey", `reason`: V2RekeyReason) throws {
        self.type = `type`
        self.reason = `reason`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `reason` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.reason = try c.decode(V2RekeyReason.self, forKey: .reason)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "rekey")
    }
}

public struct V2SessionClose: V2Wire, Equatable {
    public let `type`: String
    public let `code`: V2ErrorCode
    public init(`type`: String = "close", `code`: V2ErrorCode) throws {
        self.type = `type`
        self.code = `code`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `code` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.code = try c.decode(V2ErrorCode.self, forKey: .code)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "close")
    }
}

public struct V2Failure: V2Wire, Equatable {
    public let `type`: String
    public let `requestID`: String?
    public let `code`: V2ErrorCode
    public let `limitBytes`: Int64?
    public let `actualBytes`: Int64?
    public init(
        `type`: String = "error", `requestID`: String? = nil, `code`: V2ErrorCode, `limitBytes`: Int64? = nil,
        `actualBytes`: Int64? = nil
    ) throws {
        self.type = `type`
        self.requestID = `requestID`
        self.code = `code`
        self.limitBytes = `limitBytes`
        self.actualBytes = `actualBytes`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `requestID`, `code`, `limitBytes`, `actualBytes` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.requestID = try c.decodeIfPresent(String.self, forKey: .requestID)
        self.code = try c.decode(V2ErrorCode.self, forKey: .code)
        self.limitBytes = try c.decodeIfPresent(Int64.self, forKey: .limitBytes)
        self.actualBytes = try c.decodeIfPresent(Int64.self, forKey: .actualBytes)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "error")
        if let `requestID` {
            try v2Require((36...36).contains(`requestID`.utf8.count))
            try v2Require(
                `requestID`.range(
                    of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                    == `requestID`.startIndex..<`requestID`.endIndex)
        }
        if let `limitBytes` { try v2Require((1...737280).contains(`limitBytes`)) }
        if let `actualBytes` { try v2Require(`actualBytes` >= 0) }
    }
}

public struct V2ProductRequest: V2Wire, Equatable {
    public let `type`: String
    public let `requestID`: String
    public let `action`: String
    public let `leaseID`: String
    public let `parameters`: [String: V2JSONValue]
    public init(
        `type`: String = "productRequest", `requestID`: String, `action`: String, `leaseID`: String,
        `parameters`: [String: V2JSONValue]
    ) throws {
        self.type = `type`
        self.requestID = `requestID`
        self.action = `action`
        self.leaseID = `leaseID`
        self.parameters = `parameters`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `requestID`, `action`, `leaseID`, `parameters` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.requestID = try c.decode(String.self, forKey: .requestID)
        self.action = try c.decode(String.self, forKey: .action)
        self.leaseID = try c.decode(String.self, forKey: .leaseID)
        self.parameters = try c.decode([String: V2JSONValue].self, forKey: .parameters)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "productRequest")
        try v2Require((36...36).contains(`requestID`.utf8.count))
        try v2Require(
            `requestID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `requestID`.startIndex..<`requestID`.endIndex)
        try v2Require((1...64).contains(`action`.utf8.count))
        try v2Require(
            `action`.range(of: #"^[a-zA-Z][a-zA-Z0-9]*$"#, options: .regularExpression) == `action`
                .startIndex..<`action`.endIndex)
        try v2Require((32...32).contains(`leaseID`.utf8.count))
        try v2Require(
            `leaseID`.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) == `leaseID`
                .startIndex..<`leaseID`.endIndex)
        try v2Require(`parameters`.count <= 256)
    }
}

public struct V2ProductReply: V2Wire, Equatable {
    public let `type`: String
    public let `requestID`: String
    public let `ok`: Bool
    public let `result`: [String: V2JSONValue]?
    public let `code`: V2ErrorCode?
    public let refusalReason: ProductRefusalReason?
    public init(
        `type`: String = "productReply", `requestID`: String, `ok`: Bool, `result`: [String: V2JSONValue]? = nil,
        `code`: V2ErrorCode? = nil, refusalReason: ProductRefusalReason? = nil
    ) throws {
        self.type = `type`
        self.requestID = `requestID`
        self.ok = `ok`
        self.result = `result`
        self.code = `code`
        self.refusalReason = refusalReason
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `requestID`, `ok`, `result`, `code`, refusalReason }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.requestID = try c.decode(String.self, forKey: .requestID)
        self.ok = try c.decode(Bool.self, forKey: .ok)
        self.result = try c.decodeIfPresent([String: V2JSONValue].self, forKey: .result)
        self.code = try c.decodeIfPresent(V2ErrorCode.self, forKey: .code)
        let attributed = try c.contains(.refusalReason) && !c.decodeNil(forKey: .refusalReason)
        try v2Require(!ok || !attributed)
        self.refusalReason =
            attributed ? ((try? c.decode(ProductRefusalReason.self, forKey: .refusalReason)) ?? .other) : nil
        try validate()
    }
    public func validate() throws {
        try v2Require(refusalReason == nil || !ok)
        try v2Require(`type` == "productReply")
        try v2Require((36...36).contains(`requestID`.utf8.count))
        try v2Require(
            `requestID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `requestID`.startIndex..<`requestID`.endIndex)
        if let `result` { try v2Require(`result`.count <= 256) }
        try v2Require(ok ? (result != nil && code == nil) : (result == nil && code != nil))
    }
}

public struct V2Observation: V2Wire, Equatable {
    public let `sourceEpoch`: String
    public let `domain`: V2Domain
    public let `sequence`: String
    public let `observedAtMs`: Int64
    public let `observedElapsedMs`: Int64
    public let `ageAtSendMs`: Int64
    public let `delivery`: V2Delivery
    public let `callGeneration`: String?
    public init(
        `sourceEpoch`: String, `domain`: V2Domain, `sequence`: String, `observedAtMs`: Int64,
        `observedElapsedMs`: Int64, `ageAtSendMs`: Int64, `delivery`: V2Delivery, `callGeneration`: String? = nil
    ) throws {
        self.sourceEpoch = `sourceEpoch`
        self.domain = `domain`
        self.sequence = `sequence`
        self.observedAtMs = `observedAtMs`
        self.observedElapsedMs = `observedElapsedMs`
        self.ageAtSendMs = `ageAtSendMs`
        self.delivery = `delivery`
        self.callGeneration = `callGeneration`
        try validate()
    }
    private enum CodingKeys: String, CodingKey {
        case `sourceEpoch`, `domain`, `sequence`, `observedAtMs`, `observedElapsedMs`, `ageAtSendMs`, `delivery`,
            `callGeneration`
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.sourceEpoch = try c.decode(String.self, forKey: .sourceEpoch)
        self.domain = try c.decode(V2Domain.self, forKey: .domain)
        self.sequence = try c.decode(String.self, forKey: .sequence)
        self.observedAtMs = try c.decode(Int64.self, forKey: .observedAtMs)
        self.observedElapsedMs = try c.decode(Int64.self, forKey: .observedElapsedMs)
        self.ageAtSendMs = try c.decode(Int64.self, forKey: .ageAtSendMs)
        self.delivery = try c.decode(V2Delivery.self, forKey: .delivery)
        self.callGeneration = try c.decodeIfPresent(String.self, forKey: .callGeneration)
        try validate()
    }
    public func validate() throws {
        try v2Require((32...32).contains(`sourceEpoch`.utf8.count))
        try v2Require(
            `sourceEpoch`.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) == `sourceEpoch`
                .startIndex..<`sourceEpoch`.endIndex)
        try v2Require((1...19).contains(`sequence`.utf8.count))
        try v2Require(
            `sequence`.range(of: #"^(0|[1-9][0-9]{0,18})$"#, options: .regularExpression) == `sequence`
                .startIndex..<`sequence`.endIndex)
        try v2Require(Int64(`sequence`) != nil)
        try v2Require((0...9_007_199_254_740_991).contains(`observedAtMs`))
        try v2Require((0...9_007_199_254_740_991).contains(`observedElapsedMs`))
        try v2Require((0...604_800_000).contains(`ageAtSendMs`))
        if let `callGeneration` {
            try v2Require((1...19).contains(`callGeneration`.utf8.count))
            try v2Require(
                `callGeneration`.range(of: #"^(0|[1-9][0-9]{0,18})$"#, options: .regularExpression) == `callGeneration`
                    .startIndex..<`callGeneration`.endIndex)
            try v2Require(Int64(`callGeneration`) != nil)
        }
        try v2Require((domain == .calls) == (callGeneration != nil))
    }
}

public struct V2Snapshot: V2Wire, Equatable {
    public let `type`: String
    public let `observation`: V2Observation
    public let `payload`: [String: V2JSONValue]
    public init(`type`: String = "snapshot", `observation`: V2Observation, `payload`: [String: V2JSONValue]) throws {
        self.type = `type`
        self.observation = `observation`
        self.payload = `payload`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `observation`, `payload` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.observation = try c.decode(V2Observation.self, forKey: .observation)
        self.payload = try c.decode([String: V2JSONValue].self, forKey: .payload)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "snapshot")
        try `observation`.validate()
        try v2Require(`payload`.count <= 256)
    }
}

public struct V2Event: V2Wire, Equatable {
    public let `type`: String
    public let `observation`: V2Observation
    public let `eventID`: String
    public let `payload`: [String: V2JSONValue]
    public init(
        `type`: String = "event", `observation`: V2Observation, `eventID`: String, `payload`: [String: V2JSONValue]
    ) throws {
        self.type = `type`
        self.observation = `observation`
        self.eventID = `eventID`
        self.payload = `payload`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `observation`, `eventID`, `payload` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.observation = try c.decode(V2Observation.self, forKey: .observation)
        self.eventID = try c.decode(String.self, forKey: .eventID)
        self.payload = try c.decode([String: V2JSONValue].self, forKey: .payload)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "event")
        try `observation`.validate()
        try v2Require((36...36).contains(`eventID`.utf8.count))
        try v2Require(
            `eventID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `eventID`.startIndex..<`eventID`.endIndex)
        try v2Require(`payload`.count <= 256)
    }
}

public struct V2PageRequest: V2Wire, Equatable {
    public let `type`: String
    public let `requestID`: String
    public let `domain`: V2Domain
    public let `query`: [String: V2JSONValue]
    public let `cursor`: String?
    public let `budgetBytes`: Int64
    public init(
        `type`: String = "pageRequest", `requestID`: String, `domain`: V2Domain, `query`: [String: V2JSONValue],
        `cursor`: String? = nil, `budgetBytes`: Int64
    ) throws {
        self.type = `type`
        self.requestID = `requestID`
        self.domain = `domain`
        self.query = `query`
        self.cursor = `cursor`
        self.budgetBytes = `budgetBytes`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `requestID`, `domain`, `query`, `cursor`, `budgetBytes` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.requestID = try c.decode(String.self, forKey: .requestID)
        self.domain = try c.decode(V2Domain.self, forKey: .domain)
        self.query = try c.decode([String: V2JSONValue].self, forKey: .query)
        self.cursor = try c.decodeIfPresent(String.self, forKey: .cursor)
        self.budgetBytes = try c.decode(Int64.self, forKey: .budgetBytes)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "pageRequest")
        try v2Require((36...36).contains(`requestID`.utf8.count))
        try v2Require(
            `requestID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `requestID`.startIndex..<`requestID`.endIndex)
        try v2Require(`query`.count <= 256)
        if let `cursor` {
            try v2Require((16...512).contains(`cursor`.utf8.count))
            try v2Require(
                `cursor`.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) == `cursor`
                    .startIndex..<`cursor`.endIndex)
        }
        try v2Require((4096...720896).contains(`budgetBytes`))
    }
}

public struct V2Page: V2Wire, Equatable {
    public let `type`: String
    public let `requestID`: String
    public let `observation`: V2Observation
    public let `snapshotID`: String
    public let `items`: [[String: V2JSONValue]]
    public let `complete`: Bool
    public let `nextCursor`: String?
    public init(
        `type`: String = "page", `requestID`: String, `observation`: V2Observation, `snapshotID`: String,
        `items`: [[String: V2JSONValue]], `complete`: Bool, `nextCursor`: String? = nil
    ) throws {
        self.type = `type`
        self.requestID = `requestID`
        self.observation = `observation`
        self.snapshotID = `snapshotID`
        self.items = `items`
        self.complete = `complete`
        self.nextCursor = `nextCursor`
        try validate()
    }
    private enum CodingKeys: String, CodingKey {
        case `type`, `requestID`, `observation`, `snapshotID`, `items`, `complete`, `nextCursor`
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.requestID = try c.decode(String.self, forKey: .requestID)
        self.observation = try c.decode(V2Observation.self, forKey: .observation)
        self.snapshotID = try c.decode(String.self, forKey: .snapshotID)
        self.items = try c.decode([[String: V2JSONValue]].self, forKey: .items)
        self.complete = try c.decode(Bool.self, forKey: .complete)
        self.nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "page")
        try v2Require((36...36).contains(`requestID`.utf8.count))
        try v2Require(
            `requestID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `requestID`.startIndex..<`requestID`.endIndex)
        try `observation`.validate()
        try v2Require((32...32).contains(`snapshotID`.utf8.count))
        try v2Require(
            `snapshotID`.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) == `snapshotID`
                .startIndex..<`snapshotID`.endIndex)
        try v2Require((0...1000).contains(`items`.count))
        for item in `items` { try v2Require(item.count <= 256) }
        if let `nextCursor` {
            try v2Require((16...512).contains(`nextCursor`.utf8.count))
            try v2Require(
                `nextCursor`.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) == `nextCursor`
                    .startIndex..<`nextCursor`.endIndex)
        }
        try v2Require(complete == (nextCursor == nil))
        try v2Require(complete || !items.isEmpty)
    }
}

public struct V2TransferOffer: V2Wire, Equatable {
    public let `type`: String
    public let `transferID`: String
    public let `purpose`: V2TransferPurpose
    public let `size`: Int64
    public let `sha256`: String
    public let `chunkBytes`: Int64
    public let `windowBytes`: Int64
    public let `transport`: V2Transport
    public let `name`: String?
    public let `mime`: String?
    public let `folderToken`: String?
    public init(
        `type`: String = "transferOffer", `transferID`: String, `purpose`: V2TransferPurpose, `size`: Int64,
        `sha256`: String, `chunkBytes`: Int64, `windowBytes`: Int64, `transport`: V2Transport, `name`: String? = nil,
        `mime`: String? = nil, `folderToken`: String? = nil
    ) throws {
        self.type = `type`
        self.transferID = `transferID`
        self.purpose = `purpose`
        self.size = `size`
        self.sha256 = `sha256`
        self.chunkBytes = `chunkBytes`
        self.windowBytes = `windowBytes`
        self.transport = `transport`
        self.name = `name`
        self.mime = `mime`
        self.folderToken = `folderToken`
        try validate()
    }
    private enum CodingKeys: String, CodingKey {
        case `type`, `transferID`, `purpose`, `size`, `sha256`, `chunkBytes`, `windowBytes`, `transport`, `name`,
            `mime`, `folderToken`
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.transferID = try c.decode(String.self, forKey: .transferID)
        self.purpose = try c.decode(V2TransferPurpose.self, forKey: .purpose)
        self.size = try c.decode(Int64.self, forKey: .size)
        self.sha256 = try c.decode(String.self, forKey: .sha256)
        self.chunkBytes = try c.decode(Int64.self, forKey: .chunkBytes)
        self.windowBytes = try c.decode(Int64.self, forKey: .windowBytes)
        self.transport = try c.decode(V2Transport.self, forKey: .transport)
        self.name = try c.decodeIfPresent(String.self, forKey: .name)
        self.mime = try c.decodeIfPresent(String.self, forKey: .mime)
        self.folderToken = try c.decodeIfPresent(String.self, forKey: .folderToken)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "transferOffer")
        try v2Require((36...36).contains(`transferID`.utf8.count))
        try v2Require(
            `transferID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `transferID`.startIndex..<`transferID`.endIndex)
        try v2Require(`size` >= 0)
        try v2Require((64...64).contains(`sha256`.utf8.count))
        try v2Require(
            `sha256`.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) == `sha256`
                .startIndex..<`sha256`.endIndex)
        try v2Require((32768...32768).contains(`chunkBytes`))
        try v2Require((32768...262144).contains(`windowBytes`))
        if let `name` { try v2Require((1...240).contains(`name`.utf8.count)) }
        if let `mime` { try v2Require((1...127).contains(`mime`.utf8.count)) }
        if let `folderToken` { try v2Require((1...6000).contains(`folderToken`.utf8.count)) }
    }
}

public struct V2TransferStatusRequest: V2Wire, Equatable {
    public let `type`: String
    public let `transferID`: String
    public init(`type`: String = "transferStatusRequest", `transferID`: String) throws {
        self.type = `type`
        self.transferID = `transferID`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `transferID` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.transferID = try c.decode(String.self, forKey: .transferID)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "transferStatusRequest")
        try v2Require((36...36).contains(`transferID`.utf8.count))
        try v2Require(
            `transferID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `transferID`.startIndex..<`transferID`.endIndex)
    }
}

public struct V2TransferStatus: V2Wire, Equatable {
    public let `type`: String
    public let `transferID`: String
    public let `state`: V2TransferState
    public let `durableOffset`: Int64
    public let `size`: Int64
    public let `sha256`: String
    public let `windowBytes`: Int64
    public let `bindingID`: String?
    public let `retentionSeconds`: Int64?
    public init(
        `type`: String = "transferStatus", `transferID`: String, `state`: V2TransferState, `durableOffset`: Int64,
        `size`: Int64, `sha256`: String, `windowBytes`: Int64, `bindingID`: String? = nil,
        `retentionSeconds`: Int64? = nil
    ) throws {
        self.type = `type`
        self.transferID = `transferID`
        self.state = `state`
        self.durableOffset = `durableOffset`
        self.size = `size`
        self.sha256 = `sha256`
        self.windowBytes = `windowBytes`
        self.bindingID = `bindingID`
        self.retentionSeconds = `retentionSeconds`
        try validate()
    }
    private enum CodingKeys: String, CodingKey {
        case `type`, `transferID`, `state`, `durableOffset`, `size`, `sha256`, `windowBytes`, `bindingID`,
            `retentionSeconds`
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.transferID = try c.decode(String.self, forKey: .transferID)
        self.state = try c.decode(V2TransferState.self, forKey: .state)
        self.durableOffset = try c.decode(Int64.self, forKey: .durableOffset)
        self.size = try c.decode(Int64.self, forKey: .size)
        self.sha256 = try c.decode(String.self, forKey: .sha256)
        self.windowBytes = try c.decode(Int64.self, forKey: .windowBytes)
        self.bindingID = try c.decodeIfPresent(String.self, forKey: .bindingID)
        self.retentionSeconds = try c.decodeIfPresent(Int64.self, forKey: .retentionSeconds)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "transferStatus")
        try v2Require((36...36).contains(`transferID`.utf8.count))
        try v2Require(
            `transferID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `transferID`.startIndex..<`transferID`.endIndex)
        try v2Require(`durableOffset` >= 0)
        try v2Require(`size` >= 0)
        try v2Require((64...64).contains(`sha256`.utf8.count))
        try v2Require(
            `sha256`.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) == `sha256`
                .startIndex..<`sha256`.endIndex)
        try v2Require((32768...262144).contains(`windowBytes`))
        if let `bindingID` {
            try v2Require((32...32).contains(`bindingID`.utf8.count))
            try v2Require(
                `bindingID`.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) == `bindingID`
                    .startIndex..<`bindingID`.endIndex)
        }
        if let `retentionSeconds` { try v2Require((0...86400).contains(`retentionSeconds`)) }
        try v2Require(durableOffset <= size)
    }
}

public struct V2TransferAck: V2Wire, Equatable {
    public let `type`: String
    public let `transferID`: String
    public let `bindingID`: String
    public let `durableOffset`: Int64
    public let `windowBytes`: Int64
    public init(
        `type`: String = "transferAck", `transferID`: String, `bindingID`: String, `durableOffset`: Int64,
        `windowBytes`: Int64
    ) throws {
        self.type = `type`
        self.transferID = `transferID`
        self.bindingID = `bindingID`
        self.durableOffset = `durableOffset`
        self.windowBytes = `windowBytes`
        try validate()
    }
    private enum CodingKeys: String, CodingKey {
        case `type`, `transferID`, `bindingID`, `durableOffset`, `windowBytes`
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.transferID = try c.decode(String.self, forKey: .transferID)
        self.bindingID = try c.decode(String.self, forKey: .bindingID)
        self.durableOffset = try c.decode(Int64.self, forKey: .durableOffset)
        self.windowBytes = try c.decode(Int64.self, forKey: .windowBytes)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "transferAck")
        try v2Require((36...36).contains(`transferID`.utf8.count))
        try v2Require(
            `transferID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `transferID`.startIndex..<`transferID`.endIndex)
        try v2Require((32...32).contains(`bindingID`.utf8.count))
        try v2Require(
            `bindingID`.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) == `bindingID`
                .startIndex..<`bindingID`.endIndex)
        try v2Require(`durableOffset` >= 0)
        try v2Require((32768...262144).contains(`windowBytes`))
    }
}

public struct V2TransferResume: V2Wire, Equatable {
    public let `type`: String
    public let `transferID`: String
    public let `size`: Int64
    public let `sha256`: String
    public let `transport`: V2Transport
    public let `restart`: Bool?
    public init(
        `type`: String = "transferResume", `transferID`: String, `size`: Int64, `sha256`: String,
        `transport`: V2Transport, `restart`: Bool? = nil
    ) throws {
        self.type = `type`
        self.transferID = `transferID`
        self.size = `size`
        self.sha256 = `sha256`
        self.transport = `transport`
        self.restart = `restart`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `transferID`, `size`, `sha256`, `transport`, `restart` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.transferID = try c.decode(String.self, forKey: .transferID)
        self.size = try c.decode(Int64.self, forKey: .size)
        self.sha256 = try c.decode(String.self, forKey: .sha256)
        self.transport = try c.decode(V2Transport.self, forKey: .transport)
        self.restart = try c.decodeIfPresent(Bool.self, forKey: .restart)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "transferResume")
        try v2Require((36...36).contains(`transferID`.utf8.count))
        try v2Require(
            `transferID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `transferID`.startIndex..<`transferID`.endIndex)
        try v2Require(`size` >= 0)
        try v2Require((64...64).contains(`sha256`.utf8.count))
        try v2Require(
            `sha256`.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) == `sha256`
                .startIndex..<`sha256`.endIndex)
    }
}

public struct V2TransferCancel: V2Wire, Equatable {
    public let `type`: String
    public let `transferID`: String
    public init(`type`: String = "transferCancel", `transferID`: String) throws {
        self.type = `type`
        self.transferID = `transferID`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `transferID` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.transferID = try c.decode(String.self, forKey: .transferID)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "transferCancel")
        try v2Require((36...36).contains(`transferID`.utf8.count))
        try v2Require(
            `transferID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `transferID`.startIndex..<`transferID`.endIndex)
    }
}

public struct V2TransferCommit: V2Wire, Equatable {
    public let `type`: String
    public let `transferID`: String
    public let `bindingID`: String
    public init(`type`: String = "transferCommit", `transferID`: String, `bindingID`: String) throws {
        self.type = `type`
        self.transferID = `transferID`
        self.bindingID = `bindingID`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `transferID`, `bindingID` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.transferID = try c.decode(String.self, forKey: .transferID)
        self.bindingID = try c.decode(String.self, forKey: .bindingID)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "transferCommit")
        try v2Require((36...36).contains(`transferID`.utf8.count))
        try v2Require(
            `transferID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `transferID`.startIndex..<`transferID`.endIndex)
        try v2Require((32...32).contains(`bindingID`.utf8.count))
        try v2Require(
            `bindingID`.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) == `bindingID`
                .startIndex..<`bindingID`.endIndex)
    }
}

public enum V2EnrollmentOperation: String, Codable, Sendable {
    case `create`
    case `rotate`
    case `revoke`
}

public struct V2Enrollment: V2Wire, Equatable {
    public let `type`: String
    public let `channelID`: String
    public let `bearerSHA256`: String
    public let `generation`: Int64
    public let `operation`: V2EnrollmentOperation
    public init(
        `type`: String = "enrollment", `channelID`: String, `bearerSHA256`: String, `generation`: Int64,
        `operation`: V2EnrollmentOperation
    ) throws {
        self.type = `type`
        self.channelID = `channelID`
        self.bearerSHA256 = `bearerSHA256`
        self.generation = `generation`
        self.operation = `operation`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `channelID`, `bearerSHA256`, `generation`, `operation` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.channelID = try c.decode(String.self, forKey: .channelID)
        self.bearerSHA256 = try c.decode(String.self, forKey: .bearerSHA256)
        self.generation = try c.decode(Int64.self, forKey: .generation)
        self.operation = try c.decode(V2EnrollmentOperation.self, forKey: .operation)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "enrollment")
        try v2Require((16...128).contains(`channelID`.utf8.count))
        try v2Require(
            `channelID`.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) == `channelID`
                .startIndex..<`channelID`.endIndex)
        try v2Require((64...64).contains(`bearerSHA256`.utf8.count))
        try v2Require(
            `bearerSHA256`.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) == `bearerSHA256`
                .startIndex..<`bearerSHA256`.endIndex)
        try v2Require((1...9_007_199_254_740_991).contains(`generation`))
    }
}

public enum V2EnrollmentState: String, Codable, Sendable {
    case `enrolled`
    case `revoked`
}

public struct V2EnrollmentResult: V2Wire, Equatable {
    public let `type`: String
    public let `channelID`: String
    public let `generation`: Int64
    public let `state`: V2EnrollmentState
    public init(
        `type`: String = "enrollmentResult", `channelID`: String, `generation`: Int64, `state`: V2EnrollmentState
    ) throws {
        self.type = `type`
        self.channelID = `channelID`
        self.generation = `generation`
        self.state = `state`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `channelID`, `generation`, `state` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.channelID = try c.decode(String.self, forKey: .channelID)
        self.generation = try c.decode(Int64.self, forKey: .generation)
        self.state = try c.decode(V2EnrollmentState.self, forKey: .state)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "enrollmentResult")
        try v2Require((16...128).contains(`channelID`.utf8.count))
        try v2Require(
            `channelID`.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) == `channelID`
                .startIndex..<`channelID`.endIndex)
        try v2Require((1...9_007_199_254_740_991).contains(`generation`))
    }
}

public struct V2RelayHello: V2Wire, Equatable {
    public let `type`: String
    public let `version`: Int64
    public let `heartbeatSeconds`: Int64
    public let `idleSeconds`: Int64
    public let `presenceSequence`: String
    public let `peer`: V2PresenceState
    public init(
        `type`: String = "relayHello", `version`: Int64, `heartbeatSeconds`: Int64, `idleSeconds`: Int64,
        `presenceSequence`: String, `peer`: V2PresenceState
    ) throws {
        self.type = `type`
        self.version = `version`
        self.heartbeatSeconds = `heartbeatSeconds`
        self.idleSeconds = `idleSeconds`
        self.presenceSequence = `presenceSequence`
        self.peer = `peer`
        try validate()
    }
    private enum CodingKeys: String, CodingKey {
        case `type`, `version`, `heartbeatSeconds`, `idleSeconds`, `presenceSequence`, `peer`
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.version = try c.decode(Int64.self, forKey: .version)
        self.heartbeatSeconds = try c.decode(Int64.self, forKey: .heartbeatSeconds)
        self.idleSeconds = try c.decode(Int64.self, forKey: .idleSeconds)
        self.presenceSequence = try c.decode(String.self, forKey: .presenceSequence)
        self.peer = try c.decode(V2PresenceState.self, forKey: .peer)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "relayHello")
        try v2Require((2...2).contains(`version`))
        try v2Require((300...600).contains(`heartbeatSeconds`))
        try v2Require((930...1830).contains(`idleSeconds`))
        try v2Require((1...19).contains(`presenceSequence`.utf8.count))
        try v2Require(
            `presenceSequence`.range(of: #"^(0|[1-9][0-9]{0,18})$"#, options: .regularExpression) == `presenceSequence`
                .startIndex..<`presenceSequence`.endIndex)
        try v2Require(Int64(`presenceSequence`) != nil)
        try v2Require(idleSeconds == 3 * heartbeatSeconds + 30)
    }
}

public struct V2RelayPolicy: V2Wire, Equatable {
    public let `type`: String
    public let `heartbeatSeconds`: Int64
    public init(`type`: String = "relayPolicy", `heartbeatSeconds`: Int64) throws {
        self.type = `type`
        self.heartbeatSeconds = `heartbeatSeconds`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `heartbeatSeconds` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.heartbeatSeconds = try c.decode(Int64.self, forKey: .heartbeatSeconds)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "relayPolicy")
        try v2Require((300...600).contains(`heartbeatSeconds`))
    }
}

public struct V2RelayPresence: V2Wire, Equatable {
    public let `type`: String
    public let `sequence`: String
    public let `role`: V2Role
    public let `state`: V2PresenceState
    public let `reason`: V2DepartureReason
    public init(
        `type`: String = "relayPresence", `sequence`: String, `role`: V2Role, `state`: V2PresenceState,
        `reason`: V2DepartureReason
    ) throws {
        self.type = `type`
        self.sequence = `sequence`
        self.role = `role`
        self.state = `state`
        self.reason = `reason`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `sequence`, `role`, `state`, `reason` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.sequence = try c.decode(String.self, forKey: .sequence)
        self.role = try c.decode(V2Role.self, forKey: .role)
        self.state = try c.decode(V2PresenceState.self, forKey: .state)
        self.reason = try c.decode(V2DepartureReason.self, forKey: .reason)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "relayPresence")
        try v2Require((1...19).contains(`sequence`.utf8.count))
        try v2Require(
            `sequence`.range(of: #"^(0|[1-9][0-9]{0,18})$"#, options: .regularExpression) == `sequence`
                .startIndex..<`sequence`.endIndex)
        try v2Require(Int64(`sequence`) != nil)
    }
}

public struct V2RelayKeepalive: V2Wire, Equatable {
    public let `type`: String
    public let `sequence`: String
    public init(`type`: String = "relayKeepalive", `sequence`: String) throws {
        self.type = `type`
        self.sequence = `sequence`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `sequence` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.sequence = try c.decode(String.self, forKey: .sequence)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "relayKeepalive")
        try v2Require((1...19).contains(`sequence`.utf8.count))
        try v2Require(
            `sequence`.range(of: #"^(0|[1-9][0-9]{0,18})$"#, options: .regularExpression) == `sequence`
                .startIndex..<`sequence`.endIndex)
        try v2Require(Int64(`sequence`) != nil)
    }
}

public struct V2RelayKeepaliveAck: V2Wire, Equatable {
    public let `type`: String
    public let `sequence`: String
    public init(`type`: String = "relayKeepaliveAck", `sequence`: String) throws {
        self.type = `type`
        self.sequence = `sequence`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `sequence` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.sequence = try c.decode(String.self, forKey: .sequence)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "relayKeepaliveAck")
        try v2Require((1...19).contains(`sequence`.utf8.count))
        try v2Require(
            `sequence`.range(of: #"^(0|[1-9][0-9]{0,18})$"#, options: .regularExpression) == `sequence`
                .startIndex..<`sequence`.endIndex)
        try v2Require(Int64(`sequence`) != nil)
    }
}

public struct V2HelperHandoff: V2Wire, Equatable {
    public let `type`: String
    public let `version`: Int64
    public let `operation`: V2HelperOperation
    public let `nonce`: String?
    public let `expiresAfterMs`: Int64
    public let `descriptor`: Int64?
    public init(
        `type`: String = "helperHandoff", `version`: Int64, `operation`: V2HelperOperation, `nonce`: String? = nil,
        `expiresAfterMs`: Int64, `descriptor`: Int64? = nil
    ) throws {
        self.type = `type`
        self.version = `version`
        self.operation = `operation`
        self.nonce = `nonce`
        self.expiresAfterMs = `expiresAfterMs`
        self.descriptor = `descriptor`
        try validate()
    }
    private enum CodingKeys: String, CodingKey {
        case `type`, `version`, `operation`, `nonce`, `expiresAfterMs`, `descriptor`
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.version = try c.decode(Int64.self, forKey: .version)
        self.operation = try c.decode(V2HelperOperation.self, forKey: .operation)
        self.nonce = try c.decodeIfPresent(String.self, forKey: .nonce)
        self.expiresAfterMs = try c.decode(Int64.self, forKey: .expiresAfterMs)
        self.descriptor = try c.decodeIfPresent(Int64.self, forKey: .descriptor)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "helperHandoff")
        try v2Require((2...2).contains(`version`))
        if let `nonce` {
            try v2Require((64...64).contains(`nonce`.utf8.count))
            try v2Require(
                `nonce`.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) == `nonce`
                    .startIndex..<`nonce`.endIndex)
        }
        try v2Require((1000...5000).contains(`expiresAfterMs`))
        if let `descriptor` { try v2Require((3...1024).contains(`descriptor`)) }
        try v2Require((nonce == nil) != (descriptor == nil))
    }
}

public struct V2Provisioning: V2Wire, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let `type`: String
    public let `version`: Int64
    public let `pairingID`: String
    public let `expectedDeviceID`: String
    public let `channelID`: String
    public let `relayURL`: String
    public let `bearer`: String
    public let `psk`: String
    public let `macID`: String?
    public let `macName`: String?
    public let `localOnly`: Bool?
    public let `fallbackRelayURL`: String?
    public init(
        `type`: String = "provisioning", `version`: Int64, `pairingID`: String, `expectedDeviceID`: String,
        `channelID`: String, `relayURL`: String, `bearer`: String, `psk`: String, `macID`: String? = nil,
        `macName`: String? = nil, `localOnly`: Bool? = nil, `fallbackRelayURL`: String? = nil
    ) throws {
        self.type = `type`
        self.version = `version`
        self.pairingID = `pairingID`
        self.expectedDeviceID = `expectedDeviceID`
        self.channelID = `channelID`
        self.relayURL = `relayURL`
        self.bearer = `bearer`
        self.psk = `psk`
        self.macID = `macID`
        self.macName = `macName`
        self.localOnly = `localOnly`
        self.fallbackRelayURL = `fallbackRelayURL`
        try validate()
    }
    public var description: String { "V2Provisioning([redacted])" }
    public var debugDescription: String { description }
    private enum CodingKeys: String, CodingKey {
        case `type`, `version`, `pairingID`, `expectedDeviceID`, `channelID`, `relayURL`, `bearer`, `psk`, `macID`,
            `macName`, `localOnly`, `fallbackRelayURL`
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.version = try c.decode(Int64.self, forKey: .version)
        self.pairingID = try c.decode(String.self, forKey: .pairingID)
        self.expectedDeviceID = try c.decode(String.self, forKey: .expectedDeviceID)
        self.channelID = try c.decode(String.self, forKey: .channelID)
        self.relayURL = try c.decode(String.self, forKey: .relayURL)
        self.bearer = try c.decode(String.self, forKey: .bearer)
        self.psk = try c.decode(String.self, forKey: .psk)
        self.macID = try c.decodeIfPresent(String.self, forKey: .macID)
        self.macName = try c.decodeIfPresent(String.self, forKey: .macName)
        self.localOnly = try c.decodeIfPresent(Bool.self, forKey: .localOnly)
        self.fallbackRelayURL = try c.decodeIfPresent(String.self, forKey: .fallbackRelayURL)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "provisioning")
        try v2Require((2...2).contains(`version`))
        try v2Require((36...36).contains(`pairingID`.utf8.count))
        try v2Require(
            `pairingID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `pairingID`.startIndex..<`pairingID`.endIndex)
        try v2Require((1...128).contains(`expectedDeviceID`.utf8.count))
        try v2Require((16...128).contains(`channelID`.utf8.count))
        try v2Require(
            `channelID`.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) == `channelID`
                .startIndex..<`channelID`.endIndex)
        try v2Require((1...2048).contains(`relayURL`.utf8.count))
        try v2Require((43...43).contains(`bearer`.utf8.count))
        try v2Require(
            `bearer`.range(of: #"^[A-Za-z0-9_-]{43}$"#, options: .regularExpression) == `bearer`
                .startIndex..<`bearer`.endIndex)
        try v2Require((64...64).contains(`psk`.utf8.count))
        try v2Require(
            `psk`.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) == `psk`.startIndex..<`psk`.endIndex)
        if let `macID` {
            try v2Require((36...36).contains(`macID`.utf8.count))
            try v2Require(
                `macID`.range(
                    of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                    == `macID`.startIndex..<`macID`.endIndex)
        }
        if let `macName` { try v2Require((1...256).contains(`macName`.utf8.count)) }
        if let `fallbackRelayURL` { try v2Require((1...2048).contains(`fallbackRelayURL`.utf8.count)) }
    }
}

public struct V2ProvisioningResult: V2Wire, Equatable {
    public let `type`: String
    public let `pairingID`: String
    public let `deviceID`: String
    public let `stored`: Bool
    public let `code`: V2ErrorCode?
    public init(
        `type`: String = "provisioningResult", `pairingID`: String, `deviceID`: String, `stored`: Bool,
        `code`: V2ErrorCode? = nil
    ) throws {
        self.type = `type`
        self.pairingID = `pairingID`
        self.deviceID = `deviceID`
        self.stored = `stored`
        self.code = `code`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `pairingID`, `deviceID`, `stored`, `code` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.pairingID = try c.decode(String.self, forKey: .pairingID)
        self.deviceID = try c.decode(String.self, forKey: .deviceID)
        self.stored = try c.decode(Bool.self, forKey: .stored)
        self.code = try c.decodeIfPresent(V2ErrorCode.self, forKey: .code)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "provisioningResult")
        try v2Require((36...36).contains(`pairingID`.utf8.count))
        try v2Require(
            `pairingID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `pairingID`.startIndex..<`pairingID`.endIndex)
        try v2Require((1...128).contains(`deviceID`.utf8.count))
        try v2Require(stored == (code == nil))
    }
}

public struct V2HelperAuthenticate: V2Wire, Equatable {
    public let `type`: String
    public let `nonce`: String
    public let `operation`: V2HelperOperation
    public init(`type`: String = "helperAuthenticate", `nonce`: String, `operation`: V2HelperOperation) throws {
        self.type = `type`
        self.nonce = `nonce`
        self.operation = `operation`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `nonce`, `operation` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.nonce = try c.decode(String.self, forKey: .nonce)
        self.operation = try c.decode(V2HelperOperation.self, forKey: .operation)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "helperAuthenticate")
        try v2Require((64...64).contains(`nonce`.utf8.count))
        try v2Require(
            `nonce`.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) == `nonce`.startIndex..<`nonce`.endIndex)
    }
}

public struct V2HelperResult: V2Wire, Equatable {
    public let `type`: String
    public let `ok`: Bool
    public let `code`: V2ErrorCode?
    public init(`type`: String = "helperResult", `ok`: Bool, `code`: V2ErrorCode? = nil) throws {
        self.type = `type`
        self.ok = `ok`
        self.code = `code`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `ok`, `code` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.ok = try c.decode(Bool.self, forKey: .ok)
        self.code = try c.decodeIfPresent(V2ErrorCode.self, forKey: .code)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "helperResult")
        try v2Require(ok == (code == nil))
    }
}

public struct V2GatewayOperation: V2Wire, Equatable {
    public let `type`: String
    public let `requestID`: String
    public let `operation`: V2HelperOperation
    public let `resourceID`: String?
    public let `parameters`: [String: V2JSONValue]
    public init(
        `type`: String = "gatewayOperation", `requestID`: String, `operation`: V2HelperOperation,
        `resourceID`: String? = nil, `parameters`: [String: V2JSONValue]
    ) throws {
        self.type = `type`
        self.requestID = `requestID`
        self.operation = `operation`
        self.resourceID = `resourceID`
        self.parameters = `parameters`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `requestID`, `operation`, `resourceID`, `parameters` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.requestID = try c.decode(String.self, forKey: .requestID)
        self.operation = try c.decode(V2HelperOperation.self, forKey: .operation)
        self.resourceID = try c.decodeIfPresent(String.self, forKey: .resourceID)
        self.parameters = try c.decode([String: V2JSONValue].self, forKey: .parameters)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "gatewayOperation")
        try v2Require((36...36).contains(`requestID`.utf8.count))
        try v2Require(
            `requestID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `requestID`.startIndex..<`requestID`.endIndex)
        if let `resourceID` {
            try v2Require((32...32).contains(`resourceID`.utf8.count))
            try v2Require(
                `resourceID`.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) == `resourceID`
                    .startIndex..<`resourceID`.endIndex)
        }
        try v2Require(`parameters`.count <= 256)
    }
}

public enum V2GuardPowerOutcome: String, Codable, Sendable {
    case `applied`
    case `unavailable`
}

public struct V2GatewayResult: V2Wire, Equatable {
    public let `type`: String
    public let `requestID`: String
    public let `ok`: Bool
    public let `resourceID`: String?
    public let `code`: V2ErrorCode?
    public let `guardPhase`: V2GuardPhase?
    public let `guardReason`: String?
    public let `guardPowerOutcome`: V2GuardPowerOutcome?
    public let `bitRate`: Int64?
    public let `backpressureMs`: Int64?
    public let `admittedMaxSize`: Int64?
    public let `inputCommit`: V2InputCommitState?
    public let `inputFocusEpoch`: Int64?
    public let `independentTiming`: String?
    public init(
        `type`: String = "gatewayResult", `requestID`: String, `ok`: Bool, `resourceID`: String? = nil,
        `code`: V2ErrorCode? = nil, `guardPhase`: V2GuardPhase? = nil, `guardReason`: String? = nil,
        `guardPowerOutcome`: V2GuardPowerOutcome? = nil, `bitRate`: Int64? = nil, `backpressureMs`: Int64? = nil,
        `admittedMaxSize`: Int64? = nil, `inputCommit`: V2InputCommitState? = nil, `inputFocusEpoch`: Int64? = nil,
        `independentTiming`: String? = nil
    ) throws {
        self.type = `type`
        self.requestID = `requestID`
        self.ok = `ok`
        self.resourceID = `resourceID`
        self.code = `code`
        self.guardPhase = `guardPhase`
        self.guardReason = `guardReason`
        self.guardPowerOutcome = `guardPowerOutcome`
        self.bitRate = `bitRate`
        self.backpressureMs = `backpressureMs`
        self.admittedMaxSize = `admittedMaxSize`
        self.inputCommit = `inputCommit`
        self.inputFocusEpoch = `inputFocusEpoch`
        self.independentTiming = `independentTiming`
        try validate()
    }
    private enum CodingKeys: String, CodingKey {
        case `type`, `requestID`, `ok`, `resourceID`, `code`, `guardPhase`, `guardReason`, `guardPowerOutcome`,
            `bitRate`, `backpressureMs`, `admittedMaxSize`, `inputCommit`, `inputFocusEpoch`, `independentTiming`
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.requestID = try c.decode(String.self, forKey: .requestID)
        self.ok = try c.decode(Bool.self, forKey: .ok)
        self.resourceID = try c.decodeIfPresent(String.self, forKey: .resourceID)
        self.code = try c.decodeIfPresent(V2ErrorCode.self, forKey: .code)
        self.guardPhase = try c.decodeIfPresent(V2GuardPhase.self, forKey: .guardPhase)
        self.guardReason = try c.decodeIfPresent(String.self, forKey: .guardReason)
        self.guardPowerOutcome = try c.decodeIfPresent(V2GuardPowerOutcome.self, forKey: .guardPowerOutcome)
        self.bitRate = try c.decodeIfPresent(Int64.self, forKey: .bitRate)
        self.backpressureMs = try c.decodeIfPresent(Int64.self, forKey: .backpressureMs)
        self.admittedMaxSize = try c.decodeIfPresent(Int64.self, forKey: .admittedMaxSize)
        self.inputCommit = try c.decodeIfPresent(V2InputCommitState.self, forKey: .inputCommit)
        self.inputFocusEpoch = try c.decodeIfPresent(Int64.self, forKey: .inputFocusEpoch)
        self.independentTiming = try c.decodeIfPresent(String.self, forKey: .independentTiming)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "gatewayResult")
        try v2Require((36...36).contains(`requestID`.utf8.count))
        try v2Require(
            `requestID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `requestID`.startIndex..<`requestID`.endIndex)
        if let `resourceID` {
            try v2Require((32...32).contains(`resourceID`.utf8.count))
            try v2Require(
                `resourceID`.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) == `resourceID`
                    .startIndex..<`resourceID`.endIndex)
        }
        if let `guardReason` {
            try v2Require((1...64).contains(`guardReason`.utf8.count))
            try v2Require(
                `guardReason`.range(of: #"^[a-z_]+$"#, options: .regularExpression) == `guardReason`
                    .startIndex..<`guardReason`.endIndex)
        }
        if let `bitRate` { try v2Require((64000...20_000_000).contains(`bitRate`)) }
        if let `backpressureMs` { try v2Require((0...60000).contains(`backpressureMs`)) }
        if let `admittedMaxSize` { try v2Require((320...2560).contains(`admittedMaxSize`)) }
        if let `inputFocusEpoch` { try v2Require((1...2_147_483_647).contains(`inputFocusEpoch`)) }
        if let `independentTiming` { try v2Require((32...5836).contains(`independentTiming`.utf8.count)) }
        try v2Require(ok == (code == nil))
        try v2Require((inputCommit == nil) == (inputFocusEpoch == nil))
        try v2Require(inputCommit == nil || ok)
        try v2Require(independentTiming == nil || ok)
        try v2Require(guardPowerOutcome == nil || (ok && guardPhase == .released))
    }
}

public struct V2Diagnostic: V2Wire, Equatable {
    public let `type`: String
    public let `category`: V2DiagnosticCategory
    public let `event`: V2DiagnosticEvent
    public let `code`: Int64
    public let `count`: Int64
    public let `lane`: Int64
    public let `byteCount`: Int64
    public let `lastFailureAgeSeconds`: Int64
    public init(
        `type`: String = "diagnostic", `category`: V2DiagnosticCategory, `event`: V2DiagnosticEvent, `code`: Int64,
        `count`: Int64, `lane`: Int64, `byteCount`: Int64, `lastFailureAgeSeconds`: Int64
    ) throws {
        self.type = `type`
        self.category = `category`
        self.event = `event`
        self.code = `code`
        self.count = `count`
        self.lane = `lane`
        self.byteCount = `byteCount`
        self.lastFailureAgeSeconds = `lastFailureAgeSeconds`
        try validate()
    }
    private enum CodingKeys: String, CodingKey {
        case `type`, `category`, `event`, `code`, `count`, `lane`, `byteCount`, `lastFailureAgeSeconds`
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.category = try c.decode(V2DiagnosticCategory.self, forKey: .category)
        self.event = try c.decode(V2DiagnosticEvent.self, forKey: .event)
        self.code = try c.decode(Int64.self, forKey: .code)
        self.count = try c.decode(Int64.self, forKey: .count)
        self.lane = try c.decode(Int64.self, forKey: .lane)
        self.byteCount = try c.decode(Int64.self, forKey: .byteCount)
        self.lastFailureAgeSeconds = try c.decode(Int64.self, forKey: .lastFailureAgeSeconds)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "diagnostic")
        try v2Require((-2_147_483_648...2_147_483_647).contains(`code`))
        try v2Require((0...2_147_483_647).contains(`count`))
        try v2Require((-1...3).contains(`lane`))
        try v2Require((0...16_777_216).contains(`byteCount`))
        try v2Require((0...604800).contains(`lastFailureAgeSeconds`))
    }
}

public enum V2BluetoothPhase: String, Codable, Sendable {
    case `intent`
    case `policy`
    case `profile`
    case `hfp`
    case `sco`
    case `teardown`
    case `quarantine`
}

public enum V2BluetoothReason: String, Codable, Sendable {
    case `none`
    case `stale`
    case `external`
    case `disabled`
    case `noCall`
    case `quarantined`
    case `owner`
    case `instability`
    case `timeout`
    case `cancelled`
    case `unavailable`
}

public enum V2BluetoothReadiness: String, Codable, Sendable {
    case `unknown`
    case `pending`
    case `ready`
    case `unavailable`
    case `unsupported`
    case `permission`
}

public enum V2BluetoothOwner: String, Codable, Sendable {
    case `none`
    case `main`
    case `forwardedHelper`
    case `phone`
}

public struct V2BluetoothTransition: V2Wire, Equatable {
    public let `phase`: V2BluetoothPhase
    public let `reason`: V2BluetoothReason
    public let `elapsedMs`: Int64
    public let `callAgeMs`: Int64
    public let `profileAgeMs`: Int64
    public let `readiness`: V2BluetoothReadiness
    public let `hfpCount`: Int64
    public let `a2dpCount`: Int64
    public let `leCount`: Int64
    public let `selfPresent`: Bool
    public let `externalPresent`: Bool
    public let `sharedPresent`: Bool
    public let `hfpConnected`: Bool
    public let `scoConnected`: Bool
    public let `owner`: V2BluetoothOwner
    public let `attempts`: Int64
    public let `nativeCode`: Int64
    public init(
        `phase`: V2BluetoothPhase, `reason`: V2BluetoothReason, `elapsedMs`: Int64, `callAgeMs`: Int64,
        `profileAgeMs`: Int64, `readiness`: V2BluetoothReadiness, `hfpCount`: Int64, `a2dpCount`: Int64,
        `leCount`: Int64, `selfPresent`: Bool, `externalPresent`: Bool, `sharedPresent`: Bool, `hfpConnected`: Bool,
        `scoConnected`: Bool, `owner`: V2BluetoothOwner, `attempts`: Int64, `nativeCode`: Int64
    ) throws {
        self.phase = `phase`
        self.reason = `reason`
        self.elapsedMs = `elapsedMs`
        self.callAgeMs = `callAgeMs`
        self.profileAgeMs = `profileAgeMs`
        self.readiness = `readiness`
        self.hfpCount = `hfpCount`
        self.a2dpCount = `a2dpCount`
        self.leCount = `leCount`
        self.selfPresent = `selfPresent`
        self.externalPresent = `externalPresent`
        self.sharedPresent = `sharedPresent`
        self.hfpConnected = `hfpConnected`
        self.scoConnected = `scoConnected`
        self.owner = `owner`
        self.attempts = `attempts`
        self.nativeCode = `nativeCode`
        try validate()
    }
    private enum CodingKeys: String, CodingKey {
        case `phase`, `reason`, `elapsedMs`, `callAgeMs`, `profileAgeMs`, `readiness`, `hfpCount`, `a2dpCount`,
            `leCount`, `selfPresent`, `externalPresent`, `sharedPresent`, `hfpConnected`, `scoConnected`, `owner`,
            `attempts`, `nativeCode`
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.phase = try c.decode(V2BluetoothPhase.self, forKey: .phase)
        self.reason = try c.decode(V2BluetoothReason.self, forKey: .reason)
        self.elapsedMs = try c.decode(Int64.self, forKey: .elapsedMs)
        self.callAgeMs = try c.decode(Int64.self, forKey: .callAgeMs)
        self.profileAgeMs = try c.decode(Int64.self, forKey: .profileAgeMs)
        self.readiness = try c.decode(V2BluetoothReadiness.self, forKey: .readiness)
        self.hfpCount = try c.decode(Int64.self, forKey: .hfpCount)
        self.a2dpCount = try c.decode(Int64.self, forKey: .a2dpCount)
        self.leCount = try c.decode(Int64.self, forKey: .leCount)
        self.selfPresent = try c.decode(Bool.self, forKey: .selfPresent)
        self.externalPresent = try c.decode(Bool.self, forKey: .externalPresent)
        self.sharedPresent = try c.decode(Bool.self, forKey: .sharedPresent)
        self.hfpConnected = try c.decode(Bool.self, forKey: .hfpConnected)
        self.scoConnected = try c.decode(Bool.self, forKey: .scoConnected)
        self.owner = try c.decode(V2BluetoothOwner.self, forKey: .owner)
        self.attempts = try c.decode(Int64.self, forKey: .attempts)
        self.nativeCode = try c.decode(Int64.self, forKey: .nativeCode)
        try validate()
    }
    public func validate() throws {
        try v2Require((0...604_800_000).contains(`elapsedMs`))
        try v2Require((-1...604_800_000).contains(`callAgeMs`))
        try v2Require((-1...604_800_000).contains(`profileAgeMs`))
        try v2Require((0...64).contains(`hfpCount`))
        try v2Require((0...64).contains(`a2dpCount`))
        try v2Require((0...64).contains(`leCount`))
        try v2Require((0...3).contains(`attempts`))
        try v2Require((-2_147_483_648...2_147_483_647).contains(`nativeCode`))
    }
}

public struct V2DiagnosticExport: V2Wire, Equatable {
    public let `version`: Int64
    public let `events`: [V2Diagnostic]
    public let `bluetooth`: [V2BluetoothTransition]?
    public init(`version`: Int64, `events`: [V2Diagnostic], `bluetooth`: [V2BluetoothTransition]? = nil) throws {
        self.version = `version`
        self.events = `events`
        self.bluetooth = `bluetooth`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `version`, `events`, `bluetooth` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try c.decode(Int64.self, forKey: .version)
        self.events = try c.decode([V2Diagnostic].self, forKey: .events)
        self.bluetooth = try c.decodeIfPresent([V2BluetoothTransition].self, forKey: .bluetooth)
        try validate()
    }
    public func validate() throws {
        try v2Require((2...2).contains(`version`))
        try v2Require((0...256).contains(`events`.count))
        for item in `events` { try item.validate() }
        if let `bluetooth` {
            try v2Require((0...96).contains(`bluetooth`.count))
            for item in `bluetooth` { try item.validate() }
        }
    }
}

public struct V2CleanupRequest: V2Wire, Equatable {
    public let `type`: String
    public let `deviceNamespace`: String
    public let `generation`: String
    public init(`type`: String = "cleanupRequest", `deviceNamespace`: String, `generation`: String) throws {
        self.type = `type`
        self.deviceNamespace = `deviceNamespace`
        self.generation = `generation`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `deviceNamespace`, `generation` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.deviceNamespace = try c.decode(String.self, forKey: .deviceNamespace)
        self.generation = try c.decode(String.self, forKey: .generation)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "cleanupRequest")
        try v2Require((32...32).contains(`deviceNamespace`.utf8.count))
        try v2Require(
            `deviceNamespace`.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) == `deviceNamespace`
                .startIndex..<`deviceNamespace`.endIndex)
        try v2Require((36...36).contains(`generation`.utf8.count))
        try v2Require(
            `generation`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `generation`.startIndex..<`generation`.endIndex)
    }
}

public struct V2CleanupReceipt: V2Wire, Equatable {
    public let `type`: String
    public let `generation`: String
    public let `owner`: V2CleanupOwner
    public let `result`: V2CleanupResult
    public let `removedCount`: Int64
    public init(
        `type`: String = "cleanupReceipt", `generation`: String, `owner`: V2CleanupOwner, `result`: V2CleanupResult,
        `removedCount`: Int64
    ) throws {
        self.type = `type`
        self.generation = `generation`
        self.owner = `owner`
        self.result = `result`
        self.removedCount = `removedCount`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `generation`, `owner`, `result`, `removedCount` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.generation = try c.decode(String.self, forKey: .generation)
        self.owner = try c.decode(V2CleanupOwner.self, forKey: .owner)
        self.result = try c.decode(V2CleanupResult.self, forKey: .result)
        self.removedCount = try c.decode(Int64.self, forKey: .removedCount)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "cleanupReceipt")
        try v2Require((36...36).contains(`generation`.utf8.count))
        try v2Require(
            `generation`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `generation`.startIndex..<`generation`.endIndex)
        try v2Require((0...1_000_000).contains(`removedCount`))
    }
}

public struct V2PhoneNumberIdentity: V2Wire, Equatable {
    public let `number`: String
    public let `countryISO`: String
    public let `e164`: String?
    public init(`number`: String, `countryISO`: String, `e164`: String? = nil) throws {
        self.number = `number`
        self.countryISO = `countryISO`
        self.e164 = `e164`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `number`, `countryISO`, `e164` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.number = try c.decode(String.self, forKey: .number)
        self.countryISO = try c.decode(String.self, forKey: .countryISO)
        self.e164 = try c.decodeIfPresent(String.self, forKey: .e164)
        try validate()
    }
    public func validate() throws {
        try v2Require((1...320).contains(`number`.utf8.count))
        try v2Require((0...2).contains(`countryISO`.utf8.count))
        if let `e164` {
            try v2Require((4...16).contains(`e164`.utf8.count))
            try v2Require(
                `e164`.range(of: #"^[+][0-9]{3,15}$"#, options: .regularExpression) == `e164`
                    .startIndex..<`e164`.endIndex)
        }
    }
}

public struct V2Participant: V2Wire, Equatable {
    public let `address`: String
    public let `displayName`: String?
    public let `isSelf`: Bool
    public let `phoneNumberIdentity`: V2PhoneNumberIdentity?
    public init(
        `address`: String, `displayName`: String? = nil, `isSelf`: Bool,
        `phoneNumberIdentity`: V2PhoneNumberIdentity? = nil
    ) throws {
        self.address = `address`
        self.displayName = `displayName`
        self.isSelf = `isSelf`
        self.phoneNumberIdentity = `phoneNumberIdentity`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `address`, `displayName`, `isSelf`, `phoneNumberIdentity` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.address = try c.decode(String.self, forKey: .address)
        self.displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        self.isSelf = try c.decode(Bool.self, forKey: .isSelf)
        self.phoneNumberIdentity = try c.decodeIfPresent(V2PhoneNumberIdentity.self, forKey: .phoneNumberIdentity)
        try validate()
    }
    public func validate() throws {
        try v2Require((1...320).contains(`address`.utf8.count))
        if let `displayName` { try v2Require((0...256).contains(`displayName`.utf8.count)) }
        if let `phoneNumberIdentity` { try `phoneNumberIdentity`.validate() }
    }
}

public struct V2MessageFields: V2Wire, Equatable {
    public let `box`: V2MessageBox
    public let `status`: V2MessageStatus
    public let `participants`: [V2Participant]
    public let `group`: Bool
    public let `providerID`: String
    public let `subscriptionID`: Int64?
    public init(
        `box`: V2MessageBox, `status`: V2MessageStatus, `participants`: [V2Participant], `group`: Bool,
        `providerID`: String, `subscriptionID`: Int64? = nil
    ) throws {
        self.box = `box`
        self.status = `status`
        self.participants = `participants`
        self.group = `group`
        self.providerID = `providerID`
        self.subscriptionID = `subscriptionID`
        try validate()
    }
    private enum CodingKeys: String, CodingKey {
        case `box`, `status`, `participants`, `group`, `providerID`, `subscriptionID`
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.box = try c.decode(V2MessageBox.self, forKey: .box)
        self.status = try c.decode(V2MessageStatus.self, forKey: .status)
        self.participants = try c.decode([V2Participant].self, forKey: .participants)
        self.group = try c.decode(Bool.self, forKey: .group)
        self.providerID = try c.decode(String.self, forKey: .providerID)
        self.subscriptionID = try c.decodeIfPresent(Int64.self, forKey: .subscriptionID)
        try validate()
    }
    public func validate() throws {
        try v2Require((1...100).contains(`participants`.count))
        for item in `participants` { try item.validate() }
        try v2Require((1...128).contains(`providerID`.utf8.count))
        if let `subscriptionID` { try v2Require((0...2_147_483_647).contains(`subscriptionID`)) }
    }
}

public struct V2MessageReceipt: V2Wire, Equatable {
    public let `type`: String
    public let `requestID`: String
    public let `state`: V2ReceiptState
    public let `actualSubscriptionID`: Int64?
    public let `providerID`: String?
    public let `partsTotal`: Int64
    public let `partsSent`: Int64
    public let `partsDelivered`: Int64
    public init(
        `type`: String = "messageReceipt", `requestID`: String, `state`: V2ReceiptState,
        `actualSubscriptionID`: Int64? = nil, `providerID`: String? = nil, `partsTotal`: Int64, `partsSent`: Int64,
        `partsDelivered`: Int64
    ) throws {
        self.type = `type`
        self.requestID = `requestID`
        self.state = `state`
        self.actualSubscriptionID = `actualSubscriptionID`
        self.providerID = `providerID`
        self.partsTotal = `partsTotal`
        self.partsSent = `partsSent`
        self.partsDelivered = `partsDelivered`
        try validate()
    }
    private enum CodingKeys: String, CodingKey {
        case `type`, `requestID`, `state`, `actualSubscriptionID`, `providerID`, `partsTotal`, `partsSent`,
            `partsDelivered`
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.requestID = try c.decode(String.self, forKey: .requestID)
        self.state = try c.decode(V2ReceiptState.self, forKey: .state)
        self.actualSubscriptionID = try c.decodeIfPresent(Int64.self, forKey: .actualSubscriptionID)
        self.providerID = try c.decodeIfPresent(String.self, forKey: .providerID)
        self.partsTotal = try c.decode(Int64.self, forKey: .partsTotal)
        self.partsSent = try c.decode(Int64.self, forKey: .partsSent)
        self.partsDelivered = try c.decode(Int64.self, forKey: .partsDelivered)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "messageReceipt")
        try v2Require((36...36).contains(`requestID`.utf8.count))
        try v2Require(
            `requestID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `requestID`.startIndex..<`requestID`.endIndex)
        if let `actualSubscriptionID` { try v2Require((0...2_147_483_647).contains(`actualSubscriptionID`)) }
        if let `providerID` { try v2Require((1...128).contains(`providerID`.utf8.count)) }
        try v2Require((1...255).contains(`partsTotal`))
        try v2Require((0...255).contains(`partsSent`))
        try v2Require((0...255).contains(`partsDelivered`))
        try v2Require(partsDelivered <= partsSent && partsSent <= partsTotal)
    }
}

public struct V2ContactsRevision: V2Wire, Equatable {
    public let `type`: String
    public let `observation`: V2Observation
    public let `revision`: String
    public init(`type`: String = "contactsRevision", `observation`: V2Observation, `revision`: String) throws {
        self.type = `type`
        self.observation = `observation`
        self.revision = `revision`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `observation`, `revision` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.observation = try c.decode(V2Observation.self, forKey: .observation)
        self.revision = try c.decode(String.self, forKey: .revision)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "contactsRevision")
        try `observation`.validate()
        try v2Require((1...19).contains(`revision`.utf8.count))
        try v2Require(
            `revision`.range(of: #"^(0|[1-9][0-9]{0,18})$"#, options: .regularExpression) == `revision`
                .startIndex..<`revision`.endIndex)
        try v2Require(Int64(`revision`) != nil)
    }
}

public struct V2MmsLimit: V2Wire, Equatable {
    public let `subscriptionID`: Int64
    public let `maxMessageBytes`: Int64
    public let `maxAttachmentBytes`: Int64
    public let `maxWidth`: Int64
    public let `maxHeight`: Int64
    public let `known`: Bool
    public init(
        `subscriptionID`: Int64, `maxMessageBytes`: Int64, `maxAttachmentBytes`: Int64, `maxWidth`: Int64,
        `maxHeight`: Int64, `known`: Bool
    ) throws {
        self.subscriptionID = `subscriptionID`
        self.maxMessageBytes = `maxMessageBytes`
        self.maxAttachmentBytes = `maxAttachmentBytes`
        self.maxWidth = `maxWidth`
        self.maxHeight = `maxHeight`
        self.known = `known`
        try validate()
    }
    private enum CodingKeys: String, CodingKey {
        case `subscriptionID`, `maxMessageBytes`, `maxAttachmentBytes`, `maxWidth`, `maxHeight`, `known`
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.subscriptionID = try c.decode(Int64.self, forKey: .subscriptionID)
        self.maxMessageBytes = try c.decode(Int64.self, forKey: .maxMessageBytes)
        self.maxAttachmentBytes = try c.decode(Int64.self, forKey: .maxAttachmentBytes)
        self.maxWidth = try c.decode(Int64.self, forKey: .maxWidth)
        self.maxHeight = try c.decode(Int64.self, forKey: .maxHeight)
        self.known = try c.decode(Bool.self, forKey: .known)
        try validate()
    }
    public func validate() throws {
        try v2Require((0...2_147_483_647).contains(`subscriptionID`))
        try v2Require((1...20_971_520).contains(`maxMessageBytes`))
        try v2Require((1...20_971_520).contains(`maxAttachmentBytes`))
        try v2Require((1...8192).contains(`maxWidth`))
        try v2Require((1...8192).contains(`maxHeight`))
        try v2Require(maxAttachmentBytes <= maxMessageBytes)
    }
}

public struct V2MmsLimits: V2Wire, Equatable {
    public let `type`: String
    public let `revision`: String
    public let `limits`: [V2MmsLimit]
    public init(`type`: String = "mmsLimits", `revision`: String, `limits`: [V2MmsLimit]) throws {
        self.type = `type`
        self.revision = `revision`
        self.limits = `limits`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `revision`, `limits` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.revision = try c.decode(String.self, forKey: .revision)
        self.limits = try c.decode([V2MmsLimit].self, forKey: .limits)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "mmsLimits")
        try v2Require((1...19).contains(`revision`.utf8.count))
        try v2Require(
            `revision`.range(of: #"^(0|[1-9][0-9]{0,18})$"#, options: .regularExpression) == `revision`
                .startIndex..<`revision`.endIndex)
        try v2Require(Int64(`revision`) != nil)
        try v2Require((0...8).contains(`limits`.count))
        for item in `limits` { try item.validate() }
    }
}

public struct V2PublicNotification: V2Wire, Equatable {
    public let `title`: String
    public let `body`: String
    public init(`title`: String, `body`: String) throws {
        self.title = `title`
        self.body = `body`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `title`, `body` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try c.decode(String.self, forKey: .title)
        self.body = try c.decode(String.self, forKey: .body)
        try validate()
    }
    public func validate() throws {
        try v2Require((0...512).contains(`title`.utf8.count))
        try v2Require((0...4096).contains(`body`.utf8.count))
    }
}

public struct V2NotificationFields: V2Wire, Equatable {
    public let `visibility`: V2Visibility
    public let `localOnly`: Bool
    public let `publicVersion`: V2PublicNotification?
    public let `groupKey`: String?
    public let `groupSummary`: Bool
    public let `alertOnce`: Bool
    public let `logicalRevision`: String
    public let `imageStatus`: V2ImageStatus
    public init(
        `visibility`: V2Visibility, `localOnly`: Bool, `publicVersion`: V2PublicNotification? = nil,
        `groupKey`: String? = nil, `groupSummary`: Bool, `alertOnce`: Bool, `logicalRevision`: String,
        `imageStatus`: V2ImageStatus
    ) throws {
        self.visibility = `visibility`
        self.localOnly = `localOnly`
        self.publicVersion = `publicVersion`
        self.groupKey = `groupKey`
        self.groupSummary = `groupSummary`
        self.alertOnce = `alertOnce`
        self.logicalRevision = `logicalRevision`
        self.imageStatus = `imageStatus`
        try validate()
    }
    private enum CodingKeys: String, CodingKey {
        case `visibility`, `localOnly`, `publicVersion`, `groupKey`, `groupSummary`, `alertOnce`, `logicalRevision`,
            `imageStatus`
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.visibility = try c.decode(V2Visibility.self, forKey: .visibility)
        self.localOnly = try c.decode(Bool.self, forKey: .localOnly)
        self.publicVersion = try c.decodeIfPresent(V2PublicNotification.self, forKey: .publicVersion)
        self.groupKey = try c.decodeIfPresent(String.self, forKey: .groupKey)
        self.groupSummary = try c.decode(Bool.self, forKey: .groupSummary)
        self.alertOnce = try c.decode(Bool.self, forKey: .alertOnce)
        self.logicalRevision = try c.decode(String.self, forKey: .logicalRevision)
        self.imageStatus = try c.decode(V2ImageStatus.self, forKey: .imageStatus)
        try validate()
    }
    public func validate() throws {
        if let `publicVersion` { try `publicVersion`.validate() }
        if let `groupKey` { try v2Require((1...256).contains(`groupKey`.utf8.count)) }
        try v2Require((1...19).contains(`logicalRevision`.utf8.count))
        try v2Require(
            `logicalRevision`.range(of: #"^(0|[1-9][0-9]{0,18})$"#, options: .regularExpression) == `logicalRevision`
                .startIndex..<`logicalRevision`.endIndex)
        try v2Require(Int64(`logicalRevision`) != nil)
    }
}

public struct V2ClearItem: V2Wire, Equatable {
    public let `id`: String
    public let `logicalRevision`: String
    public init(`id`: String, `logicalRevision`: String) throws {
        self.id = `id`
        self.logicalRevision = `logicalRevision`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `id`, `logicalRevision` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.logicalRevision = try c.decode(String.self, forKey: .logicalRevision)
        try validate()
    }
    public func validate() throws {
        try v2Require((1...256).contains(`id`.utf8.count))
        try v2Require((1...19).contains(`logicalRevision`.utf8.count))
        try v2Require(
            `logicalRevision`.range(of: #"^(0|[1-9][0-9]{0,18})$"#, options: .regularExpression) == `logicalRevision`
                .startIndex..<`logicalRevision`.endIndex)
        try v2Require(Int64(`logicalRevision`) != nil)
    }
}

public struct V2ClearAllRequest: V2Wire, Equatable {
    public let `type`: String
    public let `requestID`: String
    public let `items`: [V2ClearItem]
    public init(`type`: String = "clearAllRequest", `requestID`: String, `items`: [V2ClearItem]) throws {
        self.type = `type`
        self.requestID = `requestID`
        self.items = `items`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `requestID`, `items` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.requestID = try c.decode(String.self, forKey: .requestID)
        self.items = try c.decode([V2ClearItem].self, forKey: .items)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "clearAllRequest")
        try v2Require((36...36).contains(`requestID`.utf8.count))
        try v2Require(
            `requestID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `requestID`.startIndex..<`requestID`.endIndex)
        try v2Require((1...200).contains(`items`.count))
        for item in `items` { try item.validate() }
    }
}

public struct V2ClearItemResult: V2Wire, Equatable {
    public let `id`: String
    public let `outcome`: V2ClearOutcome
    public init(`id`: String, `outcome`: V2ClearOutcome) throws {
        self.id = `id`
        self.outcome = `outcome`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `id`, `outcome` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.outcome = try c.decode(V2ClearOutcome.self, forKey: .outcome)
        try validate()
    }
    public func validate() throws {
        try v2Require((1...256).contains(`id`.utf8.count))
    }
}

public struct V2ClearAllResult: V2Wire, Equatable {
    public let `type`: String
    public let `requestID`: String
    public let `results`: [V2ClearItemResult]
    public init(`type`: String = "clearAllResult", `requestID`: String, `results`: [V2ClearItemResult]) throws {
        self.type = `type`
        self.requestID = `requestID`
        self.results = `results`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `requestID`, `results` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.requestID = try c.decode(String.self, forKey: .requestID)
        self.results = try c.decode([V2ClearItemResult].self, forKey: .results)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "clearAllResult")
        try v2Require((36...36).contains(`requestID`.utf8.count))
        try v2Require(
            `requestID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `requestID`.startIndex..<`requestID`.endIndex)
        try v2Require((1...200).contains(`results`.count))
        for item in `results` { try item.validate() }
    }
}

public enum V2ActionReceiptState: String, Codable, Sendable {
    case `accepted`
    case `submitted`
    case `failed`
    case `unknown`
}

public struct V2NotificationActionReceipt: V2Wire, Equatable {
    public let `type`: String
    public let `requestID`: String
    public let `notificationID`: String
    public let `logicalRevision`: String
    public let `state`: V2ActionReceiptState
    public init(
        `type`: String = "notificationActionReceipt", `requestID`: String, `notificationID`: String,
        `logicalRevision`: String, `state`: V2ActionReceiptState
    ) throws {
        self.type = `type`
        self.requestID = `requestID`
        self.notificationID = `notificationID`
        self.logicalRevision = `logicalRevision`
        self.state = `state`
        try validate()
    }
    private enum CodingKeys: String, CodingKey {
        case `type`, `requestID`, `notificationID`, `logicalRevision`, `state`
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.requestID = try c.decode(String.self, forKey: .requestID)
        self.notificationID = try c.decode(String.self, forKey: .notificationID)
        self.logicalRevision = try c.decode(String.self, forKey: .logicalRevision)
        self.state = try c.decode(V2ActionReceiptState.self, forKey: .state)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "notificationActionReceipt")
        try v2Require((36...36).contains(`requestID`.utf8.count))
        try v2Require(
            `requestID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `requestID`.startIndex..<`requestID`.endIndex)
        try v2Require((1...256).contains(`notificationID`.utf8.count))
        try v2Require((1...19).contains(`logicalRevision`.utf8.count))
        try v2Require(
            `logicalRevision`.range(of: #"^(0|[1-9][0-9]{0,18})$"#, options: .regularExpression) == `logicalRevision`
                .startIndex..<`logicalRevision`.endIndex)
        try v2Require(Int64(`logicalRevision`) != nil)
    }
}

public struct V2ClipboardResult: V2Wire, Equatable {
    public let `type`: String
    public let `requestID`: String
    public let `revision`: String
    public let `outcome`: V2ClipboardOutcome
    public let `reason`: V2ErrorCode?
    public init(
        `type`: String = "clipboardResult", `requestID`: String, `revision`: String, `outcome`: V2ClipboardOutcome,
        `reason`: V2ErrorCode? = nil
    ) throws {
        self.type = `type`
        self.requestID = `requestID`
        self.revision = `revision`
        self.outcome = `outcome`
        self.reason = `reason`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `requestID`, `revision`, `outcome`, `reason` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.requestID = try c.decode(String.self, forKey: .requestID)
        self.revision = try c.decode(String.self, forKey: .revision)
        self.outcome = try c.decode(V2ClipboardOutcome.self, forKey: .outcome)
        self.reason = try c.decodeIfPresent(V2ErrorCode.self, forKey: .reason)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "clipboardResult")
        try v2Require((36...36).contains(`requestID`.utf8.count))
        try v2Require(
            `requestID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `requestID`.startIndex..<`requestID`.endIndex)
        try v2Require((1...19).contains(`revision`.utf8.count))
        try v2Require(
            `revision`.range(of: #"^(0|[1-9][0-9]{0,18})$"#, options: .regularExpression) == `revision`
                .startIndex..<`revision`.endIndex)
        try v2Require(Int64(`revision`) != nil)
        try v2Require(reason == nil || outcome == .rejected)
    }
}

public struct V2CallFields: V2Wire, Equatable {
    public let `generation`: String
    public let `disposition`: V2CallDisposition
    public let `waiting`: Bool
    public let `identityKnown`: Bool
    public let `subscriptionID`: Int64?
    public init(
        `generation`: String, `disposition`: V2CallDisposition, `waiting`: Bool, `identityKnown`: Bool,
        `subscriptionID`: Int64? = nil
    ) throws {
        self.generation = `generation`
        self.disposition = `disposition`
        self.waiting = `waiting`
        self.identityKnown = `identityKnown`
        self.subscriptionID = `subscriptionID`
        try validate()
    }
    private enum CodingKeys: String, CodingKey {
        case `generation`, `disposition`, `waiting`, `identityKnown`, `subscriptionID`
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.generation = try c.decode(String.self, forKey: .generation)
        self.disposition = try c.decode(V2CallDisposition.self, forKey: .disposition)
        self.waiting = try c.decode(Bool.self, forKey: .waiting)
        self.identityKnown = try c.decode(Bool.self, forKey: .identityKnown)
        self.subscriptionID = try c.decodeIfPresent(Int64.self, forKey: .subscriptionID)
        try validate()
    }
    public func validate() throws {
        try v2Require((1...19).contains(`generation`.utf8.count))
        try v2Require(
            `generation`.range(of: #"^(0|[1-9][0-9]{0,18})$"#, options: .regularExpression) == `generation`
                .startIndex..<`generation`.endIndex)
        try v2Require(Int64(`generation`) != nil)
        if let `subscriptionID` { try v2Require((0...2_147_483_647).contains(`subscriptionID`)) }
    }
}

public struct V2CallActionRequest: V2Wire, Equatable {
    public let `type`: String
    public let `requestID`: String
    public let `action`: V2CallAction
    public let `sourceEpoch`: String
    public let `expectedGeneration`: String
    public let `leaseID`: String
    public let `number`: String?
    public init(
        `type`: String = "callActionRequest", `requestID`: String, `action`: V2CallAction, `sourceEpoch`: String,
        `expectedGeneration`: String, `leaseID`: String, `number`: String? = nil
    ) throws {
        self.type = `type`
        self.requestID = `requestID`
        self.action = `action`
        self.sourceEpoch = `sourceEpoch`
        self.expectedGeneration = `expectedGeneration`
        self.leaseID = `leaseID`
        self.number = `number`
        try validate()
    }
    private enum CodingKeys: String, CodingKey {
        case `type`, `requestID`, `action`, `sourceEpoch`, `expectedGeneration`, `leaseID`, `number`
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.requestID = try c.decode(String.self, forKey: .requestID)
        self.action = try c.decode(V2CallAction.self, forKey: .action)
        self.sourceEpoch = try c.decode(String.self, forKey: .sourceEpoch)
        self.expectedGeneration = try c.decode(String.self, forKey: .expectedGeneration)
        self.leaseID = try c.decode(String.self, forKey: .leaseID)
        self.number = try c.decodeIfPresent(String.self, forKey: .number)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "callActionRequest")
        try v2Require((36...36).contains(`requestID`.utf8.count))
        try v2Require(
            `requestID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `requestID`.startIndex..<`requestID`.endIndex)
        try v2Require((32...32).contains(`sourceEpoch`.utf8.count))
        try v2Require(
            `sourceEpoch`.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) == `sourceEpoch`
                .startIndex..<`sourceEpoch`.endIndex)
        try v2Require((1...19).contains(`expectedGeneration`.utf8.count))
        try v2Require(
            `expectedGeneration`.range(of: #"^(0|[1-9][0-9]{0,18})$"#, options: .regularExpression)
                == `expectedGeneration`.startIndex..<`expectedGeneration`.endIndex)
        try v2Require(Int64(`expectedGeneration`) != nil)
        try v2Require((32...32).contains(`leaseID`.utf8.count))
        try v2Require(
            `leaseID`.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) == `leaseID`
                .startIndex..<`leaseID`.endIndex)
        if let `number` {
            try v2Require((1...64).contains(`number`.utf8.count))
            try v2Require(
                `number`.range(of: #"^[+0-9*#]+$"#, options: .regularExpression) == `number`
                    .startIndex..<`number`.endIndex)
        }
        try v2Require((action == .dial) == (number != nil))
    }
}

public struct V2CallActionResult: V2Wire, Equatable {
    public let `type`: String
    public let `requestID`: String
    public let `generation`: String
    public let `disposition`: V2CallDisposition
    public let `confirmed`: Bool
    public init(
        `type`: String = "callActionResult", `requestID`: String, `generation`: String,
        `disposition`: V2CallDisposition, `confirmed`: Bool
    ) throws {
        self.type = `type`
        self.requestID = `requestID`
        self.generation = `generation`
        self.disposition = `disposition`
        self.confirmed = `confirmed`
        try validate()
    }
    private enum CodingKeys: String, CodingKey { case `type`, `requestID`, `generation`, `disposition`, `confirmed` }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decode(String.self, forKey: .type)
        self.requestID = try c.decode(String.self, forKey: .requestID)
        self.generation = try c.decode(String.self, forKey: .generation)
        self.disposition = try c.decode(V2CallDisposition.self, forKey: .disposition)
        self.confirmed = try c.decode(Bool.self, forKey: .confirmed)
        try validate()
    }
    public func validate() throws {
        try v2Require(`type` == "callActionResult")
        try v2Require((36...36).contains(`requestID`.utf8.count))
        try v2Require(
            `requestID`.range(
                of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression)
                == `requestID`.startIndex..<`requestID`.endIndex)
        try v2Require((1...19).contains(`generation`.utf8.count))
        try v2Require(
            `generation`.range(of: #"^(0|[1-9][0-9]{0,18})$"#, options: .regularExpression) == `generation`
                .startIndex..<`generation`.endIndex)
        try v2Require(Int64(`generation`) != nil)
    }
}
