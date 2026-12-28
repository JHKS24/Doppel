import AndroidRelayCore
import AppKit
import Combine
import CryptoKit
import Foundation
import ImageIO

@MainActor protocol ImageClipboardTransport: AnyObject, Sendable {
    var status: ProductStatus? { get }
    var identityEpoch: Int { get }
    var activeTransport: ProductConnectionMode { get }
    func allows(_ feature: ProductFeature) -> Bool
    func request<T: Decodable & Sendable>(
        _ action: String, parameters: [String: String],
        feature: ProductFeature?, target: String?, as type: T.Type
    ) async throws -> T
}
extension ImageClipboardTransport {
    var identityEpoch: Int { 0 }
}
extension ProductService: ImageClipboardTransport {}

@MainActor
final class ImageClipboardController: ObservableObject {
    enum ValidationError: Error { case oversized }
    private enum Notice { case fresh, progress(LocalizedContent), shown }
    private var notice = Notice.fresh
    private(set) var messageRevision = 0
    private var sendingRevision: Int?
    @Published private(set) var message = "" {
        didSet {
            messageRevision &+= 1
            notice = .fresh
        }
    }
    func takeNotice() -> Bool {
        if case .shown = notice { return false }
        if case .fresh = notice { notice = .shown }
        return true
    }
    func progress(for line: String) -> LocalizedContent? {
        guard line == message, case .progress(let content) = notice else { return nil }
        return content
    }
    private func showProgress(_ value: LocalizedContent) {
        message = L10n.render(value)
        notice = .progress(value)
    }
    @Published private(set) var isSending = false
    @Published private(set) var clipboardDeliveryResult: ClipboardDeliveryResult?
    @Published private(set) var receiveFailure: ClipboardLocalRefusalReason?
    private var messageExpiry: Task<Void, Never>?
    private var task: Task<Void, Never>?
    private var statusChanges: AnyCancellable?
    private var applied = Set<String>()
    private var oneTimeImageOutcomes: [String: V2ClipboardOutcome] = [:]
    private var baselineEvents = Set<String>()
    @MainActor private final class ReceiveContext {
        var request: PasteboardReplacement.Request
        var manual: Bool
        init(request: PasteboardReplacement.Request, manual: Bool) {
            self.request = request
            self.manual = manual
        }
    }
    private var activeReceive: (event: String, generation: UUID, context: ReceiveContext, task: Task<Bool, Never>)?
    private var generation = UUID()
    private var sendGeneration = UUID()
    private var receiveBaselineDeviceID: String?
    private var receiveWasEnabled = false
    private var lastOfferRevision: Int64?
    private var rejectedImage: String?
    private lazy var sender: ClipboardImageSender = {
        let value = ClipboardImageSender(service: service)
        value.onProgress = { [weak self] percent in
            guard let self else { return }
            messageExpiry?.cancel()
            showProgress("이미지 보내는 중, \(percent)%")
            sendingRevision = messageRevision
        }
        return value
    }()
    func reset() {
        activeReceive?.task.cancel()
        activeReceive = nil
        automaticUpload = nil
        sendGeneration = UUID()
        generation = UUID()
        receiveBaselineDeviceID = nil
        receiveWasEnabled = false
        lastOfferRevision = nil
        rejectedImage = nil
        clipboardDeliveryResult = nil
        receiveFailure = nil
        let wasRunning = task != nil
        task?.cancel()
        task = nil
        message = ""
        messageExpiry?.cancel()
        if wasRunning { start() }
    }
    func resetSending() {
        sendGeneration = UUID()
        automaticUpload = nil
        clipboardDeliveryResult = nil
    }
    private let service: any ImageClipboardTransport
    private var automaticUpload: (observedAt: Date, target: ClipboardImageSendTarget, id: String)?
    private let isSendingEnabled: () -> Bool
    private let isReceivingEnabled: () -> Bool
    private var isAutomaticReceivingEnabled: () -> Bool = { true }
    private let pasteboard: NSPasteboard
    var onApplied: ((String) -> Void)?
    init(service: ProductService, preferences: ProductPreferences) {
        self.service = service
        self.isSendingEnabled = { preferences.policy.permitsClipboard(.macToPhone) }
        self.isReceivingEnabled = { preferences.policy.permitsClipboard(.phoneToMac) }
        self.isAutomaticReceivingEnabled = { preferences.policy.permitsAutomaticClipboard(.phoneToMac) }
        self.pasteboard = .relay
    }
    convenience init(
        service: any ImageClipboardTransport, pasteboard: NSPasteboard = .relay, isEnabled: @escaping () -> Bool
    ) {
        self.init(
            service: service, pasteboard: pasteboard,
            isSendingEnabled: isEnabled, isReceivingEnabled: isEnabled)
    }
    init(
        service: any ImageClipboardTransport, pasteboard: NSPasteboard = .relay,
        isSendingEnabled: @escaping () -> Bool, isReceivingEnabled: @escaping () -> Bool
    ) {
        self.service = service
        self.isSendingEnabled = isSendingEnabled
        self.isReceivingEnabled = isReceivingEnabled
        self.pasteboard = pasteboard
    }
    func start() {
        guard task == nil else { return }
        if let product = service as? ProductService {
            statusChanges = product.$status
                .map {
                    $0.map {
                        "\($0.deviceID)/\($0.clipboardImageRevision ?? $0.revision)/\($0.connected)/\($0.policy["clipboard"] == true && $0.isPrimaryMac != false)"
                    }
                }.removeDuplicates()
                .sink { [weak self] _ in Task { @MainActor in await self?.pollReceiving() } }
        }
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await pollReceiving()
                let interval =
                    (service as? ProductService)?.backgroundRefreshInterval ?? ClipboardTuning.fallbackImagePollInterval
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
            }
        }
    }

    var sendTarget: ClipboardImageSendTarget? {
        guard isSendingEnabled(), service.allows(.clipboard), let device = service.status?.deviceID else { return nil }
        return ClipboardImageSendTarget(
            deviceID: device, identityEpoch: service.identityEpoch, generation: sendGeneration)
    }

    @discardableResult
    func sendImage(_ data: Data, isCurrent: @escaping @MainActor () -> Bool = { true }) async -> Bool {
        await sendImage(read: { data }, isCurrent: isCurrent) == .sent
    }

    func sendImage(
        read: @MainActor () async throws -> Data?,
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) async -> ClipboardImageSendResult {
        let result = await deliverImage(read: read, isCurrent: isCurrent)
        if result.confirmedApplied { return .sent }
        return result.localRefusalReason == .empty ? .noImage : .failed
    }

    func deliverImage(
        read: @MainActor () async throws -> Data?, observedAt: Date? = nil,
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) async -> ClipboardDeliveryResult {
        guard !isSending else { return .locallyRefused(.busy) }
        clipboardDeliveryResult = nil
        guard !Task.isCancelled else { return publishDelivery(.locallyRefused(.cancelled)) }
        guard isCurrent() else { return publishDelivery(.locallyRefused(.pasteboardChanged)) }
        guard isSendingEnabled() else { return publishDelivery(.locallyRefused(.directionDisabled)) }
        guard service.status?.connected == true else { return publishDelivery(.locallyRefused(.disconnected)) }
        guard let target = sendTarget else { return publishDelivery(.locallyRefused(.phoneSharingDisabled)) }
        isSending = true
        defer {
            isSending = false
            if messageRevision == sendingRevision { message = "" }
        }
        messageExpiry?.cancel()
        showProgress("이미지를 폰으로 보내는 중")
        sendingRevision = messageRevision
        let result: ClipboardDeliveryResult
        do {
            let data = try await read()
            try Task.checkCancellation()
            guard sendTarget == target else { return .locallyRefused(.changedDevice) }
            guard isCurrent() else { return publishDelivery(.locallyRefused(.pasteboardChanged)) }
            guard let data else { return publishDelivery(.locallyRefused(.empty)) }
            let observation = observedAt ?? Date()
            let id: String
            if observedAt != nil, let previous = automaticUpload,
                previous.observedAt == observation, previous.target == target
            {
                id = previous.id
            } else {
                id = UUID().uuidString.lowercased()
                if observedAt != nil { automaticUpload = (observation, target, id) }
            }
            result = await sendImage(
                data, target: target, id: id, observedAt: observation,
                preserveRetry: observedAt != nil, isCurrent: isCurrent)
        } catch {
            result = .locallyRefused(Task.isCancelled ? .cancelled : .imageUnavailable)
        }
        if case .failed(.transport) = result, sendTarget == target, isCurrent() {
            showBriefly(L10n.render("이미지를 전송하지 못했어요. 다시 시도해 주세요."))
        }
        if sendTarget == target { clipboardDeliveryResult = result }
        return result
    }

    @discardableResult private func publishDelivery(_ result: ClipboardDeliveryResult) -> ClipboardDeliveryResult {
        clipboardDeliveryResult = result
        return result
    }

    private func sendImage(
        _ data: Data, target: ClipboardImageSendTarget, id: String, observedAt: Date,
        preserveRetry: Bool, isCurrent: () -> Bool
    ) async -> ClipboardDeliveryResult {
        let device = target.deviceID
        do {
            guard !data.isEmpty else { return .locallyRefused(.imageUnavailable) }
            guard data.count <= ClipboardTuning.maximumImageBytes else { return .locallyRefused(.oversizedImage) }
            let png = try await Task.detached(priority: .utility) {
                try Self.validatedPNG(data, transferLimit: ClipboardTuning.maximumTransferImageBytes)
            }.value
            let delivery = try await sender.send(png, id: id, device: device, observedAt: observedAt) {
                try Task.checkCancellation()
                guard isCurrent(), self.sendTarget == target else {
                    throw CancellationError()
                }
            }
            guard sendTarget == target, delivery.confirmedApplied || isCurrent() else { throw CancellationError() }
            clipboardDeliveryResult = delivery
            if delivery.confirmedApplied { showBriefly(L10n.render("이미지를 폰으로 보냈어요")) } else { message = "" }
            return delivery
        } catch {
            let retryable = ClipboardDeliveryResult.failure(error).retryable && !(error is CancellationError)
            if sendTarget == target && !(preserveRetry && retryable && isCurrent()) {
                await sender.cancel(id: id, device: device)
            }
            if sendTarget != target { return .locallyRefused(.changedDevice) }
            if !isCurrent() { return .locallyRefused(.pasteboardChanged) }
            if case ValidationError.oversized = error { return .locallyRefused(.oversizedImage) }
            if case ProductError.invalidFile = error { return .locallyRefused(.imageUnavailable) }
            return ClipboardDeliveryResult.failure(error)
        }
    }

    private func showBriefly(_ value: String) {
        messageExpiry?.cancel()
        message = value
        messageExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(ClipboardTuning.noticeSeconds)) } catch { return }
            if self?.message == value { self?.message = "" }
        }
    }
    private var receiving = false
    private var receiveRequested = false
    func pollReceiving() async {
        receiveRequested = true
        guard !receiving else { return }
        receiving = true
        repeat {
            receiveRequested = false
            await pollReceivingOnce()
        } while receiveRequested && !Task.isCancelled
        receiving = false
        if receiveRequested { Task { [weak self] in await self?.pollReceiving() } }
    }
    private func pollReceivingOnce() async {
        let token = generation
        let enabled =
            isReceivingEnabled() && isAutomaticReceivingEnabled() && service.status?.policy["clipboard"] != false
            && service.status?.isPrimaryMac != false
        if !enabled {
            receiveWasEnabled = false
            receiveBaselineDeviceID = nil
        } else if service.allows(.clipboard), let device = service.status?.deviceID {
            if !receiveWasEnabled || receiveBaselineDeviceID != device {
                if await baseline(device: device, token: token), token == generation {
                    receiveBaselineDeviceID = device
                    receiveWasEnabled = true
                }
            } else {
                if let revision = service.status?.clipboardImageRevision, revision == lastOfferRevision { return }
                await receive(automatic: true)
            }
        }
    }
    private func baseline(device: String, token: UUID) async -> Bool {
        let request = PasteboardReplacement.beginRequest(
            for: pasteboard.name, changeCount: pasteboard.changeCount, kind: .baseline)
        defer { request.finish() }
        let revision = service.status?.clipboardImageRevision
        do {
            let offer: ProductClipboardImageOffer = try await service.request(
                "clipboardImageGet", parameters: [:], feature: .clipboard,
                target: device, as: ProductClipboardImageOffer.self)
            guard token == generation, isReceivingEnabled(), service.allows(.clipboard),
                service.status?.deviceID == device
            else { return false }
            guard request.isCurrent else { return false }
            if let file = offer.image {
                if file.oneTimeSensitive == true {
                    guard request.matches(changeCount: pasteboard.changeCount) else { return false }
                    _ = await receive(request: request)
                    return token == generation && service.status?.deviceID == device && service.allows(.clipboard)
                }
                let event = device + "/" + file.id
                applied.insert(event)
                if applied.count > ClipboardTuning.rememberedImageEvents { applied = [event] }
                baselineEvents.insert(event)
                if baselineEvents.count > ClipboardTuning.rememberedImageEvents { baselineEvents = [event] }
            }
            lastOfferRevision = revision
            return true
        } catch {
            return false
        }
    }
    private var receiveError: (any Error)?
    func receiveForOwner(request: PasteboardReplacement.Request? = nil) async throws -> Bool {
        receiveError = nil
        if await receive(request: request, manual: true) { return true }
        if let receiveError { throw receiveError }
        return false
    }
    @discardableResult func receive(
        request: PasteboardReplacement.Request? = nil, automatic: Bool = false, manual: Bool = false
    ) async -> Bool {
        guard !Task.isCancelled, let device = service.status?.deviceID else {
            request?.finish()
            return false
        }
        let request =
            request
            ?? PasteboardReplacement.beginRequest(
                for: pasteboard.name, changeCount: pasteboard.changeCount, kind: manual ? .manual : .automatic)
        defer { request.finish() }
        let token = generation
        let revision = service.status?.clipboardImageRevision
        do {
            let offer: ProductClipboardImageOffer = try await service.request(
                "clipboardImageGet", parameters: [:], feature: .clipboard, target: device,
                as: ProductClipboardImageOffer.self)
            try Task.checkCancellation()
            guard token == generation, service.status?.deviceID == device else { return false }
            guard let file = offer.image else {
                lastOfferRevision = revision
                rejectedImage = nil
                if receiveFailure != nil && message == ProductError.invalidFile.localizedDescription
                    || message == L10n.render("이미지 전송 대기")
                {
                    message = ""
                }
                receiveFailure = nil
                return false
            }
            let event = device + "/" + file.id
            if let activeReceive, activeReceive.event == event, activeReceive.generation == token,
                !activeReceive.task.isCancelled
            {
                guard manual else { return false }
                activeReceive.context.manual = true
                activeReceive.context.request = request
                return await withTaskCancellationHandler {
                    await activeReceive.task.value
                } onCancel: {
                    activeReceive.task.cancel()
                }
            }
            activeReceive?.task.cancel()
            let context = ReceiveContext(request: request, manual: manual)
            let task = Task {
                await self.receive(
                    file, device: device, token: token, revision: revision, automatic: automatic, context: context)
            }
            activeReceive = (event, token, context, task)
            defer { if activeReceive?.context === context { activeReceive = nil } }
            return await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
        } catch is CancellationError {
            if token == generation { lastOfferRevision = nil }
        } catch {
            if token == generation {
                lastOfferRevision = nil
                message = L10n.render("이미지 전송 대기")
                if case ProductError.remote("unsupported") = error {} else { receiveError = error }
            }
        }
        return false
    }
    private func receive(
        _ file: ProductFile, device: String, token: UUID, revision: Int64?, automatic: Bool,
        context: ReceiveContext
    ) async -> Bool {
        var progressMessage: String?
        var validatingImage: String?
        defer {
            if token == generation, let progressMessage, message == progressMessage { message = "" }
        }
        do {
            let event = device + "/" + file.id
            if automatic, rejectedImage == event {
                lastOfferRevision = revision
                return false
            }
            rejectedImage = nil
            receiveFailure = nil
            if !context.manual, applied.contains(event) {
                lastOfferRevision = revision
                if !baselineEvents.contains(event) {
                    await acknowledge(
                        file.id, device: device,
                        oneTime: file.oneTimeSensitive == true, outcome: oneTimeImageOutcomes[event] ?? .applied)
                }
                return false
            }
            guard
                context.manual
                    || ClipboardReceiptLedger.shared.shouldApplyIncoming(
                        createdAtMacMilliseconds: file.createdAtMacMilliseconds)
            else {
                lastOfferRevision = revision
                applied.insert(event)
                if file.oneTimeSensitive == true { oneTimeImageOutcomes[event] = .superseded }
                if applied.count > ClipboardTuning.rememberedImageEvents { applied = [event] }
                oneTimeImageOutcomes = oneTimeImageOutcomes.filter { applied.contains($0.key) }
                await acknowledge(file.id, device: device, oneTime: file.oneTimeSensitive == true, outcome: .superseded)
                return false
            }
            guard file.size > 0 && file.size <= ClipboardTuning.maximumTransferImageBytes,
                ["image/png", "image/jpeg", "image/webp", "image/gif"].contains(file.mime)
            else {
                throw ProductError.invalidFile
            }
            messageExpiry?.cancel()
            showProgress("폰 이미지를 받는 중")
            progressMessage = message
            var bytes = Data()
            bytes.reserveCapacity(Int(file.size))
            var offset: Int64 = 0
            while offset < file.size {
                try Task.checkCancellation()
                guard isReceivingEnabled() && service.allows(.clipboard) else { return false }
                let start = offset
                let segments = min(
                    ClipboardTuning.imageChunkConcurrency,
                    Int(
                        (file.size - start + Int64(ClipboardTuning.imageChunkBytes - 1))
                            / Int64(ClipboardTuning.imageChunkBytes)))
                let chunks = try await withThrowingTaskGroup(of: (Int, Data).self) { group in
                    for index in 0..<segments {
                        let position = start + Int64(index * ClipboardTuning.imageChunkBytes)
                        let length = min(ClipboardTuning.imageChunkBytes, Int(file.size - position))
                        group.addTask { [service] in
                            let chunk: ProductChunk = try await service.request(
                                "clipboardImageRead",
                                parameters: ["id": file.id, "offset": String(position), "length": String(length)],
                                feature: .clipboard, target: device, as: ProductChunk.self)
                            guard chunk.offset == position, chunk.data.count == length,
                                Self.digest(chunk.data) == chunk.sha256
                            else { throw ProductError.hashMismatch }
                            return (index, chunk.data)
                        }
                    }
                    var result: [(Int, Data)] = []
                    for try await chunk in group { result.append(chunk) }
                    return result.sorted { $0.0 < $1.0 }
                }
                guard token == generation, service.status?.deviceID == device else { return false }
                for (_, chunk) in chunks {
                    bytes.append(chunk)
                    offset += Int64(chunk.count)
                }
                showProgress("폰 이미지를 받는 중, \(Int(offset * 100 / file.size))%")
                progressMessage = message
            }
            try Task.checkCancellation()
            guard Self.digest(bytes) == file.sha256 else { throw ProductError.hashMismatch }
            let payload = bytes
            validatingImage = event
            let png = try await Task.detached(priority: .utility) { try Self.validatedPNG(payload) }.value
            validatingImage = nil
            try Task.checkCancellation()
            guard token == generation, isReceivingEnabled(), service.allows(.clipboard),
                service.status?.deviceID == device
            else { return false }
            var clipboardApplied = false
            if context.request.matches(changeCount: pasteboard.changeCount),
                context.manual
                    || ClipboardReceiptLedger.shared.shouldApplyIncoming(
                        createdAtMacMilliseconds: file.createdAtMacMilliseconds)
            {
                let sensitive = file.oneTimeSensitive == true
                guard
                    await PasteboardReplacement.write(
                        to: pasteboard, request: context.request,
                        stillCurrent: {
                            (context.manual || !self.applied.contains(event)) && token == self.generation
                                && self.isReceivingEnabled() && self.service.allows(.clipboard)
                                && self.service.status?.deviceID == device
                        },
                        prepare: {
                            var representations: [NSPasteboard.PasteboardType: Data] = [.png: png]
                            if sensitive { ClipboardPrivacy.markOneTime(&representations) }
                            return representations
                        })
                else {
                    if token == generation {
                        lastOfferRevision = nil
                        message = L10n.render("복사하지 못했어요. 다시 시도해 주세요.")
                        receiveError = SharingError.verificationFailed
                    }
                    return false
                }
                clipboardApplied = true
                onApplied?(file.id)
                showBriefly(L10n.render("이미지를 Mac에 복사했어요"))
                await ProductDiagnostics.shared.record("clipboard.imageApplied")
            } else {
                showBriefly(L10n.render("Mac에서 새로 복사한 내용을 유지했어요"))
                if context.manual {
                    receiveError = SharingError.clipboardChanged
                    return false
                }
            }
            applied.insert(event)
            if applied.count > ClipboardTuning.rememberedImageEvents { applied = [event] }
            if file.oneTimeSensitive == true { oneTimeImageOutcomes[event] = clipboardApplied ? .applied : .superseded }
            oneTimeImageOutcomes = oneTimeImageOutcomes.filter { applied.contains($0.key) }
            lastOfferRevision = revision
            await acknowledge(
                file.id, device: device, oneTime: file.oneTimeSensitive == true,
                outcome: clipboardApplied ? .applied : .superseded)
            return clipboardApplied
        } catch ValidationError.oversized {
            if token == generation {
                rejectedImage = validatingImage
                receiveFailure = .oversizedImage
                lastOfferRevision = revision
                receiveError = ProductError.invalidFile
                message = ProductError.invalidFile.localizedDescription
            }
        } catch ProductError.invalidFile {
            if token == generation {
                rejectedImage = validatingImage
                receiveFailure = .imageUnavailable
                lastOfferRevision = revision
                receiveError = ProductError.invalidFile
                message = ProductError.invalidFile.localizedDescription
            }
        } catch is CancellationError {
            if token == generation { lastOfferRevision = nil }
        } catch {
            if token == generation {
                lastOfferRevision = nil
                message = L10n.render("이미지 전송 대기")
                if case ProductError.remote("unsupported") = error {} else { receiveError = error }
            }
        }
        return false
    }
    private func acknowledge(
        _ id: String, device: String, oneTime: Bool = false, outcome: V2ClipboardOutcome = .applied
    ) async {
        let token = generation
        var parameters = ["id": id]
        if oneTime {
            parameters["oneTimeSensitive"] = "true"
            parameters["outcome"] = outcome.rawValue
        }
        do {
            let _: ProductReceipt = try await service.request(
                "clipboardImageAck", parameters: parameters,
                feature: .clipboard, target: device, as: ProductReceipt.self)
        } catch {
            if token == generation { lastOfferRevision = nil }
        }
    }
    nonisolated static func digest(_ data: Data) -> String {
        V2Bytes.hex(Data(SHA256.hash(data: data)))
    }
    nonisolated static func validatedPNG(_ data: Data, transferLimit: Int? = nil) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            width > 0, height > 0
        else { throw ProductError.invalidFile }
        var edge = max(width, height)
        if width > ClipboardTuning.maximumImagePixels / height {
            guard transferLimit != nil else { throw ProductError.invalidFile }
            let shortEdge = min(width, height)
            let limitedShortEdge = max(
                1, Int(sqrt(Double(ClipboardTuning.maximumImagePixels) * Double(shortEdge) / Double(edge))))
            edge = Int(
                min(
                    Double(ClipboardTuning.maximumImagePixels / limitedShortEdge),
                    Double(edge) * Double(limitedShortEdge) / Double(shortEdge)))
        }
        func png(edge: Int) throws -> Data {
            guard
                let image = CGImageSourceCreateThumbnailAtIndex(
                    source, 0,
                    [
                        kCGImageSourceShouldCache: false,
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: edge,
                    ] as CFDictionary)
            else { throw ProductError.invalidFile }
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else {
                throw ProductError.invalidFile
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw ProductError.invalidFile }
            return output as Data
        }
        var output = try png(edge: edge)
        if let transferLimit, output.count > transferLimit {
            let depth = properties[kCGImagePropertyDepth] as? Int ?? 8
            let bytesPerPixel = depth > 8 ? 9 : 5
            let scale = sqrt(Double(transferLimit) / Double(width) / Double(height) / Double(bytesPerPixel))
            output = try png(edge: max(1, min(edge, Int(Double(max(width, height)) * scale))))
        }
        guard output.count <= (transferLimit ?? ClipboardTuning.maximumImageBytes) else {
            throw ValidationError.oversized
        }
        return output
    }
}
