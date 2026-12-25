import AndroidRelayCore
import AppKit
import Combine
import Foundation

@MainActor final class ProductMediaController: ObservableObject {
    @Published private(set) var media: [ProductMedia] = []
    @Published private(set) var mediaTimelines: [String: MediaPlaybackTimeline] = [:]
    @Published private(set) var mediaIsStale = false
    enum MediaReadFailure: Equatable { case unavailable, timeout, invalidResponse }
    @Published private(set) var mediaReadFailure: MediaReadFailure?
    @Published private(set) var pendingMediaActions = Set<String>()
    struct CommandNotice {
        enum Reason: Equatable {
            case connection(String), unavailable, openPlayer, timeout, refused

            func message(in language: AppLanguage) -> String {
                switch self {
                case .connection(let text): text
                case .unavailable: L10n.render("미디어 상태를 확인할 수 없어요. 잠시 후 다시 시도해 주세요.", language: language)
                case .openPlayer: L10n.render("폰에서 플레이어를 열고 다시 시도해 주세요.", language: language)
                case .timeout: L10n.render("폰의 미디어 변경을 확인하지 못했어요. 다시 시도해 주세요.", language: language)
                case .refused: L10n.render("폰에서 미디어 동작을 수행하지 못했어요. 폰 플레이어에서 다시 시도해 주세요.", language: language)
                }
            }
        }

        let id = UUID()
        let issuedAt: ContinuousClock.Instant
        let reason: Reason
        let baseline: ProductMedia?
        let command: UUID?
        var message: String { reason.message(in: L10n.language) }
    }
    @Published private(set) var commandNotices: [String: CommandNotice] = [:]
    private var confirmedMedia: [ProductMedia] = []
    private var confirmedTimelines: [String: MediaPlaybackTimeline] = [:]
    private var predictions: [String: MediaCommandPrediction] = [:]
    private var commandDeadlines: [String: Task<Void, Never>] = [:]
    private var confirmationReads: [String: Task<Void, Never>] = [:]
    private var commandSends: [String: (token: UUID, task: Task<ProductReceipt?, Never>)] = [:]
    private var requestedCommands = Set<UUID>()
    private struct SkipTarget {
        let action: MediaCommandPrediction.Action
        var count: Int
    }
    private var skipTargets: [String: [UUID: SkipTarget]] = [:]
    private var trackChangeCounts: [String: Int] = [:]
    private let confirmationTimeout: Duration
    private let confirmationSleep: (Duration) async throws -> Void
    @Published private(set) var hiddenMedia = Set<ProductMedia.TrackKey>()
    @Published private(set) var selectedMediaID: String?
    @Published private(set) var mediaArtwork: [ProductMedia.ArtworkKey: NSImage] = [:]
    private(set) var lastMediaRefreshKey: String?
    private var refreshingMedia = false
    private var mediaRefreshRequested = false
    private var confirmationWaiters: [CheckedContinuation<Void, Never>] = []
    private var refreshingConfirmation = false
    private var confirmationRefreshRequested = false
    private var readSerial = 0
    private var appliedReadSerial = 0
    private var mediaGeneration = UUID()
    private var mediaArtworkLoading: [ProductMedia.ArtworkKey: (id: UUID, task: Task<Void, Never>)] = [:]
    private var mediaArtworkMissing = Set<ProductMedia.ArtworkKey>()
    private var mediaArtworkRetries: [ProductMedia.ArtworkKey: (failures: Int, after: ContinuousClock.Instant)] = [:]
    private var mediaArtworkData: [ProductMedia.ArtworkTrackKey: Data] = [:]
    private var mediaDeviceID: String?
    private let service: ProductService
    private let monotonicNow: () -> ContinuousClock.Instant
    private let decodeMediaArtwork: (Data) async -> NSImage?
    private static let artworkRetryMaximum = 6
    private static let artworkRetryBase = 3
    private static let artworkRetryCeiling = 60

