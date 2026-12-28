import AndroidRelayCore
import Combine
import CryptoKit
import Foundation

@MainActor final class AIConnections: ObservableObject {
    static let shared = AIConnections(
        files: Bundle.main.bundleIdentifier == RelayIdentity.current.bundleIdentifier
            ? try? HelperDisk(root: folder) : nil)
    @Published private(set) var accounts: [AIConnection]
    @Published private(set) var selectedID: UUID?
    @Published private(set) var messages: [AIMessage] = []
    @Published private(set) var running = false
    @Published private(set) var context = DoppContext()
    @Published private(set) var compressing = false
    @Published private(set) var conversationID = UUID()
    @Published private(set) var lastChatUsage: DoppUsage?
    @Published var summaryMethod = DoppSummaryMethod.preferred
    @Published var automaticCompaction = true
    @Published var diagnosticsAttachment: String?
    @Published var includeManual = true
    @Published var includeScreenName = false
    @Published var includePhoneState = false
    private var sending: (id: UUID, phone: Bool)?
    var canEditDraft: Bool { !running || sending?.phone == true }
    @Published private(set) var notice: String?
    @Published var draft = ""
    @Published var reminderRequest: UUID?
    @Published var reminderReceipt: DoppChatShortcut.Receipt?

    let billing: DoppBilling
    private let defaults: UserDefaults
    private let client: AIServiceClient
    private let keyStore: (AIConnection) throws -> HelperMacKeyStore
    private let history: APIChatHistory?
    private var request: Task<Void, Never>?
    private static let connectionsKey = "doppel.api.connections"
    private static let selectedKey = "doppel.api.selected"
    var selected: AIConnection? { accounts.first { $0.id == selectedID && $0.isConnected } }
    var connected: [AIConnection] { accounts.filter(\.isConnected) }
    var summarizing: [AIConnection] { connected.filter { !$0.model.isEmpty } }

    func misses(_ rule: DoppRule) -> Bool {
        guard rule.action == .brief, let id = rule.summaryAccount else { return false }
        return !summarizing.contains { $0.id == id }
    }

    static func stopNote(_ id: UUID, rules: [DoppRule]) -> String? {
        let count = rules.filter { $0.summarizes(with: id) }.count
        return count == 0 ? nil : L10n.render("이 연결로 요약하는 규칙 \(count)개가 요약을 멈춰요.")
    }
    @Published private(set) var catalogues: [UUID: [AIModel]] = [:]
    @Published private(set) var catalogueIssue: [UUID: String] = [:]
    @Published private(set) var loading = Set<UUID>()

    init(
        defaults: UserDefaults = .standard, client: AIServiceClient = .init(),
        keyStore: @escaping (AIConnection) throws -> HelperMacKeyStore = AIConnections.localKeyStore,
        files: HelperDisk? = nil
    ) {
        billing = DoppBilling(defaults: defaults)
        self.defaults = defaults
        self.client = client
        self.keyStore = keyStore
        history = files.map(APIChatHistory.init)
        let data = defaults.data(forKey: Self.connectionsKey)
        accounts = data.flatMap { try? JSONDecoder().decode([AIConnection].self, from: $0) } ?? []
        selectedID = defaults.string(forKey: Self.selectedKey).flatMap(UUID.init(uuidString:))
        if history?.expired() == true {
            try? history?.remove()
        } else if let id = selected?.id, let saved = try? history?.read(account: id) {
            messages = saved.messages
            context = saved.context
        }
    }

    private func keepChat() {
        guard let id = selectedID else { return }
        history?.save(account: id, messages: messages, context: context) { [weak self, conversationID] in
            guard let self, self.conversationID == conversationID else { return }
            notice = L10n.render("저장하지 못했어요. 다시 시도해 주세요.")
        }
    }

    nonisolated private static var folder: URL {
        .applicationSupportDirectory.appending(path: RelayIdentity.current.storageName).appending(path: "AIConnections")
    }

