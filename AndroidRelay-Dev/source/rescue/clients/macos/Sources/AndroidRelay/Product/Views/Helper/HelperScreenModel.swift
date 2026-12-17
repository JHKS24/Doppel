import AndroidRelayCore
import Foundation
import SwiftUI

enum HelperApplyChoice: String, Sendable, CaseIterable { case proposeOnly, autoApply, fullAuthority }

enum HelperDevice: String, Sendable { case mac, phone }

enum HelperPurpose: String, Sendable, CaseIterable {
    case whyNot, tidyLogs, checkSettings, free
    static let quick: [HelperPurpose] = [.whyNot, .tidyLogs, .checkSettings]
}

enum HelperEffort: String, Sendable, CaseIterable, Identifiable {
    case low, medium, high, xhigh, max
    var id: String { rawValue }
}

enum HelperLogRange: String, Sendable, CaseIterable { case thirtyMinutes, twoHours, today }

enum HelperProviderPage: Sendable { case usage, keys, billing, limits, limitsGuide, chatgptUsage }

enum HelperRoute: String, Sendable, CaseIterable { case chatgptPlan, apiKey }

enum HelperSignInProblem: Equatable, Sendable { case cancelled, denied, timedOut, failed, offline }

struct HelperScreenPlan: Equatable, Sendable {
    enum Sign: Equatable, Sendable {
        case signedOut
        case signingIn
        case signedIn
        case signInRequired
        case scopeMissing
    }
    var sign: Sign = .signedOut
    var email: String?
    var paused = false
    var notEligible = false
    var problem: HelperSignInProblem?
    var signOutUnconfirmed = false

    var signedIn: Bool { sign == .signedIn }
}

struct HelperFallback: Equatable, Sendable {
    let from: HelperRoute
    let to: HelperRoute
    let reason: String
}

enum HelperBudgetMode: Sendable { case shared, offline, peerOutdated }

struct HelperModelOption: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let shortName: String
    let costPerQuestion: Decimal?
    let isPrevious: Bool
    var inputPerMillion: Decimal? = nil
    var outputPerMillion: Decimal? = nil
    var badge: Badge? = nil
    var shutdownAt: Date? = nil
    var successorName: String? = nil
    var planOnly = false
    var onPlan = false

    enum Badge: Sendable { case recommended, new }
}

struct HelperAccountModels: Identifiable, Equatable, Sendable {
    let route: HelperRoute
    let problem: String?
    let models: [HelperModelOption]
    var unoffered: [HelperUnofferedModel] = []
    var id: HelperRoute { route }
}

struct HelperUnofferedModel: Identifiable, Equatable, Sendable {
    enum Reason: Sendable, Equatable {
        case notOpenForKey
        case priceUnknown
        case docsUnreadable
    }
    enum Limit: Sendable, Equatable { case context, maxInput, maxOutput }
    let id: String
    let name: String
    let reason: Reason
    var unknownLimits: [Limit] = []
}

enum HelperEffortSource: Sendable, Equatable { case page, guide, none }

struct HelperPriceChange: Identifiable, Equatable, Sendable {
    enum Kind: Sendable { case input, cachedInput, output }
    struct Line: Equatable, Sendable {
        let kind: Kind
        let old: Decimal
        let new: Decimal
    }
    let id: String
    let modelName: String
    let lines: [Line]
}

struct HelperEffortOption: Identifiable, Equatable, Sendable {
    let effort: HelperEffort
    let costPerQuestion: Decimal?
    var id: String { effort.rawValue }
}

struct HelperContextChip: Identifiable, Equatable, Sendable {
    enum Kind: Sendable { case screen, logs, error }
    let id: String
    let kind: Kind
    let text: String
}

