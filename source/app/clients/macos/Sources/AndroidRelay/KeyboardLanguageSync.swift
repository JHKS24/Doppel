import AndroidRelayCore
import AppKit
import Carbon
import Foundation

enum KeyboardLanguage: String, Sendable {
    case korean = "ko", english = "en"
    static func phone(_ tag: String?) -> Self? {
        guard let tag else { return nil }
        return Self(rawValue: String(tag.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? ""))
    }
    static func source(languages: [String], ascii: Bool) -> Self? {
        if languages.contains(where: { phone($0) == .korean }) { return .korean }
        if ascii && languages.contains(where: { Locale.Language(identifier: $0).script?.identifier == "Latn" }) {
            return .english
        }
        return nil
    }
}

@MainActor final class KeyboardLanguageSync {
    struct Window {
        let id: UUID
        let device: String
        let toggle: () throws -> Void
    }
    enum State: Equatable { case idle, reading, matched, confirmed, unconfirmed, noKorean, unavailable }
    static let phoneSettles = Duration.milliseconds(1_500)
    static let phoneSettlesLate = Duration.milliseconds(1_000)
    private(set) var state: State = .idle
    private let window: @MainActor () -> Window?
    private let phone: @MainActor (String) async throws -> PhoneControlWireState
    private let settle: @MainActor (Duration) async throws -> Void
    private let known: (String) -> (language: KeyboardLanguage, at: Date)?
    private let now: () -> Date
    private let failed: () -> Void
    private var expected: (id: UUID, device: String, language: KeyboardLanguage, since: Date)?
    private var owed: KeyboardLanguage?
    private var quiet = false
    private var generation = UUID()
    private var task: Task<Void, Never>?

    init(
        window: @escaping @MainActor () -> Window?,
        phone: @escaping @MainActor (String) async throws -> PhoneControlWireState,
        settle: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        known: @escaping (String) -> (language: KeyboardLanguage, at: Date)? = { _ in nil },
        now: @escaping () -> Date = Date.init, failed: @escaping () -> Void = {}
    ) {
        self.known = known
        self.now = now
        self.failed = failed
        self.window = window
        self.phone = phone
        self.settle = settle
    }
    func cancel() {
        stop()
        expected = nil
        owed = nil
    }
    private func stop() {
        generation = UUID()
        task?.cancel()
        state = .idle
    }

    func sourceChanged(_ language: KeyboardLanguage?) {
        let unverified = state == .reading
        stop()
        owed = language
        quiet = false
        guard let language, let owner = window() else {
            if unverified { expected = nil }
            return
        }
        let token = generation
        let prior = believedLanguage(of: owner)
        state = .reading
        if let prior, prior != language, !send(language, to: owner) { return }
        task = Task { [weak self] in await self?.follow(language, on: owner, prior: prior, token: token) }
    }
    func screenReady() { _ = windowCameForward(owed) }
    func windowCameForward(_ language: KeyboardLanguage?) -> Bool {
        guard let owner = window() else { return false }
        guard owed != nil, state != .reading, let language else { return true }
        stop()
        quiet = true
        state = .reading
        let token = generation
        task = Task { [weak self] in await self?.follow(language, on: owner, prior: nil, token: token) }
        return true
    }
    func finish() async { await task?.value }
    deinit { task?.cancel() }

