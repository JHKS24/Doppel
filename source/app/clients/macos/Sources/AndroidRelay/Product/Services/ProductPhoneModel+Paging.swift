import AndroidRelayCore
import Foundation

enum MessageMetadataLoadState: Equatable {
    case notRequested, loading, loaded, failed(MessageSendDetail.Failure)
}

extension ProductPhoneModel {
    struct CapturedMessageRead<Row: Sendable>: Sendable {
        let rows: [Row]
        let freshness: SnapshotFreshness
        let complete: Bool
    }
    func collectMessagePages<T: Decodable & Sendable>(
        _ action: String, query: [String: V2JSONValue], automatic: Bool = false, as type: T.Type
    ) async throws -> CapturedMessageRead<T> {
        guard messagePagingAvailable, let device = service.status?.deviceID else {
            throw ProductError.remote("unsupported")
        }
        let context = contextGeneration
        let version = threadSnapshotVersion
        let inventoryIsCurrent = { action != "threads" || version == self.threadSnapshotVersion }
        var builder = MessagePageAssembly()
        var cursor: String?
        var freshness = SnapshotFreshness.stale
        repeat {
            try Task.checkCancellation()
            let request = try V2PageRequest(
                requestID: UUID().uuidString.lowercased(), domain: .messages,
                query: query, cursor: cursor, budgetBytes: 720_896)
            let read: ObservedProductRead<V2Page> = try await AutomaticReadExecution.$scope.withValue(
                "\(context)/\(version)"
            ) {
                try await AutomaticReadExecution.$purpose.withValue({ [self] in
                    context == contextGeneration && inventoryIsCurrent() && device == service.status?.deviceID
                }) {
                    try await AutomaticReadExecution.$prefetch.withValue(automatic) {
                        try await service.phoneRequest(
                            action,
                            parameters: ["messagePage": String(decoding: try V2JSON.encode(request), as: UTF8.self)],
                            feature: .messages, target: device)
                    }
                }
            }
            try Task.checkCancellation()
            let page = read.value
            if let evidence = read.evidence {
                guard evidence.observation == page.observation else { throw V2Error.invalid }
            }
            guard context == contextGeneration, device == service.status?.deviceID else {
                throw ProductError.changedDevice
            }
            guard inventoryIsCurrent() else { throw CancellationError() }
            let previous = builder
            builder = try await BackgroundWork.run {
                var next = previous
                try next.append(page)
                return next
            }
            try Task.checkCancellation()
            guard context == contextGeneration, device == service.status?.deviceID else {
                throw ProductError.changedDevice
            }
            guard inventoryIsCurrent() else { throw CancellationError() }
            if page.complete { freshness = SnapshotFreshness(evidence: read.evidence) }
            cursor = page.nextCursor
        } while cursor != nil
        let items = builder.items
        let rows = try await BackgroundWork.run {
            try JSONDecoder().decode([T].self, from: JSONEncoder().encode(items))
        }
        try Task.checkCancellation()
        guard context == contextGeneration,
            device == service.status?.deviceID
        else { throw ProductError.changedDevice }
        guard inventoryIsCurrent() else { throw CancellationError() }
        guard service.allows(.messages) else { throw ProductError.remote("disabled") }
        return CapturedMessageRead(
            rows: rows, freshness: freshness, complete: items.first?["inventoryComplete"] != .bool(false))
    }
    func clearMessageSearch() {
        messageSearchID = UUID()
        messageSearchResults = []
        messageSearchAreStale = false
        messageSearchFailure = nil
    }

    func searchMessageHistory(_ text: String) async {
        guard !Task.isCancelled else { return }
        clearMessageSearch()
        let searchID = messageSearchID
        let revision = service.status?.messageRevision
        guard !text.isEmpty else { return }
        do {
            let read = try await collectMessagePages(
                "search", query: ["text": .string(text)], as: AndroidTextMessage.self)
            guard messageSearchID == searchID else { return }
            messageSearchResults = read.rows
            messageSearchAreStale = !readEvidenceIsFresh(read.freshness) || revision != service.status?.messageRevision
            messageSearchFailure = nil
        } catch { if messageSearchID == searchID { messageSearchFailure = .init(error) } }
    }
    var canReadMMSLimits: Bool {
        mmsLimitsAvailable || service.negotiatedCapabilities.isSuperset(of: ["messageFieldsV2", "mmsLimitsV2"])
    }