struct HelperAttachmentItem: Identifiable, Equatable, Sendable {
    enum Kind: Sendable { case image, text, file }
    enum Masking: Sendable { case masked, imageAsIs, fileAsIs }
    struct Blocked: Equatable, Sendable {
        let code: String
        let reason: String
    }
    let id: String
    let name: String
    let kind: Kind
    let sourceBytes: Int
    let preparedBytes: Int
    let pixelWidth: Int?
    let pixelHeight: Int?
    let thumbnail: Data?
    let excerpt: String?
    let masking: Masking
    let blocked: Blocked?
}

struct HelperImageSource: Sendable {
    let name: String
    let load: @Sendable () async throws -> Data
}

struct HelperAttachmentProblem: Equatable, Sendable {
    let name: String?
    let code: String
    let reason: String
}

struct HelperMaskedText: Equatable, Sendable {
    enum Part: Equatable, Sendable { case text(String), masked(String) }
    let parts: [Part]
    init(_ parts: [Part]) { self.parts = parts }
    init(plain: String) { parts = [.text(plain)] }

    static func parse(_ value: String) -> HelperMaskedText {
        var parts: [Part] = []
        var rest = Substring(value)
        var text = ""
        while let open = rest.firstIndex(of: "["), let close = rest[open...].firstIndex(of: "]") {
            text += rest[..<open]
            var inner = rest[rest.index(after: open)..<close]
            if inner.hasPrefix("맥:") || inner.hasPrefix("폰:") { inner = inner.dropFirst(2) }
            let kind =
                inner == "비밀값 지움"
                ? String(inner)
                : String(inner.reversed().drop(while: \.isNumber).reversed()).trimmingCharacters(in: .whitespaces)
            if !kind.isEmpty, kind != String(inner) || inner == "비밀값 지움", !kind.contains("[") {
                if !text.isEmpty {
                    parts.append(.text(text))
                    text = ""
                }
                parts.append(.masked(HelperWords.maskKind(kind)))
            } else {
                text += rest[open...close]
            }
            rest = rest[rest.index(after: close)...]
        }
        text += rest
        if !text.isEmpty { parts.append(.text(text)) }
        return HelperMaskedText(parts)
    }
}

enum HelperOrigin: Equatable, Sendable {
    case mainWindow, settings, menuBar, mirror, shortcut
    case problem(String)
}

enum HelperStepKind: Equatable, Sendable {
    case collecting
    case readLogs(HelperDevice, HelperLogRange)
    case peerState(HelperDevice)
    case settings
    case check(String)
    case readingMore
    case waitingRetry
    case repairing
    case switching(HelperRoute)
    case writing
}

struct HelperStep: Identifiable, Equatable, Sendable {
    enum State: Sendable { case running, done, failed }
    let id: String
    let kind: HelperStepKind
    let state: State
}

struct HelperProgress: Equatable, Sendable {
    var steps: [HelperStep]
    var spentSoFar: Decimal
    var route: HelperRoute = .apiKey
}

enum HelperVerdict: String, Sendable { case found, likely, unclear, notAProblem }
enum HelperLikelihood: String, Sendable { case high, medium, low }
enum HelperSystemPage: String, Sendable { case battery, appPermissions, appSettings }

struct HelperEvidenceLine: Identifiable, Equatable, Sendable {
    let id: String
    let time: String
    let text: HelperMaskedText
}

struct HelperCause: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let likelihood: HelperLikelihood
    let evidence: [HelperEvidenceLine]
}

struct HelperUserStep: Identifiable, Equatable, Sendable {
    let id: String
    let text: String
    let systemPage: HelperSystemPage?
}

struct HelperSimilarCase: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
}

struct HelperWebSourceItem: Identifiable, Equatable, Sendable {
    let url: URL
    let title: String
    let host: String
    var id: String { url.absoluteString }
}

struct HelperChangePreview: Equatable, Sendable {
    let question: String
    let current: String
    let next: String
    let impact: String
    let actionTitle: String
}

enum HelperVerification: Equatable, Sendable { case checking, resolved, notYet }

struct HelperAppliedResult: Equatable, Sendable {
    let operationID: String
    let title: String
    let at: Date
    let detail: String?
    let canUndo: Bool
    var verification: HelperVerification?
}

