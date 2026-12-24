import AVFoundation
import AndroidRelayCore
import Combine
import Foundation

@MainActor final class PhoneMediaPlaybackController: ObservableObject {
    private static let activeOwners = NSHashTable<PhoneMediaPlaybackController>.weakObjects()
    static var hasActivePlayback: Bool { activeOwners.allObjects.contains { $0.loading || $0.player != nil } }
    @Published private(set) var player: AVPlayer?
    @Published private(set) var message = ""
    @Published private(set) var loading = false
    private var epoch = UUID()
    private var task: Task<Void, Never>?
    private var transport: PhoneMediaTransport?
    private var loader: PhoneMediaAssetLoader?
    private var observation: NSKeyValueObservation?
    private var subscriptions: Set<AnyCancellable> = []
    func open(service: ProductService, item: ProductRecentItem, kind: ProductRecentKind) {
        close()
        let captured = epoch
        let owner = service.phoneMediaOwnerKey
        Self.activeOwners.add(self)
        loading = true
        message = L10n.render("폰 파일 직접 재생 준비 중")
        let events: [AnyPublisher<Void, Never>] = [
            service.$status.map { _ in () }.eraseToAnyPublisher(),
            service.$identityEpoch.map { _ in () }.eraseToAnyPublisher(),
            service.$screenRoute.map { _ in () }.eraseToAnyPublisher(),
            service.$activeTransport.map { _ in () }.eraseToAnyPublisher(),
            service.$phase.map { _ in () }.eraseToAnyPublisher(),
            service.preferences.$policy.map { _ in () }.eraseToAnyPublisher(),
        ]
        events.forEach { publisher in
            publisher.sink { [weak self, weak service] _ in
                Task { @MainActor [weak self, weak service] in
                    guard let self, captured == self.epoch, service?.phoneMediaOwnerKey != owner else { return }
                    self.close()
                    self.message = L10n.render("연결이 바뀌어 재생을 멈췄어요")
                }
            }.store(in: &subscriptions)
        }
        task = Task { [weak self] in
            do {
                let transport = try await PhoneMediaTransport.open(service: service, item: item, kind: kind)
                guard let self, self.epoch == captured, !Task.isCancelled else {
                    transport.close()
                    return
                }
                self.transport = transport
                let loader = PhoneMediaAssetLoader(lease: transport.lease, ranges: transport.ranges)
                self.loader = loader
                let avItem = AVPlayerItem(asset: loader.asset)
                avItem.preferredForwardBufferDuration = 3
                let player = AVPlayer(playerItem: avItem)
                self.player = player
                self.observation = avItem.observe(\.status, options: [.initial, .new]) { [weak self] value, _ in
                    let status = value.status.rawValue
                    Task { @MainActor [weak self] in
                        guard let self, self.epoch == captured, service.phoneMediaOwnerKey == owner else { return }
                        if status == AVPlayerItem.Status.readyToPlay.rawValue {
                            self.loading = false
                            self.message = L10n.render("폰 파일 직접 재생")
                            self.player?.play()
                        } else if status == AVPlayerItem.Status.failed.rawValue {
                            let failure = self.loader?.playbackFailure
                            self.close()
                            self.message = failure?.localizedDescription ?? L10n.render("재생할 수 없어요. 파일 형식과 연결을 확인해 주세요")
                        }
                    }
                }
            } catch {
                guard let self, self.epoch == captured, !Task.isCancelled else { return }
                self.close()
                if let failure = PhoneMediaAssetLoader.failure(for: error) {
                    self.message = failure.localizedDescription
                } else if case ProductError.remote("unsupported_operation") = error {
                    self.message = L10n.render("폰에서 직접 재생을 지원하지 않는 파일이에요")
                } else if case ProductError.remote("capability_required") = error {
                    self.message = L10n.render("폰 앱 업데이트가 필요해요")
                } else {
                    self.message = L10n.render("폰 파일을 열지 못했어요. 권한과 연결을 확인해 주세요")
                }
            }
        }
    }
    func close() {
        Self.activeOwners.remove(self)
        epoch = UUID()
        task?.cancel()
        task = nil
        subscriptions.removeAll()
        observation = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        loader?.close()
        loader = nil
        transport?.close()
        transport = nil
        loading = false
    }
}