    func messageSubscriptionID(for requestedSIM: String) -> Int? {
        let id = requestedSIM.isEmpty ? defaultSubscriptionID : Int(requestedSIM)
        return subscriptions.first { $0.id == id }?.id
    }

    func messageMMSLimit(for requestedSIM: String) -> V2MmsLimit? {
        guard canReadMMSLimits else { return nil }
        if messageSubscriptionsLoadState == .failed(.permission) {
            guard requestedSIM.isEmpty, mmsLimitsLoadState == .loaded, mmsLimits?.limits.count == 1,
                refusedRoster == rosterTerms(service.status, policy: service.phonePolicy)
            else { return nil }
            return mmsLimits?.limits.first
        }
        guard let id = messageSubscriptionID(for: requestedSIM) else { return nil }
        return mmsLimits?.limits.first { $0.subscriptionID == id }
    }
    func scheduleMessageLimitsRefresh() {
        guard canReadMMSLimits, service.allows(.messages), messageLimitsRefreshTask == nil else { return }
        let context = contextGeneration
        messageLimitsRefreshTask = Task { [weak self] in
            guard let self else { return }
            defer { if context == contextGeneration { messageLimitsRefreshTask = nil } }
            do { try await refreshSubscriptions(feature: .messages) } catch {
                if context == contextGeneration { mmsLimitsLoadState = .failed(.init(error)) }
            }
        }
    }
    @discardableResult
    func refreshMessageMMSLimits() async throws -> V2MmsLimits {
        if let existing = messageLimitsRequestTask { return try await existing.value }
        guard canReadMMSLimits else { throw ProductError.remote("unsupported") }
        guard let target = service.status?.deviceID else { throw ProductError.changedDevice }
        let context = contextGeneration
        let revision = subscriptionsRevision
        let epoch = service.status?.subscriptionsSourceEpoch
        let id = UUID()
        messageLimitsRefreshID = id
        mmsLimitsLoadState = .loading
        let task = Task {
            defer { if messageLimitsRefreshID == id { messageLimitsRequestTask = nil } }
            do {
                let limits: V2MmsLimits = try await service.phoneRequest(
                    "mmsLimits", feature: .messages, target: target)
                try Task.checkCancellation()
                guard context == contextGeneration, service.status?.deviceID == target else {
                    throw ProductError.changedDevice
                }
                guard revision == subscriptionsRevision, epoch == service.status?.subscriptionsSourceEpoch else {
                    throw ProductError.remote("source_changed")
                }
                mmsLimits = limits
                mmsLimitsLoadState = .loaded
                return limits
            } catch {
                if context == contextGeneration { mmsLimitsLoadState = .failed(.init(error)) }
                throw error
            }
        }
        messageLimitsRequestTask = task
        return try await task.value
    }
    func preflightMMS(session: MessageAttachmentsController, requestedSIM: String) async throws -> (String, V2MmsLimit?)
    {
        guard session.fileURL != nil else { return (requestedSIM, nil) }
        try await refreshSubscriptions(feature: .messages, reuseCurrent: true)
        guard canReadMMSLimits, let device = service.status?.deviceID else { return (requestedSIM, nil) }
        if messageSubscriptionsLoadState == .failed(.permission) {
            return (requestedSIM, messageMMSLimit(for: requestedSIM))
        }
        guard device == subscriptionsDevice, let sim = messageSubscriptionID(for: requestedSIM) else {
            throw ProductError.remote("sim")
        }
        if case .failed = mmsLimitsLoadState { return (requestedSIM, nil) }
        guard let limits = mmsLimits, mmsLimitsLoadState == .loaded else { throw ProductError.remote("sim") }
        return (String(sim), limits.limits.first { $0.subscriptionID == sim })
    }
}