enum HelperApplyProblem: Sendable {
    case conflict
    case unavailable
    case wrongPeer
    case unsupported
    case cooldown
    case userUndone
    case autoSlotsExhausted
    case notFound
    case failed
    case unknown
}

struct HelperProposalItem: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        case ready
        case applying
        case applied(HelperAppliedResult)
        case autoApplied(HelperAppliedResult)
        case undone(at: Date)
        case failed(HelperApplyProblem)
        case notAllowed(HelperApplyProblem)
    }
    let id: String
    let title: String
    let device: HelperDevice
    let impact: String
    let change: HelperChangePreview
    var state: State
}

struct HelperAnswer: Equatable, Sendable {
    var verdict: HelperVerdict
    var summary: String
    var scopeNote: String?
    var causes: [HelperCause]
    var userSteps: [HelperUserStep]
    var proposals: [HelperProposalItem]
    var logDigest: String?
    var askBack: String?
    var interruption: HelperInterruption?
    var modelName: String
    var effort: HelperEffort
    var effortFallback: HelperEffortFallback? = nil
    var cost: Decimal
    var costSettled: Bool
    var route: HelperRoute = .apiKey
    var fallback: HelperFallback? = nil
    var similarCases: [HelperSimilarCase] = []
    var webSources: [HelperWebSourceItem] = []
}

enum HelperInterruption: Equatable, Sendable {
    case outputLimit(longerCost: Decimal?)
    case refused
    case cutOff
}

struct HelperEffortFallback: Equatable, Sendable {
    let asked: HelperEffort
    let sent: HelperEffort?
}

enum HelperFailure: Equatable, Sendable {
    case offline
    case keyRejected
    case keyUnreadable
    case forbidden
    case creditExhausted
    case providerLimit
    case rateLimited(retryAt: Date?)
    case providerError
    case redirected
    case requestInvalid
    case inputTooLarge
    case answerTooLarge
    case priceUnknown
    case modelUnavailable
    case unsupportedEffort
    case deadline
    case busy
    case storeProblem
    case perQuestionCap(Decimal)
    case perQuestionCapReached(Decimal, spent: Decimal)
    case monthRemaining(Decimal)
    case invalidAnswer
    case replyUnreadable
    case appProblem
    case stopped
    case credentialRequired
    case planUsageLimit
    case planNotEligible
    case planSignInRequired
    case planScopeMissing
    case planAuthorizationInvalid
    case other(String)
}

enum HelperTurnBody: Equatable, Sendable {
    case working(HelperProgress)
    case answer(HelperAnswer)
    case failed(HelperFailure)
}

struct HelperTurn: Identifiable, Equatable, Sendable {
    let id: String
    let question: String
    var body: HelperTurnBody
    var attachments: [HelperAttachmentItem] = []
    var run: HelperRunView? = nil
}

enum HelperBlock: Equatable, Sendable {
    case credentialRequired
    case keyUnreadable
    case monthlyLimit(limit: Decimal, reopensAt: Date)
    case planUsageLimit
    case planSignInRequired
    case planScopeMissing
    case planNotEligible
}

struct HelperPreviewSection: Identifiable, Equatable, Sendable {
    enum Body: Equatable, Sendable {
        case text(HelperMaskedText)
        case lines([HelperEvidenceLine])
        case values([HelperPreviewValue])
        case attachments([HelperAttachmentItem])
    }
    let id: String
    let title: String
    let body: Body
}

struct HelperPreviewValue: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let value: HelperMaskedText
}

struct HelperMaskedCount: Equatable, Sendable {
    let kind: String
    let count: Int
}

struct HelperPreview: Equatable, Sendable {
    var estimatedTokens: Int
    var maxCost: Decimal
    var masked: [HelperMaskedCount]
    var sections: [HelperPreviewSection]
    var sent: Bool
}

enum HelperKeyStatus: Equatable, Sendable {
    case none
    case checking
    case saved(suffix: String, checkedAt: Date?)
    case rejected
    case unreadable
}

