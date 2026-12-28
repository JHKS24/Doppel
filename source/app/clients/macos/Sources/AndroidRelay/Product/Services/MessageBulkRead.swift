import AndroidRelayCore
import Foundation

struct MessageReadUndo: Equatable {
    let device: String
    let before: [String: PhoneSeenState.Thread?]
    var kept = 0
    var unchecked = 0
}

@MainActor final class PhoneReadWait {
    static let undoTime = Duration.seconds(8)
    private var timer: Task<Void, Never>?
    private var send: (@MainActor () -> Void)?

    func start(
        _ time: Duration = undoTime, expired: @escaping @MainActor () -> Void, send: @escaping @MainActor () -> Void
    ) {
        finish()
        self.send = send
        timer = Task {
            do { try await Task.sleep(for: time) } catch { return }
            expired()
        }
    }

    func finish() {
        let waiting = send
        cancel()
        waiting?()
    }

    func cancel() {
        timer?.cancel()
        timer = nil
        send = nil
    }
}

struct MessageReadReply: Decodable, Sendable {
    let allowed: Bool
    let changed: Int
}

extension AndroidMessageThread {
    fileprivate var phoneReadRange: String {
        "\(id):\(newestIncomingAtEpochMilliseconds ?? updatedAtEpochMilliseconds)"
    }
}

struct PhoneReadAttempt {
    private var asked: Set<String> = []
    private var running: Set<String> = []
    var sending: Bool { !running.isEmpty }
    var isEmpty: Bool { asked.isEmpty && running.isEmpty }

    mutating func begin(_ id: String) -> Bool {
        guard asked.insert(id).inserted else { return false }
        running.insert(id)
        return true
    }

    mutating func finish(_ id: String, succeeded: Bool) {
        running.remove(id)
        if !succeeded { asked.remove(id) }
    }

    mutating func reconcile(_ threads: [AndroidMessageThread]) {
        for thread in threads where thread.unreadCount == 0 { asked.remove(thread.phoneReadRange) }
    }
}

enum MessageAds {
    private static let sms = "com.android.mms"

    private static func current(_ package: String, _ profile: String?, _ isCurrent: Bool?) -> Bool {
        (isCurrent ?? (profile == nil)) && NotificationRoute.smsPackages.contains(package.lowercased())
    }

    private static func sameSender(_ notice: DoppSortedNotice, _ key: String, _ threads: [AndroidMessageThread]) -> Bool
    {
        current(notice.package, notice.profile, notice.isCurrent)
            && DoppNames.same(
                DoppCorrection.senderKey(
                    notice.sender, package: notice.package, profile: notice.profile,
                    isCurrent: notice.isCurrent, threads: threads), key)
    }

    private static func matches(_ notice: DoppSortedNotice, body: String, time: Int64) -> Bool {
        abs(Int64(notice.date.timeIntervalSince1970 * 1_000) - time) <= NotificationRoute.providerMatchMilliseconds
            && (notice.line.isEmpty || notice.line == DoppSortedNotice.line(body))
    }

    static func isAd(
        sender: String, body: String, time: Int64, memory: DoppMemory, sorted: [DoppSortedNotice],
        threads: [AndroidMessageThread] = []
    ) -> Bool {
        let key = DoppCorrection.senderKey(sender, package: sms, threads: threads)
        let notice = sorted.first { matches($0, body: body, time: time) && sameSender($0, key, threads) }
        return isAd(sender: sender, key: key, body: body, time: time, memory: memory, notice: notice, threads: threads)
    }

    private static func isAd(
        sender: String, key: String, body: String, time: Int64, memory: DoppMemory,
        notice: DoppSortedNotice?, threads: [AndroidMessageThread]
    ) -> Bool {
        let known =
            notice == nil
            ? memory.corrections.last { $0.sender == key && current($0.package, $0.profile, $0.isCurrent) } : nil
        let item = DoppIncoming(
            source: "", package: notice?.package ?? known?.package ?? sms, app: "", sender: sender, body: body,
            date: Date(timeIntervalSince1970: Double(time) / 1_000), conversation: false,
            profile: notice?.profile ?? known?.profile, isCurrent: notice?.isCurrent ?? known?.isCurrent)
        let screening = DoppScreening(item, memory: memory, threads: threads)
        switch screening.direct {
        case .ad: return true
        case .spam: return false
        case .real: return screening.correction?.ad != false && notice?.kind == .promotion
        }
    }