    init(
        service: ProductService,
        monotonicNow: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now },
        confirmationTimeout: Duration = .seconds(5),
        confirmationSleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        decodeMediaArtwork: @escaping (Data) async -> NSImage? = ShellMediaArtworkDecoder.decode
    ) {
        self.service = service
        self.monotonicNow = monotonicNow
        self.confirmationTimeout = confirmationTimeout
        self.confirmationSleep = confirmationSleep
        self.decodeMediaArtwork = decodeMediaArtwork
    }

    var visibleMedia: [ProductMedia] { media.filter { !hiddenMedia.contains($0.trackKey) } }
    var nowPlayingMedia: ProductMedia? {
        visibleMedia.first { $0.id == selectedMediaID } ?? visibleMedia.first(where: \.playing) ?? visibleMedia.first
    }
    func selectMedia(id: String) {
        guard visibleMedia.contains(where: { $0.id == id }) else { return }
        selectedMediaID = id
        if let item = nowPlayingMedia { Task { await loadMediaArtwork(item) } }
    }
    func hideMedia(_ item: ProductMedia) { hiddenMedia.insert(item.trackKey) }
    func showMedia() { hiddenMedia.removeAll() }

    func reset() {
        mediaGeneration = UUID()
        commandDeadlines.values.forEach { $0.cancel() }
        commandDeadlines = [:]
        confirmationReads.values.forEach { $0.cancel() }
        confirmationReads = [:]
        commandSends.values.forEach { $0.task.cancel() }
        commandSends = [:]
        requestedCommands = []
        confirmationRefreshRequested = false
        commandNotices = [:]
        skipTargets = [:]
        trackChangeCounts = [:]
        predictions = [:]
        confirmedMedia = []
        confirmedTimelines = [:]
        mediaArtworkLoading.values.forEach { $0.task.cancel() }
        mediaArtworkLoading = [:]
        mediaArtworkData = [:]
        mediaArtworkMissing = []
        mediaArtworkRetries = [:]
        mediaDeviceID = nil
        selectedMediaID = nil
        lastMediaRefreshKey = nil
        media = []
        mediaTimelines = [:]
        mediaArtwork = [:]
        mediaIsStale = false
        mediaReadFailure = nil
        hiddenMedia.removeAll()
        pendingMediaActions = []
    }
    func refreshMedia(commandConfirmation: Bool = false, userInitiated: Bool = false) async {
        if commandConfirmation && (mediaIsStale || mediaReadFailure != nil || predictions.isEmpty) { return }
        let confirming = userInitiated || (!predictions.isEmpty && !mediaIsStale && mediaReadFailure == nil)
        if confirming {
            if refreshingConfirmation {
                if userInitiated {
                    await withCheckedContinuation { confirmationWaiters.append($0) }
                } else {
                    confirmationRefreshRequested = true
                }
                return
            }
            refreshingConfirmation = true
        } else {
            mediaRefreshRequested = true
            guard !refreshingMedia else { return }
            refreshingMedia = true
        }
        defer {
            if confirming {
                refreshingConfirmation = false
                for waiter in confirmationWaiters { waiter.resume() }
                confirmationWaiters.removeAll()
            } else {
                refreshingMedia = false
            }
        }
        repeat {
            if confirming { confirmationRefreshRequested = false } else { mediaRefreshRequested = false }
            guard service.allows(.notifications), let target = service.status?.deviceID else {
                if !service.preferences.policy.connectionPermitted
                    || !service.preferences.policy.permits(.notifications)
                    || service.status?.policy["notifications"] == false || service.status?.notificationsReady == false
                    || mediaDeviceID != service.mainDeviceID
                {
                    reset()
                } else {
                    markMediaStale(.unavailable)
                }
                return
            }
            if mediaDeviceID != target {
                reset()
                mediaDeviceID = target
            }
            let generation = mediaGeneration
            let commandsAtRead = predictions.mapValues(\.token)
            let receiptsAtRead = requestedCommands
            let refreshKey = service.status.map { "\($0.deviceID)/\($0.mediaRevision ?? 0)/\($0.notificationsReady)" }
            readSerial += 1
            let serial = readSerial
            do {
                let artwork = mediaArtworkLoading.values.map(\.task)
                artwork.forEach { $0.cancel() }
                mediaArtworkLoading.removeAll()
                let data: ProductMediaList
                if confirming || (!predictions.isEmpty && !mediaIsStale && mediaReadFailure == nil) {
                    data = try await service.request(
                        "media", feature: .notifications, target: target,
                        requestID: UUID().uuidString.lowercased())
                } else {
                    data = try await service.request("media", feature: .notifications, target: target)
                }
                guard generation == mediaGeneration, target == service.status?.deviceID,
                    service.allows(.notifications)
                else { continue }
                guard serial > appliedReadSerial else { continue }
                appliedReadSerial = serial
                let receivedAt = monotonicNow()
                let incoming = data.granted ? data.sessions.uniqueIdentities() : []
                let byID = Dictionary(uniqueKeysWithValues: incoming.map { ($0.id, $0) })
                for (id, notice) in commandNotices {
                    guard let baseline = notice.baseline else { continue }
                    let sample = byID[baseline.id]
                    if sample?.trackKey != baseline.trackKey || sample?.playing != baseline.playing
                        || sample?.actions != baseline.actions
                    {
                        dismissMediaCommandNotice(id: id)
                    }
                }
                let previous = Dictionary(confirmedMedia.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
                for item in incoming {
                    guard let old = previous[item.id] else { continue }
                    let restart =
                        skipTargets[item.id]?.values.contains { $0.action == .previous } == true
                        && (old.positionMilliseconds ?? 0) > 1_000 && (item.positionMilliseconds ?? Int64.max) <= 1_000
                    if old.trackKey != item.trackKey || restart {
                        trackChangeCounts[item.id, default: 0] += 1
                        let count = trackChangeCounts[item.id, default: 0]
                        skipTargets[item.id] = skipTargets[item.id]?.filter { $0.value.count > count }
                    }
                }
                let priorTimelines = confirmedTimelines
                confirmedTimelines = Dictionary(
                    incoming.map { item in
                        if !mediaIsStale, let old = previous[item.id], item.hasSameTimelineSample(as: old),
                            let timeline = priorTimelines[item.id]
                        {
                            return (item.id, timeline)
                        }
                        return (item.id, MediaPlaybackTimeline(item, sampledAt: receivedAt))
                    }, uniquingKeysWith: { _, latest in latest })
                confirmedMedia = incoming
                for (id, command) in predictions where commandsAtRead[id] == command.token {
                    if let sample = byID[id] {
                        if command.isSuperseded(by: sample) {
                            finishCommand(id, token: command.token, result: "superseded")
                        } else if receiptsAtRead.contains(command.token),
                            command.confirms(
                                sample, at: receivedAt, trackChangeCount: trackChangeCounts[id, default: 0])
                        {
                            finishCommand(id, token: command.token, result: "confirmed")
                        }
                    } else {
                        finishCommand(id, token: command.token, result: "refused")
                    }
                }
                rebuildMedia()
                if let selectedMediaID, byID[selectedMediaID] == nil { self.selectedMediaID = nil }
                mediaIsStale = false
                mediaReadFailure = nil
                lastMediaRefreshKey = refreshKey
                let activeArtwork = Set(media.map(\.artworkTrackKey))
                let activeKeys = Set(media.map(\.artworkKey))
                for key in mediaArtworkLoading.keys.filter({ !activeKeys.contains($0) }) {
                    mediaArtworkLoading.removeValue(forKey: key)?.task.cancel()
                }
                mediaArtworkMissing.formIntersection(activeKeys)
                mediaArtworkRetries = mediaArtworkRetries.filter { activeKeys.contains($0.key) }
                hiddenMedia.formIntersection(media.map(\.trackKey))
                let retained = mediaArtwork.filter { activeArtwork.contains($0.key.track) }
                if retained.count != mediaArtwork.count { mediaArtwork = retained }
                mediaArtworkData = mediaArtworkData.filter { activeArtwork.contains($0.key) }
                if let item = nowPlayingMedia {
                    Task { [weak self] in await self?.loadMediaArtwork(item) }
                }
            } catch {
                if Task.isCancelled { return }
                guard generation == mediaGeneration, target == service.status?.deviceID, serial == readSerial,
                    commandsAtRead == predictions.mapValues(\.token)
                else { continue }
                let failure: MediaReadFailure
                switch error {
                case CommandRunnerError.timeout: failure = .timeout
                case is DecodingError: failure = .invalidResponse
                default: failure = .unavailable
                }
                markMediaStale(failure)
                if userInitiated { service.report(error) }
                return
            }
        } while confirming ? confirmationRefreshRequested : mediaRefreshRequested
    }
    func markMediaStale(_ failure: MediaReadFailure) {
        if !mediaIsStale {
            confirmedTimelines = confirmedTimelines.mapValues { $0.frozen(at: monotonicNow()) }
            mediaTimelines = mediaTimelines.mapValues { $0.frozen(at: monotonicNow()) }
        }
        mediaIsStale = !media.isEmpty
        mediaReadFailure = failure
        for (id, command) in predictions { finishCommand(id, token: command.token, result: "unavailable") }
    }
    func mediaPosition(_ item: ProductMedia) -> Double {
        mediaTimelines[item.id]?.position(at: monotonicNow()) ?? Double(max(0, item.positionMilliseconds ?? 0))
    }
    func mediaArtwork(for item: ProductMedia) -> NSImage? {
        mediaArtwork[item.artworkKey] ?? mediaArtwork.first { $0.key.track == item.artworkTrackKey }?.value
    }
    func loadMediaArtwork(_ item: ProductMedia) async {
        let key = item.artworkKey
        guard mediaArtwork[key] == nil, !mediaArtworkMissing.contains(key),
            mediaArtworkRetries[key].map({ monotonicNow() >= $0.after }) ?? true,
            !(item.artworkRevision == nil && mediaArtwork(for: item) != nil),
            media.contains(where: { $0.artworkKey == key }),
            let target = mediaDeviceID, target == service.status?.deviceID
        else { return }
        if let pending = mediaArtworkLoading[key] {
            await pending.task.value
            return
        }
        let generation = mediaGeneration
        let requestID = UUID()
        let pending = Task { [weak self] in
            guard let self else { return }
            defer {
                if generation == mediaGeneration, mediaArtworkLoading[key]?.id == requestID {
                    mediaArtworkLoading.removeValue(forKey: key)
                }
            }
            var parameters = ["id": item.id, "title": item.title, "artist": item.artist]
            parameters["revision"] = item.artworkRevision
            do {
                let value: ProductMediaArtwork = try await service.request(
                    "mediaArtwork", parameters: parameters, feature: .notifications, target: target)
                guard !Task.isCancelled, generation == mediaGeneration, target == service.status?.deviceID,
                    service.allows(.notifications), media.contains(where: { $0.artworkKey == key }),
                    value.id == item.id
                else { return }
                if value.png.isEmpty {
                    mediaArtworkMissing.insert(key)
                    mediaArtworkRetries.removeValue(forKey: key)
                    return
                }
                if mediaArtworkData[item.artworkTrackKey] == value.png, let image = mediaArtwork(for: item) {
                    var next = mediaArtwork.filter { $0.key.track != item.artworkTrackKey }
                    next[key] = image
                    mediaArtwork = next
                    mediaArtworkRetries.removeValue(forKey: key)
                    return
                }
                guard let image = await decodeMediaArtwork(value.png) else {
                    throw ProductError.remote("artwork_unavailable")
                }
                guard !Task.isCancelled, generation == mediaGeneration, target == service.status?.deviceID,
                    service.allows(.notifications), media.contains(where: { $0.artworkKey == key })
                else { return }
                var next = mediaArtwork.filter { $0.key.track != item.artworkTrackKey }
                next[key] = image
                mediaArtworkData[item.artworkTrackKey] = value.png
                mediaArtworkRetries.removeValue(forKey: key)
                mediaArtwork = next
            } catch {
                guard !Task.isCancelled, generation == mediaGeneration,
                    target == service.status?.deviceID, media.contains(where: { $0.artworkKey == key })
                else { return }
                let failures = min(Self.artworkRetryMaximum, (mediaArtworkRetries[key]?.failures ?? 0) + 1)
                let delay = min(Self.artworkRetryCeiling, Self.artworkRetryBase * (1 << (failures - 1)))
                mediaArtworkRetries[key] = (failures, monotonicNow().advanced(by: .seconds(delay)))
            }
        }
        mediaArtworkLoading[key] = (requestID, pending)
        await pending.value
    }
    func mediaAction(_ action: String, id: String) async {
        await beginMediaAction(action, id: id).value
    }
    @discardableResult func beginMediaAction(_ action: String, id: String) -> Task<Void, Never> {
        sendMediaCommand(id: id, parameters: ["id": id, "action": action])
    }
    func mediaSeek(id: String, positionMilliseconds: Int64) async {
        await beginMediaSeek(id: id, positionMilliseconds: positionMilliseconds).value
    }
    @discardableResult func beginMediaSeek(id: String, positionMilliseconds: Int64) -> Task<Void, Never> {
        sendMediaCommand(
            id: id,
            parameters: [
                "id": id, "action": "seek",
                "positionMilliseconds": String(max(0, positionMilliseconds)),
            ])
    }
    private func sendMediaCommand(id: String, parameters: [String: String]) -> Task<Void, Never> {
        guard service.allows(.notifications), let target = mediaDeviceID, target == service.status?.deviceID else {
            showCommandNotice(
                id: id, message: service.featureOffReason(.notifications)?.detail ?? service.missingPhoneTitle)
            return Task {}
        }
        guard !mediaIsStale, mediaReadFailure == nil else {
            dismissMediaCommandNotice(id: id)
            pendingMediaActions.insert(id)
            let generation = mediaGeneration
            let original = confirmedMedia.first { $0.id == id }?.trackKey
            return Task { [weak self] in
                guard let self else { return }
                defer {
                    if generation == self.mediaGeneration, self.predictions[id] == nil {
                        self.pendingMediaActions.remove(id)
                    }
                }
                await self.refreshMedia(userInitiated: true)
                guard !Task.isCancelled, generation == self.mediaGeneration, target == self.mediaDeviceID else {
                    return
                }
                guard original != nil, !self.mediaIsStale, self.mediaReadFailure == nil,
                    self.confirmedMedia.first(where: { $0.id == id })?.trackKey == original
                else {
                    self.showCommandNotice(id: id, reason: .unavailable)
                    return
                }
                await self.sendMediaCommand(id: id, parameters: parameters).value
            }
        }
        guard
            let confirmed = confirmedMedia.first(where: { $0.id == id }),
            let action = parameters["action"].flatMap(MediaCommandPrediction.Action.init(rawValue:))
        else {
            showCommandNotice(id: id, reason: .openPlayer)
            return Task {}
        }
        let generation = mediaGeneration
        let item =
            predictions[id].flatMap { $0.original.trackKey == confirmed.trackKey ? $0.projected : nil } ?? confirmed
        let skipTarget =
            action.isSkip
            ? max(trackChangeCounts[id, default: 0], skipTargets[id]?.values.map(\.count).max() ?? 0) + 1 : nil
        let command = MediaCommandPrediction(
            action: action, item: item, position: mediaPosition(item),
            seek: parameters["positionMilliseconds"].flatMap(Int64.init), now: monotonicNow(),
            requiredTrackChangeCount: skipTarget)
        if let previous = predictions[id] { finishCommand(id, token: previous.token, result: "superseded") }
        if let skipTarget {
            skipTargets[id, default: [:]][command.token] = SkipTarget(action: action, count: skipTarget)
        }
        predictions[id] = command
        pendingMediaActions.insert(id)
        rebuildMedia()
        commandDeadlines[id] = Task { [weak self, confirmationTimeout] in
            do { try await Task.sleep(for: confirmationTimeout) } catch { return }
            self?.finishCommand(id, token: command.token, result: "timeout")
        }
        let predecessor = commandSends[id]?.task
        let sending = Task { [weak self] () -> ProductReceipt? in
            _ = await predecessor?.value
            guard let self, generation == self.mediaGeneration, !Task.isCancelled else { return nil }
            guard command.pressedAt.duration(to: self.monotonicNow()) < self.confirmationTimeout else {
                self.rejectSkip(id, token: command.token)
                self.finishCommand(id, token: command.token, result: "timeout")
                return nil
            }
            guard !self.mediaIsStale, self.mediaReadFailure == nil else {
                self.rejectSkip(id, token: command.token)
                self.finishCommand(id, token: command.token, result: "unavailable")
                return nil
            }
            if let current = self.confirmedMedia.first(where: { $0.id == id }), command.isSuperseded(by: current) {
                self.finishCommand(id, token: command.token, result: "superseded")
                return nil
            }
            do {
                let receipt: ProductReceipt = try await self.service.request(
                    "mediaCommand", parameters: parameters, feature: .notifications, target: target)
                guard generation == self.mediaGeneration else { return nil }
                if receipt.state == "requested" {
                    if self.predictions[id]?.token == command.token { self.requestedCommands.insert(command.token) }
                    if action.isSkip { await self.refreshMedia(commandConfirmation: true) }
                } else {
                    self.rejectSkip(id, token: command.token)
                    self.finishCommand(id, token: command.token, result: "refused")
                }
                return receipt
            } catch {
                guard generation == self.mediaGeneration else { return nil }
                self.rejectSkip(id, token: command.token)
                self.finishCommand(id, token: command.token, result: "refused")
                self.service.report(error)
                return nil
            }
        }
        commandSends[id] = (command.token, sending)
        return Task { [weak self] in
            let receipt = await sending.value
            guard let self, generation == self.mediaGeneration else { return }
            if self.commandSends[id]?.token == command.token { self.commandSends.removeValue(forKey: id) }
            guard self.predictions[id]?.token == command.token, let receipt else { return }
            guard receipt.state == "requested" else {
                self.finishCommand(id, token: command.token, result: "refused")
                return
            }
            if !action.isSkip { await self.refreshMedia(commandConfirmation: true) }
            guard self.shouldConfirm(id, token: command.token) else { return }
            self.confirmationReads[id] = Task { [weak self] in
                var delay = 250
                while let self, self.shouldConfirm(id, token: command.token) {
                    do { try await self.confirmationSleep(.milliseconds(delay)) } catch { return }
                    guard self.shouldConfirm(id, token: command.token) else { return }
                    await self.refreshMedia(commandConfirmation: true)
                    delay = min(1_000, delay * 2)
                }
            }
        }
    }

    private func shouldConfirm(_ id: String, token: UUID) -> Bool {
        predictions[id]?.token == token && !mediaIsStale && mediaReadFailure == nil
    }
    func mediaCommandNotice(for id: String) -> String? { commandNotices[id]?.message }
    func dismissMediaCommandNotice(id: String) { commandNotices.removeValue(forKey: id) }
    private func showCommandNotice(id: String, message: String) {
        showCommandNotice(id: id, reason: .connection(message))
    }
    private func showCommandNotice(id: String, reason: CommandNotice.Reason, command: UUID? = nil) {
        commandNotices[id] = CommandNotice(
            issuedAt: monotonicNow(), reason: reason, baseline: confirmedMedia.first { $0.id == id }, command: command)
    }
    private func rejectSkip(_ id: String, token: UUID) {
        guard let rejected = skipTargets[id]?.removeValue(forKey: token) else { return }
        for (key, target) in skipTargets[id] ?? [:] where target.count > rejected.count {
            skipTargets[id]?[key]?.count -= 1
        }
        if let target = predictions[id]?.requiredTrackChangeCount, target > rejected.count {
            predictions[id]?.requiredTrackChangeCount = target - 1
        }
    }
    private func rebuildMedia() {
        media = confirmedMedia.map { item in
            guard let prediction = predictions[item.id], prediction.original.trackKey == item.trackKey else {
                return item
            }
            return prediction.projected
        }
        mediaTimelines = confirmedTimelines
        for item in confirmedMedia {
            if let prediction = predictions[item.id], prediction.original.trackKey == item.trackKey {
                mediaTimelines[item.id] = prediction.timeline
            }
        }
    }
    private func finishCommand(_ id: String, token: UUID, result: String) {
        guard let command = predictions[id], command.token == token else {
            if result == "refused" {
                showCommandNotice(id: id, reason: .refused, command: token)
            }
            return
        }
        predictions.removeValue(forKey: id)
        if result == "timeout" || result == "unavailable" { skipTargets.removeValue(forKey: id) }
        pendingMediaActions.remove(id)
        requestedCommands.remove(command.token)
        commandDeadlines.removeValue(forKey: id)?.cancel()
        confirmationReads.removeValue(forKey: id)
        MediaControlTiming.record(
            action: command.action.rawValue, result: result, pressedAt: command.pressedAt, now: monotonicNow())
        rebuildMedia()
        if result == "confirmed" {
            if commandNotices[id]?.command == nil || commandNotices[id]?.command == token {
                dismissMediaCommandNotice(id: id)
            }
        } else if result != "superseded" {
            let reason: CommandNotice.Reason =
                result == "timeout" ? .timeout : result == "unavailable" ? .unavailable : .refused
            showCommandNotice(id: id, reason: reason, command: token)
        }
    }
}
