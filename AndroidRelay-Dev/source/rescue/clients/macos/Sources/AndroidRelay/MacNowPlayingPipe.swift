import AndroidRelayCore
import Darwin
import Foundation

enum MacNowPlayingRequest: Encodable, Sendable {
    case command(MacMediaInput, forCall: Bool)
    case artwork(revision: String, pixels: Int)

    private enum Keys: CodingKey { case call, revision, pixels }
    func encode(to encoder: Encoder) throws {
        switch self {
        case .command(let input, let call):
            try input.encode(to: encoder)
            if call {
                var fields = encoder.container(keyedBy: Keys.self)
                try fields.encode(true, forKey: .call)
            }
        case .artwork(let revision, let pixels):
            var fields = encoder.container(keyedBy: Keys.self)
            try fields.encode(revision, forKey: .revision)
            try fields.encode(pixels, forKey: .pixels)
        }
    }
}

struct MacNowPlayingPipe: Sendable {
    let output: AsyncStream<Data>
    let send: @Sendable (MacNowPlayingRequest) throws -> Void
    let close: @Sendable () -> Void

    static func bundled() throws -> Self {
        guard let library = Bundle.main.privateFrameworksURL?.appendingPathComponent("DoppelNowPlaying.dylib"),
            FileManager.default.isReadableFile(atPath: library.path)
        else { throw MacControlErrorCode.unsupported }
        return try launch(library: library)
    }

    static func launch(library: URL) throws -> Self {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        let loader = """
            use DynaLoader ();
            my $file = shift;
            my $lib = DynaLoader::dl_load_file($file, 0) or exit 2;
            my $start = DynaLoader::dl_find_symbol($lib, 'doppel_now_playing') or exit 2;
            DynaLoader::dl_install_xsub('main::observe', $start, $file);
            observe();
            """
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = ["-e", loader, "--", library.path]
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw MacControlErrorCode.executionFailed }
        let (stream, sink) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(64))
        try process.run()
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        reader.readabilityHandler = { handle in
            let chunk = (try? ScreenGuardPipe.readChunk(from: handle)) ?? Data()
            if !chunk.isEmpty, case .enqueued = sink.yield(chunk) { return }
            handle.readabilityHandler = nil
            sink.finish()
        }
        return .init(
            output: stream,
            send: { input in
                var line = try JSONEncoder().encode(input)
                line.append(10)
                try writer.write(contentsOf: line)
            },
            close: {
                try? writer.close()
                reader.readabilityHandler = nil
                try? reader.close()
                sink.finish()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
                    if process.isRunning { process.terminate() }
                }
            })
    }
}

struct MacNowPlayingEvent: Decodable, Sendable {
    let player: MacMediaPlayer?
    let trackKey: String?
    let timeStamp: Double?
    let callCommands: [MacMediaInput.Operation]?
    let callAccepted: Bool?
    let hasArtwork: Bool?
    let artwork: MacMediaArtwork?
}

struct MacNowPlayingLines {
    private var buffer = Data()

    mutating func append(_ chunk: Data) throws -> [MacNowPlayingEvent] {
        var result: [MacNowPlayingEvent] = []
        var remaining = chunk
        while !remaining.isEmpty {
            let end = remaining.firstIndex(of: 10) ?? remaining.endIndex
            buffer.append(remaining[..<end])
            let picture = buffer.first == UInt8(ascii: "@")
            guard buffer.count <= (picture ? 161_024 : 8192) else { throw MacControlErrorCode.invalidRequest }
            guard end != remaining.endIndex else { break }
            let event = try JSONDecoder().decode(MacNowPlayingEvent.self, from: buffer.dropFirst(picture ? 1 : 0))
            guard (event.artwork != nil) == picture else { throw MacControlErrorCode.invalidRequest }
            if let player = event.player, player.commands == nil || player.artwork != nil {
                throw MacControlErrorCode.invalidRequest
            }
            result.append(event)
            buffer.removeAll()
            remaining = remaining[(end + 1)...]
        }
        return result
    }
}
