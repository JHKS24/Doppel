import AndroidRelayCore
import Combine
import Foundation

@MainActor public enum MirrorLabUnlockPreferences {
    public static let changedNotification = Notification.Name(
        RelayIdentity.current.scoped("local.androidrelay.unlockMacro.changed"))
    public static let openSetupNotification = Notification.Name(
        RelayIdentity.current.scoped("local.androidrelay.unlockMacro.openSetup"))
    public static var title: String { L10n.text("화면 열 때 자동 잠금 해제 입력") }
    public static var detail: String {
        L10n.text("잠긴 폰 화면을 열 때 기록한 입력을 한 번 실행해요. 끄면 자동으로 입력하지 않아요. 기록은 이 Mac의 키체인에만 저장돼요.")
    }
    public static func postChange() {
        DistributedNotificationCenter.default().postNotificationName(
            changedNotification, object: nil, userInfo: nil, deliverImmediately: true)
    }
    nonisolated static func read(deviceID: String, store: any MirrorLabUnlockMacroStore) throws
        -> MirrorLabUnlockMacroArchive
    {
        guard var data = try store.load(deviceID: deviceID) else { return .init() }
        defer { data.resetBytes(in: 0..<data.count) }
        return try decode(data)
    }
    nonisolated static func decode(_ data: Data) throws -> MirrorLabUnlockMacroArchive {
        guard data.count <= 1_048_576 else { throw MirrorLabUnlockMacroError.invalidRecording }
        do {
            let archive = try JSONDecoder().decode(MirrorLabUnlockMacroArchive.self, from: data)
            try archive.validate()
            return archive
        } catch let error as MirrorLabUnlockMacroError { throw error } catch {
            throw MirrorLabUnlockMacroError.invalidRecording
        }
    }
    nonisolated static func set(_ enabled: Bool, deviceID: String, store: any MirrorLabUnlockMacroStore) throws {
        let archive = try read(deviceID: deviceID, store: store)
        defer { archive.clear() }
        archive.autoRunAfterWake = enabled
        var data = try JSONEncoder().encode(archive)
        defer { data.resetBytes(in: 0..<data.count) }
        try store.save(data, deviceID: deviceID)
    }
}

@MainActor final class MirrorLabUnlockSettingsModel: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var failure: String?
    @Published private(set) var busy = false
    private var deviceID: String?
    private let owner: MirrorLabUnlockOwner
    private var observer: NSObjectProtocol?
    private var revision = 0
    init(owner: MirrorLabUnlockOwner = .shared, observe: Bool = true) {
        self.owner = owner
        guard observe else { return }
        observer = DistributedNotificationCenter.default().addObserver(
            forName: MirrorLabUnlockPreferences.changedNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.reload() }
        }
    }
    isolated deinit { if let observer { DistributedNotificationCenter.default().removeObserver(observer) } }
    func select(deviceID: String?) async {
        guard self.deviceID != deviceID else { return }
        self.deviceID = deviceID
        enabled = false
        failure = nil
        await reload()
    }
    func reload() async { await update(enabled: nil) }
    func setEnabled(_ value: Bool) async { await update(enabled: value) }
    private func update(enabled value: Bool?) async {
        revision += 1
        let attempt = revision
        guard let deviceID, !deviceID.isEmpty else {
            enabled = false
            failure = nil
            busy = false
            return
        }
        busy = true
        defer { if revision == attempt { busy = false } }
        do {
            let access = owner.access(deviceID: deviceID)
            let metadata: MirrorLabUnlockMetadata
            if let value {
                metadata = try await access.setAutomatic(value)
            } else {
                metadata = try await access.metadata()
            }
            guard revision == attempt else { return }
            enabled = metadata.automatic
            failure = metadata.notice.flatMap(MirrorLabUnlockMacroError.init(rawValue:))?.localizedDescription
        } catch {
            guard revision == attempt else { return }
            failure = ((error as? MirrorLabUnlockMacroError) ?? .storage).localizedDescription
        }
    }
}