    nonisolated private static func localKeyStore(_ account: AIConnection) throws -> HelperMacKeyStore {
        let id = account.id.uuidString
        let destination = SHA256.hash(data: Data(account.base.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return try HelperMacKeyStore(
            files: HelperDisk(root: folder),
            serviceSuffix: "local.androidrelay.ai." + account.provider.rawValue + "." + destination,
            metaName: id + ".json", fixedAccount: id)
    }

    func select(_ id: UUID?) {
        guard id != selectedID else { return }
        guard clearChat() else { return }
        selectedID = id
        defaults.set(id?.uuidString, forKey: Self.selectedKey)
    }

    private func persist(_ item: AIConnection) throws {
        var updated = accounts
        if let index = updated.firstIndex(where: { $0.id == item.id }) {
            updated[index] = item
        } else {
            updated.append(item)
        }
        defaults.set(try JSONEncoder().encode(updated), forKey: Self.connectionsKey)
        accounts = updated
    }

    func check(_ item: AIConnection, key: String) async throws {
        guard item.provider.checksKey else { return }
        do {
            if item.provider == .openRouter {
                _ = try await client.keyRemaining(item, key: key)
            } else {
                _ = try await client.catalogue(for: item, key: key)
            }
        } catch AIServiceError.denied {
            throw AIServiceError.denied
        } catch AIServiceError.http(400) where item.provider == .gemini {
            throw AIServiceError.denied
        } catch {}
        try Task.checkCancellation()
    }

    func save(_ item: AIConnection, key: String) async throws {
        let token = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty {
            guard !item.isOAuth, !token.contains(where: \.isNewline) else { throw AIServiceError.missingKey }
            try await keyStore(item).save(token, checkedAtUtcMs: nil, modelCount: nil)
        } else if !accounts.contains(where: { $0.id == item.id }) {
            throw AIServiceError.missingKey
        }
        let old = accounts.first { $0.id == item.id }
        if selectedID == item.id, old?.provider != item.provider || old?.base != item.base { try eraseChat() }
        try persist(item)
        select(item.id)
    }

    func changeModel(_ item: AIConnection, to model: AIModel, effort: String?) {
        var updated = item
        updated.choose(model)
        updated.effort = effort
        if selectedID == item.id && updated.model != item.model { lastChatUsage = nil }
        do { try persist(updated) } catch { catalogueIssue[item.id] = Self.message(for: error) }
    }

    func delete(_ account: AIConnection) async throws {
        try await keyStore(account).delete()
        let updated = accounts.filter { $0.id != account.id }
        defaults.set(try JSONEncoder().encode(updated), forKey: Self.connectionsKey)
        if selectedID == account.id { select(nil) }
        billing.setLimit(nil, for: account.id)
        catalogues[account.id] = nil
        catalogueIssue[account.id] = nil
        accounts = updated
    }

    func logOut(_ account: AIConnection) async throws {
        try await keyStore(account).delete()
        var saved = account
        saved.loggedOut = true
        try persist(saved)
        if selectedID == account.id { select(nil) }
        catalogues[account.id] = nil
        catalogueIssue[account.id] = nil
    }

    func signIn(_ item: AIConnection, google: DoppGoogleClient?) async throws {
        guard item.isOAuth, (item.provider == .openRouter) == (google == nil) else { throw AIServiceError.client }
        let session = try await DoppAuthorization(google: google).login(using: client)
        try Task.checkCancellation()
        try await storeSession(session, for: item)
    }

    func storeSession(_ session: DoppSession, for item: AIConnection) async throws {
        var ready = item
        ready.loggedOut = nil
        try await keyStore(ready).save(session.encoded(), checkedAtUtcMs: nil, modelCount: nil)
        if selectedID == ready.id { try eraseChat() }
        try persist(ready)
        select(ready.id)
    }

    func savedGoogleClient(_ item: AIConnection) async throws -> DoppGoogleClient? {
        guard item.isOAuth, item.isConnected, item.provider != .openRouter,
            let stored = try await keyStore(item).readValue()
        else { return nil }
        return try JSONDecoder().decode(DoppSession.self, from: Data(stored.utf8)).google
    }

    private func credential(_ item: AIConnection) async throws -> String {
        let vault = try keyStore(item)
        guard item.isConnected, let stored = try await vault.readValue() else {
            throw item.isOAuth ? AIServiceError.reauthenticate : AIServiceError.missingKey
        }
        guard item.isOAuth else { return stored }
        let session = try JSONDecoder().decode(DoppSession.self, from: Data(stored.utf8))
        guard let expiry = session.expires, expiry.timeIntervalSinceNow < 60 else { return session.token }
        guard let google = session.google, let refresh = session.refreshToken else {
            throw AIServiceError.reauthenticate
        }
        let renewed = try await client.googleToken(
            google, fields: ["grant_type": "refresh_token", "refresh_token": refresh])
        try Task.checkCancellation()
        guard connected.contains(where: { $0.id == item.id }), let saved = try await vault.readValue() else {
            throw CancellationError()
        }
        guard saved == stored else { return try JSONDecoder().decode(DoppSession.self, from: Data(saved.utf8)).token }
        try await vault.save(renewed.encoded(), checkedAtUtcMs: nil, modelCount: nil)
        return renewed.token
    }

    func options(_ item: AIConnection, key: String = "") async throws -> [AIModel] {
        var token = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty && !item.provider.publicModels { token = try await credential(item) }
        return try await client.catalogue(for: item, key: token)
    }

    func refresh(_ item: AIConnection) async {
        guard loading.insert(item.id).inserted else { return }
        defer { loading.remove(item.id) }
        do {
            let options = try await self.options(item)
            try Task.checkCancellation()
            guard var current = connected.first(where: { $0.id == item.id }) else { return }
            catalogues[item.id] = options
            catalogueIssue[item.id] = nil
            if let choice = current.model.isEmpty ? options.first : options.first(where: { $0.id == current.model }) {
                current.choose(choice)
                if accounts.first(where: { $0.id == item.id }) != current { try persist(current) }
            }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { catalogueIssue[item.id] = Self.message(for: error) }
        }
    }

    func remaining(_ account: AIConnection) async throws -> Double? {
        try await client.keyRemaining(account, key: credential(account))
    }

    private func infer(
        _ input: [AIMessage], via account: AIConnection, key: String, instructions: String,
        chat: UUID? = nil
    ) async throws -> String {
        try billing.authorize(account.id)
        let rate = catalogues[account.id]?.first(where: { $0.id == account.model })?.rate
        return try await client.reply(
            to: input, via: account, key: key, instructions: instructions,
            conversationID: chat, rate: rate
        ) { [self] usage in
            billing.record(usage, id: account.id)
            if chat == conversationID && selected?.model == account.model { lastChatUsage = usage }
        }
    }

    func summarize(account id: UUID, format: String, items: [DoppNotice]) async throws -> String {
        guard let account = connected.first(where: { $0.id == id }) else { throw AIServiceError.missingKey }
        let key = try await credential(account)
        let data = try DoppPrompts.notificationData(items, external: true)
        let requested = format.isEmpty ? "" : "\nOwner's formatting preference: " + format
        return try await infer(
            [.init(isUser: true, text: "Now: " + DoppPrompts.stamp(Date()) + "\n" + data)], via: account, key: key,
            instructions: DoppPrompts.digest + requested)
    }

    @discardableResult func clearChat() -> Bool {
        do {
            try eraseChat()
            return true
        } catch {
            notice = L10n.render("Dopp 기록을 지우지 못했어요. 다시 시도해 주세요.")
            return false
        }
    }

    func eraseChat() throws {
        try history?.remove()
        sending = nil
        stop()
        messages.removeAll()
        context = DoppContext()
        conversationID = UUID()
        lastChatUsage = nil
        diagnosticsAttachment = nil
        includeManual = true
        automaticCompaction = true
        includeScreenName = false
        includePhoneState = false
        summaryMethod = .preferred
        draft = ""
        reminderRequest = nil
        reminderReceipt = nil
        notice = nil
    }

    func pruneChat() {
        guard !running, history?.expired() == true else { return }
        let unsent = draft
        if clearChat() { draft = unsent }
    }

    func stop() {
        request?.cancel()
        request = nil
        running = false
        compressing = false
        guard let sending else { return }
        self.sending = nil
        guard messages.last?.id == sending.id else { return }
        if sending.phone {
            notice = HelperWords.failure(.stopped).text
            keepChat()
        } else if let last = messages.popLast() {
            draft = last.text
        }
    }

    func addReminder(_ request: DoppChatRequest, agent: DoppAgent, for device: String?, sent: String? = nil) {
        let id = UUID()
        notice = nil
        reminderReceipt = nil
        reminderRequest = id
        Task {
            let result = await DoppChatShortcut.add(request, agent: agent, for: device)
            guard reminderRequest == id else { return }
            reminderRequest = nil
            if result.done, let sent, draft == sent { draft = "" }
            reminderReceipt = (result.line, result.undo, device)
        }
    }

    func send(question remote: String? = nil, extra: String? = nil) {
        let question = (remote ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !running, let account = selected, !question.isEmpty else { return }
        guard !account.model.isEmpty else {
            notice = AIServiceError.missingModel.localizedDescription
            return
        }
        notice = nil
        if remote == nil { draft = "" }
        let manual = includeManual
        let instructions = [DoppContext.instructions, manual ? DoppPrompts.guide : ""].filter { !$0.isEmpty }.joined(
            separator: "\n")
        let planning =
            question.range(of: #"일정|캘린더|미리 알림|calendar|remind"#, options: [.regularExpression, .caseInsensitive]) != nil
        let reference =
            manual
            ? [planning ? DoppPrompts.planning : "", DiagnosticTopic.reference(for: question)]
                .filter { !$0.isEmpty }.joined(separator: "\n") : ""
        let message = AIMessage(isUser: true, text: question, reference: reference)
        sending = (message.id, remote != nil)
        running = true
        messages.append(message)
        let attachment = extra.map { value in
            [value, manual ? DiagnosticTopic.reference(for: value) : ""].filter { !$0.isEmpty }.joined(separator: "\n")
        }
        let chat = conversationID
        let input = messages
        let memory = context
        let method = summaryMethod
        let limit = catalogues[account.id]?.first { $0.id == account.model }?.inputLimit
        let cacheHit = (lastChatUsage?.cacheRead ?? 0) > 0
        compressing = automaticCompaction && memory.nextCut(input, inputLimit: limit, cached: cacheHit) > memory.through
        request = Task {
            do {
                let key = try await credential(account)
                try Task.checkCancellation()
                let next =
                    compressing
                    ? try await memory.compress(
                        input, inputLimit: limit,
                        method: method, model: summarizer(method, account: account, key: key)) : memory
                try Task.checkCancellation()
                if context != next { context = next }
                compressing = false
                let answer = try await infer(
                    next.request(input, extra: attachment, includeManual: manual),
                    via: account, key: key, instructions: instructions, chat: chat)
                try Task.checkCancellation()
                sending = nil
                if remote == nil {
                    includeScreenName = false
                    includePhoneState = false
                    diagnosticsAttachment = nil
                }
                messages.append(.init(isUser: false, text: answer))
                keepChat()
                running = false
                request = nil
            } catch {
                guard !Task.isCancelled else { return }
                stop()
                notice = Self.message(for: error)
            }
        }
    }

    private func summarizer(_ method: DoppSummaryMethod, account: AIConnection, key: String? = nil)
        -> (@Sendable (String) async throws -> String)?
    {
        switch method {
        case .extract: return nil
        case .device: return { try await DoppSummaryMethod.onDevice($0, instructions: DoppPrompts.summary) }
        case .provider:
            return { [self] archive in
                let token: String
                if let key { token = key } else { token = try await credential(account) }
                return try await infer(
                    [.init(isUser: true, text: archive)], via: account, key: token, instructions: DoppPrompts.summary)
            }
        }
    }

    func compactNow() {
        guard !running, messages.count > context.through, let account = selected else { return }
        running = true
        compressing = true
        notice = nil
        let method = summaryMethod
        request = Task {
            do {
                let next = try await context.compress(
                    messages, inputLimit: nil, manual: true,
                    method: method, model: summarizer(method, account: account))
                try Task.checkCancellation()
                context = next
                keepChat()
                lastChatUsage = nil
                compressing = false
                running = false
                request = nil
            } catch {
                guard !Task.isCancelled else { return }
                stop()
                notice = Self.message(for: error)
            }
        }
    }

    static func message(for error: Error) -> String {
        if let issue = error as? AIServiceError { return issue.localizedDescription }
        if error is HelperSignInFailure { return AIServiceError.authorization.localizedDescription }
        if error is HelperError { return L10n.render("저장된 API 키를 읽지 못했어요.") }
        return AIServiceError.unavailable.localizedDescription
    }
}

private final class APIChatHistory: @unchecked Sendable {
    private struct Entry: Codable {
        let account: UUID
        let messages: [AIMessage]
        let context: DoppContext?
    }
    private static let io = DispatchQueue(label: "doppel.api.chat")
    private let files: HelperDisk
    private let name = "chat.json"
    private var count = 0
    private var context = DoppContext()
    private var length = 0
    private var legacy = false

    init(_ files: HelperDisk) { self.files = files }

    func expired() -> Bool {
        Self.io.sync {
            guard
                let modified = try? files.root.appendingPathComponent(name).resourceValues(forKeys: [
                    .contentModificationDateKey
                ]).contentModificationDate
            else { return false }
            return modified.timeIntervalSinceNow < -30 * 86_400
        }
    }

    func read(account: UUID) throws -> (messages: [AIMessage], context: DoppContext)? {
        try Self.io.sync {
            guard var data = try files.read(name) else { return nil }
            if let last = data.lastIndex(of: 10) {
                if last + 1 < data.count {
                    data.removeSubrange((last + 1)...)
                    try files.truncate(name, to: data.count)
                }
            } else {
                legacy = true
            }
            var messages: [AIMessage] = []
            var current = DoppContext()
            let decoder = JSONDecoder()
            for line in data.split(separator: 10) {
                let entry = try decoder.decode(Entry.self, from: Data(line))
                guard entry.account == account else { return nil }
                messages.append(contentsOf: entry.messages)
                if let next = entry.context { current = next }
            }
            length = data.count
            count = messages.count
            context = current
            return (messages, current)
        }
    }

    func save(
        account: UUID, messages: [AIMessage], context: DoppContext, failed: @escaping @MainActor @Sendable () -> Void
    ) {
        Self.io.async { [self] in
            let added = Array(messages.dropFirst(count))
            let summary = self.context != context ? context : nil
            guard !added.isEmpty || summary != nil else { return }
            do {
                var data = try JSONEncoder().encode(Entry(account: account, messages: added, context: summary))
                if legacy && length > 0 { data.insert(10, at: 0) }
                data.append(10)
                if length == 0 { try files.replace(data, at: name) } else { try files.append(data, to: name) }
                length += data.count
                legacy = false
                count = messages.count
                self.context = context
            } catch {
                if length > 0 { try? files.truncate(name, to: length) }
                Task { @MainActor in failed() }
            }
        }
    }

    func remove() throws {
        try Self.io.sync {
            try files.remove(name + ".tmp")
            try files.remove(name)
            count = 0
            length = 0
            context = DoppContext()
            legacy = false
        }
    }
}
