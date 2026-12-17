import AndroidRelayCore
import AppKit
import UniformTypeIdentifiers

final class PhoneFilePromise: NSObject, NSFilePromiseProviderDelegate {
    private let name: String
    private let write: @MainActor @Sendable (URL) async throws -> Void

    init(name: String, write: @escaping @MainActor @Sendable (URL) async throws -> Void) {
        self.name = name
        self.write = write
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { name }

    func filePromiseProvider(
        _ provider: NSFilePromiseProvider, writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        nonisolated(unsafe) let finish = completionHandler
        Task { @MainActor [write] in
            do {
                try await write(url)
                finish(nil)
            } catch { finish(error) }
        }
    }

    @MainActor func provider(type: UTType) -> NSFilePromiseProvider {
        let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: self)
        provider.userInfo = self
        return provider
    }
}

@MainActor final class PhoneFileDragSource: NSObject, NSDraggingSource {
    private var dragging = false

    func begin(_ items: [ProductRecentItem], kind: ProductRecentKind, root: ProductRoot) {
        guard !dragging, let event = NSApp.currentEvent, event.type == .leftMouseDragged,
            let view = event.window?.contentView, let device = root.service.status?.deviceID,
            root.service.isConnected
        else { return }
        let point = view.convert(event.locationInWindow, from: nil)
        let files = items.filter { !$0.isDirectory && FileNamePolicy.issue($0.name) == nil }
        guard !files.isEmpty else { return }
        let writers = files.map { item in
            let type =
                UTType(filenameExtension: (item.name as NSString).pathExtension) ?? UTType(mimeType: item.mime) ?? .data
            let promise = PhoneFilePromise(name: item.name) { url in
                try await root.receivePromise(item, kind: kind, device: device, at: url)
            }
            let writer = NSDraggingItem(pasteboardWriter: promise.provider(type: type))
            writer.setDraggingFrame(
                NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32),
                contents: NSWorkspace.shared.icon(for: type))
            return writer
        }
        dragging = true
        let session = view.beginDraggingSession(with: writers, event: event, source: self)
        session.draggingFormation = .stack
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
        -> NSDragOperation
    {
        context == .outsideApplication ? .copy : []
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragging = false
    }
}
