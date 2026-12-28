@preconcurrency import AVFAudio
import AndroidRelayCore
import AudioToolbox
import Foundation

enum MacFindFile {
    static let frames = MacFindSamples.rate * 20

    static func samples(_ url: URL, imported: Bool = false) throws -> MacFindSamples {
        let file = try AVAudioFile(forReading: url)
        let source = file.processingFormat
        if imported {
            guard file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC,
                source.channelCount == 1, file.length <= Int64(source.sampleRate * 20.25)
            else { throw MacControlHardwareError.executionFailed }
        }
        guard source.channelCount > 0, source.channelCount <= 32, source.sampleRate > 0,
            let target = AVAudioFormat(standardFormatWithSampleRate: Double(MacFindSamples.rate), channels: 1),
            let converter = AVAudioConverter(from: source, to: target),
            let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(frames)),
            let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 8192)
        else {
            throw MacControlHardwareError.executionFailed
        }
        converter.downmix = true
        let reader = Input(file: file, buffer: input)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { count, result in
            reader.read(count: count, result: result)
        }
        guard !reader.failed, status != .error, output.frameLength > 0, let channel = output.floatChannelData?[0]
        else { throw MacControlHardwareError.executionFailed }
        let values = Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
        guard values.allSatisfy(\.isFinite), values.contains(where: { abs($0) > 0.0001 }) else {
            throw MacControlHardwareError.executionFailed
        }
        return .init(mono: values)
    }

    private final class Input: @unchecked Sendable {
        let file: AVAudioFile
        let buffer: AVAudioPCMBuffer
        var failed = false
        init(file: AVAudioFile, buffer: AVAudioPCMBuffer) {
            self.file = file
            self.buffer = buffer
        }
        func read(count: AVAudioPacketCount, result: UnsafeMutablePointer<AVAudioConverterInputStatus>)
            -> AVAudioBuffer?
        {
            guard file.framePosition < file.length else {
                result.pointee = .endOfStream
                return nil
            }
            do {
                try file.read(into: buffer, frameCount: min(buffer.frameCapacity, count))
                if buffer.frameLength > 0 {
                    result.pointee = .haveData
                    return buffer
                }
            } catch { failed = true }
            result.pointee = .endOfStream
            return nil
        }
    }

    static func buffer(_ samples: MacFindSamples) throws -> AVAudioPCMBuffer {
        let count = AVAudioFrameCount(samples.mono.count)
        guard count > 0,
            let format = AVAudioFormat(standardFormatWithSampleRate: Double(MacFindSamples.rate), channels: 1),
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
            let destination = buffer.floatChannelData?[0]
        else { throw MacControlHardwareError.executionFailed }
        buffer.frameLength = count
        samples.mono.withUnsafeBufferPointer { destination.update(from: $0.baseAddress!, count: $0.count) }
        return buffer
    }

    static func encode(_ samples: MacFindSamples, to url: URL) throws {
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: MacFindSamples.rate, AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64_000,
            ])
        try file.write(from: buffer(samples))
    }
}

extension MacFindLibrary {
    mutating func addSound(_ sound: MacFindSound) {
        var name = sound.name
        var base = name
        var copy = 1
        while sounds.contains(where: { $0.name == name }) {
            copy += 1
            let number = " (\(copy))"
            while !MacFindContract.validName(base + number) { base.removeLast() }
            name = base + number
        }
        sounds.append(MacFindSound(id: sound.id, name: name))
        selected = sound.id
    }
}

struct MacFindSoundStore: Sendable {
    static var application: Self {
        Self(
            root: URL.applicationSupportDirectory.appending(path: RelayIdentity.current.storageName).appending(
                path: "MacFind"))
    }
    let root: URL
    private var index: URL { root.appending(path: "sounds.json") }
    private func file(_ id: String) throws -> URL {
        guard MacFindContract.custom(id) else { throw MacControlErrorCode.invalidRequest }
        return root.appending(path: id + ".m4a")
    }

    func load() -> MacFindLibrary {
        guard let bytes = try? Data(contentsOf: index),
            let value = try? JSONDecoder().decode(MacFindLibrary.self, from: bytes),
            value.valid
        else { return .init() }
        return value
    }

    func audio(_ id: String) throws -> Data {
        let bytes = try Data(contentsOf: file(id), options: .mappedIfSafe)
        guard (1...MacFindContract.maximumBytes).contains(bytes.count) else {
            throw MacControlHardwareError.executionFailed
        }
        return bytes
    }

    func samples(_ id: String) throws -> MacFindSamples {
        if let tone = MacFindTone(rawValue: id) { return MacFindSamples(tone) }
        return try MacFindFile.samples(file(id), imported: true)
    }

    func ringing(_ id: String) -> MacFindSamples {
        guard let sound = try? samples(id) else { return MacFindSamples(.bell) }
        guard MacFindContract.custom(id), let start = sound.mono.firstIndex(where: { abs($0) > 0.0001 }),
            start > 0
        else { return sound }
        return .init(mono: Array(sound.mono.dropFirst(start)))
    }

    func prepare(_ source: URL) throws -> MacFindInput {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let samples = try MacFindFile.samples(source)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let temporary = try file(UUID().uuidString.lowercased())
        defer { try? FileManager.default.removeItem(at: temporary) }
        try MacFindFile.encode(samples, to: temporary)
        let original = source.lastPathComponent.unicodeScalars.reduce(into: "") { name, scalar in
            if !CharacterSet.controlCharacters.contains(scalar) { name.unicodeScalars.append(scalar) }
        }
        let name = MacFindContract.validName(original) ? original : L10n.render("소리") + ".m4a"
        let result = MacFindInput(.add, name: name, audio: try Data(contentsOf: temporary))
        guard result.valid else { throw MacControlHardwareError.executionFailed }
        return result
    }

    func stage(_ input: MacFindInput) throws -> MacFindSound {
        guard input.valid, input.operation == .add, let name = input.name, let audio = input.audio else {
            throw MacControlErrorCode.invalidRequest
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let sound = MacFindSound(id: UUID().uuidString.lowercased(), name: name)
        let url = try file(sound.id)
        try audio.write(to: url, options: .atomic)
        do { _ = try MacFindFile.samples(url, imported: true) } catch {
            remove(sound.id)
            throw error
        }
        return sound
    }

    func remove(_ id: String) {
        if let url = try? file(id) { try? FileManager.default.removeItem(at: url) }
    }

    func save(_ value: MacFindLibrary) throws {
        guard value.valid else { throw MacControlErrorCode.invalidRequest }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: index, options: .atomic)
    }
}