enum HelperKeySave: Equatable, Sendable { case checking, saved, rejected, failed }

enum HelperKeyNote: Equatable, Sendable {
    case offerAsked
    case offerNotSent
    case deleteFailed
}

struct HelperUsageRow: Identifiable, Equatable, Sendable {
    let id: String
    let at: Date
    let question: String
    let device: HelperDevice
    let modelName: String
    let effort: HelperEffort
    let cost: Decimal
    let settled: Bool
    var billing: HelperRoute = .apiKey
    let inputTokens: Int
    let cachedTokens: Int
    let outputTokens: Int
    var parts: [HelperUsagePart] = []
}

struct HelperJournalRow: Identifiable, Equatable, Sendable {
    enum Origin: Sendable { case asked, automatic }
    let id: String
    let at: Date
    let title: String
    let change: String?
    let device: HelperDevice
    let origin: Origin
    let canUndo: Bool
    let note: String?
}

struct HelperAllowRow: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let device: HelperDevice
    let automatic: Bool
}

struct HelperSettingsState: Equatable, Sendable {
    var key: HelperKeyStatus = .none
    var applyMode: HelperApplyChoice = .proposeOnly
    var logRange: HelperLogRange = .thirtyMinutes
    var monthlyLimit: Decimal = 100
    var perQuestionCap: Decimal = 1
    var monthSpent: Decimal = 0
    var monthPending: Decimal = 0
    var monthQuestions: Int = 0
    var monthQuestionsOnMac: Int = 0
    var monthResetsAt: Date?
    var budgetMode: HelperBudgetMode = .shared
    var appTotalSpent: Decimal = 0
    var credit: Decimal = 200
    var catalogFetchedAt: Date?
    var catalogFailed = false
    var catalogRefreshing = false

    var usedShare: Double {
        monthlyLimit > 0 ? NSDecimalNumber(decimal: (monthSpent + monthPending) / monthlyLimit).doubleValue : 1
    }

    var monthRemaining: Decimal?
    var planQuestions = 0
    var plan = HelperScreenPlan()
    var credentialOrder: HelperRoute = .chatgptPlan
    var nextRoute: HelperRoute?
    var webSearch = true

    var keySaved: Bool {
        if case .saved = key { return true }
        return false
    }

    var monthLeft: Decimal { max(0, monthRemaining ?? (monthlyLimit - monthSpent - monthPending)) }
}

@MainActor protocol HelperScreenActions: AnyObject {
    func opened(from origin: HelperOrigin)
    func ask(_ text: String, purpose: HelperPurpose)
    func stop()
    func newConversation()
    func removeChip(_ id: String)
    func addFiles(_ urls: [URL])
    func addImages(_ images: [HelperImageSource])
    func removeAttachment(_ id: String)
    func setApplyMode(_ mode: HelperApplyChoice)
    func chooseModel(_ id: String, account: HelperRoute)
    func setMenuShown(_ id: String, account: HelperRoute, shown: Bool)
    func chooseEffort(_ effort: HelperEffort)
    func preparePreview(for text: String)
    func showSentPreview(turnID: String)
    func apply(proposalID: String)
    func undo(operationID: String)
    func retry(turnID: String)
    func retryLonger(turnID: String)
    func openSystemPage(_ page: HelperSystemPage)
    func saveKey(_ key: String, sendToPhone: Bool)
    func deleteKey()
    func sendKeyToPhone()
    func refreshModels()
    func acceptPrices(_ id: String)
    func setLogRange(_ range: HelperLogRange)
    func setWebSearch(_ on: Bool)
    func setMonthlyLimit(_ value: Decimal)
    func setPerQuestionCap(_ value: Decimal)
    func openProvider(_ page: HelperProviderPage)
    func openWebSource(_ url: URL)
    func signInWithChatGPT()
    func cancelSignIn()
    func signOutChatGPT()
    func retryPlan()
    func setCredentialOrder(_ route: HelperRoute)
    func acknowledgePlanNotice()
    func acknowledgeAuthorityReset()
    func setShellEnabled(_ on: Bool)
    func setApprovalMode(_ approval: HelperAuthorityState.Approval)
    func setJudge(model: String?, effort: HelperEffort?)
    func approveCommand(_ id: String, remember: Bool)
    func declineCommand(_ id: String)
    func continueRun(_ id: String)
    func undoQuestion(turnID: String)
    func revokeGrant(_ id: String)
    func revokeAllGrants()
}