    static func onlyAds(
        in messages: [AndroidTextMessage], for thread: AndroidMessageThread,
        memory: DoppMemory, notices: inout [DoppSortedNotice], threads: [AndroidMessageThread] = []
    ) -> Bool? {
        let incoming = messages.uniqueIdentities().filter { !$0.isOutgoing }
        let unread = incoming.filter { $0.isUnread != false }
        let known = unread.lazy.filter { $0.isUnread == true }.count
        guard (known...unread.count).contains(thread.unreadCount), messages.first?.unavailableRCS?.isEmpty != false,
            !unread.contains(where: { $0.partial == true }),
            let newest = incoming.lazy.map(\.sentAtEpochMilliseconds).max(),
            newest == (thread.newestIncomingAtEpochMilliseconds ?? newest)
        else { return nil }

        let sender = thread.conversationTitle
        let key = DoppCorrection.senderKey(sender, package: sms, threads: threads)
        var matched: [String: DoppSortedNotice] = [:]
        notices.removeAll { notice in
            guard sameSender(notice, key, threads) else { return false }
            let time = Int64(notice.date.timeIntervalSince1970 * 1_000)
            let candidates = incoming.lazy.filter { matches(notice, body: $0.body, time: $0.sentAtEpochMilliseconds) }
            guard
                let row = candidates.min(by: {
                    abs($0.sentAtEpochMilliseconds - time) < abs($1.sentAtEpochMilliseconds - time)
                })
            else { return false }
            if matched[row.id] == nil { matched[row.id] = notice }
            return true
        }
        return unread.allSatisfy {
            isAd(
                sender: sender, key: key, body: $0.body, time: $0.sentAtEpochMilliseconds, memory: memory,
                notice: matched[$0.id], threads: threads)
        }
    }
}

extension ProductPhoneModel {
    func isUnseen(_ thread: AndroidMessageThread) -> Bool {
        guard let device = messageContentDevice, thread.unreadCount > 0 else { return false }
        return shownEvidence(thread, device: device) != .seen
    }

    @discardableResult func markRead(_ ids: [String]) -> [AndroidMessageThread] {
        markRead(ids.compactMap { messageThreadIndex[$0] }, keeping: 0, unchecked: 0)
    }

    private func markRead(_ snapshots: [AndroidMessageThread], keeping kept: Int, unchecked: Int)
        -> [AndroidMessageThread]
    {
        phoneReadWait.finish()
        guard let device = messageContentDevice else { return [] }
        var updated = seenState
        var before: [String: PhoneSeenState.Thread?] = [:]
        var marked: [AndroidMessageThread] = []
        for thread in snapshots where isUnseen(thread) {
            if updated.markSeen(thread, device: device, through: thread.newestIncomingAtEpochMilliseconds) {
                before.updateValue(seenState.threads[device]?[thread.id], forKey: thread.id)
                marked.append(thread)
            }
        }
        readUndo =
            marked.isEmpty && kept + unchecked == 0
            ? nil
            : MessageReadUndo(device: device, before: before, kept: kept, unchecked: unchecked)
        guard !marked.isEmpty else { return [] }
        seenState = updated
        saveSeenState()
        return marked
    }

    func forgetReads() {
        phoneReadWait.cancel()
        mixedAdThreads = [:]
        if !phoneReads.isEmpty { phoneReads = PhoneReadAttempt() }
        if readUndo != nil { readUndo = nil }
    }

    func undoRead() {
        guard let undo = readUndo else { return }
        phoneReadWait.cancel()
        readUndo = nil
        guard undo.device == messageContentDevice else { return }
        var restored = seenState
        for (id, thread) in undo.before { restored.threads[undo.device, default: [:]][id] = thread }
        seenState = restored
        saveSeenState()
    }

    func markReadOnPhoneAfterUndo(
        _ marked: [AndroidMessageThread], collections: ProductCollections, wait: Duration = PhoneReadWait.undoTime
    ) {
        guard let device = messageContentDevice, !marked.isEmpty else { return }
        let notices = readNotices(for: marked, in: collections)
        phoneReadWait.start(
            wait, expired: { [weak self] in self?.readUndo = nil },
            send: { [weak self] in
                Task { await self?.sendPhoneRead(marked, notices: notices, device: device, collections: collections) }
            })
    }

