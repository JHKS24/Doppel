import AndroidRelayCore
import Foundation

struct HelperDiagnosticSnapshot: Sendable {
    let events: [HelperJSON], coverage: HelperJSON, aggregate: HelperJSON
    static func window(_ window: HelperLogWindow, now: Int64, calendar: Calendar = .current) -> (Int64, Int64) {
        let start: Int64
        switch window {
        case .thirtyMinutes: start = now - 1_800_000
        case .twoHours: start = now - 7_200_000
        case .today:
            start = Int64(
                calendar.startOfDay(for: Date(timeIntervalSince1970: Double(now) / 1000)).timeIntervalSince1970 * 1000)
        }
        return (start, now)
    }
    static func decode(_ raw: HelperJSON, start: Int64, end: Int64, codes: HelperCodeTable? = nil) -> Self {
        let ring = raw["ring"]
        let rows = ring["entries"].array ?? []
        let anchor = raw["exportUtcMs"].uint ?? end
        let mono = raw["exportMonotonicMs"].uint ?? 0
        let rolled = rows.last?.array?.count == 5 && (ring["overwritten"].int ?? 0) > 0
        let newestStart = rows.lastIndex { $0.array?[1].int == 9_300_001 } ?? (rolled ? 0 : nil)
        var events = [HelperJSON]()
        for (index, row) in rows.enumerated() {
            guard let values = row.array, values.count >= 3, let time = values[0].int, let code = values[1].int else {
                continue
            }
            let certain = newestStart.map { index >= $0 } ?? false
            let utc = anchor - (mono - time)
            if certain && !(start...end).contains(utc) { continue }
            let source = code >= 930_000_000 ? "phone" : "mac"
            let segment = values.count >= 5 ? values[4].int ?? 0 : 0
            let definition = codes?.lookup(source: source, code: code)
            let meaning = definition.map { HelperJSON.string($0.meaning) } ?? .null
            let item = HelperJSON.object([
                "id": .string("\(source):\(segment):\(index+1)"), "source": .string(source), "segment": .int(segment),
                "code": .int(code),
                "firstUtcMs": certain ? .string(String(max(0, utc))) : .null,
                "lastUtcMs": certain ? .string(String(max(0, utc))) : .null, "count": .int(1),
                "timeQuality": .string(certain ? "anchored" : "uncertain"),
                "ageLowerMs": .string(String(max(0, mono - time))),
                "family": definition.map { .string($0.family) } ?? .null, "meaning": meaning,
            ])
            if let last = events.last, last["code"] == item["code"], last["source"] == item["source"],
                last["segment"] == item["segment"], last["timeQuality"] == item["timeQuality"]
            {
                events[events.count - 1] = last.setting("lastUtcMs", item["lastUtcMs"]).setting(
                    "count", .int((last["count"].int ?? 1) + 1))
            } else {
                events.append(item)
            }
        }
        return Self(
            events: events,
            coverage: .object([
                "requestedStart": .string(String(start)), "requestedEnd": .string(String(end)),
                "oldestKnownUtcMs": events.first { $0["firstUtcMs"] != .null }?["firstUtcMs"] ?? .null,
                "overwrittenCount": ring["overwritten"],
                "timeQuality": .string(newestStart == 0 ? "anchored" : "uncertain"),
                "truncated": .bool((ring["overwritten"].int ?? 0) > 0),
            ]), aggregate: raw["aggregate"])
    }
    func readEvents(_ arguments: HelperJSON) throws -> ToolResult {
        guard let from = arguments["from_minutes"].int, let to = arguments["to_minutes"].int, 0 <= to, to <= from else {
            throw HelperError.invalid
        }
        let end = coverage["requestedEnd"].uint ?? 0
        let families = Set(arguments["families"].array?.compactMap(\.string) ?? [])
        let rows = events(in: (end - from * 60000)...(end - to * 60000), families: families)
        var bytes = 1
        var count = 0
        for row in rows.reversed().prefix(256) {
            bytes += (try row.data()).count + 1
            if bytes > 15000 { break }
            count += 1
        }
        return .object([
            "ok": .bool(true), "events": .array(Array(rows.suffix(count))), "coverage": coverage,
            "truncated": .bool(count < rows.count),
        ])
    }
    func events(in window: ClosedRange<Int64>, families: Set<String>) -> [HelperJSON] {
        events.filter { row in
            (families.isEmpty || families.contains(row["family"].string ?? "")) && Self.overlaps(row, window)
        }
    }
    static func overlaps(_ row: HelperJSON, _ window: ClosedRange<Int64>) -> Bool {
        guard let first = row["firstUtcMs"].uint, let last = row["lastUtcMs"].uint else { return true }
        return first <= window.upperBound && last >= window.lowerBound
    }
}
@MainActor final class MacHelperBackend: HelperContextProviding, HelperActionBackend {
    private weak var root: ProductRoot?
    private let rules: HelperRules
    private let installation: String
    private var frozen: HelperDiagnosticSnapshot?
    private var actions = [HelperJSON]()
    var peerContext: (@Sendable (HelperTarget, Int64, Int64, Int64) async -> HelperJSON)?
    init(root: ProductRoot, rules: HelperRules, installation: String) {
        self.root = root
        self.rules = rules
        self.installation = installation
    }
    func noteAction(_ id: String, at: Int64) {
        actions.append(.object(["id": .string(id), "atUtcMs": .string(String(at))]))
        actions = Array(actions.suffix(5))
    }
    private func owner(_ target: HelperTarget) throws -> ProductRoot {
        guard let root, !root.isPhone, root.preferences.isAuthority else { throw HelperError.unavailable }
        guard (root.pairings.main?.deviceID ?? "") == target.peerBinding else { throw HelperError.wrongPeer }
        if let subject = target.subject, root.mobileData.networkRoute != subject { throw HelperError.conflict }
        return root
    }
    func collect(_ invocation: HelperInvocation, window: HelperLogWindow) async throws -> HelperContext {
        try await collectLocal(invocation, window: window, includePeer: true)
    }
    func collectLocal(
        _ invocation: HelperInvocation, window: HelperLogWindow, includePeer: Bool = false,
        requestedBounds: (Int64, Int64)? = nil
    ) async throws -> HelperContext {
        let root = try owner(invocation.target)
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let bounds = requestedBounds ?? HelperDiagnosticSnapshot.window(window, now: now)
        let snapshot: HelperDiagnosticSnapshot
        if invocation.trigger == "helperSettings" {
            snapshot = .init(
                events: [],
                coverage: .object([
                    "requestedStart": .string(String(bounds.0)), "requestedEnd": .string(String(bounds.1)),
                    "oldestKnownUtcMs": .null, "overwrittenCount": .int(0), "timeQuality": .string("uncertain"),
                    "truncated": .bool(false),
                ]), aggregate: .array([]))
        } else {
            let raw = try await root.service.helperDiagnostics()
            snapshot = try await Task.detached {
                let codes = try HelperCodeTable.shared.get()
                return HelperDiagnosticSnapshot.decode(raw, start: bounds.0, end: bounds.1, codes: codes)
            }.value
        }
        if includePeer { frozen = snapshot }
        let routes = await root.routeSnapshot()
        let live = liveness(invocation.target)
        var bundles = [String: SettingBundle]()
        for group in Set(
            rules.actions.filter { $0["owner"].string == "mac" && $0["kind"].string == "setting" }.flatMap {
                $0["groups"].array?.compactMap(\.string) ?? []
            })
        {
            if let value = try? self.snapshot(group: group, target: invocation.target) { bundles[group] = value }
        }
        if let current = try? root.preferences.helperBundle("mac.screenRoute", subject: root.mobileData.networkRoute) {
            bundles["mac.screenRoute.current"] = current
        }
        var known = [String: String]()
        known[installation] = "기기"
        if let name = root.service.status?.name { known[name] = "폰" }
        known[root.mobileData.networkRoute] = "Wi-Fi"
        if let device = root.pairings.main {
            if let id = device.deviceID { known[id] = "기기" }
        }
        for device in root.connection.devices { known[device.serial] = "기기" }
        for bundle in bundles.values {
            for row in bundle.values["choices"].array ?? [] {
                if let key = row["network"].string { known[key] = "Wi-Fi" }
            }
        }
        var state = HelperJSON.object([
            "phase": .string(root.service.phase.rawValue),
            "connectivity": .string(String(describing: root.service.connectivity)),
            "activeTransport": .string(root.service.activeTransport.rawValue),
            "consecutiveHealthFailures": .int(Int64(root.service.consecutiveHealthFailures)),
            "phoneHeld": .bool(root.service.phoneHeld), "phoneOff": .bool(root.service.phoneOff),
            "peerLive": .bool(live.live), "connectionIntended": .bool(live.intended),
            "screenRequested": .bool(root.mirror.wantsScreen),
            "firstFrame": .bool(root.mirror.helperFirstFrameAdmitted),
            "controlRoute": .string(
                ShellRouteSnapshot.named(routes.control, onPhoneHotspot: root.service.onPhoneHotspot)),
            "bulkRoute": .string(ShellRouteSnapshot.named(routes.bulk, onPhoneHotspot: root.service.onPhoneHotspot)),
            "screenRoute": .string(
                ShellRouteSnapshot.named(routes.screen, onPhoneHotspot: root.service.onPhoneHotspot)),
            "productEncrypted": .bool(routes.productEncrypted), "screenEncrypted": .bool(routes.screenEncrypted),
        ])
        let adbStates = root.service.adbFeatureStates.map { feature, value -> HelperJSON in
            switch value {
            case .available:
                return .object(["feature": .string(feature.rawValue), "available": .bool(true), "reason": .null])
            case .unavailable(let reason, _):
                return .object([
                    "feature": .string(feature.rawValue), "available": .bool(false), "reason": .string(reason.rawValue),
                ])
            }
        }.sorted { ($0["feature"].string ?? "") < ($1["feature"].string ?? "") }
        state = state.setting("adbFeatureStates", .array(adbStates)).setting(
            "developerMode", .bool(root.preferences.policy.developer)
        )
        .setting(
            "pausedUntilUtcMs", .string(String(max(0, Int64(root.preferences.policy.pauseUntilEpochSeconds * 1000))))
        )
        .setting(
            "screenErrorCode",
            (ScreenNotReadyReason.current(root: root)?.helperText
                ?? root.mirror.preparationFailure.map { String(describing: $0) }).map(HelperJSON.string) ?? .null)
        if let debug = root.service.debuggingState {
            state = state.setting("usbDebugging", debug.usbEnabled.map(HelperJSON.bool) ?? .null).setting(
                "wirelessDebugging", debug.wirelessEnabled.map(HelperJSON.bool) ?? .null
            ).setting("debugWriteGranted", debug.settingsPermission.map(HelperJSON.bool) ?? .null)
        }
        state = Self.doppState(
            state, settings: root.doppAgent.autoSettings, preview: root.collections.defaultPreviewPolicy,
            mac: root.collections.macNotificationHealth, phone: root.doppPhone.phoneCanAlert)
        let localDate = ISO8601DateFormatter()
        localDate.timeZone = .current
        var payload = HelperJSON.object([
            "header": .object([
                "appVersion": .string(
                    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"),
                "osVersion": .string(ProcessInfo.processInfo.operatingSystemVersionString), "source": .string("mac"),
                "observedAtUtcMs": .string(String(now)), "localTime": .string(localDate.string(from: Date())),
            ]),
            "invocation": try HelperJSON.from(invocation), "state": state, "recentActions": .array(actions),
            "settings": .array(
                try bundles.values.sorted { $0.groupID < $1.groupID }.map {
                    try HelperJSON.from($0).setting("differsFromDefault", Self.differsFromDefault($0))
                }),
            "events": .array(snapshot.events), "aggregate": snapshot.aggregate, "coverage": snapshot.coverage,
            "peer": .object(["available": .bool(false), "observedAtUtcMs": .string(String(now))]),
        ])
        if includePeer, let peerContext {
            payload = payload.setting("peer", await peerContext(invocation.target, bounds.0, bounds.1, 2_000))
        }
        if let id = payload["peer"]["installation"].string { known[id] = "기기" }
        return HelperContext(
            payload: payload, bundles: bundles,
            evidenceIDs: Set(
                (snapshot.events + (payload["peer"]["events"].array ?? [])).compactMap { $0["id"].string }),
            knownLiterals: known)
    }
    static func doppState(
        _ state: HelperJSON, settings: DoppAutoSettings, preview: NotificationPreviewPolicy,
        mac: RelayUserNotifications.AuthorizationState, phone: Bool?
    ) -> HelperJSON {
        state.setting("doppEnabled", .bool(settings.enabled)).setting("doppPhone", .bool(settings.phone)).setting(
            "doppPreview", .string(preview.rawValue)
        )
        .setting("macNotifications", .string(String(describing: mac))).setting(
            "phoneRemindersCanShow", phone.map(HelperJSON.bool) ?? .null)
    }
    static func differsFromDefault(_ bundle: SettingBundle) -> HelperJSON {
        let p = ProductPolicy()
        let v = bundle.values
        switch bundle.groupID {
        case "mac.routing":
            return .bool(
                v["automaticTransport"].bool != p.automaticTransport
                    || v["connectionMode"].string != p.connectionMode.rawValue)
        case "mac.clipboard":
            return .bool(
                v["automatic"].bool != p.automaticClipboard || v["macToPhone"].bool != p.clipboardMacToPhone
                    || v["phoneToMac"].bool != p.clipboardPhoneToMac)
        case "mac.internetQuality":
            return .bool(
                v["profile"].string != p.mobileScreenProfile.rawValue || v["size"].int != Int64(p.mobileScreenMaxSize)
                    || v["bitrate"].int != Int64(p.mobileScreenBitRateMbps)
                    || v["fps"].int != Int64(p.mobileScreenMaxFPS) || v["codec"].string != p.mobileScreenCodec.rawValue)
        case "mac.localQuality":
            let d = ScrcpyOptions()
            return .bool(
                v["size"].int != Int64(d.maxSize) || v["bitrate"].int != Int64(d.videoBitRateMbps)
                    || v["fps"].int != Int64(d.maxFPS) || v["codec"].string != d.videoCodec.rawValue)
        case "mac.screenRoute":
            return .bool(
                v["present"].bool
                    ?? (v["transport"].string != p.mobileScreenTransport.rawValue
                        || !(v["choices"].array ?? []).isEmpty))
        case "mac.developerScreenMode": return .bool(v["value"].string != "automatic")
        case "mac.autoReconnect": return .bool(v["value"].bool != true)
        case "mac.idleSleep": return .bool(v["value"].int != 3)
        case "mac.loginItem": return .bool(v["requestedEnabled"].bool != true)
        default: return .null
        }
    }
    func read(_ call: ValidatedReadCall, boundTo target: HelperTarget) async -> ToolResult {
        do {
            let root = try owner(target)
            switch call.name {
            case "read_events":
                guard let frozen else { throw HelperError.invalid }
                return try frozen.readEvents(call.arguments)
            case "get_settings":
                var values = [HelperJSON]()
                for id in call.arguments["ids"].array?.compactMap(\.string) ?? [] {
                    let action = try rules.action(id)
                    let group = action["groups"].array!.first!.string!
                    let bundle = try? snapshot(group: group, target: target)
                    values.append(
                        .object([
                            "id": .string(id), "groupID": .string(group), "applicable": .bool(bundle != nil),
                            "value": bundle?.values ?? .null, "domain": action["valueSchema"],
                        ]))
                }
                return .object(["ok": .bool(true), "settings": .array(values)])
            case "peer_status":
                return await peerContext?(
                    target, frozen?.coverage["requestedStart"].uint ?? 0, frozen?.coverage["requestedEnd"].uint ?? 0,
                    call.timeoutMs) ?? .object(["ok": .bool(false), "reason": .string("peerUnavailable")])
            case "run_check":
                let check = call.arguments["check_id"].string ?? ""
                let result: Bool
                switch check {
                case "adb_state":
                    result = await Task.detached { ADBServerStartupGate.passiveStatus(until: call.deadline) }.value
                case "bonjour": result = !(try await root.connection.helperBonjourServices()).isEmpty
                case "relay_reachability": result = root.service.helperRelayLive
                case "phone_status": result = liveness(target).live
                default: throw HelperError.unsupported
                }
                return .object([
                    "ok": .bool(true), "check": .string(check), "passed": .bool(result),
                    "observedAtUtcMs": .string(String(Int64(Date().timeIntervalSince1970 * 1000))),
                ])
            default: throw HelperError.unsupported
            }
        } catch {
            return .object(["ok": .bool(false), "reason": .string((error as? HelperError)?.rawValue ?? "unavailable")])
        }
    }
    func snapshot(group: String, target: HelperTarget) throws -> SettingBundle {
        let root = try owner(target)
        switch group {
        case "mac.screenRoute.current":
            return try root.preferences.helperBundle("mac.screenRoute", subject: root.mobileData.networkRoute)
        case "mac.autoReconnect":
            guard !root.preferences.policy.automaticTransport else { throw HelperError.unavailable }
            return .init(groupID: group, values: .object(["value": .bool(root.connection.autoReconnectEnabled)]))
        case "mac.localQuality": return root.mirror.helperQualitySnapshot()
        case "mac.idleSleep":
            return .init(groupID: group, values: .object(["value": .int(Int64(root.mirror.protection.idleMinutes))]))
        case "mac.loginItem":
            return .init(
                groupID: group,
                values: .object([
                    "requestedEnabled": .bool(root.loginItem.requestedEnabled),
                    "status": .string(String(describing: root.loginItem.state)),
                ]))
        default:
            return try root.preferences.helperBundle(group, subject: group == "mac.screenRoute" ? target.subject : nil)
        }
    }
    func intended(_ change: ValidatedChange, before: SettingBundle?) throws -> SettingBundle? {
        guard let before else { return nil }
        let root = try owner(change.target)
        switch change.actionID {
        case "mac.autoReconnect", "mac.idleSleep":
            return .init(groupID: before.groupID, values: .object(["value": change.value]))
        case "mac.localScreenQuality": return .init(groupID: before.groupID, values: change.value)
        case "mac.loginItem":
            return .init(
                groupID: before.groupID,
                values: before.values.setting("requestedEnabled", change.value).setting(
                    "status", .string(change.value.bool == true ? "enabled" : "disabled")))
        default: return try root.preferences.helperIntended(change, before: before)
        }
    }
    func apply(_ change: ValidatedChange, expected: SettingBundle?, operationID: String) async throws -> ObservedChange
    {
        let root = try owner(change.target)
        if let expected {
            guard try snapshot(group: expected.groupID, target: change.target) == expected else {
                throw HelperError.conflict
            }
        }
        if let expected, let desired = try intended(change, before: expected) {
            return try await restore(
                desired, expected: expected, target: change.target, operationID: operationID, connectionRollback: false)
        }
        switch change.actionID {
        case "mac.reconnect": try await root.service.applyHelperReconnect()
        case "mac.connectionResume": try await root.service.applyHelperConnectionResume()
        case "mac.refresh":
            let answered = await root.service.refresh(force: true, waitForFreshStatus: true)
            return .init(changed: answered, observedBundle: nil, completion: answered ? "confirmed" : "partial")
        case "mac.recoverScreens": try await root.recoverHelperScreens(reset: false)
        case "mac.resetScreenPreparation": try await root.recoverHelperScreens(reset: true)
        case "mac.wakePhoneScreen": return try Self.woke(await root.wakePhoneScreen())
        case "mac.retryScreenCover":
            guard root.mirror.protection.shouldProtect else { throw HelperError.unavailable }
            root.mirror.protection.retry()
        case "mac.restartADBServer":
            guard let adb = root.connection.tool(.adb).executableURL else { throw HelperError.unavailable }
            try await ADBServerStartupGate.restartOwned(executableURL: adb)
        default: throw HelperError.unsupported
        }
        return .init(changed: true, observedBundle: nil)
    }
    static func woke(_ outcome: PhoneWakeOutcome?) throws -> ObservedChange {
        switch outcome {
        case .confirmed: return .init(changed: true, observedBundle: nil)
        case .requested: return .init(changed: true, observedBundle: nil, completion: "partial")
        case .failed, nil: throw HelperError.unavailable
        }
    }
    func restore(
        _ before: SettingBundle, expected: SettingBundle, target: HelperTarget, operationID: String,
        connectionRollback: Bool
    ) async throws -> ObservedChange {
        let root = try owner(target)
        if connectionRollback {
            let live = liveness(target)
            guard live.binding == target.peerBinding, live.intended, !live.live else { throw HelperError.unavailable }
        }
        guard try snapshot(group: expected.groupID, target: target) == expected else { throw HelperError.conflict }
        switch before.groupID {
        case "mac.autoReconnect": root.connection.autoReconnectEnabled = before.values["value"].bool!
        case "mac.localQuality": _ = try root.mirror.helperWriteQuality(before, expecting: expected)
        case "mac.idleSleep": root.mirror.protection.idleMinutes = Int(before.values["value"].int!)
        case "mac.loginItem":
            guard !root.loginItem.busy else { throw HelperError.busy }
            await root.loginItem.setEnabled(before.values["requestedEnabled"].bool!)
            return .init(
                changed: true, observedBundle: try snapshot(group: before.groupID, target: target),
                completion: root.loginItem.state == .requiresApproval
                    ? "pendingExternal" : root.loginItem.failure != nil ? "partial" : "confirmed")
        default: _ = try root.preferences.helperWrite(before, expecting: expected)
        }
        return .init(changed: before != expected, observedBundle: try snapshot(group: before.groupID, target: target))
    }
    func liveness(_ target: HelperTarget) -> HelperPeerLiveness {
        root?.service.helperPeerLiveness() ?? .init(binding: "", live: false, intended: false)
    }
    func beginRecoveryVerification(_ change: ValidatedChange, operationID: String) {
        guard let root = try? owner(change.target) else { return }
        if ["mac.transportSelection", "mac.autoReconnect"].contains(change.actionID) {
            root.service.helperBeginConnectionVerification(operationID)
        }
        if rules.authority.recovery(action: change.actionID)?["verification"].string == "firstFrame15" {
            root.mirror.helperBeginFrameVerification(operationID)
        }
    }
    func endRecoveryVerification(operationID: String) {
        root?.mirror.helperEndFrameVerification(operationID)
        root?.service.helperEndConnectionVerification(operationID)
    }
    func recoveryObservation(_ check: String, change: ValidatedChange, operationID: String) async
        -> HelperRecoveryObservation
    {
        guard let root = try? owner(change.target) else { return .init(state: .notVerified) }
        if check == "connected30", ["mac.transportSelection", "mac.autoReconnect"].contains(change.actionID) {
            let group = change.actionID == "mac.autoReconnect" ? "mac.autoReconnect" : "mac.routing"
            guard let actual = try? snapshot(group: group, target: change.target),
                let expected = try? intended(change, before: actual)
            else { return .init(state: .pending) }
            return root.service.helperConnectionObservation(operationID, expected: expected)
        }
        if check == "firstFrame15" {
            guard root.mirror.wantsScreen else {
                return .init(state: .notVerified, details: .object(["reason": .string("screenClosed")]))
            }
            switch change.actionID {
            case "mac.localScreenQuality":
                return await root.mirror.helperScreenObservation(operationID, desiredQuality: change.value)
            case "mac.mobileScreenProfile", "mac.internetScreenQuality":
                guard let actual = try? snapshot(group: "mac.internetQuality", target: change.target),
                    let desired = try? intended(change, before: actual)
                else { return .init(state: .pending) }
                return await root.mirror.helperScreenObservation(
                    operationID, desiredQuality: .object((desired.values.object ?? [:]).filter { $0.key != "profile" }))
            case "mac.mobileScreenTransport", "mac.clearScreenNetworkChoice":
                return await root.mirror.helperScreenObservation(
                    operationID, desiredTransport: root.preferences.screenTransport(for: root.mobileData.networkRoute))
            default: break
            }
        }
        return .init(state: check == "setting" || verify(check, target: change.target) ? .passed : .pending)
    }
    func verificationAvailable(_ check: String, target: HelperTarget) -> Bool {
        guard let root = try? owner(target) else { return false }
        if check == "setting" { return true }
        if check == "firstFrame15" { return root.mirror.wantsScreen && liveness(target).live }
        if check == "protected15" { return root.mirror.protection.shouldProtect && liveness(target).live }
        return liveness(target).intended
    }
    func verify(_ check: String, target: HelperTarget) -> Bool {
        guard let root = try? owner(target) else { return false }
        if check == "firstFrame15" { return root.mirror.helperFirstFrameAdmitted }
        if check == "protected15" { return root.mirror.protection.phase == .protected }
        if check == "adb20" { return !root.connection.devices.isEmpty }
        return liveness(target).live
    }
}
