import AndroidRelayCore
import Foundation

actor MirrorEngineDiagnostics {
    static let maximumBytes = 32_768
    private var bytes = Data()
    private var dirty = false
    private var scheduled: Task<Void, Never>?
    private let write: @Sendable (Data) throws -> Void

    init(write: @escaping @Sendable (Data) throws -> Void = MirrorEngineDiagnostics.writeFile) {
        self.write = write
    }

    func append(_ data: Data) {
        guard !data.isEmpty else { return }
        if data.count >= Self.maximumBytes {
            bytes = Data(data.suffix(Self.maximumBytes))
        } else {
            bytes.append(data)
            if bytes.count > Self.maximumBytes {
                bytes = bytes.subdata(in: (bytes.count - Self.maximumBytes)..<bytes.endIndex)
            }
        }
        dirty = true
        guard scheduled == nil else { return }
        scheduled = Task { [weak self] in
            do { try await Task.sleep(for: MirrorTiming.diagnosticFlush) } catch { return }
            await self?.flush()
        }
    }

    func flush() {
        scheduled?.cancel()
        scheduled = nil
        guard dirty else { return }
        dirty = false
        try? write(bytes)
    }

    private nonisolated static func writeFile(_ data: Data) throws {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "\(RelayIdentity.current.name)/Diagnostics")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let url = directory.appending(path: "screen-engine.txt")
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
