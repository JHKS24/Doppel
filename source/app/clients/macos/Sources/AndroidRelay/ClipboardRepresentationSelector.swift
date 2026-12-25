import AndroidRelayCore
import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor enum ClipboardRepresentationSelector {
    static func access(_ board: NSPasteboard) -> ClipboardCaptureAccess {
        if #available(macOS 15.4, *) {
            switch board.accessBehavior {
            case .alwaysAllow: return .allowed
            case .alwaysDeny: return .denied
            case .ask, .default: return .mayPrompt
            @unknown default: return .unknown
            }
        }
        return .legacy
    }

    static func read(_ board: NSPasteboard, oneTimeSensitive: Bool = false) async throws -> ClipboardCapturedContent {
        if !oneTimeSensitive && !ClipboardPrivacy.permits(board) { return .protected }
        guard let types = board.types else { throw unavailable(board) }
        if types.isEmpty { return .empty }
        if types.contains(.fileURL) {
            guard let path = board.string(forType: .fileURL) else { throw unavailable(board) }
            guard let url = URL(string: path), url.isFileURL else { throw ProductError.invalidFile }
            guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) else {
                return .unsupported
            }
            let task = Task.detached(priority: .utility) {
                try Task.checkCancellation()
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true,
                    let count = values.fileSize, count > 0, count <= ClipboardTuning.maximumImageBytes
                else { throw ProductError.invalidFile }
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                try Task.checkCancellation()
                return data
            }
            let data = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            return .image(ClipboardImageRepresentation(data: data, pasteboardType: type.identifier))
        }
        if ClipboardImageSender.hasImage(board) {
            if let image = try ClipboardImageSender.imageRepresentation(board) { return .image(image) }
            throw unavailable(board)
        }
        if let text = board.string(forType: .string) {
            if !oneTimeSensitive && ClipboardTextPrivacy.requiresOneTime(text) { return .protected }
            return text.isEmpty ? .empty : .text(text)
        }
        if types.contains(.string) { throw unavailable(board) }
        return .unsupported
    }
    private static func unavailable(_ board: NSPasteboard) -> ClipboardCaptureIssue {
        switch access(board) {
        case .denied: return .accessDenied
        case .mayPrompt, .unknown: return .permissionRequired
        case .legacy, .allowed: return .unavailable
        }
    }
}
