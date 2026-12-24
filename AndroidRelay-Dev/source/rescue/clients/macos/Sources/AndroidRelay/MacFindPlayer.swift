@preconcurrency import AVFAudio
import AndroidRelayCore
import AppKit
import Combine
import CoreAudio
import Foundation

@MainActor protocol MacFindPlaying: AnyObject, Sendable {
    func start(
        _ samples: MacFindSamples, authorized: @escaping @Sendable () -> Bool,
        muted: @escaping @Sendable () -> Void
    ) async throws -> Int64
    func stop(muteKey: Bool)
}

@MainActor private final class MacFindAudioEngine {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var tapping = false

    func prepare(_ samples: MacFindSamples, device: AudioDeviceID? = nil) throws -> AVAudioPCMBuffer {
        let buffer = try MacFindFile.buffer(samples)
        if let device {
            try engine.outputNode.auAudioUnit.setDeviceID(device)
            guard engine.outputNode.auAudioUnit.deviceID == device else { throw MacControlHardwareError.noAudioDevice }
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: buffer.format)
        engine.prepare()
        try engine.start()
        if let device, engine.outputNode.auAudioUnit.deviceID != device { throw MacControlHardwareError.noAudioDevice }
        return buffer
    }

    func loop(_ buffer: AVAudioPCMBuffer, started: AsyncStream<Int64>.Continuation) {
        tapping = true
        player.installTap(onBus: 0, bufferSize: 512, format: nil, block: Self.firstSamples(started))
        player.scheduleBuffer(buffer, at: nil, options: .loops)
        player.play()
    }

    nonisolated private static func firstSamples(_ event: AsyncStream<Int64>.Continuation) -> AVAudioNodeTapBlock {
        { buffer, _ in
            guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            let values = UnsafeBufferPointer(start: data, count: Int(buffer.frameLength))
            if values.contains(where: { abs($0) > 0.00001 }) {
                event.yield(Int64(Date().timeIntervalSince1970 * 1000))
                event.finish()
            }
        }
    }

    func once(_ buffer: AVAudioPCMBuffer, completed: @escaping @Sendable () -> Void) {
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in completed() }
        player.play()
    }

    func endTap() {
        if tapping {
            tapping = false
            player.removeTap(onBus: 0)
        }
    }

    func stop() {
        if player.engine != nil { player.stop() }
        endTap()
        engine.stop()
    }
}

@MainActor final class MacFindPlayer: MacFindPlaying {
    private let engine = MacFindAudioEngine()
    private let volume = MacFindVolume.system
    private var signal: AsyncStream<Int64>.Continuation?
    private var stopped = false
    private var termination: AnyCancellable?

    func start(
        _ samples: MacFindSamples, authorized: @escaping @Sendable () -> Bool,
        muted: @escaping @Sendable () -> Void
    ) async throws -> Int64 {
        guard !stopped, authorized() else { throw MacControlErrorCode.stale }
        MacFindPreview.shared.stop()
        let target = try volume.target()
        let buffer = try engine.prepare(samples, device: target.objectID)
        guard authorized() else { throw MacControlErrorCode.stale }
        termination = NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in self?.stop(muteKey: false) }
        let (events, continuation) = AsyncStream<Int64>.makeStream(bufferingPolicy: .bufferingOldest(1))
        signal = continuation
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            continuation.finish()
        }
        defer {
            timeout.cancel()
            engine.endTap()
            signal = nil
        }
        try volume.raise(
            target,
            ready: { [weak self] in
                guard let self, !self.stopped, self.signal != nil, authorized() else {
                    continuation.finish()
                    return
                }
                self.engine.loop(buffer, started: continuation)
            },
            muted: {
                if let session = CGSessionCopyCurrentDictionary() as? [String: Any],
                    session["CGSSessionScreenIsLocked"] as? Bool == true
                {
                    muted()
                }
            })
        for await first in events { return first }
        throw MacControlHardwareError.executionFailed
    }

    func stop(muteKey: Bool) {
        guard !stopped else { return }
        stopped = true
        signal?.finish()
        engine.stop()
        try? volume.restore(muteKey: muteKey)
        termination = nil
    }
}

@MainActor final class MacFindDeviceChanges {
    private var observed: [AudioObjectPropertyAddress] = []
    private let device: AudioDeviceID
    private let block: AudioObjectPropertyListenerBlock

    init(device: AudioDeviceID, changed: @escaping @MainActor @Sendable () -> Void) {
        self.device = device
        block = { _, _ in Task { @MainActor in changed() } }
        for var address in [
            CoreAudioMacVolume.muteAddress, CoreAudioMacVolume.volumeAddress,
            AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain),
        ] {
            if AudioObjectAddPropertyListenerBlock(device, &address, .main, block) == noErr { observed.append(address) }
        }
    }

    func cancel() {
        for var address in observed { AudioObjectRemovePropertyListenerBlock(device, &address, .main, block) }
        observed.removeAll()
    }
}

@MainActor final class MacFindPreview: ObservableObject {
    static let shared = MacFindPreview()
    @Published private(set) var playing: String?
    private var engine: MacFindAudioEngine?
    private var task: Task<Void, Never>?
    private var generation = UUID()

    func toggle(_ id: String, failed: @escaping @MainActor () -> Void) {
        let again = playing == id
        stop()
        guard !again else { return }
        playing = id
        let current = generation
        task = Task {
            do {
                let samples = try await Task.detached { try MacFindSoundStore.application.samples(id).preview }.value
                guard generation == current else { return }
                let instance = MacFindAudioEngine()
                engine = instance
                let buffer = try instance.prepare(samples)
                instance.once(buffer) { [weak self] in
                    Task { @MainActor in if self?.generation == current { self?.stop() } }
                }
            } catch {
                guard generation == current else { return }
                stop()
                failed()
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        generation = UUID()
        engine?.stop()
        engine = nil
        playing = nil
    }
}
