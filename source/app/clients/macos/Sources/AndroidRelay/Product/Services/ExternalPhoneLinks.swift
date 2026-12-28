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
    enum RejectedMessage: Equatable { case number, body }
    @Published private(set) var rejectedMessage: RejectedMessage?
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
        if message {
            let validNumber = number.isEmpty || PhoneRecipient.validated(number) != nil
            let bodies = parts?.queryItems?.filter { $0.name == "body" } ?? []
            let validBody = bodies.count <= 1 && (bodies.first?.value?.utf16.count ?? 0) <= 10_000
            rejectedMessage = !validNumber ? .number : !validBody ? .body : nil
            if rejectedMessage == nil {
                pendingMessage = Message(number: number, body: bodies.first?.value ?? "", device: identity())
                applyMessagePrefill()
            } else {
                discardPendingMessage()
                if model.composeNumber == nil { model.beginMessage(to: model.newMessageRecipient) }
            }
            presentMessage()
        } else {
            pendingDial = number.isEmpty ? nil : Dial(number: number, device: identity(), generation: generation)
            presentDial(number)
        }
        return true
    }

    func needsRecipientChoice(_ number: String) -> Bool {
        guard !model.newMessageRecipient.isEmpty,
            model.recipientKey(number) != model.recipientKey(model.newMessageRecipient),
            model.hasDraft(for: model.newMessageDraftKey)
        else { return false }
        pendingMessage = Message(number: number, body: "", device: identity())
        return true
    }

    func applyMessagePrefill(replacingDraft: Bool = false) {
        guard let pending = pendingMessage, pending.device == identity(),
            replacingDraft || (model.messagePersistenceFailure == nil && !model.hasDraft(for: model.newMessageDraftKey))
        else { return }
        if replacingDraft {
            model.newMessageComposition.commit()
            model.newMessageAttachments.reset()
        }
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
        rejectedMessage = nil
        model.dialNumber = ""
    }

    func discardPendingDial() {
        guard pendingDial != nil else { return }
        pendingDial = nil
    }

    func discardPendingMessage() { pendingMessage = nil }
    func discardRejectedMessage() { if rejectedMessage != nil { rejectedMessage = nil } }
}
