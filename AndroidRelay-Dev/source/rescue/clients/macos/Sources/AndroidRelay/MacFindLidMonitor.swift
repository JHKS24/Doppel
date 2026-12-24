import AndroidRelayCore
import Foundation
import IOKit
import IOKit.pwr_mgt

final class MacFindLidMonitor: @unchecked Sendable {
    static let shared = MacFindLidMonitor()
    private static let clamshellStateChange: UInt32 = (0x38 << 26) | (13 << 14) | 0x100
    private var port: IONotificationPortRef?
    private var observer: io_object_t = 0

    static func read() -> MacFindLid {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != IO_OBJECT_NULL else { return .unknown }
        defer { IOObjectRelease(root) }
        return read(root)
    }

    private static func read(_ root: io_service_t) -> MacFindLid {
        let property = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
        guard let closed = property?.takeRetainedValue() as? Bool else { return .unknown }
        return closed ? .closed : .open
    }

    @MainActor func start() {
        guard port == nil else { return }
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != IO_OBJECT_NULL else { return }
        defer { IOObjectRelease(root) }
        guard let source = IONotificationPortCreate(kIOMainPortDefault) else { return }
        IONotificationPortSetDispatchQueue(source, .main)
        let result = IOServiceAddInterestNotification(
            source, root, kIOGeneralInterest,
            { _, root, kind, _ in
                guard kind == MacFindLidMonitor.clamshellStateChange else { return }
                let state = MacFindLidMonitor.read(root)
                Task { await MacFinderController.shared.lidChanged(state) }
            }, nil, &observer)
        guard result == KERN_SUCCESS else {
            IONotificationPortDestroy(source)
            return
        }
        port = source
    }

    deinit {
        if observer != 0 { IOObjectRelease(observer) }
        if let port { IONotificationPortDestroy(port) }
    }
}
