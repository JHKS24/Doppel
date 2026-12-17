import AndroidRelayCore
import AppKit
import Combine
import Foundation

struct HelperQuestionUndoItem: Sendable, Equatable {
    enum Outcome: String, Sendable { case reverted, failed }
    let operationID: String
    let outcome: Outcome
    let receipt: HelperJSON
    let errorCode: String?
}
struct HelperQuestionUndoResult: Sendable, Equatable {
    let questionID: String
    let items: [HelperQuestionUndoItem]
    var revertedCount: Int { items.filter { $0.outcome == .reverted }.count }
    var failedCount: Int { items.filter { $0.outcome == .failed }.count }
}

@MainActor final class HelperController: ObservableObject {
    enum Phase: Equatable { case ready, collecting, working, answered, blocked(HelperError) }
    enum KeyStatus { case missing, available, inaccessible }
    @Published private(set) var phase: Phase = .ready
    @Published private(set) var keyStatus: KeyStatus = .missing
    @Published private(set) var credentials: HelperJSON = .null
    @Published private(set) var signIn: HelperSignInPhase = .idle
    @Published private(set) var signInURL: URL?
    @Published private(set) var planNoticePending = false
    enum KeySaveResult: String { case savedChecked, savedUnchecked, rejected, storeError, offered, offerFailed }
    enum KeyDeleteResult: String { case deleted, unavailable }
    enum KeyOfferResult: String { case pending, refused, unavailable }
    @Published private(set) var preview: HelperJSON = .null
    @Published private(set) var answer: HelperJSON = .null
    var answerReferences: HelperAnswerReferences { HelperAnswerReferences(answer: answer) }
    var similarCases: [HelperKnowledgeEntry] { engine.knowledgeEntries(for: answerReferences.knowledgeIDs) }
    var webSources: [HelperWebSource] { answerReferences.webSources }
    var webSearchEnabled: Bool { sharedSettings["webSearchEnabled"]["value"].bool ?? true }
    @Published private(set) var answerMeta: HelperJSON?
    @Published private(set) var retrying: HelperJSON?
    @Published private(set) var repairing = false
    @Published private(set) var failureDetail: HelperJSON?
    @Published private(set) var proposals = [HelperProposal]()
    @Published private(set) var operations = [HelperJSON]()
    @Published private(set) var runSteps = [HelperRunStep]()
    @Published private(set) var currentRunState: String?
    @Published private(set) var currentRunEndReason: String?
    @Published private(set) var checks = [String]()
    @Published private(set) var readResults = [HelperJSON]()
    @Published private(set) var partialAnswer = ""
    @Published private(set) var budgetSummary: HelperJSON = .null
    @Published private(set) var spendNanoUSD = "0"
    @Published private(set) var reservedNanoUSD = "0"
    @Published private(set) var costCertainty = "reserved"
    @Published private(set) var usageQuestions = [HelperJSON]()
    @Published private(set) var sharedSettings: HelperJSON = .null
    @Published private(set) var defaultModelSelection: HelperDefaultModelSelection?
    @Published private(set) var modelAccounts = [HelperModelAccount]()
    @Published private(set) var localAuthority: HelperLocalAuthority?
    @Published private(set) var standingGrants = [HelperGrantListItem]()
    @Published private(set) var pendingShellApproval: HelperPendingShellApproval?
    @Published private(set) var judgeReviewInProgress = false
    @Published private(set) var pendingRunAllowance: HelperPendingRunAllowance?
    @Published private(set) var catalogState: HelperJSON = .null
    @Published private(set) var catalogRefreshing = false
    @Published private(set) var catalogLastRefreshedAtUtcMs: String?
    @Published private(set) var catalogRefreshError: HelperError?
    var catalogMetadata: HelperJSON { catalogState["metadata"] }
    @Published private(set) var usage = [HelperJSON]()
    @Published private(set) var journal = [HelperJSON]()
    @Published private(set) var notificationChanges = [HelperJSON]()
    @Published private(set) var attachments = [HelperAttachmentDescriptor]()
    @Published private(set) var monthReopensAtUtcMs: String?
    @Published var draft = ""
    @Published var purpose = "diagnosis"
    @Published var excludedContext = Set<String>()
    @Published var selectedModel: String? {
        didSet {
            Task {
                await refreshAttachmentAvailability()
                await refreshCredentials()
            }
        }
    }
    @Published var selectedEffort: String? { didSet { Task { await refreshCredentials() } } }
    @Published var questionCap: String? { didSet { Task { await refreshCredentials() } } }
    @Published private(set) var invocation: HelperInvocation?
    private var conversationID = UUID().uuidString.lowercased()
    private var question: HelperQuestion?
    private var preparedQuestion: HelperQuestion?
    private var consumer: Task<Void, Never>?
    private var starting: Task<Void, Never>?
    private var startWaiter: CheckedContinuation<Void, Never>?
    private struct Opening {
        let screenID: String, trigger: String, errorCode: String?, newConversation: Bool, conversationID: String?
    }
    private var pendingOpen: Opening?
    private enum SendIntent { case send, retry, followup(String), longer }
    private var daily: Task<Void, Never>?
    private var wake: AnyCancellable?
    private var peerChanges: AnyCancellable?
    let engine: HelperEngine, store: HelperStore, catalog: ModelCatalog, sync: HelperSync, actions: HelperActions
    private let backend: any HelperActionBackend
    private let target: @Sendable () async throws -> HelperTarget
    private let peerState: @Sendable () async -> (connected: Bool, supportsSync: Bool)
    private weak var root: ProductRoot?
    private let keys: HelperMacKeyStore?
    private let keyHTTP: any HelperHTTPTransport
    private let planProvider: HelperMacChatGPTProvider?
    private let attachmentStore: HelperAttachmentStore?
    private var attachmentTurnID = UUID().uuidString.lowercased()
    private var lastSentAttachmentTurnID: String?
    init(
        root: ProductRoot? = nil, engine: HelperEngine, store: HelperStore, catalog: ModelCatalog, sync: HelperSync,
        actions: HelperActions, backend: any HelperActionBackend,
        target: @escaping @Sendable () async throws -> HelperTarget,
        peerState: @escaping @Sendable () async -> (connected: Bool, supportsSync: Bool) = { (false, false) },
        keys: HelperMacKeyStore? = nil, keyHTTP: any HelperHTTPTransport = HelperURLTransport(),
        planProvider: HelperMacChatGPTProvider? = nil, attachmentStore: HelperAttachmentStore? = nil
    ) {
        self.root = root
        self.engine = engine
        self.store = store
        self.catalog = catalog
        self.sync = sync
        self.actions = actions
        self.backend = backend
        self.target = target
        self.peerState = peerState
        self.keys = keys
        self.keyHTTP = keyHTTP
        self.planProvider = planProvider
        self.attachmentStore = attachmentStore
    }
    static func make(
        root: ProductRoot, handler: MacControlRequestHandler, keys: (any HelperKeyProviding)? = nil,
        plan: (any HelperPlanProviding)? = nil
    ) async throws -> HelperController {
        guard Bundle.main.bundleIdentifier == RelayIdentity.current.bundleIdentifier,
            !root.isPhone, root.preferences.isAuthority
        else { throw HelperError.unavailable }
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(RelayIdentity.current.storageName).appendingPathComponent("Helper")
        let (rules, store) = try await Task.detached {
            let rules = try HelperRules()
            return (rules, try HelperStore(files: HelperDisk(root: directory), rules: rules))
        }.value
        let attachmentStore = try HelperAttachmentStore(root: directory)
        let keyStore: HelperMacKeyStore?
        if let supplied = keys {
            keyStore = supplied as? HelperMacKeyStore
        } else {
            keyStore = try HelperMacKeyStore(files: HelperDisk(root: directory))
        }
        let activeKeys: any HelperKeyProviding = keys ?? keyStore ?? HelperNoKeyProvider()
        let planStore: HelperMacChatGPTProvider?
        if let supplied = plan {
            planStore = supplied as? HelperMacChatGPTProvider
        } else {
            planStore = try HelperMacChatGPTProvider(
                files: HelperDisk(root: directory),
                secure: HelperMacKeyStore(
                    files: HelperDisk(root: directory),
                    serviceSuffix: "local.androidrelay.helper.chatgpt", metaName: "chatgpt-item-meta.json",
                    fixedAccount: "helper-chatgpt-v1"), authorityStore: store)
        }
        let activePlan: any HelperPlanProviding = plan ?? planStore ?? HelperNoPlanProvider()
        for id in try await store.prune() { _ = try? await attachmentStore.deleteConversation(id) }
        try await attachmentStore.pruneOrphans(retaining: try await store.conversationAttachmentReferences())
        let backend = MacHelperBackend(root: root, rules: rules, installation: store.installationID)
        let http = HelperURLTransport()
        let actions = HelperActions(store: store, rules: rules, backend: backend)
        let workers = HelperInferenceWorkers()
        let catalog = ModelCatalog(
            store: store, keys: activeKeys, http: http, docs: HelperURLTransport(documentation: true), plan: activePlan,
            workers: workers)
        try await catalog.load()
        let target: @Sendable () async throws -> HelperTarget = { [weak root] in
            try await MainActor.run {
                guard let root, !root.isPhone, root.preferences.isAuthority else { throw HelperError.unavailable }
                let binding = root.pairings.main?.deviceID ?? ""
                return HelperTarget(installation: store.installationID, device: binding, peerBinding: binding)
            }
        }
        let sync = HelperSync(
            store: store, rules: rules, actions: actions, backend: backend,
            collectLocal: { try await backend.collectLocal($0, window: .today, requestedBounds: ($1, $2)) },
            localTarget: target,
            peer: { [weak root] in
                guard let root, let binding = await root.pairings.main?.deviceID,
                    let installation = await store.peerInstallation(binding: binding)
                else { return nil }
                let supported = await MainActor.run { root.service.helperAvailable || root.mobileData.helperAvailable }
                guard supported else { return nil }
                return HelperPeer(
                    installation: installation,
                    target: .init(installation: installation, device: binding, peerBinding: binding),
                    minor: await MainActor.run {
                        root.service.helperAvailable ? root.service.helperMinor : root.mobileData.helperMinor
                    })
            },
            send: { [weak root] request in
                guard let root else { throw HelperError.unavailable }
                if await root.service.helperAvailable { return try await root.service.helperRequest(request) }
                return try await root.mobileData.helperRequest(request)
            }, plan: planStore)
        let runAllowances = HelperRunAllowances(store: store)
        let engine = HelperEngine(
            store: store, rules: rules, keys: activeKeys, http: http, backend: backend, actions: actions,
            probeSource: MacHelperProbeSource(root: root), plan: activePlan,
            resolvePlanModel: { try await catalog.planModel($0) }, workers: workers, runAllowances: runAllowances,
            attachmentParts: { conversationID, attachmentIDs, model in
                try await attachmentStore.providerParts(
                    conversationID: conversationID, attachmentIDs: attachmentIDs, model: model)
            },
            resolveModel: { try await catalog.model($0) })
        let approvals = HelperShellApprovals(store: store) { request, model, effort in
            try await engine.evaluateJudge(request, model: model, effort: effort)
        }
        let shell = try HelperShell(policy: HelperAuthority.decodeTable(try HelperRules.resource("shell-policy.json")))
        let shellService = HelperMacShellService(
            rules: rules, store: store, approvals: approvals, shell: shell,
            source: try MacHelperShellExecutionSource(root: root), runAllowances: runAllowances)
        await engine.connectShell(service: shellService, approvals: approvals)
        let peerInference = HelperPeerInference(store: store, rules: rules, inference: engine.inference)
        await sync.setInference(running: { await peerInference.isRunning() }) { kind, body, sender, minor, authorized in
            try await peerInference.receive(
                kind: kind, body: body, sender: sender, minor: minor, authorized: authorized)
        }
        await engine.connect(
            sync: { await sync.exchange() }, apply: { try await sync.apply($0, intent: $1) },
            undo: { try await sync.undo($0, expected: $1) }, peer: sync)
        let controller = HelperController(
            root: root, engine: engine, store: store, catalog: catalog, sync: sync, actions: actions, backend: backend,
            target: target,
            peerState: { [weak root] in
                await MainActor.run {
                    guard let root, root.pairings.main != nil else { return (false, false) }
                    return (
                        root.service.isConnected || root.mobileData.state.isConnected,
                        root.service.helperAvailable || root.mobileData.helperAvailable
                    )
                }
            }, keys: keyStore, keyHTTP: http, planProvider: planStore, attachmentStore: attachmentStore)
        await approvals.setChanged { [weak controller] in await controller?.reload() }
        await runAllowances.setChanged { [weak controller] in await controller?.reload() }
        if let planStore {
            await planStore.setObserver(
                { [weak controller] phase, url, notice in
                    Task { @MainActor in
                        controller?.signIn = phase
                        controller?.signInURL = url
                        controller?.planNoticePending = notice
                    }
                }, changed: { [weak controller] in await controller?.reload() })
        }
        MacPeerStatus.setHelperInstallationID(store.installationID)
        let receiveStatus: (String, String) -> Void = { [weak controller] installation, binding in
            Task {
                guard (try? await sync.learnPeer(installation: installation, binding: binding)) == true else { return }
                _ = await sync.exchange()
                await controller?.reload()
            }
        }
        root.service.helperStatusReceived = receiveStatus
        root.mobileData.helperStatusReceived = receiveStatus
        backend.peerContext = { _, start, end, timeoutMs in
            await sync.peerContext(start: start, end: end, timeoutMs: timeoutMs)
        }
        try await actions.recover()
        await actions.setChanged { [weak controller] receipt in await controller?.operationChanged(receipt) }
        await handler.setHelper { request, _, device, authorized in
            let current = try await target()
            guard device == current.device, authorized(), request.value["recipient"].string == store.installationID
            else { throw HelperError.wrongPeer }
            try await store.learnPeer(installation: request.value["sender"].string!, binding: current.peerBinding)
            let reply = try await sync.receive(request, authorized: authorized)
            Task { await controller.reload() }
            return reply
        }
        controller.wake = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification).sink {
            [weak controller] _ in Task { @MainActor in await controller?.recoverAfterWake() }
        }
        controller.peerChanges = root.service.objectWillChange.merge(with: root.mobileData.objectWillChange).merge(
            with: root.pairings.objectWillChange
        )
        .receive(on: RunLoop.main).sink { [weak controller] _ in
            Task { @MainActor in
                await controller?.reconcilePairing()
                await controller?.refreshBudget(fromPeerNotification: true)
            }
        }
        await controller.reload()
        controller.daily = Task { [weak controller] in
            while !Task.isCancelled {
                do {
                    for id in try await store.prune() { _ = try? await attachmentStore.deleteConversation(id) }
                    var retained = try await store.conversationAttachmentReferences()
                    if let controller {
                        retained[controller.conversationID, default: []].formUnion(controller.attachments.map(\.id))
                    }
                    try await attachmentStore.pruneOrphans(retaining: retained)
                } catch {}
                try? await controller?.refreshModels(force: false)
                do { try await Task.sleep(for: .seconds(86400)) } catch { return }
            }
        }
        return controller
    }
    private func validateKey(_ key: String, work: HelperInferenceWorkers.Work) async throws -> (Int?, Int?) {
        do {
            try work.check()
            let response = try await keyHTTP.open(
                .init(
                    url: URL(string: "https://api.openai.com/v1/models")!, method: "GET", authorization: "Bearer " + key
                ))
            work.attach(response.cancel)
            defer { response.cancel() }
            try work.check()
            var bytes = Data()
            for try await chunk in response.bytes {
                try work.check()
                bytes.append(chunk)
                if bytes.count > 4 * 1024 * 1024 { throw HelperError.tooLarge }
            }
            try work.check()
            response.cancel()
            guard response.status == 200 else { return (response.status, nil) }
            let count = try HelperJSON.decodeProvider(bytes)["data"].array?.count
            return count.map { (200, $0) } ?? (nil, nil)
        } catch {
            try work.check()
            if error is CancellationError { throw error }
            return (nil, nil)
        }
    }
    func saveKey(_ key: String, offerToPhone: Bool = false) async -> KeySaveResult {
        guard let keys, !key.isEmpty else { return .storeError }
        let work: HelperInferenceWorkers.Work
        do { work = try engine.inference.workers.register() } catch { return .storeError }
        let saving = Task<KeySaveResult, Never> {
            defer { work.finish() }
            do {
                return try await HelperInferenceWorkers.$current.withValue(work) {
                    let (status, count) = try await validateKey(key, work: work)
                    try work.check()
                    if status == 401 {
                        try await keys.markRejected(work: work)
                        try work.check()
                        await reload()
                        return KeySaveResult.rejected
                    }
                    try await store.authorityEvent(.keySet)
                    try work.check()
                    try await keys.save(
                        key, checkedAtUtcMs: count == nil ? nil : String(Int64(Date().timeIntervalSince1970 * 1000)),
                        modelCount: count, work: work)
                    try work.check()
                    if count != nil { do { try await refreshModels() } catch { try work.check() } }
                    try work.check()
                    await reload()
                    try work.check()
                    if offerToPhone { return await offerKeyToPhone() == .pending ? .offered : .offerFailed }
                    return count == nil ? .savedUnchecked : .savedChecked
                }
            } catch {
                await reload()
                return .storeError
            }
        }
        work.attach { saving.cancel() }
        return await withTaskCancellationHandler(operation: { await saving.value }, onCancel: { saving.cancel() })
    }
    func deleteKey() async -> KeyDeleteResult {
        guard let keys else { return .unavailable }
        let result: KeyDeleteResult
        var authorityFailed = false
        do {
            let workers = engine.inference.workers
            workers.beginCredentialChange()
            defer { workers.endCredentialChange() }
            cancelQuestion()
            do { try await store.authorityEvent(.keyRemoval) } catch { authorityFailed = true }
            do {
                try await keys.delete()
                result = .deleted
            } catch { result = .unavailable }
        }
        await reload()
        if authorityFailed { phase = .blocked(.storeError) }
        return result
    }
    func offerKeyToPhone() async -> KeyOfferResult {
        guard let keys, let root, root.preferences.isAuthority, !root.isPhone,
            let pairing = root.pairings.main?.deviceID, let current = try? await target(), current.device == pairing
        else { return .unavailable }
        let payload: String
        do {
            let value = try await keys.offerValue()
            let body: [String: Any] = [
                "offerID": UUID().uuidString.lowercased(),
                "senderName": String((Host.current().localizedName ?? "Mac").prefix(128)),
                "key": value, "createdAtUtcMs": String(Int64(Date().timeIntervalSince1970 * 1000)),
            ]
            payload = String(
                data: try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]), encoding: .utf8)!
        } catch { return .unavailable }
        guard root.pairings.main?.deviceID == pairing else { return .unavailable }
        do {
            let reply: ProductReply
            if root.service.helperAvailable {
                reply = try await root.service.helperKeyOffer(payload, target: pairing)
            } else if root.mobileData.helperAvailable {
                reply = try await root.mobileData.helperKeyOffer(payload, target: pairing)
            } else {
                return .unavailable
            }
            let code = try reply.decode(HelperOfferCodeReply.self).code
            return code == "pending" ? .pending : .refused
        } catch { return .unavailable }
    }
    private struct HelperOfferCodeReply: Decodable { let code: String }
    func signInWithChatGPT() async throws -> URL {
        guard let planProvider else { throw HelperSignInFailure.storeError }
        return try await planProvider.signInWithChatGPT()
    }
    func cancelSignIn() { Task { await planProvider?.cancelSignIn() } }
    func signOutChatGPT() async -> HelperSignOutResult {
        let result: HelperSignOutResult
        var authorityFailed = false
        do {
            let workers = engine.inference.workers
            workers.beginCredentialChange()
            defer { workers.endCredentialChange() }
            cancelQuestion()
            do { try await store.authorityEvent(.signOut) } catch { authorityFailed = true }
            result = await planProvider?.signOutChatGPT() ?? .unconfirmed
        }
        await reload()
        if authorityFailed { phase = .blocked(.storeError) }
        return result
    }
    func acknowledgePlanNotice() { Task { try? await planProvider?.acknowledgePlanNotice() } }
    func open(
        screenID: String, trigger: String, errorCode: String? = nil, newConversation: Bool = false,
        conversationID: String? = nil
    ) async {
        guard phase != .collecting, phase != .working else {
            await reload()
            return
        }
        let opening = Opening(
            screenID: screenID, trigger: trigger, errorCode: errorCode, newConversation: newConversation,
            conversationID: conversationID)
        if consumer != nil || starting != nil {
            pendingOpen = opening
            await reload()
            return
        }
        pendingOpen = nil
        do { try await applyOpening(opening) } catch {
            phase = .blocked((error as? HelperRouteFailure)?.code ?? error as? HelperError ?? .unavailable)
        }
    }
    private func applyOpening(_ opening: Opening) async throws {
        if opening.conversationID != nil || opening.newConversation { try await discardAttachmentTurn() }
        if let conversationID = opening.conversationID {
            self.conversationID = conversationID
            lastSentAttachmentTurnID = nil
            question = nil
            preparedQuestion = nil
        }
        if opening.newConversation {
            self.conversationID = UUID().uuidString.lowercased()
            lastSentAttachmentTurnID = nil
            answer = .null
            answerMeta = nil
            proposals = []
            question = nil
            preparedQuestion = nil
            phase = .ready
        }
        invocation = HelperInvocation(
            screenID: opening.screenID, trigger: opening.trigger, errorCode: opening.errorCode,
            atUtcMs: String(Int64(Date().timeIntervalSince1970 * 1000)), target: try await target())
        if let saved = try await store.conversation(self.conversationID) {
            if saved["terminal"]["reason"].string == HelperHostedWebSearch.rejectionReason {
                answer = .null
                proposals = []
                answerMeta = saved["answerMeta"] == .null ? nil : saved["answerMeta"]
                partialAnswer = HelperHostedWebSearch.rejectionMessage
                failureDetail = .object([
                    "reason": .string(HelperHostedWebSearch.rejectionReason),
                    "code": saved["terminal"]["error"]["code"],
                ])
                phase = .blocked(.refused)
            } else if saved["answer"] != .null {
                answer = saved["answer"]
                answerMeta = saved["answerMeta"] == .null ? nil : saved["answerMeta"]
                phase = .answered
            }
        }
        try? await refreshModels(force: false)
    }
    func noteUserAction(_ stableID: String) {
        backend.noteAction(stableID, at: Int64(Date().timeIntervalSince1970 * 1000))
    }
    private func makeQuestion() async throws -> HelperQuestion {
        guard let invocation, HelperQuestion.purposes.contains(purpose) else { throw HelperError.invalid }
        let defaults = await store.setting("defaultModelEffort")
        let cap = await store.setting("perQuestionCap").string ?? "0"
        return HelperQuestion(
            conversationID: conversationID, purpose: purpose, text: draft,
            model: selectedModel ?? defaults["model"].string!, effort: selectedEffort ?? defaults["effort"].string!,
            invocation: invocation, capNanoUSD: questionCap ?? cap, excludedContext: excludedContext.sorted(),
            attachmentIDs: attachments.map(\.id))
    }
    func startAttachmentTurn() async throws {
        try await discardAttachmentTurn()
        question = nil
        preparedQuestion = nil
    }
    private func resetAttachmentTurn() {
        attachmentTurnID = UUID().uuidString.lowercased()
        attachments = []
    }
    private func discardAttachmentTurn() async throws {
        if attachmentTurnID != lastSentAttachmentTurnID, !attachments.isEmpty, let attachmentStore {
            try await attachmentStore.deleteTurn(conversationID: conversationID, turnID: attachmentTurnID)
        }
        resetAttachmentTurn()
    }
    @discardableResult func addAttachment(fileURL: URL) async throws -> HelperAttachmentDescriptor {
        guard phase != .collecting, phase != .working, let attachmentStore else { throw HelperError.unavailable }
        if attachmentTurnID == lastSentAttachmentTurnID { resetAttachmentTurn() }
        let defaults = await store.setting("defaultModelEffort")
        try HelperAttachmentSupport.validate(model: selectedModel ?? defaults["model"].string ?? "")
        let addition = try await attachmentStore.addFile(
            fileURL, conversationID: conversationID, turnID: attachmentTurnID,
            redactor: HelperRedactor(correspondence: try await store.correspondence(conversationID), source: "맥"))
        do { try await store.saveCorrespondence(conversationID, map: addition.redactor.correspondence) } catch {
            try? await attachmentStore.remove(conversationID: conversationID, attachmentID: addition.attachment.id)
            throw error
        }
        attachments.append(addition.attachment)
        question = nil
        preparedQuestion = nil
        return addition.attachment
    }
    @discardableResult func addAttachment(imageData: Data, name: String = "pasted-image.png") async throws
        -> HelperAttachmentDescriptor
    {
        guard phase != .collecting, phase != .working, let attachmentStore else { throw HelperError.unavailable }
        if attachmentTurnID == lastSentAttachmentTurnID { resetAttachmentTurn() }
        let defaults = await store.setting("defaultModelEffort")
        try HelperAttachmentSupport.validate(model: selectedModel ?? defaults["model"].string ?? "")
        let addition = try await attachmentStore.addImageBytes(
            imageData, name: name, conversationID: conversationID, turnID: attachmentTurnID)
        attachments.append(addition.attachment)
        question = nil
        preparedQuestion = nil
        return addition.attachment
    }
    func removeAttachment(_ id: String) async throws {
        guard phase != .collecting, phase != .working, let attachmentStore,
            attachments.contains(where: { $0.id == id })
        else { throw HelperAttachmentFailure.notFound }
        try await attachmentStore.remove(conversationID: conversationID, attachmentID: id)
        attachments.removeAll { $0.id == id }
        question = nil
        preparedQuestion = nil
    }
    func preparePreview() async {
        do {
            let q = try await makeQuestion()
            question = q
            preparedQuestion = q
            preview = try await engine.preview(q)
        } catch { phase = .blocked((error as? HelperRouteFailure)?.code ?? error as? HelperError ?? .unavailable) }
    }
    func send(reusingQuestion: Bool = false) async { await enqueue(reusingQuestion ? .longer : .send) }
    private func enqueue(_ intent: SendIntent) async {
        if let starting {
            await starting.value
            return
        }
        let registration: HelperInferenceWorkers.Work
        do { registration = try engine.inference.workers.register() } catch {
            phase = .blocked(.cancelled)
            return
        }
        let work = Task { [weak self] in
            defer { registration.finish() }
            guard let self else { return }
            defer { starting = nil }
            if consumer != nil { await withCheckedContinuation { startWaiter = $0 } }
            do {
                try Task.checkCancellation()
                if let opening = pendingOpen {
                    pendingOpen = nil
                    try await applyOpening(opening)
                }
                try Task.checkCancellation()
                switch intent {
                case .retry:
                    question = nil
                    preparedQuestion = nil
                case .followup(let text):
                    if attachmentTurnID == lastSentAttachmentTurnID { resetAttachmentTurn() }
                    draft = text
                    question = nil
                    preparedQuestion = nil
                default: break
                }
                let candidate = try await makeQuestion()
                try Task.checkCancellation()
                let reuse: Bool
                if case .longer = intent { reuse = true } else { reuse = false }
                let q: HelperQuestion
                if reuse, let previous = question, previous.purpose == candidate.purpose {
                    q = previous
                } else if let prepared = preparedQuestion, prepared.conversationID == candidate.conversationID,
                    prepared.purpose == candidate.purpose, prepared.text == candidate.text,
                    prepared.model == candidate.model, prepared.effort == candidate.effort,
                    prepared.excludedContext == candidate.excludedContext, prepared.capNanoUSD == candidate.capNanoUSD,
                    prepared.invocation == candidate.invocation, prepared.attachmentIDs == candidate.attachmentIDs
                {
                    q = prepared
                } else {
                    q = candidate
                }
                if !reuse { lastSentAttachmentTurnID = attachmentTurnID }
                question = q
                preparedQuestion = nil
                phase = .collecting
                checks = []
                readResults = []
                partialAnswer = ""
                answer = .null
                answerMeta = nil
                retrying = nil
                repairing = false
                failureDetail = nil
                proposals = []
                operations = []
                runSteps = []
                currentRunState = nil
                currentRunEndReason = nil
                spendNanoUSD = "0"
                reservedNanoUSD = "0"
                let events = try await engine.ask(
                    q, longerAnswer: reuse,
                    onDeferredEvent: { [weak self] event in
                        await self?.consumeDeferred(event, for: q)
                    })
                consumer = Task { [weak self] in
                    for await event in events {
                        guard let self else { return }
                        consume(event)
                    }
                    await self?.reload()
                    self?.consumer = nil
                    let waiter = self?.startWaiter
                    self?.startWaiter = nil
                    waiter?.resume()
                }
            } catch {
                phase = .blocked(
                    error is CancellationError
                        ? .cancelled : ((error as? HelperRouteFailure)?.code ?? error as? HelperError ?? .unavailable))
            }
        }
        starting = work
        registration.attach { work.cancel() }
        await work.value
    }
    private func cancelQuestion() {
        starting?.cancel()
        let waiter = startWaiter
        startWaiter = nil
        waiter?.resume()
        if let question { Task { await engine.cancel(questionID: question.id) } }
    }
    @discardableResult func stop() -> Task<Void, Never> {
        starting?.cancel()
        let waiter = startWaiter
        startWaiter = nil
        waiter?.resume()
        return Task {
            do { try await store.authorityEvent(.stop) } catch { phase = .blocked(.storeError) }
            cancelQuestion()
            await reload()
        }
    }
    func longerAnswer() async { await enqueue(.longer) }
    func longerEstimate() async throws -> HelperJSON {
        guard let question else { return .object(["available": .bool(false), "nanoUSD": .string("0")]) }
        return try await engine.longerEstimate(questionID: question.id)
    }
    func sampleCost(modelID: String, output: Int64 = 7000) async throws -> HelperJSON {
        let model = try await catalog.model(modelID)
        return try await store.sampleCost(model: model, output: output)
    }
    func displayText(_ text: String) async throws -> String {
        HelperRedactor(correspondence: try await store.correspondence(conversationID)).display(text)
    }
    func retry() async { await enqueue(.retry) }
    func followup(_ text: String) async { await enqueue(.followup(text)) }
    func chooseUserAnswer(_ choice: String) async throws {
        guard answer["ask_user"]["choices"].array?.contains(.string(choice)) == true else { throw HelperError.invalid }
        purpose = "followup"
        await followup(choice)
    }
    func review(_ proposalID: String) async throws -> HelperJSON {
        let p = try await engine.proposal(proposalID)
        let current: HelperJSON
        if p.change.target.installation == store.installationID, let expected = p.expected {
            current = try HelperJSON.from(backend.snapshot(group: expected.groupID, target: p.change.target))
        } else {
            current = try p.expected.map(HelperJSON.from) ?? .null
        }
        return .object([
            "proposalID": .string(proposalID), "device": try HelperJSON.from(p.change.target), "current": current,
            "proposed": p.change.value, "actionID": .string(p.change.actionID), "reason": .string(p.reason),
        ])
    }
    func apply(_ proposalID: String) async throws -> OperationReceipt {
        let receipt = try await engine.apply(proposalID, intent: .manual)
        operationChanged(receipt)
        await reload()
        return receipt
    }
    func reviewUndo(_ id: String) async throws -> SettingBundle { try await sync.reviewUndo(id) }
    func retryOperation(_ id: String) async throws -> OperationReceipt {
        let receipt = try await sync.retryOperation(id)
        operationChanged(receipt)
        return receipt
    }
    func undo(_ operationID: String, reviewedCurrent: SettingBundle) async throws -> OperationReceipt {
        let receipt = try await engine.revert(operationID, expectedCurrent: reviewedCurrent)
        operationChanged(receipt)
        await reload()
        return receipt
    }
    func undoQuestionChanges() async throws -> HelperQuestionUndoResult {
        guard let questionID = await displayedQuestionID(), let run = await store.runForQuestion(questionID) else {
            throw HelperError.notFound
        }
        let changes = await store.changeSnapshot()
        let steps = project(run: run, changes: changes.byID)
        var items = [HelperQuestionUndoItem]()
        for operationID in HelperRunStep.undoableOperationIDs(steps) {
            do {
                let current = try await sync.reviewUndo(operationID)
                let receipt = try await engine.revert(operationID, expectedCurrent: current)
                operationChanged(receipt)
                items.append(.init(operationID: operationID, outcome: .reverted, receipt: receipt, errorCode: nil))
            } catch {
                items.append(
                    .init(
                        operationID: operationID, outcome: .failed, receipt: .null,
                        errorCode: (error as? HelperError)?.rawValue ?? HelperError.unavailable.rawValue))
            }
        }
        await reload()
        return .init(questionID: questionID, items: items)
    }
    func observeOperation(_ id: String) async {
        let end = Date().addingTimeInterval(30)
        repeat {
            do {
                let receipt = try await sync.refreshOperation(id)
                operationChanged(receipt)
                if !["accepted", "prepared", "applying"].contains(receipt["state"].string ?? "") { break }
            } catch { break }
            do { try await Task.sleep(for: .seconds(1)) } catch { break }
        } while Date() < end
        await reload()
    }
    func editSetting(_ name: String, value: HelperJSON) async throws {
        try await store.editSetting(name, value: value)
        _ = await sync.exchange()
        await reload()
    }
    func chooseModel(model: String, effort: String, account: HelperBilling?) async throws {
        try await store.setDefaultModel(model: model, effort: effort, account: account)
        _ = await sync.exchange()
        await reload()
    }
    func models(for account: HelperBilling) async throws -> [HelperJSON] { try await catalog.models(for: account) }
    func displayModels(for account: HelperBilling) async throws -> [HelperJSON] {
        try await catalog.displayModels(for: account)
    }
    func notOffered(for account: HelperBilling) -> [HelperJSON] {
        catalogState["notOffered"][account.rawValue].array ?? []
    }
    func selectMode(_ mode: HelperEffectiveMode) async throws {
        do { try await store.selectMode(mode) } catch {
            await reload()
            throw error
        }
        await engine.authorityChanged()
        if mode != .fullAuthority { _ = await sync.exchange() }
        await reload()
    }
    func acknowledgeAuthorityReset() async {
        await store.acknowledgeAuthorityReset()
        await reload()
    }
    func setShellEnabled(_ enabled: Bool) async throws {
        try await store.setShellEnabled(enabled)
        await engine.authorityChanged()
        await reload()
    }
    func setApprovalMode(_ mode: HelperApprovalMode) async throws {
        try await store.setApprovalMode(mode)
        await engine.authorityChanged()
        await reload()
    }
    func setJudge(model: String?, effort: String?) async throws {
        if let model {
            let value = try await catalog.model(model)
            if let effort, !value.efforts.contains(effort) { throw HelperError.modelUnavailable }
        }
        try await store.setJudge(model: model, effort: effort)
        await engine.authorityChanged()
        await reload()
    }
    func approveShell(_ id: String, remember: Bool = false) async -> Bool {
        let value = await engine.approveShell(id, remember: remember)
        await reload()
        return value
    }
    func declineShell(_ id: String) async -> Bool {
        let value = await engine.declineShell(id)
        await reload()
        return value
    }
    func continueRun(_ id: String) async -> Bool {
        let value = await engine.continueRun(id)
        await reload()
        return value
    }
    func revokeStandingGrant(_ id: String) async throws {
        try await store.revokeStandingGrant(id)
        await engine.authorityChanged()
        await reload()
    }
    func revokeAllStandingGrants() async throws {
        try await store.revokeAllStandingGrants()
        await engine.authorityChanged()
        await reload()
    }
    func retryPlan() async {
        await engine.retryPlan()
        await reload()
    }
    func refreshModels(force: Bool = true) async throws {
        catalogRefreshing = true
        catalogRefreshError = nil
        defer { catalogRefreshing = false }
        do { try await catalog.refresh(force: force) } catch {
            await reload()
            catalogRefreshError = (error as? HelperError) ?? (error is CancellationError ? .cancelled : .offline)
            throw error
        }
        await reload()
    }
    func acceptPrices(_ id: String) async throws {
        try await catalog.accept(id)
        await reload()
    }
    func reconnected() async {
        _ = await sync.exchange()
        await reload()
    }
    private func reconcilePairing() async {
        do { try await engine.pairingChanged(target().peerBinding) } catch {
            phase = .blocked(error as? HelperError ?? .unavailable)
        }
    }
    func recoverAfterWake() async {
        try? await actions.reconcileWatches()
        await reload()
    }
    func acknowledgeNotification(_ operationID: String) {
        notificationChanges.removeAll { $0["operationID"].string == operationID }
    }
    static func repairing(after event: HelperEvent, was: Bool) -> Bool {
        switch event.kind {
        case .retrying:
            return event.value["reason"].string == "modelRepair" ? true : (event.value["route"] != .null ? false : was)
        case .collecting, .checking, .answer, .error, .stopped: return false
        default: return was
        }
    }
    func consume(_ event: HelperEvent) {
        if event.kind != .retrying { retrying = nil }
        repairing = Self.repairing(after: event, was: repairing)
        switch event.kind {
        case .collecting: phase = .collecting
        case .checking:
            phase = .working
            if let s = event.value.string { checks.append(s) }
        case .preview: preview = event.value
        case .cost:
            spendNanoUSD = event.value["spentNanoUSD"].string ?? spendNanoUSD
            reservedNanoUSD = event.value["reservedNanoUSD"].string ?? reservedNanoUSD
            costCertainty = event.value["certainty"].string ?? "reserved"
        case .retrying:
            retrying = event.value
            if event.value["route"] != .null { partialAnswer = "" }
            Task { await refreshCredentials() }
        case .answerMeta: answerMeta = event.value
        case .answer:
            answer = event.value
            phase = .answered
        case .proposal: if let p = try? event.value.decoded(HelperProposal.self) { proposals.append(p) }
        case .operation: operationChanged(event.value)
        case .error:
            failureDetail = event.value == .null ? nil : event.value
            if let error = event.error { phase = .blocked(error) }
        case .stopped: if phase == .collecting || phase == .working { phase = .ready }
        case .partial: partialAnswer = event.value.string ?? ""
        case .readResult: readResults.append(event.value)
        case .text: break
        }
    }
    private func consumeDeferred(_ event: HelperEvent, for q: HelperQuestion) {
        guard question?.id == q.id, conversationID == q.conversationID, pendingOpen == nil else { return }
        consume(event)
    }
    private func operationChanged(_ receipt: HelperJSON) {
        operations.removeAll { $0["operationID"] == receipt["operationID"] }
        operations.append(receipt)
        if receipt["actionID"].string?.hasPrefix("phone.") == true { notificationChanges.append(receipt) }
        Task { await reload() }
    }
    func refreshBudget(fromPeerNotification: Bool = false) async {
        let peer = await peerState()
        let summary = await store.spendSummary(peerConnected: peer.connected, peerSupportsSync: peer.supportsSync)
        if fromPeerNotification && summary == budgetSummary { return }
        budgetSummary = summary
        await refreshCredentials()
    }
    private func refreshCredentials() async {
        let defaults = await store.setting("defaultModelEffort")
        let cap = await store.setting("perQuestionCap").string ?? "0"
        let current =
            invocation
            ?? HelperInvocation(
                screenID: "helper.settings", trigger: "settings", atUtcMs: "0",
                target: HelperTarget(installation: store.installationID, device: "", peerBinding: ""))
        let q = HelperQuestion(
            conversationID: conversationID, purpose: purpose, text: draft,
            model: selectedModel ?? defaults["model"].string!, effort: selectedEffort ?? defaults["effort"].string!,
            invocation: current, capNanoUSD: questionCap ?? cap)
        credentials = await engine.credentials(q, shared: budgetSummary["budgetMode"].string == "shared")
        modelAccounts = await engine.inference.credentials.accounts()
        if MacPeerStatus.setHelperCredentials(await engine.inference.usableStatus()) {
            await root?.mobileData.resourceActivityChanged()
            await root?.service.helperTelemetryChanged()
        }
        switch credentials["apiKey"]["state"].string {
        case "available", "rejected": keyStatus = .available
        case "unreadable": keyStatus = .inaccessible
        default: keyStatus = .missing
        }
    }
    private func refreshAttachmentAvailability() async {
        guard !attachments.isEmpty else { return }
        let defaults = await store.setting("defaultModelEffort")
        let availability = HelperAttachmentSupport.availability(model: selectedModel ?? defaults["model"].string ?? "")
        attachments = attachments.map { $0.withAvailability(availability) }
    }
    private func displayedQuestionID() async -> String? {
        if let question { return question.id }
        return (try? await store.conversation(conversationID))?["questionID"].string
    }
    private func project(run: HelperRunRecord, changes: [String: HelperJSON]) -> [HelperRunStep] {
        run.operations.map { operation in
            let replacement = changes[operation.operationID].map { row in
                row["receipt"] != .null ? row["receipt"] : actions.receipt(row)
            }
            return HelperRunStep(operation: operation, receipt: replacement)
        }
    }
    func reload() async {
        usageQuestions = await store.questionUsage()
        await refreshBudget()
        sharedSettings = await store.sharedSettings()
        usage = await store.entries()
        let changes = await store.changeSnapshot()
        if journal != changes.rows { journal = changes.rows }
        catalogState = (try? await catalog.state()) ?? .null
        catalogLastRefreshedAtUtcMs = catalogState["lastRefreshedAtUtcMs"].string
        catalogRefreshError = (catalogState["error"].string ?? catalogState["planError"].string).flatMap(
            HelperError.init(rawValue:))
        defaultModelSelection = await store.defaultModelSelection()
        localAuthority = await store.localAuthority()
        standingGrants = await store.standingGrants()
        pendingShellApproval = await engine.pendingShellApproval()
        judgeReviewInProgress = await engine.judgeReviewInProgress()
        pendingRunAllowance = await engine.pendingRunAllowance()
        if let questionID = await displayedQuestionID(), let run = await store.runForQuestion(questionID) {
            currentRunState = run.state.rawValue
            currentRunEndReason = run.endReason
            var steps = project(run: run, changes: changes.byID)
            if run.state == .waitingApproval {
                let card = pendingShellApproval
                steps.append(
                    .init(
                        id: card?.id ?? run.runID + ":approval", kind: .shell, state: .waitingApproval,
                        classification: card?.classification.rawValue))
            }
            if let card = pendingRunAllowance, card.runID == run.runID {
                steps.append(.init(id: card.id, kind: card.kind, state: .waitingAllowance))
            }
            runSteps = steps
        } else {
            currentRunState = nil
            currentRunEndReason = nil
            runSteps = []
        }
        for index in operations.indices {
            if let id = operations[index]["operationID"].string, let row = changes.byID[id] {
                operations[index] = row["receipt"] != .null ? row["receipt"] : actions.receipt(row)
            }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        if let month = calendar.dateInterval(of: .month, for: Date()) {
            monthReopensAtUtcMs = String(Int64(month.end.timeIntervalSince1970 * 1000))
        }
        if let digest = try? await sync.dirty(), MacPeerStatus.setHelperDirty(digest) {
            await root?.mobileData.resourceActivityChanged()
            await root?.service.helperTelemetryChanged()
        }
        await refreshAttachmentAvailability()
    }
}
