import AndroidRelayCore
import Combine
import Darwin
import Foundation

struct ResourceMonitorSnapshot: Equatable, Sendable {
    let cpuPercent: Double?
    let memoryBytes: UInt64?
    let gpuPercent: Double?
    let batteryDischargeWatts: Double?
    let externalPower: Bool
    let thermalState: String?
    let sampledAt: Date
    let cpuPowerWatts: Double?
    let scope: String
    let unsupportedReasons: [String: String]
    let seriesIdentity: String
    let mainCPUPercent: Double?, helperCPUPercent: Double?
    let mainMemoryBytes: UInt64?, helperMemoryBytes: UInt64?
    let diskReadBytes: UInt64?, diskWriteBytes: UInt64?
    let diskReadBytesPerSecond: Double?, diskWriteBytesPerSecond: Double?
    init(
        cpuPercent: Double?, memoryBytes: UInt64?, gpuPercent: Double?, batteryDischargeWatts: Double? = nil,
        externalPower: Bool = false, thermalState: String? = nil, sampledAt: Date,
        cpuPowerWatts: Double? = nil, scope: String = "relay-main-process", unsupportedReasons: [String: String] = [:],
        seriesIdentity: String = "main-process", mainCPUPercent: Double? = nil, helperCPUPercent: Double? = nil,
        mainMemoryBytes: UInt64? = nil, helperMemoryBytes: UInt64? = nil,
        diskReadBytes: UInt64? = nil, diskWriteBytes: UInt64? = nil,
        diskReadBytesPerSecond: Double? = nil, diskWriteBytesPerSecond: Double? = nil
    ) {
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.gpuPercent = gpuPercent
        self.batteryDischargeWatts = batteryDischargeWatts
        self.externalPower = externalPower
        self.thermalState = thermalState
        self.sampledAt = sampledAt
        self.cpuPowerWatts = cpuPowerWatts
        self.scope = scope
        self.unsupportedReasons = unsupportedReasons
        self.seriesIdentity = seriesIdentity
        self.mainCPUPercent = mainCPUPercent
        self.helperCPUPercent = helperCPUPercent
        self.mainMemoryBytes = mainMemoryBytes
        self.helperMemoryBytes = helperMemoryBytes
        self.diskReadBytes = diskReadBytes
        self.diskWriteBytes = diskWriteBytes
        self.diskReadBytesPerSecond = diskReadBytesPerSecond
        self.diskWriteBytesPerSecond = diskWriteBytesPerSecond
    }
    func withoutDeltas() -> Self {
        .init(
            cpuPercent: nil, memoryBytes: memoryBytes, gpuPercent: gpuPercent,
            batteryDischargeWatts: batteryDischargeWatts, externalPower: externalPower, thermalState: thermalState,
            sampledAt: sampledAt, cpuPowerWatts: nil, scope: scope, unsupportedReasons: unsupportedReasons,
            seriesIdentity: seriesIdentity, mainMemoryBytes: mainMemoryBytes, helperMemoryBytes: helperMemoryBytes,
            diskReadBytes: diskReadBytes, diskWriteBytes: diskWriteBytes)
    }
}
struct ResourceIODelta: Sendable {
    private var previous: (identity: String, bytes: UInt64, wall: Double)?
    mutating func read(identity: String, bytes: UInt64?, wall: Double, maximumGap: Double = 90) -> Double? {
        guard let bytes, wall.isFinite, wall >= 0 else {
            previous = nil
            return nil
        }
        defer { previous = (identity, bytes, wall) }
        guard let old = previous, old.identity == identity, bytes >= old.bytes,
            wall > old.wall, wall - old.wall <= maximumGap
        else { return nil }
        return Double(bytes - old.bytes) / (wall - old.wall)
    }
}
struct ResourceCPUDelta: Sendable {
    private var previous: (identity: String, cpu: UInt64, wall: TimeInterval)?
    var identity: String? { previous?.identity }
    mutating func read(identity: String, cpuNanoseconds: UInt64, wall: TimeInterval, maximumGap: Double = 90) -> Double?
    {
        guard wall.isFinite, wall >= 0 else {
            previous = nil
            return nil
        }
        defer { previous = (identity, cpuNanoseconds, wall) }
        guard let old = previous, old.identity == identity, cpuNanoseconds >= old.cpu,
            wall > old.wall, wall - old.wall <= maximumGap
        else { return nil }
        let value = Double(cpuNanoseconds - old.cpu) / 1_000_000_000 / (wall - old.wall) * 100
        return value.isFinite ? value : nil
    }
}
enum ResourceCPUClock {
    static var seconds: Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000 }
    private static let scale: Double = {
        var info = mach_timebase_info_data_t()
        guard mach_timebase_info(&info) == KERN_SUCCESS, info.denom > 0 else { return 1 }
        return Double(info.numer) / Double(info.denom)
    }()
    static func nanoseconds(_ ticks: UInt64) -> UInt64? {
        let value = Double(ticks) * scale
        return value < Double(UInt64.max) ? UInt64(value) : nil
    }
}
enum ResourcePowerReading {
    static func discharge(amperageMilliamps: Double?, voltageMillivolts: Double?, external: Bool?) -> Double? {
        guard external == false, let a = amperageMilliamps, let v = voltageMillivolts,
            a.isFinite, v.isFinite, a <= 0, abs(a) <= 100_000, v > 0, v <= 100_000
        else { return nil }
        return -a * v / 1_000_000
    }
}
enum ResourceHelperPolicy {
    static func permits(path: String, bundle: String) -> Bool {
        guard !bundle.isEmpty, bundle.hasSuffix(".app"), !path.contains("/../") else { return false }
        let resources = bundle + "/Contents/Resources/"
        return path == resources + "PlatformTools/adb" || path == resources + "ScreenEngine/scrcpy"
            || path == resources + "ScreenEngine/Doppel Screen.app/Contents/MacOS/scrcpy"
    }
}
struct ResourceEnergyDelta {
    private var previous: (identity: String, value: UInt64, wall: Double)?
    mutating func read(identity: String, nanojoules: UInt64, wall: Double, maximumGap: Double = 90) -> Double? {
        guard nanojoules > 0, wall.isFinite, wall >= 0 else {
            previous = nil
            return nil
        }
        defer { previous = (identity, nanojoules, wall) }
        guard let old = previous, old.identity == identity, nanojoules >= old.value,
            wall > old.wall, wall - old.wall <= maximumGap
        else { return nil }
        return Double(nanojoules - old.value) / (wall - old.wall) / 1e9
    }
}
actor SystemResourceSampler {
    private var cpuDeltas: [Int32: ResourceCPUDelta] = [:]
    private var energyDeltas: [Int32: ResourceEnergyDelta] = [:]
    private var readDeltas: [Int32: ResourceIODelta] = [:], writeDeltas: [Int32: ResourceIODelta] = [:]
    private let bundlePath: String
    init(bundlePath: String = Bundle.main.bundleURL.path) { self.bundlePath = bundlePath }
    private func helpers() -> [Int32: Int32] {
        var accepted: [Int32: Int32] = [:]
        var frontier = [getpid()]
        var visited = Set(frontier)
        for _ in 0..<2 {
            var next: [Int32] = []
            for parent in frontier {
                var pids = [Int32](repeating: 0, count: 32)
                let count = pids.withUnsafeMutableBytes { proc_listchildpids(parent, $0.baseAddress, Int32($0.count)) }
                guard count > 0 else { continue }
                for pid in pids.prefix(min(32, Int(count))) where pid > 0 && !visited.contains(pid) {
                    guard visited.count < 32 else { break }
                    visited.insert(pid)
                    var path = [CChar](repeating: 0, count: 4096)
                    let n = path.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
                    if n > 0, ResourceHelperPolicy.permits(path: String(cString: path), bundle: bundlePath) {
                        accepted[pid] = parent
                        next.append(pid)
                    }
                }
            }
            frontier = next
        }
        return accepted
    }
    static func unsupportedReasons(energyValid: Bool) -> [String: String] {
        var result = ["gpu": "app_gpu_unavailable"]
        if !energyValid { result["cpuPower"] = "cpu_energy_unavailable" }
        return result
    }
    private nonisolated func usage(_ pid: Int32, parent: Int32?) throws -> rusage_info_v6 {
        var usage = rusage_info_v6()
        func read(_ version: Int32) -> Bool {
            withUnsafeMutablePointer(to: &usage) {
                proc_pid_rusage(pid, version, UnsafeMutableRawPointer($0).assumingMemoryBound(to: rusage_info_t?.self))
                    == 0
            }
        }
        if !read(RUSAGE_INFO_V6) {
            guard read(RUSAGE_INFO_V4) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            usage.ri_energy_nj = 0
        }
        if let parent {
            var info = proc_bsdinfo()
            var path = [CChar](repeating: 0, count: 4096)
            let infoBytes = withUnsafeMutablePointer(to: &info) {
                proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, $0, Int32(MemoryLayout<proc_bsdinfo>.size))
            }
            guard infoBytes == MemoryLayout<proc_bsdinfo>.size else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if info.pbi_status == UInt32(SZOMB) { throw POSIXError(.ESRCH) }
            let n = path.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
            guard n > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard info.pbi_ppid == UInt32(parent),
                ResourceHelperPolicy.permits(path: String(cString: path), bundle: bundlePath)
            else { throw POSIXError(.EPERM) }
        }
        return usage
    }
    func sample(maximumGap: Double = 90) -> ResourceMonitorSnapshot {
        sample(parents: helpers(), now: ResourceCPUClock.seconds, maximumGap: maximumGap) {
            try self.usage($0, parent: $1)
        }
    }
    func sample(
        parents: [Int32: Int32], now: Double, maximumGap: Double = 90,
        read: @Sendable (Int32, Int32?) throws -> rusage_info_v6
    ) -> ResourceMonitorSnapshot {
        let pids = [getpid()] + parents.keys.sorted()
        cpuDeltas = cpuDeltas.filter { pids.contains($0.key) }
        energyDeltas = energyDeltas.filter { pids.contains($0.key) }
        readDeltas = readDeltas.filter { pids.contains($0.key) }
        writeDeltas = writeDeltas.filter { pids.contains($0.key) }
        var cpu = 0.0
        var energy = 0.0
        var memory: UInt64 = 0
        var readBytes: UInt64 = 0
        var writeBytes: UInt64 = 0
        var readRate = 0.0
        var writeRate = 0.0
        var readValid = true
        var writeValid = true
        var readRateValid = true
        var writeRateValid = true
        var mainIdentity = ""
        var hasHelpers = false
        var mainCPU: Double?
        var helpersCPU = 0.0
        var helpersCPUValid = true
        var mainMemory: UInt64?
        var helpersMemory: UInt64 = 0
        var helpersMemoryValid = true
        var cpuValid = true
        var energyValid = true
        var memoryValid = true
        var helperUnverified = false
        var firstMeasurement = false
        for pid in pids {
            let usage: rusage_info_v6
            do { usage = try read(pid, parents[pid]) } catch {
                cpuDeltas[pid] = nil
                energyDeltas[pid] = nil
                readDeltas[pid] = nil
                writeDeltas[pid] = nil
                if pid != getpid(), (error as? POSIXError)?.code == .ESRCH { continue }
                if pid != getpid() { helperUnverified = true }
                cpuValid = false
                memoryValid = false
                energyValid = false
                helpersCPUValid = false
                helpersMemoryValid = false
                readValid = false
                writeValid = false
                readRateValid = false
                writeRateValid = false
                continue
            }
            let identity = "\(pid):\(usage.ri_proc_start_abstime)"
            if pid == getpid() { mainIdentity = identity } else { hasHelpers = true }
            let firstCPU = cpuDeltas[pid]?.identity != identity
            let newHelper = pid != getpid() && firstCPU
            let (reads, readOverflow) = readBytes.addingReportingOverflow(usage.ri_diskio_bytesread)
            let (writes, writeOverflow) = writeBytes.addingReportingOverflow(usage.ri_diskio_byteswritten)
            readBytes = reads
            writeBytes = writes
            if readOverflow { readValid = false }
            if writeOverflow { writeValid = false }
            var r = readDeltas[pid] ?? ResourceIODelta()
            var w = writeDeltas[pid] ?? ResourceIODelta()
            if let rate = r.read(
                identity: identity, bytes: usage.ri_diskio_bytesread, wall: now, maximumGap: maximumGap)
            {
                readRate += rate
            } else if !newHelper {
                readRateValid = false
            }
            if let rate = w.read(
                identity: identity, bytes: usage.ri_diskio_byteswritten, wall: now, maximumGap: maximumGap)
            {
                writeRate += rate
            } else if !newHelper {
                writeRateValid = false
            }
            readDeltas[pid] = r
            writeDeltas[pid] = w
            let (total, overflow) = usage.ri_user_time.addingReportingOverflow(usage.ri_system_time)
            var c = cpuDeltas[pid] ?? ResourceCPUDelta()
            if !overflow, let used = ResourceCPUClock.nanoseconds(total),
                let v = c.read(identity: identity, cpuNanoseconds: used, wall: now, maximumGap: maximumGap)
            {
                cpu += v
                if pid == getpid() { mainCPU = v } else { helpersCPU += v }
            } else {
                if !newHelper { cpuValid = false }
                if pid != getpid() { helpersCPUValid = false }
                if firstCPU { firstMeasurement = true }
            }
            cpuDeltas[pid] = c
            var e = energyDeltas[pid] ?? ResourceEnergyDelta()
            if let v = e.read(identity: identity, nanojoules: usage.ri_energy_nj, wall: now, maximumGap: maximumGap) {
                energy += v
            } else if !newHelper || usage.ri_energy_nj == 0 {
                energyValid = false
            }
            energyDeltas[pid] = e
            let (sum, memoryOverflow) = memory.addingReportingOverflow(usage.ri_phys_footprint)
            memory = sum
            if memoryOverflow { memoryValid = false }
            if pid == getpid() {
                mainMemory = usage.ri_phys_footprint
            } else {
                let (helperSum, helperOverflow) = helpersMemory.addingReportingOverflow(usage.ri_phys_footprint)
                helpersMemory = helperSum
                if helperOverflow { helpersMemoryValid = false }
            }
        }
        var reasons = Self.unsupportedReasons(energyValid: energyValid)
        if !cpuValid {
            reasons["cpu"] =
                helperUnverified
                ? "helper_identity_unverified" : firstMeasurement ? "first_sample" : "app_cpu_unavailable"
        }
        if !memoryValid {
            reasons["memory"] = helperUnverified ? "helper_identity_unverified" : "app_memory_unavailable"
        }
        if !readValid { reasons["diskRead"] = "app_disk_io_unavailable" }
        if !writeValid { reasons["diskWrite"] = "app_disk_io_unavailable" }
        return .init(
            cpuPercent: cpuValid ? cpu : nil, memoryBytes: memoryValid ? memory : nil, gpuPercent: nil,
            sampledAt: Date(), cpuPowerWatts: energyValid ? energy : nil,
            scope: hasHelpers ? "relay-main+verified-bundled-helpers" : "relay-main-process",
            unsupportedReasons: reasons, seriesIdentity: mainIdentity,
            mainCPUPercent: mainCPU, helperCPUPercent: hasHelpers && helpersCPUValid ? helpersCPU : nil,
            mainMemoryBytes: mainMemory, helperMemoryBytes: hasHelpers && helpersMemoryValid ? helpersMemory : nil,
            diskReadBytes: readValid ? readBytes : nil, diskWriteBytes: writeValid ? writeBytes : nil,
            diskReadBytesPerSecond: readValid && readRateValid ? readRate : nil,
            diskWriteBytesPerSecond: writeValid && writeRateValid ? writeRate : nil)
    }
}
@MainActor final class ResourceMonitorController: ObservableObject {
    static let shared = ResourceMonitorController()
    @Published private(set) var trafficEnabled: Bool
    @Published private(set) var trafficSnapshot: ApplicationTrafficSnapshot?
    private let trafficRegistry: ApplicationTrafficRegistry
    func setTrafficEnabled(_ enabled: Bool) {
        guard trafficEnabled != enabled else { return }
        trafficEnabled = enabled
        defaults.set(enabled, forKey: "applicationTrafficEnabledV1")
        trafficSnapshot = nil
        trafficRegistry.resetSampling()
        generation = UUID()
        task?.cancel()
        reconcile()
    }
    @Published private(set) var options: ResourceMonitorOptions
    @Published private(set) var unsupportedReasons: [String: String] = [:]
    @Published private(set) var historyUnavailableReason: String?
    @Published private(set) var historyRevision: UInt64 = 0
    private var publishedHistoryMinute: Int?
    private let defaults: UserDefaults
    private let sampler: @Sendable (Double) async -> ResourceMonitorSnapshot
    private let customSleep: (@Sendable () async throws -> Void)?
    private let store: ResourceHistoryStore
    private var appVisible = false
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var taskOwner: UUID?
    private var runGeneration: UInt64 = 0
    private var recordingRun: (generation: UInt64, options: ResourceMonitorOptions)?
    init(
        defaults: UserDefaults = .standard, sampler: (@Sendable () async -> ResourceMonitorSnapshot)? = nil,
        sleep: (@Sendable () async throws -> Void)? = nil, historyStore: ResourceHistoryStore? = nil,
        trafficRegistry: ApplicationTrafficRegistry = .shared
    ) {
        self.defaults = defaults
        self.trafficRegistry = trafficRegistry
        trafficEnabled = defaults.bool(forKey: "applicationTrafficEnabledV1")
        if let data = defaults.data(forKey: "resourceMonitorOptionsV1"),
            let saved = try? JSONDecoder().decode(ResourceMonitorOptions.self, from: data)
        {
            options = saved.validated()
        } else {
            options = ResourceMonitorOptions()
        }
        if let sampler {
            self.sampler = { _ in await sampler() }
        } else {
            let system = SystemResourceSampler()
            self.sampler = { gap in await system.sample(maximumGap: gap) }
        }
        self.customSleep = sleep
        store =
            historyStore
            ?? ResourceHistoryStore(
                root: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("\(RelayIdentity.current.storageName)/ResourceHistory"),
                build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown")
        reconcile()
    }
    func updateOptions(_ value: ResourceMonitorOptions) {
        let next = value.validated()
        guard next != options else { return }
        var displayChange = options
        displayChange.visibleMetrics = next.visibleMetrics
        options = next
        defaults.set(try? JSONEncoder().encode(next), forKey: "resourceMonitorOptionsV1")
        guard next != displayChange else { return }
        historyRevision &+= 1
        finishRecordedRun()
        generation = UUID()
        runGeneration &+= 1
        task?.cancel()
        reconcile()
    }
    private var visibleWindows = Set<String>()
    private var pause: Task<Void, any Error>?
    func setAppVisible(_ visible: Bool, window: String = "main") {
        if visible { visibleWindows.insert(window) } else { visibleWindows.remove(window) }
        guard appVisible == visibleWindows.isEmpty else { return }
        appVisible.toggle()
        if appVisible { pause?.cancel() }
        reconcile()
    }
    private var resourceShouldRun: Bool { options.recordEnabled && (appVisible || options.backgroundRecordEnabled) }
    private var shouldRun: Bool { resourceShouldRun || trafficEnabled }
    private func finished(_ owner: UUID, generation token: UUID) {
        guard taskOwner == owner else { return }
        taskOwner = nil
        task = nil
        if generation != token { reconcile() }
    }
    private func finishRecordedRun() {
        guard let recorded = recordingRun else { return }
        recordingRun = nil
        runGeneration &+= 1
        let store = store
        Task { await store.finishSegment(now: Date(), options: recorded.options, runGeneration: recorded.generation) }
    }
    private func reconcile() {
        if !resourceShouldRun { finishRecordedRun() }
        guard shouldRun else {
            guard task != nil || trafficSnapshot != nil else { return }
            finishRecordedRun()
            generation = UUID()
            runGeneration &+= 1
            task?.cancel()
            trafficSnapshot = nil
            trafficRegistry.resetSampling()
            return
        }
        guard task == nil else { return }
        let token = generation
        let owner = UUID()
        let sampler = sampler
        let sleep = customSleep
        taskOwner = owner
        task = Task { [weak self] in
            defer { self?.finished(owner, generation: token) }
            var first = true
            var slept = 0
            while !Task.isCancelled {
                guard let self, self.generation == token, self.shouldRun, !Task.isCancelled else { return }
                var samplingOptions = self.options
                if !self.appVisible {
                    samplingOptions.intervalSeconds = max(30, samplingOptions.intervalSeconds)
                }
                var spanOptions = samplingOptions
                spanOptions.intervalSeconds = max(slept, samplingOptions.intervalSeconds)
                slept = samplingOptions.intervalSeconds
                if self.resourceShouldRun {
                    let recordedGeneration = self.runGeneration
                    let next = await sampler(Double(spanOptions.intervalSeconds) * 3)
                    guard self.generation == token, self.shouldRun, !Task.isCancelled else { return }
                    if self.resourceShouldRun && self.runGeneration == recordedGeneration {
                        let value = first ? next.withoutDeltas() : next
                        if !first, self.unsupportedReasons != value.unsupportedReasons {
                            self.unsupportedReasons = value.unsupportedReasons
                        }
                        first = false
                        if self.options.recordEnabled {
                            self.recordingRun = (recordedGeneration, samplingOptions)
                            await self.store.append(
                                value, monotonic: ResourceCPUClock.seconds,
                                options: spanOptions, runGeneration: recordedGeneration)
                            let minute = Int(value.sampledAt.timeIntervalSince1970 / 60)
                            if await self.store.unavailableReason == nil, self.publishedHistoryMinute != minute {
                                self.publishedHistoryMinute = minute
                                self.historyRevision &+= 1
                            }
                        }
                        guard self.generation == token, !Task.isCancelled else { return }
                        let reason = await self.store.unavailableReason
                        if self.historyUnavailableReason != reason { self.historyUnavailableReason = reason }
                    }
                }
                if !self.resourceShouldRun { first = true }
                if self.trafficEnabled {
                    let traffic = await self.trafficRegistry.sample(maximumGap: Double(spanOptions.intervalSeconds) * 3)
                    guard self.generation == token, self.trafficEnabled, !Task.isCancelled else { return }
                    if ApplicationTrafficPresentation.displayedValues(traffic)
                        != ApplicationTrafficPresentation.displayedValues(self.trafficSnapshot)
                    {
                        self.trafficSnapshot = traffic
                    }
                }
                if let sleep {
                    do { try await sleep() } catch { return }
                } else {
                    let pause = Task { try await Task.sleep(for: .seconds(slept)) }
                    self.pause = pause
                    _ = await withTaskCancellationHandler {
                        await pause.result
                    } onCancel: {
                        pause.cancel()
                    }
                }
            }
        }
    }
    func history(period: ResourcePeriod, now: Date = Date()) async -> ResourceHistoryComparison {
        let result = await store.comparison(period: period, now: now, options: options)
        let reason = await store.unavailableReason
        if historyUnavailableReason != reason { historyUnavailableReason = reason }
        return result
    }
    func clearHistory() async {
        await store.clear()
        historyUnavailableReason = await store.unavailableReason
        if historyUnavailableReason == nil {
            publishedHistoryMinute = nil
            historyRevision &+= 1
        }
    }
    func flushBeforeQuit() async {
        task?.cancel()
        await store.flush(now: Date(), options: options)
    }
}
