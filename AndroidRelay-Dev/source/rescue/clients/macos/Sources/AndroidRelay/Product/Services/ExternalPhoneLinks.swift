import AndroidRelayCore
import Foundation

@MainActor final class ExternalPhoneLinks: ObservableObject {
    struct Dial: Equatable {
        let number: String
        let device: String?
        let generation: UUID
    }
    @Published private(set) var pendingDial: Dial?
    struct Message: Equatable {
        let number: String
        let body: String
        let device: String?
    }
    @Published private(set) var pendingMessage: Message?
    private let model: ProductPhoneModel
    private let identity: () -> String?
    private let presentDial: (String) -> Void
    private let presentMessage: () -> Void
    private var generation = UUID()

    init(
        model: ProductPhoneModel, identity: @escaping () -> String?,
        presentDial: @escaping (String) -> Void, presentMessage: @escaping () -> Void
    ) {
        self.model = model
        self.identity = identity
        self.presentDial = presentDial
        self.presentMessage = presentMessage
    }

    @discardableResult func route(_ url: URL) -> Bool {
        let quick = PhoneURLRoute.parse(url)?.kind == .quick
        let destination = ShellURLDestination.parse(url)
        guard quick || destination?.section == .calls || destination?.section == .messages else { return false }
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let number =
            quick ? parts?.queryItems?.first(where: { $0.name == "number" })?.value ?? "" : destination?.number ?? ""
        let message = destination?.section == .messages
        guard quick || !number.isEmpty || (message && parts?.queryItems?.contains(where: { $0.name == "body" }) == true)
        else { return false }
        guard number.isEmpty || PhoneRecipient.validated(number, forMessage: message) != nil else { return true }
        if message {
            let bodies = parts?.queryItems?.filter { $0.name == "body" } ?? []
            guard bodies.count <= 1, (bodies.first?.value?.utf16.count ?? 0) <= 10_000 else { return true }
            pendingMessage = Message(number: number, body: bodies.first?.value ?? "", device: identity())
            applyMessagePrefill()
            presentMessage()
        } else {
            pendingDial = Dial(number: number, device: identity(), generation: generation)
            model.dialNumber = number
            presentDial(number)
        }
        return true
    }

    func applyMessagePrefill(replacingDraft: Bool = false) {
        guard let pending = pendingMessage, pending.device == identity(),
            replacingDraft || !model.hasDraft(for: model.newMessageDraftKey)
        else { return }
        if replacingDraft { model.newMessageAttachments.reset() }
        model.beginMessage(to: pending.number)
        model.newMessageRecipient = pending.number
        model.newMessageDraft = pending.body
        pendingMessage = nil
    }

    @discardableResult func confirmDial(_ intent: Dial, editedNumber: String? = nil) async -> Bool {
        guard pendingDial == intent, intent.generation == generation,
            let device = intent.device, identity() == device
        else { return false }
        let number = editedNumber ?? intent.number
        guard PhoneRecipient.validated(number, forMessage: false) != nil else { return false }
        pendingDial = nil
        await model.dial(number: number)
        return true
    }

    func deviceChanged() {
        generation = UUID()
        pendingDial = nil
        pendingMessage = nil
        model.dialNumber = ""
    }

    func discardPendingDial() {
        guard pendingDial != nil else { return }
        pendingDial = nil
    }

    func discardPendingMessage() { pendingMessage = nil }
}
