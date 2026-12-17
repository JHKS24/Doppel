import Darwin
import Foundation
import OSLog

public final class IndependentStageTrace: @unchecked Sendable {
    public static let runParameter = "engineStageRun"
    public static let defaultsDomain = "local.androidrelay.engine-bench"
    public static var stageRun: String? {
        UserDefaults(suiteName: defaultsDomain)?.string(forKey: "StageRun")
    }
    public static func validRun(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 40
            && value.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }
    }
    public enum Stage: Int, Sendable {
        case capture = 1, encoderInput, encoderOutput, shellHandoff, companionReceive, send
        case macReceive = 10, brokerHandoff, hostReceive, decodeOutput, presenterOffer, display, replaced
        case sourcePTS = 20
    }
    private struct Entry {
        var generation: Int = 0, pts: Int64 = 0, stage: Int = 0
        var seconds: Double = 0
    }
    private let lock = NSLock()
    private var entries: [Entry]
    private var count = 0, cursor = 0, overwritten = 0, closed = false
    private let run: String, role: String
    private let epoch = Date().timeIntervalSince1970
    private let monotonic = ProcessInfo.processInfo.systemUptime
    public init(run: String, role: String, capacity: Int = 131072) throws {
        guard Self.validRun(run), Self.validRun(role), capacity > 0 else { throw V2Error.invalid }
        self.run = run
        self.role = role
        entries = Array(repeating: Entry(), count: capacity)
    }
    public func record(_ stage: Stage, generation: Int, pts: Int64, at: Double = ProcessInfo.processInfo.systemUptime) {
        lock.withLock {
            guard !closed else { return }
            entries[cursor] = Entry(generation: generation, pts: pts, stage: stage.rawValue, seconds: at)
            cursor = (cursor + 1) % entries.count
            if count == entries.count { overwritten += 1 } else { count += 1 }
        }
    }
    public func packet(_ stage: Stage, _ bytes: Data, at: Double = ProcessInfo.processInfo.systemUptime) {
        bytes.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            guard p.count >= 80, p[0] == 82, p[1] == 86, p[2] == 70, p[3] == 80,
                p[68] == 0, p[69] == 0
            else { return }
            func integer(_ offset: Int, _ size: Int) -> UInt64 {
                var value: UInt64 = 0
                for i in offset..<offset + size { value = value << 8 | UInt64(p[i]) }
                return value
            }
            record(stage, generation: Int(integer(28, 4)), pts: Int64(clamping: integer(52, 8)), at: at)
        }
    }
    public func finish(directory: URL? = nil) throws {
        let text: String? = lock.withLock {
            guard !closed else { return nil }
            closed = true
            var result =
                "# engine-stages-v1 run=\(run) records=\(count) epoch=\(epoch) monotonic=\(monotonic) end_epoch=\(Date().timeIntervalSince1970) end_monotonic=\(ProcessInfo.processInfo.systemUptime) overwritten=\(overwritten)\ngeneration,pts_us,stage,monotonic_s\n"
            let first = count == entries.count ? cursor : 0
            for i in 0..<count {
                let e = entries[(first + i) % entries.count]
                result += "\(e.generation),\(e.pts),\(e.stage),\(e.seconds)\n"
            }
            entries.removeAll()
            return result
        }
        guard let text else { return }
        let folder =
            directory
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(RelayIdentity.current.storageName).appendingPathComponent("EngineStages")
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent("\(run)-\(role)-\(UUID().uuidString).csv")
        let descriptor = Darwin.open(file.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }
    public func finishReportingFailure() {
        do { try finish() } catch {
            Logger(subsystem: Self.defaultsDomain, category: "stages").error("stageTrace.writeFailed")
        }
    }
}
