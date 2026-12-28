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

    static func type(name: String, mime: String) -> UTType {
        let ext = (name as NSString).pathExtension
        if !ext.isEmpty, let type = UTType(filenameExtension: ext) { return type }
        return UTType(mimeType: mime.baseMIMEType) ?? .data
    }

    func begin(_ items: [ProductRecentItem], kind: ProductRecentKind, root: ProductRoot) {
        guard !dragging, let device = root.recentContent.receiveDevice(for: items, kind: kind) else { return }
        begin(
            items.map { item in
                let type = Self.type(name: item.name, mime: item.mime)
                let promise = PhoneFilePromise(name: item.name) { url in
                    try await root.receivePromise(item, kind: kind, device: device, at: url)
                }
                return (promise.provider(type: type), type)
            })
    }

    func beginSaved(_ urls: [URL]) {
        begin(urls.map { ($0 as NSURL, UTType(filenameExtension: $0.pathExtension) ?? .data) })
    }

    private func begin(_ files: [(any NSPasteboardWriting, UTType)]) {
        guard !dragging, !files.isEmpty, let event = NSApp.currentEvent, event.type == .leftMouseDragged,
            let view = event.window?.contentView
        else { return }
        let point = view.convert(event.locationInWindow, from: nil)
        let writers = files.map { source, type in
            let writer = NSDraggingItem(pasteboardWriter: source)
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