    private func readNotices(for marked: [AndroidMessageThread], in collections: ProductCollections)
        -> [AndroidNotificationSnapshot]
    {
        let targets = NotificationRoute.readTargets(in: threads, notifications: collections.notificationInventory)
        return marked.filter { messageThreadIndex[$0.id] == $0 }.flatMap { targets[$0.id] ?? [] }
    }

    func markReadOnPhone(_ shown: [AndroidMessageThread], collections: ProductCollections) async {
        let marked = shown.filter { readUndo?.before.keys.contains($0.id) != true }
        guard let device = seenDevice, !marked.isEmpty else { return }
        await sendPhoneRead(
            marked, notices: readNotices(for: marked, in: collections), device: device, collections: collections)
    }

    private func sendPhoneRead(
        _ marked: [AndroidMessageThread], notices: [AndroidNotificationSnapshot],
        device: String, collections: ProductCollections
    ) async {
        var told = false
        for item in notices {
            guard device == seenDevice, collections.notificationActionsAllowed else { break }
            guard collections.notificationInventory.contains(item), let action = item.readAction,
                phoneReads.begin(action.id)
            else { continue }
            let sent = await collections.performNotificationAction(
                id: item.id, actionID: action.id, target: device, refreshAfter: false)
            phoneReads.finish(action.id, succeeded: sent)
            if sent { told = true }
        }
        if device == seenDevice, await markReadInStore(marked, device: device) { told = true }
        guard told, device == seenDevice else { return }
        await collections.refreshNotifications()
        await refreshMessages(includeHistory: false, force: true)
    }

    private func markReadInStore(_ marked: [AndroidMessageThread], device: String) async -> Bool {
        guard service.status?.messageReads == "allowed" else { return false }
        let items = marked.filter { !$0.id.hasPrefix("local:") }
            .map(\.phoneReadRange)
            .filter { phoneReads.begin($0) }
        guard !items.isEmpty else { return false }
        let reply: MessageReadReply? = try? await service.phoneRequest(
            "messageRead", parameters: ["items": items.joined(separator: ",")],
            feature: .messages, target: device)
        for item in items { phoneReads.finish(item, succeeded: reply?.allowed == true) }
        return (reply?.changed ?? 0) > 0
    }

    func ads(in threads: [AndroidMessageThread], dopp: DoppAutoState) async -> [AndroidMessageThread] {
        let memory = dopp.memory
        let sorted = dopp.sorted
        let all = self.threads
        return
            (try? await BackgroundWork.run {
                threads.filter {
                    MessageAds.isAd(
                        sender: $0.conversationTitle, body: $0.lastMessage,
                        time: $0.newestIncomingAtEpochMilliseconds ?? $0.updatedAtEpochMilliseconds, memory: memory,
                        sorted: sorted, threads: all)
                }
            }) ?? []
    }

    func markAdsRead(_ ads: [AndroidMessageThread], dopp: DoppAutoState) async -> [AndroidMessageThread] {
        guard let device = seenDevice else { return markRead([], keeping: 0, unchecked: ads.count) }
        var confirmed: [AndroidMessageThread] = []
        var mixed = 0
        var unchecked = 0
        let all = threads
        var notices = dopp.sorted
        for thread in ads where thread.unreadCount > 0 {
            let history = try? await readMessageHistory(thread.id, target: device)
            guard device == seenDevice else { return [] }
            guard let (result, freshness, complete) = history, result.permissionGranted, complete,
                readEvidenceIsFresh(freshness)
            else {
                unchecked += 1
                continue
            }
            let decision = try? await BackgroundWork.run { [notices, memory = dopp.memory] in
                var remaining = notices
                let onlyAds = MessageAds.onlyAds(
                    in: result.messages, for: thread, memory: memory, notices: &remaining, threads: all)
                return (onlyAds, remaining)
            }
            guard device == seenDevice, let (onlyAds, remaining) = decision else { return [] }
            guard let onlyAds else {
                unchecked += 1
                continue
            }
            notices = remaining
            if onlyAds {
                confirmed.append(thread)
            } else {
                mixedAdThreads[thread.id] = thread
                mixed += 1
            }
        }
        return markRead(confirmed, keeping: mixed, unchecked: unchecked)
    }
}
