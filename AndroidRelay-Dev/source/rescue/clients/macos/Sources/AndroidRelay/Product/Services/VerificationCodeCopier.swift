import AndroidRelayCore
import AppKit
import Combine
import Foundation

@MainActor final class VerificationCodeCopier: ObservableObject {
    static let enabledKey = "notifications.codes.autoCopy"
    static let windowMilliseconds: Int64 = 120_000
    static let toleranceMilliseconds: Int64 = 30_000
    static let sameEventSeconds: TimeInterval = 60
    private static let memoryLimit = 512

    enum Icon: Equatable {
        case app(AndroidNotificationSnapshot)
        case messages
    }

    struct Copy: Equatable {
        let code: String
        let hidesContent: Bool
        let icon: Icon
    }

    private enum Source: Hashable {
        case notification(String, String)
        case thread(String, Int64)
    }

    private struct Held {
        let source: Source
        let sentAt: Int64
        let phoneNow: Int64
        let at: TimeInterval
        let copy: Copy
    }

    @Published private(set) var enabled: Bool
    var onHeld: (() -> Void)?
    var onCopied: ((Copy) -> Void)?
    private let defaults: UserDefaults
    private let macNow: () -> Date
    private let monotonicNow: () -> TimeInterval
    private let unlocked: () -> Bool
    private let write: (String) async -> Bool
    private var writing: Task<Void, Never>?
    private var handled = Set<Source>()
    private var handledOrder: [Source] = []
    private var held: [Held] = []
    private var lastCopy: (code: String, at: TimeInterval, sentAt: Int64)?

    init(
        defaults: UserDefaults, macNow: @escaping () -> Date = Date.init,
        monotonicNow: @escaping () -> TimeInterval = V2MonotonicClock.now,
        unlocked: @escaping () -> Bool = NotificationActionAuthorization.isUnlocked,
        write: @escaping (String) async -> Bool = {
            await ClipboardPrivacy.writeReceivedText($0, oneTimeSensitive: true)
        }
    ) {
        self.defaults = defaults
        self.macNow = macNow
        self.monotonicNow = monotonicNow
        self.unlocked = unlocked
        self.write = write
        enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: Self.enabledKey)
    }

    static func phoneNow(freshness: SnapshotFreshness?, monotonicNow: TimeInterval, macNow: Date) -> Int64 {
        guard let observation = freshness?.observation, let receivedAt = freshness?.receivedAt else {
            return Int64((macNow.timeIntervalSince1970 * 1_000).rounded())
        }
        let queued = Int64((max(0, monotonicNow - receivedAt) * 1_000).rounded())
        return observation.observedAtMs + observation.ageAtSendMs + queued
    }

    static func isRecent(sentAt: Int64, phoneNow: Int64) -> Bool {
        let age = phoneNow - sentAt
        return age >= -toleranceMilliseconds && age <= windowMilliseconds
    }

    static func incomingThreads(_ threads: [AndroidMessageThread]) -> [AndroidMessageThread] {
        threads.filter { thread in
            guard let incoming = thread.newestIncomingAtEpochMilliseconds, !thread.id.hasPrefix("local:") else {
                return false
            }
            return incoming == thread.updatedAtEpochMilliseconds
                && incoming >= (thread.newestOutgoingAtEpochMilliseconds ?? 0)
        }
    }

    func notifications(
        _ rows: [AndroidNotificationSnapshot], freshness: SnapshotFreshness?,
        hidesContent: (AndroidNotificationSnapshot) -> Bool
    ) {
        let now = Self.phoneNow(freshness: freshness, monotonicNow: monotonicNow(), macNow: macNow())
        for row in rows.sorted(by: { $0.postedAtEpochMilliseconds < $1.postedAtEpochMilliseconds })
        where row.hiddenByAndroid != true {
            consider(.notification(row.id, row.seenRevision), sentAt: row.postedAtEpochMilliseconds, phoneNow: now) {
                VerificationCodeDetector.best(title: row.title, body: row.body).map {
                    Copy(code: $0, hidesContent: hidesContent(row), icon: .app(row))
                }
            }
        }
    }

    func threads(_ threads: [AndroidMessageThread], freshness: SnapshotFreshness?, hidesContent: Bool) {
        let now = Self.phoneNow(freshness: freshness, monotonicNow: monotonicNow(), macNow: macNow())
        for thread in Self.incomingThreads(threads).sorted(by: {
            $0.updatedAtEpochMilliseconds < $1.updatedAtEpochMilliseconds
        }) {
            guard let incoming = thread.newestIncomingAtEpochMilliseconds else { continue }
            consider(.thread(thread.id, incoming), sentAt: incoming, phoneNow: now) {
                VerificationCodeDetector.best(in: thread.lastMessage).map {
                    Copy(code: $0, hidesContent: hidesContent, icon: .messages)
                }
            }
        }
    }

    private func consider(_ source: Source, sentAt: Int64, phoneNow: Int64, detect: () -> Copy?) {
        guard !handled.contains(source), Self.isRecent(sentAt: sentAt, phoneNow: phoneNow) else { return }
        if enabled, !unlocked() {
            guard !held.contains(where: { $0.source == source }), let copy = detect() else { return }
            held.append(Held(source: source, sentAt: sentAt, phoneNow: phoneNow, at: monotonicNow(), copy: copy))
            onHeld?()
            return
        }
        remember(source)
        guard enabled, let copy = detect() else { return }
        put(copy, sentAt: sentAt)
    }

    func macUnlocked() {
        guard unlocked() else { return }
        let waiting = held
        held = []
        guard enabled else { return }
        let now = monotonicNow()
        let fresh = waiting.filter { row in
            !handled.contains(row.source)
                && Self.isRecent(sentAt: row.sentAt, phoneNow: row.phoneNow + Int64(((now - row.at) * 1_000).rounded()))
        }
        fresh.forEach { remember($0.source) }
        if let newest = fresh.max(by: { $0.sentAt < $1.sentAt }) { put(newest.copy, sentAt: newest.sentAt) }
    }

    private func put(_ copy: Copy, sentAt: Int64) {
        let at = monotonicNow()
        let previous = writing
        writing = Task { [weak self, write] in
            await previous?.value
            guard let self, enabled, unlocked() else { return }
            if let last = lastCopy, last.code == copy.code,
                at - last.at < Self.sameEventSeconds || abs(sentAt - last.sentAt) <= 5_000
            {
                return
            }
            guard await write(copy.code) else { return }
            lastCopy = (copy.code, at, sentAt)
            onCopied?(copy)
        }
    }

    func settle() async { await writing?.value }

    private func remember(_ source: Source) {
        handled.insert(source)
        handledOrder.append(source)
        if handledOrder.count > Self.memoryLimit {
            handled.remove(handledOrder.removeFirst())
        }
    }
}
