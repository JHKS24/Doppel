import AndroidRelayCore
import AppKit
import ApplicationServices
import Foundation

struct MacBannerAXSchema: Sendable {
    let osVersion: OperatingSystemVersion
    let containerIdentifier: String
    let containerRole: String
    let closeButtonIdentifier: String?
    let exactCloseValidated: Bool
}

@MainActor final class SystemMacBannerAccess: MacBannerAccess {
    private struct Handle {
        let window: AXUIElement, container: AXUIElement
        let button: AXUIElement?
        let observation: MacBannerObservation
    }
    private let schema: MacBannerAXSchema?
    private var pid: pid_t?
    private var handles: [Handle] = []
    nonisolated init(schema: MacBannerAXSchema? = nil) { self.schema = schema }
    func trusted() -> Bool { AXIsProcessTrusted() }
    func supported() -> Bool {
        guard let schema, !schema.containerIdentifier.isEmpty, schema.containerIdentifier.utf8.count <= 256,
            [kAXGroupRole as String, kAXWindowRole as String].contains(schema.containerRole)
        else { return false }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return schema.osVersion.majorVersion == os.majorVersion && schema.osVersion.minorVersion == os.minorVersion
            && schema.osVersion.patchVersion == os.patchVersion
    }
    private func isSystemCenter(_ app: NSRunningApplication) -> Bool {
        app.bundleIdentifier == "com.apple.notificationcenterui" && !app.isTerminated
            && app.bundleURL?.resolvingSymlinksInPath().path == "/System/Library/CoreServices/NotificationCenter.app"
    }
    func clear() {
        handles.removeAll()
        pid = nil
    }
    func snapshot() throws -> MacBannerSnapshot {
        guard trusted() else {
            clear()
            throw MacControlErrorCode.permissionDenied
        }
        guard let schema, supported() else {
            clear()
            throw MacControlErrorCode.unsupported
        }
        guard let app = NSWorkspace.shared.runningApplications.first(where: { isSystemCenter($0) }) else {
            clear()
            return .init(observations: [], visibleIDs: [])
        }
        if pid != app.processIdentifier {
            clear()
            pid = app.processIdentifier
        }
        let deadline = ContinuousClock.now + .milliseconds(150)
        let root = AXUIElementCreateApplication(app.processIdentifier)
        let windows = try elements(root, kAXWindowsAttribute, maximum: 32, deadline: deadline, required: true)
        var next: [Handle] = []
        var visibleIDs = Set<String>()
        var visited = 0
        for window in windows {
            var queue: [(AXUIElement, Int)] = [(window, 0)]
            var nextElement = 0
            while nextElement < queue.count {
                let (element, depth) = queue[nextElement]
                nextElement += 1
                visited += 1
                guard visited <= 256, depth <= 12, ContinuousClock.now < deadline else {
                    throw MacControlErrorCode.leaseBusy
                }
                let previous = handles.first { CFEqual($0.window, window) && CFEqual($0.container, element) }
                let identifier = try string(element, kAXIdentifierAttribute, deadline: deadline)
                let role = try string(element, kAXRoleAttribute, deadline: deadline, required: true)
                if previous != nil || identifier == schema.containerIdentifier && role == schema.containerRole {
                    let id = previous?.observation.id ?? UUID().uuidString
                    visibleIDs.insert(id)
                    guard identifier == schema.containerIdentifier, role == schema.containerRole else {
                        throw MacControlErrorCode.unsupported
                    }
                    var texts: [String] = []
                    var button: AXUIElement?
                    var contents = [element]
                    var count = 0
                    while count < contents.count {
                        let child = contents[count]
                        count += 1
                        visited += 1
                        guard count <= 128, visited <= 256, ContinuousClock.now < deadline else {
                            throw MacControlErrorCode.leaseBusy
                        }
                        let role = try string(child, kAXRoleAttribute, deadline: deadline, required: true)
                        if role == kAXStaticTextRole as String,
                            let value = try string(child, kAXValueAttribute, deadline: deadline, required: true),
                            !value.isEmpty
                        {
                            guard texts.count < 32, value.utf8.count <= 8192 else {
                                throw MacControlErrorCode.unsupported
                            }
                            texts.append(value)
                        }
                        if schema.exactCloseValidated, let closeID = schema.closeButtonIdentifier,
                            role == kAXButtonRole as String,
                            try string(child, kAXIdentifierAttribute, deadline: deadline) == closeID
                        {
                            guard button == nil else { throw MacControlErrorCode.unsupported }
                            try prepare(child, deadline: deadline)
                            var actions: CFArray?
                            if AXUIElementCopyActionNames(child, &actions) == .success,
                                let names = actions as? [String], names.count <= 16,
                                names.contains(kAXPressAction as String)
                            {
                                button = child
                            }
                        }
                        contents += try children(child, role: role, deadline: deadline)
                    }
                    let title = try Self.requiredTitle(texts)
                    let body = texts.dropFirst().joined(separator: "\n")
                    guard body.utf8.count <= 8192 else { throw MacControlErrorCode.unsupported }
                    let observation = MacBannerObservation(
                        id: id,
                        title: title, body: body,
                        observedAt: previous?.observation.observedAt ?? Int64(Date().timeIntervalSince1970 * 1000),
                        canClose: button != nil)
                    next.append(.init(window: window, container: element, button: button, observation: observation))
                    guard next.count <= 128 else { throw MacControlErrorCode.unsupported }
                } else {
                    queue += try children(element, role: role, deadline: deadline).map { ($0, depth + 1) }
                }
            }
        }
        handles = next
        return .init(observations: next.map(\.observation), visibleIDs: visibleIDs)
    }
    func close(_ expected: MacBannerObservation, authorized: @escaping @Sendable () -> Bool) throws {
        guard trusted(), schema?.exactCloseValidated == true else { throw MacControlErrorCode.unsupported }
        guard try snapshot().observations.contains(expected),
            let handle = handles.first(where: { $0.observation == expected }),
            let button = handle.button, let pid,
            NSWorkspace.shared.runningApplications.contains(where: { $0.processIdentifier == pid && isSystemCenter($0) }
            ),
            authorized()
        else { throw MacControlErrorCode.stale }
        guard AXUIElementSetMessagingTimeout(button, 0.02) == .success,
            AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
        else { throw MacControlErrorCode.executionFailed }
    }
    static func requiredTitle(_ texts: [String]) throws -> String {
        guard let title = texts.first, !title.isEmpty else { throw MacControlErrorCode.unsupported }
        return title
    }
    static func checkedArrayCount(error: AXError, count: Int, maximum: Int, required: Bool) throws -> Int {
        if !required && (error == .attributeUnsupported || error == .noValue) { return 0 }
        guard error == .success, count >= 0, count <= maximum else { throw MacControlErrorCode.unsupported }
        return count
    }
    private func children(_ element: AXUIElement, role: String?, deadline: ContinuousClock.Instant) throws
        -> [AXUIElement]
    {
        if [kAXStaticTextRole as String, kAXButtonRole as String, kAXImageRole as String].contains(role ?? "") {
            return []
        }
        return try elements(element, kAXChildrenAttribute, maximum: 64, deadline: deadline, required: true)
    }
    private func prepare(_ element: AXUIElement, deadline: ContinuousClock.Instant) throws {
        guard ContinuousClock.now < deadline else { throw MacControlErrorCode.leaseBusy }
        guard AXUIElementSetMessagingTimeout(element, 0.02) == .success else { throw MacControlErrorCode.unsupported }
    }
    private func string(
        _ element: AXUIElement, _ name: String, deadline: ContinuousClock.Instant, required: Bool = false
    ) throws -> String? {
        try prepare(element, deadline: deadline)
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        if !required && (error == .attributeUnsupported || error == .noValue) { return nil }
        guard error == .success, let string = value as? String else { throw MacControlErrorCode.unsupported }
        return string
    }
    private func elements(
        _ element: AXUIElement, _ name: String, maximum: Int, deadline: ContinuousClock.Instant, required: Bool = false
    ) throws -> [AXUIElement] {
        try prepare(element, deadline: deadline)
        var count: CFIndex = 0
        let error = AXUIElementGetAttributeValueCount(element, name as CFString, &count)
        let available = try Self.checkedArrayCount(error: error, count: count, maximum: maximum, required: required)
        guard available > 0 else { return [] }
        try prepare(element, deadline: deadline)
        var value: CFArray?
        guard AXUIElementCopyAttributeValues(element, name as CFString, 0, count, &value) == .success,
            let elements = value as? [AXUIElement], elements.count == count
        else { throw MacControlErrorCode.unsupported }
        return elements
    }
}
