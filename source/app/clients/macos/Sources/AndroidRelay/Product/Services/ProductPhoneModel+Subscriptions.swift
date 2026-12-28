import AndroidRelayCore
import Foundation

extension ProductPhoneModel {
    func refreshSubscriptions(feature: ProductFeature, reuseCurrent: Bool = false) async throws {
        guard service.allows(feature) else { throw ProductError.remote("disabled") }
        guard let device = service.status?.deviceID else { throw ProductError.changedDevice }
        let needsLimits = feature == .messages && canReadMMSLimits && mmsLimitsLoadState != .loaded
        if reuseCurrent, !subscriptionsRefreshRequested, subscriptionRosterState == .permissionRequired,
            refusedRoster == rosterTerms(service.status, policy: service.phonePolicy)
        {
            if needsLimits { _ = try? await refreshMessageMMSLimits() }
            return
        }
        if reuseCurrent, !subscriptionsRefreshRequested, !needsLimits, subscriptionRosterState == .loaded,
            subscriptionsDevice == device, let epoch = service.status?.subscriptionsSourceEpoch,
            epoch == loadedSubscriptionsSourceEpoch, let revision = service.status?.subscriptionsRevision,
            revision == subscriptionsRevision
        {
            return
        }
        if let existing = subscriptionsRefreshTask {
            let ownerFeature = subscriptionsRefreshFeature
            let context = contextGeneration
            do { try await existing.value } catch {
                guard case ProductError.remote(let code) = error, ["disabled", "permission"].contains(code),
                    ownerFeature != feature,
                    context == contextGeneration, service.status?.deviceID == device, service.allows(feature)
                else { throw error }
                try await refreshSubscriptions(feature: feature)
            }
            return
        }
        let context = contextGeneration
        let id = UUID()
        subscriptionsRefreshID = id
        subscriptionsRefreshFeature = feature
        subscriptionRosterState = .loading
        messageSubscriptionsLoadState = .loading
        let task = Task {
            defer {
                if subscriptionsRefreshID == id {
                    subscriptionsRefreshTask = nil
                    subscriptionsRefreshFeature = nil
                }
            }
            do {
                repeat {
                    subscriptionsRefreshRequested = false
                    var requestFeature = feature
                    let action: String
                    guard service.allows(feature) else { throw ProductError.remote("disabled") }
                    if feature == .calls {
                        guard service.status?.callCapabilities?.observe != false else {
                            throw ProductError.remote("permission")
                        }
                        if service.status?.callSubscriptionsAvailable == true {
                            action = "callSubscriptions"
                        } else if service.allows(.messages) {
                            action = "subscriptions"
                            requestFeature = .messages
                        } else {
                            throw ProductError.remote("unsupported")
                        }
                    } else {
                        action = "subscriptions"
                    }
                    let epoch = service.status?.subscriptionsSourceEpoch
                    let roster: ProductSubscriptions = try await service.phoneRequest(
                        action, feature: requestFeature, target: device)
                    try Task.checkCancellation()
                    guard context == contextGeneration, subscriptionsRefreshID == id,
                        service.status?.deviceID == device
                    else { throw ProductError.changedDevice }
                    guard service.allows(requestFeature) else { throw ProductError.remote("disabled") }
                    if subscriptionsRefreshRequested { continue }
                    guard epoch == service.status?.subscriptionsSourceEpoch else {
                        throw ProductError.remote("source_changed")
                    }
                    let next = roster.permissionGranted ? roster.subscriptions.uniqueIdentities() : []
                    let defaultID = roster.permissionGranted ? roster.defaultID : nil
                    if subscriptionsRevision != roster.revision || subscriptions != next
                        || defaultSubscriptionID != defaultID
                    {
                        mmsLimits = nil
                        mmsLimitsLoadState = .notRequested
                    }
                    subscriptions = next
                    defaultSubscriptionID = defaultID
                    subscriptionsRevision = roster.revision
                    subscriptionsDevice = roster.permissionGranted ? device : nil
                    loadedSubscriptionsSourceEpoch = roster.permissionGranted ? epoch : nil
                    subscriptionRosterState = roster.permissionGranted ? .loaded : .permissionRequired
                    if !roster.permissionGranted {
                        refusedRoster = rosterTerms(service.status, policy: service.phonePolicy)
                    }
                    messageSubscriptionsLoadState = roster.permissionGranted ? .loaded : .failed(.permission)
                    if !roster.permissionGranted {
                        mmsLimits = nil
                        mmsLimitsLoadState = .notRequested
                    }
                    if service.allows(.messages), canReadMMSLimits {
                        do { _ = try await refreshMessageMMSLimits() } catch {
                            if error is CancellationError || context != contextGeneration { throw error }
                        }
                    }
                } while subscriptionsRefreshRequested && !Task.isCancelled
            } catch {
                if context == contextGeneration, subscriptionsRefreshID == id {
                    subscriptionsDevice = nil
                    messageSubscriptionsLoadState = .failed(.init(error))
                    switch error {
                    case ProductError.remote("permission"):
                        subscriptions = []
                        defaultSubscriptionID = nil
                        subscriptionsRevision = nil
                        subscriptionRosterState = .permissionRequired
                        mmsLimits = nil
                        mmsLimitsLoadState = .failed(.permission)
                        refusedRoster = rosterTerms(service.status, policy: service.phonePolicy)
                    case ProductError.remote("unsupported"):
                        subscriptions = []
                        defaultSubscriptionID = nil
                        subscriptionsRevision = nil
                        subscriptionRosterState = .unavailable
                        refusedRoster = rosterTerms(service.status, policy: service.phonePolicy)
                    default: subscriptionRosterState = .failed
                    }
                }
                throw error
            }
        }
        subscriptionsRefreshTask = task
        try await task.value
    }
}
