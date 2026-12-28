import AndroidRelayCore
import Combine
import Foundation

extension ProductPhoneModel {
    func moveCallAudioToMac(using controller: BluetoothCallController, isCurrent: @escaping () -> Bool) async {
        guard let audioRequest = controller.beginAudioRequest() else { return }
        defer { controller.finishAudioRequest(audioRequest) }
        callAudioFailure = nil
        guard service.allows(.calls), let expected = callState.identity else {
            callAudioFailure = .staleEvidence
            return
        }
        let context = contextGeneration
        let target = service.status?.deviceID
        controller.setAutomaticConnectionEnabled(true)
        guard await controller.prepareAudioRequest(), controller.audioRequestIsCurrent(audioRequest), isCurrent(),
            context == contextGeneration,
            target == service.status?.deviceID, callState.identity == expected, service.allows(.calls)
        else { return }
        var requestID = UUID().uuidString.lowercased()
        func readPhoneAudio() async throws -> ProductCallState {
            requestID = UUID().uuidString.lowercased()
            var parameters = ["audioEvidenceRequestID": requestID]
            if let address = controller.localAdapterAddress { parameters["localAdapterAddress"] = address }
            return try await service.request(
                "callState", parameters: parameters,
                feature: .calls, target: target, as: ProductCallState.self)
        }
        do {
            var fresh = try await readPhoneAudio()
            for _ in 0..<3 {
                guard fresh.bluetoothAudio?.fieldsV2?.profiles.contains(where: { $0.readiness == .pending }) == true,
                    fresh.identity == expected, callState.identity == expected, isCurrent()
                else { break }
                try await Task.sleep(for: CallTiming.actionSettleInterval)
                let answered = requestID
                do { fresh = try await readPhoneAudio() } catch {
                    requestID = answered
                    break
                }
            }
            guard !Task.isCancelled, controller.audioRequestIsCurrent(audioRequest), isCurrent(),
                context == contextGeneration,
                target == service.status?.deviceID, service.allows(.calls), callState.identity == expected
            else { return }
            guard fresh.identity == expected,
                fresh.state == .active || fresh.state == .ringing,
                let evidence = fresh.bluetoothAudio?.fieldsV2
            else {
                callAudioFailure = .staleEvidence
                return
            }
            setCallState(fresh, explicitAudioRead: true)
            guard controller.authorizeAudio(for: expected, evidence: evidence, requestID: requestID),
                controller.connect()
            else {
                callAudioFailure = controller.failure ?? .staleEvidence
                return
            }
            callAudioOutcome = .requestingMac
        } catch {
            if !Task.isCancelled, controller.audioRequestIsCurrent(audioRequest), isCurrent(),
                context == contextGeneration,
                target == service.status?.deviceID, callState.identity == expected
            {
                callAudioFailure = .staleEvidence
            }
        }
    }
    func canAddContact(_ number: String) -> Bool {
        service.status?.callContactEditorAvailable == true && service.allows(.calls)
            && PhoneRecipient.validated(number) != nil && contactName(for: number) == nil
    }

    func onSamePhone(_ action: @escaping @MainActor () async -> Void) {
        RelayDesktop.onSamePhone({ [service] in service.status?.deviceID }, action)
    }

    func addContact(_ number: String) async {
        guard let device = service.status?.deviceID, canAddContact(number) else { return }
        callCommandResultSeen?.state = nil
        contactEditorHint = nil
        struct Result: Decodable { let state: String }
        do {
            let reply: Result = try await service.phoneRequest(
                "callContactEditor", parameters: ["number": number],
                feature: .calls, target: device)
            guard service.status?.deviceID == device else { return }
            switch reply.state {
            case "awaitingPhoneTap": contactEditorHint = L10n.render("폰에서 1분 안에 도플 알림을 눌러 연락처를 저장해 주세요.")
            case "permission": contactEditorHint = L10n.render("폰에서 도플 알림을 허용한 뒤 다시 시도하세요.")
            default: contactEditorHint = L10n.render("폰에서 연락처를 편집할 앱을 찾지 못했습니다.")
            }
        } catch {
            guard service.status?.deviceID == device else { return }
            contactEditorHint = L10n.render("연락처 추가 요청을 보내지 못했습니다. 폰 연결을 확인하세요.")
            service.report(error)
        }
    }