enum HelperSignInPlace: Sendable { case panel, settings }

@MainActor final class HelperScreenModel: ObservableObject {
    static let shared = HelperScreenModel()

    @Published var turns: [HelperTurn] = []
    @Published var block: HelperBlock?
    @Published var chips: [HelperContextChip] = []
    @Published var attachments: [HelperAttachmentItem] = []
    @Published var attachmentsAdding = 0
    @Published var attachmentProblem: HelperAttachmentProblem?
    var composerShown = false
    @Published var models: [HelperModelOption] = []
    @Published var selectedModelID: String?
    @Published var accounts: [HelperAccountModels] = []
    @Published var selectedAccount: HelperRoute?
    @Published var menuHidden: [HelperRoute: Set<String>] = [:]
    @Published var effort: HelperEffort = .medium
    @Published var efforts: [HelperEffortOption] = HelperEffort.allCases.map {
        HelperEffortOption(effort: $0, costPerQuestion: nil)
    }
    @Published var effortSource: HelperEffortSource = .page
    @Published var maxCost: Decimal?
    @Published var preview: HelperPreview?
    @Published var previewLoading = false
    @Published var settings = HelperSettingsState()
    @Published var usage: [HelperUsageRow] = []
    @Published var journal: [HelperJournalRow] = []
    @Published var allowlist: [HelperAllowRow] = []
    @Published var priceChanges: [HelperPriceChange] = []
    @Published var draft = ""
    @Published var settingsRoute: HelperSettingsRoute = .main
    @Published var planNoticePending = false
    var signInStartedFrom: HelperSignInPlace?
    @Published var keySave: HelperKeySave?
    @Published var keyNote: HelperKeyNote?
    @Published var authority = HelperAuthorityState()
    @Published var judgeChoices: [HelperJudgeChoice] = []
    @Published var grants: [HelperGrantRow] = []
    @Published var authorityProblem = false

    weak var actions: HelperScreenActions?

    var selectedModel: HelperModelOption? { models.first { $0.id == selectedModelID } }
    var selectedModelName: String? { selectedModel?.name ?? selectedModelID.map(HelperEngineMapping.modelName) }
    var selectedModelShortName: String? {
        selectedModel?.shortName ?? selectedModelID.map(HelperEngineMapping.shortModelName)
    }
    var selectedModelUnavailable: Bool { selectedModelID != nil && !models.isEmpty && selectedModel == nil }

    var checkedAccount: HelperRoute? {
        guard let id = selectedModelID else { return nil }
        if let selectedAccount { return selectedAccount }
        let order = settings.credentialOrder == .apiKey ? [HelperRoute.apiKey, .chatgptPlan] : [.chatgptPlan, .apiKey]
        return order.first { route in accounts.first { $0.route == route }?.models.contains { $0.id == id } == true }
    }

    var asksOnPlan: Bool { checkedAccount == .chatgptPlan || selectedModel?.planOnly == true }

    func menuModels(_ account: HelperAccountModels) -> [HelperModelOption] {
        let hidden = menuHidden[account.route] ?? []
        return account.models.filter { option in
            (option.id == selectedModelID && account.route == checkedAccount)
                || (!option.isPrevious && !hidden.contains(option.id))
        }
    }
    var isWorking: Bool {
        if case .working = turns.last?.body { return true }
        return false
    }
    var attachmentsHoldSending: Bool { attachmentsAdding > 0 || attachments.contains { $0.blocked != nil } }
    var canAttach: Bool { block == nil && !isWorking }
}
