import AndroidRelayCore
import Combine
import CryptoKit
import Foundation

@MainActor final class AIConnections: ObservableObject {
    static let shared = AIConnections()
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
    private var fromPhone = false
    @Published private(set) var notice: String?
    @Published var draft = ""

    let billing: DoppBilling
    private let defaults: UserDefaults
    private let client: AIServiceClient
    private let keyStore: (AIConnection) throws -> HelperMacKeyStore
    private var request: Task<Void, Never>?
    private static let connectionsKey = "doppel.api.connections"
    private static let selectedKey = "doppel.api.selected"
    var selected: AIConnection? { accounts.first { $0.id == selectedID && $0.isConnected } }
    var connected: [AIConnection] { accounts.filter(\.isConnected) }
    @Published private(set) var catalogues: [UUID: [AIModel]] = [:]
    @Published private(set) var catalogueIssue: [UUID: String] = [:]
    @Published private(set) var loading = Set<UUID>()

    init(
        defaults: UserDefaults = .standard, client: AIServiceClient = .init(),
        keyStore: @escaping (AIConnection) throws -> HelperMacKeyStore = AIConnections.localKeyStore
    ) {
        billing = DoppBilling(defaults: defaults)
        self.defaults = defaults
        self.client = client
        self.keyStore = keyStore
        let data = defaults.data(forKey: Self.connectionsKey)
        accounts = data.flatMap { try? JSONDecoder().decode([AIConnection].self, from: $0) } ?? []
        selectedID = defaults.string(forKey: Self.selectedKey).flatMap(UUID.init(uuidString:))
    }

    nonisolated private static func localKeyStore(_ account: AIConnection) throws -> HelperMacKeyStore {
        let folder = URL.applicationSupportDirectory.appending(path: RelayIdentity.current.storageName)
            .appending(path: "AIConnections")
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
        clearChat()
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

    func save(_ item: AIConnection, key: String) async throws {
        let token = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty {
            guard !item.isOAuth, !token.contains(where: \.isNewline) else { throw AIServiceError.missingKey }
            try await keyStore(item).save(token, checkedAtUtcMs: nil, modelCount: nil)
        } else if !accounts.contains(where: { $0.id == item.id }) {
            throw AIServiceError.missingKey
        }
        try persist(item)
        if selectedID == item.id { clearChat() }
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
        try persist(ready)
        clearChat()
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
        guard connected.contains(where: { $0.id == item.id }), try await vault.readValue() == stored else {
            throw CancellationError()
        }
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

    func clearChat() {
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
        notice = nil
    }

    func stop() {
        request?.cancel()
        request = nil
        running = false
        compressing = false
        if messages.last?.isUser == true, let last = messages.popLast(), !fromPhone { draft = last.text }
    }

    func send(question remote: String? = nil, extra: String? = nil) {
        let question = (remote ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !running, let account = selected, !question.isEmpty else { return }
        guard !account.model.isEmpty else {
            notice = AIServiceError.missingModel.localizedDescription
            return
        }
        running = true
        notice = nil
        fromPhone = remote != nil
        if !fromPhone { draft = "" }
        let manual = includeManual
        let instructions = [DoppContext.instructions, manual ? DoppPrompts.guide : ""].filter { !$0.isEmpty }.joined(
            separator: "\n")
        let planning =
            question.range(of: #"일정|캘린더|미리 알림|calendar|remind"#, options: [.regularExpression, .caseInsensitive]) != nil
        let reference =
            manual
            ? [planning ? DoppPrompts.planning : "", DiagnosticTopic.reference(for: question)]
                .filter { !$0.isEmpty }.joined(separator: "\n") : ""
        messages.append(.init(isUser: true, text: question, reference: reference))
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
                if !fromPhone {
                    includeScreenName = false
                    includePhoneState = false
                    diagnosticsAttachment = nil
                }
                messages.append(.init(isUser: false, text: answer))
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
        if error is HelperError { return L10n.render("키체인에서 API 키를 확인하지 못했어요.") }
        return AIServiceError.unavailable.localizedDescription
    }
}