    var currentCallDisplayName: String {
        guard let number = currentCallNumber else { return L10n.render("통화 중") }
        return contactName(for: number) ?? number
    }
    func contact(for number: String) -> ProductContact? {
        guard phoneNumberCountryISO == nil else {
            let key = recipientKey(number)
            return key.isEmpty ? nil : contacts.first { recipientKey($0.number) == key }
        }
        let keys = Set(PhoneNumberFormatting.koreanLookupAliases(number))
        return contacts.first { keys.contains(PhoneRecipient.normalized($0.number)) }
    }
    func contactName(for number: String) -> String? {
        let directory = callDirectory.names(contacts: contacts, calls: calls, countryISO: phoneNumberCountryISO)
        if phoneNumberCountryISO != nil { return directory.name(for: recipientKey(number)) }
        return PhoneNumberFormatting.koreanLookupAliases(number).lazy.compactMap { directory.name(for: $0) }.first
    }
    func visibleContacts(category: ContactListCategory, query: String) -> [ProductContact] {
        callDirectory.contacts(
            contacts, calls: calls, category: category, query: query, countryISO: phoneNumberCountryISO)
    }
    func visibleCalls(query: String) -> [CallHistoryPayload] {
        callDirectory.calls(calls, contacts: contacts, query: query, countryISO: phoneNumberCountryISO)
    }
    func quickDialCandidates(query: String) -> [QuickDialCandidate] {
        callDirectory.quickDial(contacts: contacts, calls: calls, query: query, countryISO: phoneNumberCountryISO)
    }
    func confirmMissed(_ ids: [String]) {
        guard let device = messageContentDevice else { return }
        seenState.confirmMissed(ids: ids, calls: calls, device: device)
        saveSeenState()
    }
    var currentMissedCallCount: Int {
        guard let device = messageContentDevice else { return 0 }
        return seenState.missedCount(calls, device: device)
    }
    func markCallsViewed(at date: Date = Date()) {
        guard service.isConnected, !callsAreStale,
            callInventoryFreshness?.observation == nil || readEvidenceIsFresh(callInventoryFreshness),
            let device = seenDevice
        else { return }
        seenState.markCallsViewed(device: device, at: Int64(date.timeIntervalSince1970 * 1_000), calls: calls)
        saveSeenState()
    }
    func refreshCalls(force: Bool = false) async {
        guard force || callRefreshForceRequested || permitsContentRead else { return }
        let forced = force || ContentDownloadExecution.userInitiated
        if !forced, !callRefreshForceRequested, reuseCallInventory() { return }
        let requestedContext = contextGeneration
        let requestedDevice = service.status?.deviceID
        try? await refreshSubscriptions(feature: .calls, reuseCurrent: true)
        guard requestedContext == contextGeneration, requestedDevice == service.status?.deviceID,
            !Task.isCancelled
        else { return }
        callRefreshForceRequested = callRefreshForceRequested || forced
        callsRequested = true
        guard !readingCalls else { return }
        readingCalls = true
        offlineReads.enter()
        defer {
            offlineReads.leave()
            if requestedContext == contextGeneration {
                readingCalls = false
                if callsRequested { Task { [weak self] in await self?.refreshCalls() } }
            }
        }
        repeat {
            let force = callRefreshForceRequested
            callRefreshForceRequested = false
            callsRequested = false
            guard force || permitsContentRead else { return }
            if !force, reuseCallInventory() { return }
            guard service.allows(.calls), let target = service.status?.deviceID else { return }
            let context = contextGeneration
            let snapshot = callSnapshotVersion
            let revision = service.status?.callRevision
            let readScope = readCacheScope(messages: false)
            let readEpoch = service.status?.subscriptionsSourceEpoch
            if revision != callHistoryAttemptedRevision { callHistoryRetryCount = 0 }
            callHistoryAttemptedRevision = revision
            let shown = callsLoadState
            callsLoadState = .loading
            defer { if context == contextGeneration, callsLoadState == .loading { callsLoadState = shown } }
            do {
                let read: ObservedProductRead<AndroidCallHistoryResponse> = try await AutomaticReadExecution.$prefetch
                    .withValue(!force) {
                        try await service.phoneRequest("calls", feature: .calls, target: target)
                    }
                let data = read.value
                guard context == contextGeneration, service.allows(.calls), target == service.status?.deviceID,
                    !Task.isCancelled
                else { return }
                guard snapshot == callSnapshotVersion else { continue }
                let freshness = SnapshotFreshness(evidence: read.evidence, legacy: service.status?.protocolVersion == 1)
                if !data.permissionGranted, !readEvidenceIsFresh(freshness) {
                    callsAreStale = true
                    callsLoadState = .failed
                    callInventoryFreshness = nil
                    callInventoryScope = nil
                    continue
                }
                let next = data.permissionGranted ? data.calls.uniqueIdentities() : []
                if calls != next { calls = next }
                callsLoadState = data.permissionGranted ? .loaded : .permissionRequired
                let unchanged =
                    readScope == readCacheScope(messages: false) && revision == service.status?.callRevision
                    && readEpoch == service.status?.subscriptionsSourceEpoch
                callsAreStale = !readEvidenceIsFresh(freshness) || !unchanged
                localCallRevision = revision
                localCallCapturedEpoch = readEpoch
                callInventoryScope =
                    data.permissionGranted && unchanged ? capturedScope(freshness, messages: false) : nil
                callInventoryFreshness = data.permissionGranted ? freshness : nil
                callInventoryContentRevision = callInventoryScope?.contentRevision
                callHistoryRetryCount = 0
                callHistoryRetryTask?.cancel()
                callHistoryRetryTask = nil
                if data.permissionGranted {
                    offlineDeniedFeatures.remove(.calls)
                    emitOfflineContent(OfflinePhoneContent(calls: calls), device: target)
                } else {
                    revokeOfflineCalls()
                }
                if !callsAreStale { reconcileMissedCalls() }
            } catch {
                guard context == contextGeneration else { return }
                guard snapshot == callSnapshotVersion, target == service.status?.deviceID, service.allows(.calls),
                    !Task.isCancelled
                else { continue }
                callsLoadState = .failed
                callsAreStale = true
                callHistoryRetryCount += 1
                callHistoryFailedAt = ProcessInfo.processInfo.systemUptime
                if callHistoryRetryCount < 3, callHistoryRetryTask == nil {
                    callHistoryRetryTask = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        guard let self, context == contextGeneration else { return }
                        callHistoryRetryTask = nil
                        await refreshCalls()
                    }
                }
                if force { service.report(error) }
            }
        } while callsRequested && !Task.isCancelled
    }
    func applyRemoteCalls(
        _ response: AndroidCallHistoryResponse, freshness: SnapshotFreshness = SnapshotFreshness(),
        contentRevision: String? = nil
    ) {
        if !service.isConnected {
            callContentVerified = false
            callSnapshotVersion += 1
            callsAreStale = !calls.isEmpty
            callsLoadState = calls.isEmpty ? .notRequested : .loaded
            return
        }
        if readEvidenceIsFresh(freshness), contentRevision == nil { callContentVerified = false }
        if readEvidenceIsFresh(freshness), let observation = freshness.observation, observation.delivery == .live,
            observation.domain == .calls,
            observation.sourceEpoch == service.status?.subscriptionsSourceEpoch, let contentRevision
        {
            callContentRevision = contentRevision
            callContentEpoch = observation.sourceEpoch
            callContentVerified = true
            callContentStatusRevision = service.status?.callRevision
            if response.permissionGranted, callsLoadState == .loaded, callInventoryContentRevision == contentRevision,
                let scope = readCacheScope(messages: false), scope == callInventoryScope
            {
                _ = reuseCallInventory()
                return
            }
        }
        let allowed = service.allows(.calls)
        guard allowed || contentFeatureDenied(.calls, status: service.status) else { return }
        callSnapshotVersion += 1
        guard !allowed || readEvidenceIsFresh(freshness) else {
            callsAreStale = true
            callsLoadState = .notRequested
            let context = contextGeneration
            let snapshot = callSnapshotVersion
            let device = service.status?.deviceID
            Task { [weak self] in
                guard let self, context == contextGeneration, snapshot == callSnapshotVersion,
                    device == service.status?.deviceID, service.allows(.calls), permitsContentRead
                else { return }
                await refreshCalls()
            }
            return
        }
        callHistoryRetryTask?.cancel()
        callHistoryRetryTask = nil
        callHistoryRetryCount = 0
        if !allowed || !response.permissionGranted {
            callInventoryFreshness = nil
            callInventoryScope = nil
            callContentRevision = nil
            callContentEpoch = nil
            callInventoryContentRevision = nil
            callContentVerified = false
        }
        let next = allowed && response.permissionGranted ? response.calls.uniqueIdentities() : []
        if calls != next { calls = next }
        callsLoadState = !allowed ? .notRequested : response.permissionGranted ? .loaded : .permissionRequired
        callsAreStale = false
        callInventoryScope = response.permissionGranted ? capturedScope(freshness, messages: false) : nil
        callInventoryFreshness = allowed && response.permissionGranted ? freshness : nil
        callInventoryContentRevision = callInventoryScope?.contentRevision
        if allowed && response.permissionGranted, let device = service.status?.deviceID {
            offlineDeniedFeatures.remove(.calls)
            emitOfflineContent(OfflinePhoneContent(calls: calls), device: device)
        } else {
            revokeOfflineCalls()
        }
        reconcileMissedCalls()
    }
    func applyRemoteCallState(_ response: ProductCallState, observedAt: Date = Date()) {
        if service.allows(.calls) { setCallState(response, observedAt: observedAt) }
    }
    func applyRemoteCallObservation(_ response: ProductCallState, observedAt: Date) {
        guard service.allows(.calls) else { return }
        setCallState(response, observedAt: nil, sourceObservedAt: observedAt)
    }
    func monitorCallState() async {
        guard !callPoller.isRunning else { return }
        let events = (service as? any CallMonitoringEventSource)?.callMonitoringEvents.sink { [weak self] in
            Task { @MainActor [weak self] in self?.reconcileCallMonitoring() }
        }
        defer { events?.cancel() }
        reconcileCallMonitoring()
        await callPoller.run { [weak self] in
            guard let self else { return }
            reconcileCallMonitoring()
            guard
                CallPollingPolicy.enabled(
                    status: service.status, transport: service.activeTransport,
                    connected: service.isConnected, policy: service.phonePolicy)
            else { return }
            await refreshCallState(reportError: false)
        }
    }
    func reconcileCallMonitoring() {
        let announced = (service as? any CallMonitoringEventSource)?.announcesCalls == true
        callPoller.setInterval(
            CallPollingPolicy.enabled(
                status: service.status, transport: service.activeTransport,
                connected: service.isConnected, policy: service.phonePolicy)
                ? CallPollingPolicy.interval(announced: announced, state: callState.state) : nil)
    }
    func answerIncomingCall() async {
        guard !preparingMacAudio, !callActionPending else { return }
        preparingMacAudio = true
        defer { preparingMacAudio = false }
        if let answerOnMac { await answerOnMac() }
    }
    func answerUsingPhoneControl() async -> Bool {
        let identity = callState.identity
        let session = callSessionID
        let answered = await callAction("callAnswer")
        return answered && callState.identity == identity && callSessionID == session
    }
    func rejectIncomingCall() async {
        guard callState.isRinging, !callActionPending, !preparingMacAudio else { return }
        let intent = callPanelTracker.beginRejection()
        let succeeded = await callAction("callReject")
        callPanelTracker.finishRejection(intent, succeeded: succeeded)
    }
    func dial(number: String, name: String? = nil, from place: DialPlace? = nil) async {
        guard !callActionPending else { return }
        dialPlace = place
        callPanelTracker.session.clearOutgoing()
        guard let normalized = CallDialGrammar.normalize(number) else {
            return refuseDial(.invalidNumber, code: "invalid_number")
        }
        guard !CallDialGrammar.isEmergency(normalized) else {
            return refuseDial(.emergencyUnsupported, code: "emergency_unsupported")
        }
        dialNumber = normalized
        callPanelTracker.session.rememberOutgoing(name: name, number: normalized)
        await callAction("callDial", parameters: ["number": normalized])
        if case .failed = callCommandOutcome { callPanelTracker.session.clearOutgoing() }
        if callCommandOutcome == .confirmed { dialPlace = nil }
    }
    private func refuseDial(_ failure: CallCommandOutcome.Failure, code: String) {
        callCommandRequestID = nil
        callCommandAttempt &+= 1
        callCommandOutcome = .failed(failure)
        callActionError = ProductError.remote(code).localizedDescription
    }
    func endCall() async { await callAction("callEnd") }
    private func refreshCallState(reportError: Bool) async {
        guard !readingCallState, service.allows(.calls), !Task.isCancelled else { return }
        readingCallState = true
        defer { readingCallState = false }
        let context = contextGeneration
        do {
            let next: ProductCallState = try await service.phoneRequest("callState", feature: .calls)
            guard context == contextGeneration, service.allows(.calls), !Task.isCancelled else { return }
            if callPoller.interval == CallTiming.announcedIdleInterval, callState.state == .idle,
                next.state == .ringing || next.state == .active
            {
                RelayRuntimeMetrics.shared.record("calls.announcementMissed")
            }
            setCallState(next)
        } catch {
            if reportError { service.report(error) }
        }
    }
    func pruneFinishedCallCommands() {
        callCommands = callCommands.filter { _, operation in
            switch operation.receiptResult {
            case .confirmed, .failed: false
            case .unknown, .unavailable: true
            }
        }
    }

    @discardableResult
    private func callAction(_ action: String, parameters: [String: String] = [:]) async -> Bool {
        guard !callActionPending else { return false }
        if action != "callDial" { dialPlace = nil }
        guard service.allows(.calls), let device = service.status?.deviceID else {
            callCommandRequestID = nil
            callCommandAttempt &+= 1
            callCommandOutcome = .failed(service.allows(.calls) ? .unavailable : .disabled)
            callActionError =
                ProductError.remote(service.allows(.calls) ? "unavailable" : "disabled").localizedDescription
            return false
        }
        let requestID = UUID().uuidString.lowercased()
        pruneFinishedCallCommands()
        callCommands[requestID] = .init(
            requestID: requestID, deviceID: device, action: action,
            expectedIdentity: callState.identity, outcome: .requested)
        callCommandRequestID = requestID
        callCommandAttempt &+= 1
        callActionError = nil
        callCommandOutcome = .requested
        let context = contextGeneration
        let session = callSessionID
        let expected = callState.identity
        let deadline = ProcessInfo.processInfo.systemUptime + callCommandTimeout
        var safeErrorCode = "unavailable"
        callActionPending = true
        defer {
            if let outcome = callCommands[requestID]?.outcome, !outcome.isTerminal {
                callCommands[requestID]?.outcome = .unknown
                if callCommandRequestID == requestID {
                    callCommandOutcome = .unknown
                    callActionError = nil
                }
            }
            if context == contextGeneration { callActionPending = false }
        }
        func remaining() -> TimeInterval { deadline - ProcessInfo.processInfo.systemUptime }
        do {
            var args = parameters
            if let expected {
                args["sourceEpoch"] = expected.sourceEpoch
                args["expectedGeneration"] = expected.generation
            }
            let commandParameters = args
            let reply: CallCommandReply = try await withCallDeadline(remaining()) { [service] in
                try await service.phoneRequest(
                    action, parameters: commandParameters, feature: .calls, target: device, requestID: requestID)
            }
            guard context == contextGeneration, service.allows(.calls) else { return false }
            callCommandOutcome = .accepted
            if let receipt = reply.receipt {
                try receipt.validate()
                guard receipt.requestID == requestID else { throw V2Error.invalid }
                guard let expected, callState.identity?.sourceEpoch == expected.sourceEpoch else {
                    throw ProductError.remote("stale_call")
                }
                let old = Int64(expected.generation)
                let next = Int64(receipt.generation)
                let matches =
                    action == "callAnswer" ? next == old : old.map { $0 < Int64.max && next == $0 + 1 } == true
                guard matches || !receipt.confirmed else { throw ProductError.remote("stale_call") }
                if receipt.confirmed {
                    callCommandOutcome = .confirmed
                    Task { [weak self] in
                        guard let self, context == contextGeneration else { return }
                        await refreshCallState(reportError: false)
                    }
                    return true
                }
                callCommandOutcome = .unknown
            } else if let next = reply.state {
                setCallState(next)
                while remaining() > 0 {
                    guard context == contextGeneration, service.allows(.calls) else { return false }
                    let confirmed: Bool
                    switch action {
                    case "callAnswer", "callDial": confirmed = callState.state == .active
                    case "callReject", "callEnd": confirmed = callState.state == .idle
                    default: confirmed = false
                    }
                    if confirmed {
                        callCommandOutcome = .confirmed
                        return true
                    }
                    if callSessionID != session && callState.isRinging { throw ProductError.remote("stale_call") }
                    try await Task.sleep(for: callObservationInterval)
                    let next: ProductCallState = try await withCallDeadline(remaining()) { [service] in
                        try await service.phoneRequest("callState", feature: .calls)
                    }
                    guard context == contextGeneration else { return false }
                    setCallState(next)
                }
                callCommandOutcome = .unknown
            }
        } catch {
            guard context == contextGeneration else { return false }
            let code: String
            if case ProductError.remote(let remote) = error { code = remote } else { code = "unavailable" }
            if action == "callDial" {
                safeErrorCode =
                    code == "permission"
                    ? "dial_permission"
                    : ["emergency_unsupported", "call_in_progress", "invalid_number", "disabled"].contains(code)
                        ? code : "unavailable"
            } else {
                safeErrorCode = ["permission", "stale_call", "disabled"].contains(code) ? code : "unavailable"
            }
            callCommandOutcome = CallCommandOutcome.Failure(refusal: code).map(CallCommandOutcome.failed) ?? .unknown
        }
        if case .failed = callCommandOutcome {
            let safeError = ProductError.remote(safeErrorCode)
            callActionError = safeError.localizedDescription
            if action != "callDial" { service.report(safeError) }
        } else {
            callActionError = nil
        }
        return false
    }

    @discardableResult
    func checkCallCommandReceipt(_ requestID: String) async -> ActionReceiptResult {
        guard let operation = callCommands[requestID] else { return .unknown }
        if operation.receiptResult == .confirmed { return .confirmed }
        if case .failed = operation.receiptResult { return operation.receiptResult }
        let lookup = await service.lookupActionReceipt(
            requestID: requestID, action: operation.action,
            device: operation.deviceID, feature: .calls)
        guard service.status?.deviceID == operation.deviceID, callCommands[requestID] != nil else { return .unknown }
        var result = lookup.result
        if let receipt = try? lookup.receipt?.decodeReply(V2CallActionResult.self), receipt.requestID == requestID,
            let old = operation.expectedIdentity.flatMap({ Int64($0.generation) }), let next = Int64(receipt.generation)
        {
            let matches = operation.action == "callAnswer" ? next == old : old < Int64.max && next == old + 1
            if receipt.confirmed && matches { result = .confirmed }
        }
        callCommands[requestID]?.receiptResult = result
        if result == .confirmed { callCommands[requestID]?.outcome = .confirmed }
        if case .failed(let failure) = result {
            var reason: CallCommandOutcome.Failure?
            if case .remote(let code) = failure { reason = .init(refusal: code.rawValue) }
            callCommands[requestID]?.outcome = .failed(reason ?? .unavailable)
        }
        if callCommandRequestID == requestID {
            callCommandOutcome = callCommands[requestID]!.outcome
            if case .failed = result, operation.action == "callDial" { callPanelTracker.session.clearOutgoing() }
            if callCommandOutcome == .unknown || callCommandOutcome == .confirmed { callActionError = nil }
        }
        return result
    }

    var supportsInCallKeypad: Bool { false }
    var supportsMicrophoneMute: Bool { false }
    var canEditNextDialNumber: Bool { callState.state == .idle && !callActionPending }
    func hideOverlayForCurrentCall() { overlayPreferences.hide(session: callSessionID) }
    var shouldShowCallOverlay: Bool {
        overlayPreferences.shouldShow(session: callSessionID, explicitlyHandledOnMac: callAudioOutcome == .macConfirmed)
    }

    private func reconcileMissedCalls() {
        guard !missedCallCandidates.isEmpty else { return }
        func numberKey(_ value: String) -> String {
            if phoneNumberCountryISO != nil { return recipientKey(value) }
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            var digits = text.filter(\.isNumber)
            if text.hasPrefix("+82"), digits.count >= 11 { digits = "0" + digits.dropFirst(2) }
            if text.hasPrefix("0082"), digits.count >= 13 { digits = "0" + digits.dropFirst(4) }
            return digits
        }
        let now = ProcessInfo.processInfo.systemUptime
        let waiting = missedCallCandidates.compactMap { candidate -> MissedCallCandidate? in
            var candidate = candidate
            let expiresAt = candidate.expiresAt ?? now + 30
            candidate.expiresAt = expiresAt
            return expiresAt > now && !numberKey(candidate.number).isEmpty ? candidate : nil
        }
        var pairs: [(candidate: Int, row: CallHistoryPayload, distance: TimeInterval)] = []
        for (index, candidate) in waiting.enumerated() {
            let number = numberKey(candidate.number)
            for row in calls where !candidate.previousIDs.contains(row.id) {
                let started = Double(row.startedAtEpochMilliseconds) / 1000
                guard let distance = candidate.dates.map({ abs(started - $0.timeIntervalSince1970) }).min(),
                    distance <= 5
                        || candidate.after.map({ after in
                            started >= after.timeIntervalSince1970 - 5
                                && candidate.dates.contains { started <= $0.timeIntervalSince1970 }
                        }) == true,
                    numberKey(row.number) == number
                else { continue }
                pairs.append((index, row, distance))
            }
        }
        pairs.sort {
            ($0.distance, $0.row.direction == .missed ? 0 : 1, $0.candidate) < (
                $1.distance, $1.row.direction == .missed ? 0 : 1, $1.candidate
            )
        }
        var resolved = Set<Int>()
        var used: [String: CallHistoryPayload] = [:]
        for pair in pairs where !resolved.contains(pair.candidate) && used[pair.row.id] == nil {
            resolved.insert(pair.candidate)
            used[pair.row.id] = pair.row
        }
        callHistoryAtRing.formUnion(used.keys)
        missedCallCandidates = waiting.enumerated().filter { !resolved.contains($0.offset) }.map { item in
            var candidate = item.element
            candidate.previousIDs.formUnion(used.keys)
            return candidate
        }
        for row in used.values.filter({ $0.direction == .missed }).sorted(by: {
            $0.startedAtEpochMilliseconds < $1.startedAtEpochMilliseconds
        }) {
            onConfirmedMissedCall?(row)
        }
    }
    func setCallState(
        _ next: ProductCallState, observedAt: Date? = Date(), sourceObservedAt: Date? = nil,
        explicitAudioRead: Bool = false
    ) {
        let previous = callState
        if let id = callCommandRequestID, let command = callCommands[id], command.action == "callDial",
            !command.matchesDial(next, device: service.status?.deviceID)
        {
            callPanelTracker.session.clearOutgoing()
        }
        if previous.fieldsV2?.subscriptionID != next.fieldsV2?.subscriptionID {
            Task { [weak self] in try? await self?.refreshSubscriptions(feature: .calls) }
        }
        callStateObservedAt = next.state == .unavailable ? nil : observedAt
        callObservedAtUptime = observedAt == nil ? nil : ProcessInfo.processInfo.systemUptime
        callStateSourceObservedAt = sourceObservedAt
        if next.state == .unavailable, previous.state != .unavailable {
            interruptedCall = previous.identity.map {
                ($0, previous.fieldsV2?.waiting == true ? nil : currentCallNumber)
            }
        }
        let resumingSameCall =
            previous.state == .unavailable && next.identity != nil && next.identity == interruptedCall?.identity
        let changedCaller =
            previous.isRinging && next.isRinging && next.identity == nil
            && CallPanelSession.changedCaller(previous.incomingNumber, next.incomingNumber)
        let newRing =
            !resumingSameCall && next.isRinging
            && (!previous.isRinging || next.identity != previous.identity || changedCaller)
        let newActiveCall =
            !resumingSameCall && next.state == .active
            && (next.identity != previous.identity || previous.state == .idle || previous.state == .unavailable)
        if resumingSameCall { missedCallCandidates.removeAll { $0.identity == next.identity } }
        if previous.isRinging,
            newRing || next.state == .idle || next.state == .unavailable
                || (previous.fieldsV2?.waiting == true && next.state == .active),
            let number = previous.incomingNumber, callRingingStartedAt != nil || callRingingObservedAt != nil
        {
            let dates = [callRingingStartedAt, callRingingObservedAt].compactMap { $0 }
            missedCallCandidates.append(
                (
                    previous.identity, callHistoryAtRing, number, dates,
                    next.state == .unavailable ? nil : ProcessInfo.processInfo.systemUptime + 30,
                    callRingingStartedAt == nil ? callRingingAfter : nil
                ))
            if missedCallCandidates.count > 8 { missedCallCandidates.removeFirst() }
            if next.state != .unavailable {
                let context = contextGeneration
                Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard let self, context == contextGeneration else { return }
                    await refreshCalls(force: true)
                }
            }
        }
        if newRing || newActiveCall {
            callSessionID = UUID().uuidString
            if callAudioFailure != nil { callAudioFailure = nil }
            if callAudioOwnerResult != nil || callAudioOutcome == .returnUnconfirmed {
                callAudioOwnerResult = nil
                callAudioOutcome = .phoneControlled
            }
        }
        if next.state != previous.state || newRing || newActiveCall { callCommandResultSeen?.state = nil }
        if next.state == .idle {
            overlayPreferences.clearHiddenCall()
            callQuietAt = sourceObservedAt ?? observedAt
        }
        if next.state == .unavailable { callQuietAt = nil }
        if newRing {
            callRingingStartedAt = sourceObservedAt
            callHistoryAtRing = Set(calls.map(\.id))
            callRingingObservedAt = observedAt
            let longest = 2 * TimeInterval(CallTiming.announcedIdleInterval.components.seconds)
            callRingingAfter =
                previous.state == .idle
                ? observedAt.flatMap { seen in
                    callQuietAt.map { max($0, seen.addingTimeInterval(-longest)) }
                } : nil
        } else if next.isRinging, callRingingStartedAt == nil, let sourceObservedAt {
            callRingingStartedAt = sourceObservedAt
        }
        let number: String?
        if next.isRinging {
            number = next.fieldsV2?.identityKnown == false ? nil : next.incomingNumber
        } else if next.state == .active {
            if previous.fieldsV2?.waiting == true {
                number = next.fieldsV2?.identityKnown == false ? nil : next.incomingNumber
            } else {
                let remembered = resumingSameCall ? interruptedCall?.number : (newActiveCall ? nil : currentCallNumber)
                number = next.incomingNumber ?? remembered ?? callPanelTracker.session.outgoing(at: Date())?.number
            }
        } else {
            number = nil
        }
        if currentCallNumber != number { currentCallNumber = number }
        if next.state != .unavailable { interruptedCall = nil }
        if activeCallStartedAt != nil { activeCallStartedAt = nil }
        onCallAudioObservation?(next)
        guard next != previous, explicitAudioRead || !next.hasSameNews(as: previous) else { return }
        rememberPhoneNumberIdentity(next.phoneNumberIdentity)
        callState = next
        reconcileCallMonitoring()
        onCallStateChange?(next)
        if newRing { onIncomingCall?() }
    }
    private func currentContactsReadScope() -> ContactReadScope? {
        guard service.isConnected, let status = service.status, status.contactsReady == true,
            status.eventDrivenUpdates == true, let revision = status.contactsRevisionV2,
            revision.observation.domain == .contacts, revision.observation.delivery == .live
        else { return nil }
        return ContactReadScope(
            device: status.deviceID, context: contextGeneration,
            epoch: revision.observation.sourceEpoch, revision: revision.revision,
            numberCountryISO: status.phoneNumberIdentityCountryISO)
    }

    var messageContactsAvailable: Bool {
        service.negotiatedCapabilities.contains("messageFieldsV2") || messagePagingAvailable
    }

    func refreshContacts(force: Bool = false) async {
        guard force || contactsRefreshForceRequested || permitsContentRead else { return }
        contactsRefreshForceRequested = contactsRefreshForceRequested || force || ContentDownloadExecution.userInitiated
        contactsRequested = true
        guard !readingContacts else { return }
        readingContacts = true
        offlineReads.enter()
        let refreshContext = contextGeneration
        defer {
            offlineReads.leave()
            if refreshContext == contextGeneration {
                readingContacts = false
                if contactsRequested { Task { [weak self] in await self?.refreshContacts() } }
            }
        }
        repeat {
            let force = contactsRefreshForceRequested
            contactsRefreshForceRequested = false
            contactsRequested = false
            guard force || permitsContentRead else { return }
            let context = contextGeneration
            let revision = service.status?.contactsRevisionV2
            let directoryFeature: ProductFeature = service.allows(.calls) ? .calls : .messages
            let directoryAction = directoryFeature == .calls ? "contacts" : "messageContacts"
            guard service.allows(directoryFeature), directoryFeature == .calls || messageContactsAvailable,
                service.status?.contactsReady == true,
                let target = service.status?.deviceID
            else { return }
            let scope = currentContactsReadScope()
            if !force, contactsLoadState == .loaded, !contactsAreStale,
                let scope, scope == contactsReadScope
            {
                continue
            }
            contactsReadScope = nil
            let shown = contactsLoadState
            contactsLoadState = .loading
            defer { if context == contextGeneration, contactsLoadState == .loading { contactsLoadState = shown } }
            do {
                var entries: [ProductContact] = []
                var offset = 0
                var snapshotRevision: String?
                var granted = true
                repeat {
                    var parameters = ["offset": String(offset)]
                    if let snapshotRevision { parameters["snapshotRevision"] = snapshotRevision }
                    let data: ProductContacts = try await AutomaticReadExecution.$prefetch.withValue(!force) {
                        try await service.phoneRequest(
                            directoryAction, parameters: parameters, feature: directoryFeature, target: target)
                    }
                    if let previous = snapshotRevision, previous != data.snapshotRevision {
                        throw ProductError.remote("source_changed")
                    }
                    snapshotRevision = data.snapshotRevision
                    guard context == contextGeneration, target == service.status?.deviceID, !Task.isCancelled,
                        service.allows(directoryFeature), service.status?.contactsReady == true
                    else { return }
                    guard data.granted else {
                        entries = []
                        granted = false
                        break
                    }
                    entries.append(contentsOf: data.contacts)
                    guard let next = data.nextOffset else { break }
                    guard next > offset, !data.contacts.isEmpty else { throw ProductError.invalidFile }
                    offset = next
                    try Task.checkCancellation()
                } while true
                guard context == contextGeneration, target == service.status?.deviceID, !Task.isCancelled,
                    service.allows(directoryFeature), service.status?.contactsReady == true
                else { return }
                let next = entries.uniqueIdentities()
                if contacts != next { contacts = next }
                contactsLoadState = granted ? .loaded : .permissionRequired
                let unchanged = scope != nil && scope == currentContactsReadScope()
                contactsAreStale = granted && scope != nil && !unchanged
                contactsReadScope = granted && unchanged ? scope : nil
                if granted {
                    offlineContactsDenied = false
                    emitOfflineContent(OfflinePhoneContent(contacts: contacts), device: target)
                } else {
                    revokeOfflineContacts()
                }
                contactRevision =
                    granted && (unchanged || scope == nil) ? (revision.flatMap { Int64($0.revision) } ?? 0) : nil
                contactsRevisionEpoch = granted && (unchanged || scope == nil) ? revision?.observation.sourceEpoch : nil
            } catch {
                if context == contextGeneration, target == service.status?.deviceID, !Task.isCancelled {
                    contactRevision = nil
                    contactsRevisionEpoch = nil
                    contactsAreStale = true
                    contactsLoadState = .failed
                    if force { service.report(error) }
                }
            }
        } while contactsRequested && !Task.isCancelled
    }
}
