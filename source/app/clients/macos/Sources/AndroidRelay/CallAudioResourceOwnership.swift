import AndroidRelayCore
import Darwin
import Foundation

@MainActor final class CallAudioResourceOwnership {
    static var applicationURL: URL {
        let directory: URL
        if ProductDiagnostics.isTestExecutable(CommandLine.arguments.first ?? "") {
            directory = FileManager.default.temporaryDirectory
        } else {
            directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("\(RelayIdentity.real.storageName)/Runtime", isDirectory: true)
        }
        return directory.appendingPathComponent("call-audio-hardware.lock")
    }
    private final class PreparedFile: @unchecked Sendable {
        let descriptor: Int32
        init(_ descriptor: Int32) { self.descriptor = descriptor }
        deinit {
            flock(descriptor, LOCK_UN)
            Darwin.close(descriptor)
        }
    }
    private let preparation: Task<PreparedFile?, Never>
    private var file: PreparedFile?
    private var owned = false
    init(url: URL, openFile: @escaping @Sendable (URL) throws -> Int32 = openLockFile) {
        preparation = Task.detached(priority: .utility) { try? PreparedFile(openFile(url)) }
    }
    func prepare() async { file = await preparation.value }
    nonisolated static func openLockFile(_ url: URL) throws -> Int32 {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let descriptor = Darwin.open(url.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return descriptor
    }
    var available: Bool {
        file != nil
    }
    func acquire() -> Bool {
        if owned { return true }
        guard let file, flock(file.descriptor, LOCK_EX | LOCK_NB) == 0 else { return false }
        owned = true
        return true
    }
    func release() {
        if owned, let file {
            flock(file.descriptor, LOCK_UN)
            owned = false
        }
    }
}
