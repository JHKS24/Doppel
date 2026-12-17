extension ProductPhoneModel {
    var unreadThreadCount: Int { threads.filter { unreadCount(for: $0) > 0 }.count }
    var macUnseenThreadCount: Int {
        guard let device = seenDevice else { return 0 }
        return threads.filter { thread in
            guard thread.unreadCount > 0 else { return false }
            guard let marker = seenState.threads[device]?[thread.id]?.timestamp else { return true }
            guard let incoming = thread.newestIncomingAtEpochMilliseconds else { return false }
            return incoming > marker
        }.count
    }
    var macUnseenThreadCountComplete: Bool {
        threadsComplete
            && threads.filter { $0.unreadCount > 0 }.allSatisfy { $0.newestIncomingAtEpochMilliseconds != nil }
    }
    var missedCallCount: Int { currentMissedCallCount }
}
