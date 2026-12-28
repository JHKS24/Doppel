import AndroidRelayCore
import Combine
import Foundation

struct GuideStep: Identifiable, Equatable {
    enum State: Equatable {
        case pending, current, done
        case failed(String)
    }
    enum Accessory: Equatable {
        case copyValue(label: String, value: String)
        case entry(id: String, placeholder: String, submitTitle: String, secure: Bool, initial: String)
    }
    struct Action: Identifiable, Equatable {
        let id: String
        let title: String
        var prominent = false
        var enabled = true
    }
    let id: String
    let title: String
    let detail: String
    var state: State = .pending
    var accessories: [Accessory] = []
    var actions: [Action] = []
    var optional = false

    func spokenTitle(number: Int?) -> String {
        guard let number else { return title }
        return L10n.render("\(number)단계: \(title)")
    }

    static func resolve(_ steps: [GuideStep], completed: [Bool], problems: [String?]) -> [GuideStep] {
        let first = completed.firstIndex(of: false)
        return steps.enumerated().map { index, step in
            var step = step
            if index == first {
                step.state = problems[index].map(State.failed) ?? .current
            } else {
                step.state = completed[index] ? .done : .pending
            }
            return step
        }
    }
}

@MainActor final class GuideOverlayModel: ObservableObject {
    let id: String
    @Published var title: String
    @Published var summary: String
    @Published var note = ""
    @Published var steps: [GuideStep] = []
    @Published var isChecking = false
    @Published var isComplete = false
    var perform: (_ step: String, _ action: String) -> Void = { _, _ in }
    var submit: (_ step: String, _ entry: String, _ text: String) -> Task<Bool, Never>? = { _, _, _ in nil }
    init(id: String, title: String, summary: String) {
        self.id = id
        self.title = title
        self.summary = summary
    }
    var currentStep: GuideStep? { steps.first { $0.state != .done && $0.state != .pending } }
    var completedCount: Int { steps.filter { !$0.optional && $0.state == .done }.count }
    var requiredCount: Int { steps.filter { !$0.optional }.count }
    var numberedSteps: [(number: Int?, step: GuideStep)] {
        var number = 0
        return steps.map { step in
            if step.optional { return (nil, step) }
            number += 1
            return (number, step)
        }
    }
}

enum GuideAttention: Equatable, Sendable {
    case none
    case setupGap(String)
    case unhealthy(String)

    var problem: String? {
        switch self {
        case .none: nil
        case .setupGap(let problem), .unhealthy(let problem): problem
        }
    }
}

struct GuideAttentionFilter: Equatable {
    var threshold = 3
    var minimumCheckInterval: TimeInterval = 30
    private(set) var unhealthyChecks = 0
    private(set) var isNeeded = false
    private var lastCountedAt: TimeInterval?

    mutating func record(
        _ attention: GuideAttention, networkUp: Bool,
        at now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        switch attention {
        case .none:
            unhealthyChecks = 0
            lastCountedAt = nil
            isNeeded = false
        case .setupGap:
            unhealthyChecks = 0
            lastCountedAt = nil
            isNeeded = true
        case .unhealthy:
            guard networkUp else {
                unhealthyChecks = 0
                lastCountedAt = nil
                isNeeded = false
                return
            }
            if lastCountedAt == nil || now - lastCountedAt! >= minimumCheckInterval {
                unhealthyChecks += 1
                lastCountedAt = now
            }
            isNeeded = unhealthyChecks >= threshold
        }
    }
    var isConfirming: Bool { unhealthyChecks > 0 && !isNeeded }
}

@MainActor final class GuidePreferences: ObservableObject {
    static let enabledKey = "guides.enabled.v1"
    static let suppressedKey = "guides.suppressed.v1"
    @Published private(set) var enabled: Bool
    @Published private(set) var suppressed: Set<String>
    private let defaults: UserDefaults

    init(
        defaults: UserDefaults = UserDefaults(suiteName: RelayIdentity.current.scoped("local.androidrelay.product"))
            ?? .standard
    ) {
        self.defaults = defaults
        enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        suppressed = Set(defaults.stringArray(forKey: Self.suppressedKey) ?? [])
    }
    var guidesOn: Bool { enabled && suppressed.isEmpty }
    func setGuidesOn(_ on: Bool) {
        enabled = on
        if on { suppressed = [] }
        save()
    }
    func suppress(_ id: String) {
        suppressed.insert(id)
        save()
    }
    func allows(_ id: String) -> Bool { enabled && !suppressed.contains(id) }
    private func save() {
        defaults.set(enabled, forKey: Self.enabledKey)
        defaults.set(suppressed.sorted(), forKey: Self.suppressedKey)
    }
}

struct GuidePresentation: Equatable {
    private(set) var isVisible = false
    private(set) var isManual = false
    private var deferredForSession = false
    private var closed = false
    private var closedProblem: String?
    var allowsAutomaticChecks: Bool { !deferredForSession }

    mutating func evaluate(needed: Bool, problem: String?, allowed: Bool) {
        if closed, needed || problem == nil, closedProblem != problem { closed = false }
        if isVisible {
            if !isManual, !allowed || !needed { isVisible = false }
            return
        }
        isVisible = allowed && needed && !deferredForSession && !closed
    }
    mutating func openManually() {
        isVisible = true
        isManual = true
        closed = false
    }
    mutating func later() {
        deferredForSession = true
        hide()
    }
    mutating func close(problem: String?) {
        closed = true
        closedProblem = problem
        hide()
    }
    mutating func suppress() { hide() }
    private mutating func hide() {
        isVisible = false
        isManual = false
    }
}
