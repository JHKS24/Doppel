import Foundation
import IOKit

protocol USBDeviceObserving: AnyObject, Sendable {
    var adbInterfaceCount: Int { get }
    var adbSerials: Set<String> { get }
    func start(onChange: @escaping @Sendable () -> Void) throws
    func stop()
}
extension USBDeviceObserving { var adbSerials: Set<String> { [] } }

final class USBDeviceMonitor: USBDeviceObserving, @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.androidrelay.usb-events")
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var attachedIterators = Set<io_iterator_t>()
    private var interfaceIterators = Set<io_iterator_t>()
    private var adbInterfaces = Set<UInt64>()
    private var serials: [UInt64: String] = [:]
    var adbInterfaceCount: Int { queue.sync { adbInterfaces.count } }
    var adbSerials: Set<String> { queue.sync { Set(serials.values) } }
    private var onChange: (@Sendable () -> Void)?

    func start(onChange: @escaping @Sendable () -> Void) throws {
        try queue.sync {
            guard port == nil else { return }
            guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
                throw MonitorError.registration(kIOReturnNoResources)
            }
            self.port = port
            self.onChange = onChange
            IONotificationPortSetDispatchQueue(port, queue)
            do {
                for serviceClass in ["IOUSBHostDevice", "IOUSBHostInterface"] {
                    for notification in [kIOFirstMatchNotification, kIOTerminatedNotification] {
                        var iterator: io_iterator_t = 0
                        let result = IOServiceAddMatchingNotification(
                            port, notification,
                            IOServiceMatching(serviceClass),
                            { context, iterator in
                                guard let context else { return }
                                let owner = Unmanaged<USBDeviceMonitor>.fromOpaque(context).takeUnretainedValue()
                                if owner.drain(iterator) { owner.onChange?() }
                            }, Unmanaged.passUnretained(self).toOpaque(), &iterator)
                        guard result == KERN_SUCCESS else { throw MonitorError.registration(result) }
                        iterators.append(iterator)
                        if notification == kIOFirstMatchNotification { attachedIterators.insert(iterator) }
                        if serviceClass == "IOUSBHostInterface" { interfaceIterators.insert(iterator) }
                        _ = drain(iterator)
                    }
                }
            } catch {
                close()
                throw error
            }
        }
    }

    func stop() { queue.sync { close() } }
    deinit { stop() }

    private func drain(_ iterator: io_iterator_t) -> Bool {
        var changed = false
        while case let device = IOIteratorNext(iterator), device != 0 {
            if interfaceIterators.contains(iterator) {
                var id: UInt64 = 0
                if IORegistryEntryGetRegistryEntryID(device, &id) == KERN_SUCCESS {
                    if attachedIterators.contains(iterator) {
                        func number(_ key: String) -> Int? {
                            (IORegistryEntryCreateCFProperty(device, key as CFString, kCFAllocatorDefault, 0)?
                                .takeRetainedValue() as? NSNumber)?.intValue
                        }
                        if number("bInterfaceClass") == 255 && number("bInterfaceSubClass") == 66
                            && number("bInterfaceProtocol") == 1
                        {
                            changed = adbInterfaces.insert(id).inserted || changed
                            if let serial = IORegistryEntrySearchCFProperty(
                                device, kIOServicePlane, "USB Serial Number" as CFString,
                                kCFAllocatorDefault,
                                IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? String,
                                !serial.isEmpty
                            {
                                serials[id] = serial
                            }
                        }
                    } else {
                        changed = (adbInterfaces.remove(id) != nil) || changed
                        serials[id] = nil
                    }
                }
            } else {
                changed = true
            }
            IOObjectRelease(device)
        }
        return changed
    }

    private func close() {
        onChange = nil
        for iterator in iterators { IOObjectRelease(iterator) }
        iterators.removeAll()
        attachedIterators.removeAll()
        interfaceIterators.removeAll()
        adbInterfaces.removeAll()
        serials.removeAll()
        if let port { IONotificationPortDestroy(port) }
        port = nil
    }

    private enum MonitorError: LocalizedError {
        case registration(kern_return_t)
        var errorDescription: String? {
            switch self {
            case .registration(let code): "USB 연결 알림을 등록하지 못했어요 (\(code))."
            }
        }
    }
}
