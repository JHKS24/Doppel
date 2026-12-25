import Foundation
import IOKit.ps

extension MacBatteryStatus {
    struct Charge: Equatable { let charging: Bool, externalPower: Bool }
    var charge: Charge? {
        guard case .available(_, let charging, let externalPower) = self else { return nil }
        return Charge(charging: charging, externalPower: externalPower)
    }
}

@MainActor final class MacChargeWatcher {
    private let read: @MainActor () -> MacBatteryStatus
    private let settle: @MainActor () async throws -> Void
    private let changed: @MainActor (MacBatteryStatus) async -> Void
    private var known: MacBatteryStatus.Charge?
    private var delivery: Task<Void, Never>?
    private var source: CFRunLoopSource?

    init(
        observesSystem: Bool = true, read: @escaping @MainActor () -> MacBatteryStatus = MacBatteryStatus.read,
        settle: @escaping @MainActor () async throws -> Void = { try await Task.sleep(for: .seconds(1)) },
        changed: @escaping @MainActor (MacBatteryStatus) async -> Void
    ) {
        self.read = read
        self.settle = settle
        self.changed = changed
        known = read().charge
        if observesSystem { observeSystem() }
    }

    func powerSourceChanged() {
        guard delivery == nil, unannounced() != nil else { return }
        delivery = Task { [weak self, settle, changed] in
            repeat {
                do { try await settle() } catch { break }
                guard let status = self?.unannounced() else { break }
                self?.known = status.charge
                await changed(status)
            } while self?.unannounced() != nil
            self?.delivery = nil
        }
    }

    func finish() async { await delivery?.value }

    private func unannounced() -> MacBatteryStatus? {
        let status = read()
        guard let charge = status.charge, charge != known else { return nil }
        return status
    }

    private func observeSystem() {
        source = IOPSNotificationCreateRunLoopSource(
            { context in
                guard let context else { return }
                let watcher = Unmanaged<MacChargeWatcher>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { watcher.powerSourceChanged() }
            }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
    }

    isolated deinit {
        delivery?.cancel()
        if let source { CFRunLoopSourceInvalidate(source) }
    }
}
