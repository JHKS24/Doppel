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
    private(set) var state: State = .idle
    private let window: @MainActor () -> Window?
    private let phone: @MainActor (String) async throws -> PhoneControlWireState
    private let settle: @MainActor () async throws -> Void
    private var generation = UUID()
    private var task: Task<Void, Never>?

    init(
        window: @escaping @MainActor () -> Window?,
        phone: @escaping @MainActor (String) async throws -> PhoneControlWireState,
        settle: @escaping @MainActor () async throws -> Void = { try await Task.sleep(for: .milliseconds(300)) }
    ) {
        self.window = window
        self.phone = phone
        self.settle = settle
    }
    func cancel() {
        generation = UUID()
        state = .idle
    }
    func sourceChanged(_ language: KeyboardLanguage?) {
        let previous = task
        cancel()
        guard let language, let owner = window() else {
            state = .idle
            return
        }
        let token = generation
        func current() -> Bool {
            guard self.generation == token else { return false }
            guard !Task.isCancelled, let live = self.window(), live.id == owner.id, live.device == owner.device else {
                self.state = .idle
                return false
            }
            return true
        }
        state = .reading
        task = Task { [weak self] in
            guard let self else { return }
            await previous?.value
            guard current() else { return }
            do {
                let before = try await phone(owner.device)
                guard current() else { return }
                guard before.keyboardHasKorean == true else {
                    state = before.keyboardHasKorean == false ? .noKorean : .unavailable
                    return
                }
                if KeyboardLanguage.phone(before.keyboardLanguageTag) == language {
                    state = .matched
                    return
                }
                try owner.toggle()
                try await settle()
                guard current() else { return }
                let after = try await phone(owner.device)
                guard current() else { return }
                state =
                    after.keyboardHasKorean == true && KeyboardLanguage.phone(after.keyboardLanguageTag) == language
                    ? .confirmed : .unconfirmed
            } catch { if current() { state = .unavailable } }
        }
    }
    func finish() async { await task?.value }
    deinit { task?.cancel() }
}

@MainActor final class MacKeyboardSourceObserver {
    private var observer: NSObjectProtocol?
    private var lastID: String?
    private let changed: (KeyboardLanguage?) -> Void
    init(changed: @escaping (KeyboardLanguage?) -> Void) {
        self.changed = changed
        lastID = Self.selected()?.id
        observer = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.selectionChanged() }
        }
    }
    private func selectionChanged() {
        guard let source = Self.selected(), source.id != lastID else { return }
        lastID = source.id
        changed(source.language)
    }
    private static func selected() -> (id: String, language: KeyboardLanguage?)? {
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
