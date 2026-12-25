extension ProductPhoneModel {
    var unreadThreadCount: Int { threads.filter { unreadCount(for: $0) > 0 }.count }
    var macUnseenThreadCount: Int {
        guard let device = messageContentDevice else { return 0 }
        return threads.filter { $0.unreadCount > 0 && seenState.macEvidence($0, device: device) == .unseen }.count
    }
    var macUnseenThreadCountComplete: Bool {
        threadsComplete
            && threads.filter { $0.unreadCount > 0 }.allSatisfy { $0.newestIncomingAtEpochMilliseconds != nil }
    }
    var missedCallCount: Int { currentMissedCallCount }
}
