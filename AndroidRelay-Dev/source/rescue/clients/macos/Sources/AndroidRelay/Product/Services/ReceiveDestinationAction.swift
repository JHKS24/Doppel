import Combine
import Foundation

@MainActor final class ReceiveDestinationAction: ObservableObject {
    enum Purpose { case receive, openFolder }
    enum State: Equatable { case idle, resolving, ready(URL), needsSelection, failed }
    @Published private(set) var state: State = .idle
    @Published private(set) var pendingItemID: String?
    private let resolve: @Sendable () async throws -> URL
    private var generation = UUID()
    init(resolve: @escaping @Sendable () async throws -> URL = { try await ProductReceiveDestination.directoryAsync() })
    { self.resolve = resolve }
    func directory(for itemID: String? = nil, purpose: Purpose = .receive) async -> URL? {
        let token = UUID()
        generation = token
        pendingItemID = itemID
        state = .resolving
        do {
            let url = try await resolve()
            try await Task.detached(priority: .utility) {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
                    (purpose == .receive
                        ? FileManager.default.isWritableFile(atPath: url.path)
                        : FileManager.default.isReadableFile(atPath: url.path))
                else { throw CocoaError(.fileWriteNoPermission) }
            }.value
            guard token == generation, !Task.isCancelled else { return nil }
            state = .ready(url)
            return url
        } catch {
            guard token == generation else { return nil }
            state = .needsSelection
            return nil
        }
    }
    func cancel() {
        generation = UUID()
        pendingItemID = nil
        state = .idle
    }
}