    private func believedLanguage(of owner: Window) -> KeyboardLanguage? {
        let observed = known(owner.device)
        guard let expected, expected.id == owner.id, expected.device == owner.device,
            expected.since >= (observed?.at ?? .distantPast)
        else { return observed?.language }
        return expected.language
    }
    private func send(_ language: KeyboardLanguage, to owner: Window) -> Bool {
        do {
            try owner.toggle()
            expected = (owner.id, owner.device, language, now().addingTimeInterval(Self.phoneSettles / .seconds(1)))
            return true
        } catch {
            state = .unavailable
            report()
            return false
        }
    }
    private func report() { if !quiet { failed() } }
    private func current(_ owner: Window, _ token: UUID) -> Bool {
        guard generation == token else { return false }
        guard !Task.isCancelled, let live = window(), live.id == owner.id, live.device == owner.device else {
            state = .idle
            expected = nil
            return false
        }
        return true
    }
    private enum Reading { case language(KeyboardLanguage?), stopped }
    private func read(_ owner: Window, _ token: UUID) async throws -> Reading {
        let value = try await phone(owner.device)
        guard current(owner, token) else { return .stopped }
        guard value.keyboardHasKorean == true else {
            state = value.keyboardHasKorean == false ? .noKorean : .unavailable
            if state == .unavailable { report() } else { owed = nil }
            return .stopped
        }
        return .language(KeyboardLanguage.phone(value.keyboardLanguageTag))
    }
    private enum Arrival { case arrived, different, stopped }
    private func arrival(of language: KeyboardLanguage, on owner: Window, token: UUID) async throws -> Arrival {
        for wait in [Self.phoneSettles, Self.phoneSettlesLate] {
            try await settle(wait)
            guard current(owner, token), case .language(let read) = try await read(owner, token) else {
                return .stopped
            }
            if read == language { return .arrived }
        }
        return .different
    }
    private func follow(_ language: KeyboardLanguage, on owner: Window, prior: KeyboardLanguage?, token: UUID) async {
        do {
            let sent = prior != nil && prior != language
            if !sent {
                if expected?.id == owner.id, let since = expected?.since, since > now() {
                    try await settle(Self.phoneSettles)
                    guard current(owner, token) else { return }
                }
                guard case .language(let read) = try await read(owner, token) else { return }
                if read == language { return settled(.matched, language, owner) }
                guard send(language, to: owner) else { return }
            }
            for attempt in 0..<2 {
                switch try await arrival(of: language, on: owner, token: token) {
                case .stopped: return
                case .arrived: return settled(.confirmed, language, owner)
                case .different:
                    guard sent, attempt == 0 else {
                        state = .unconfirmed
                        expected = nil
                        owed = nil
                        report()
                        return
                    }
                    guard send(language, to: owner) else { return }
                }
            }
        } catch {
            if current(owner, token) {
                state = .unavailable
                report()
            }
        }
    }
    private func settled(_ result: State, _ language: KeyboardLanguage, _ owner: Window) {
        expected = (owner.id, owner.device, language, now())
        state = result
        owed = nil
    }
}

@MainActor final class MacKeyboardSourceObserver {
    private var observer: NSObjectProtocol?
    private var front: NSKeyValueObservation?
    private var frontChange = UUID()
    typealias Source = (id: String, language: KeyboardLanguage?)
    static let reads = [Duration.milliseconds(20), .milliseconds(150)]
    static let frontReads = [Duration.milliseconds(150), .milliseconds(1_500)]
    private var lastID: String?
    private let selected: @MainActor () -> Source?
    private let later: @MainActor (Duration, @escaping @MainActor () -> Void) -> Void
    private let cameForward: (KeyboardLanguage?) -> Bool
    private let changed: (KeyboardLanguage?) -> Void
    init(
        selected: @escaping @MainActor () -> Source? = { MacKeyboardSourceObserver.system() },
        later: @escaping @MainActor (Duration, @escaping @MainActor () -> Void) -> Void = { wait, read in
            DispatchQueue.main.asyncAfter(deadline: .now() + wait / .seconds(1)) { MainActor.assumeIsolated(read) }
        }, cameForward: @escaping (KeyboardLanguage?) -> Bool = { _ in true },
        changed: @escaping (KeyboardLanguage?) -> Void
    ) {
        self.selected = selected
        self.later = later
        self.cameForward = cameForward
        self.changed = changed
        lastID = selected()?.id
        observer = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.selectionChanged() }
        }
        front = NSWorkspace.shared.observe(\.frontmostApplication) { [weak self] _, _ in
            Task { @MainActor in self?.appCameForward() }
        }
    }
    func appCameForward() {
        let change = UUID()
        frontChange = change
        for wait in Self.frontReads {
            later(wait) { [weak self] in
                guard let self, frontChange == change, cameForward(selected()?.language) else { return }
                frontChange = UUID()
            }
        }
    }
    func selectionChanged() {
        for wait in Self.reads { later(wait) { [weak self] in self?.read() } }
    }
    private func read() {
        guard let source = selected(), source.id != lastID else { return }
        lastID = source.id
        changed(source.language)
    }
    private static func system() -> Source? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        func property(_ key: CFString) -> AnyObject? {
            guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
            return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue()
        }
        guard let id = property(kTISPropertyInputSourceID) as? String else { return nil }
        return (
            id,
            KeyboardLanguage.source(
                languages: property(kTISPropertyInputSourceLanguages) as? [String] ?? [],
                ascii: property(kTISPropertyInputSourceIsASCIICapable) as? Bool ?? false)
        )
    }
    isolated deinit { if let observer { DistributedNotificationCenter.default().removeObserver(observer) } }
}
