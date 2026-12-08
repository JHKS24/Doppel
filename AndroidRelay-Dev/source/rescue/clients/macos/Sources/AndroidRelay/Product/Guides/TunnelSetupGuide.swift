import AndroidRelayCore
import AppKit
import Combine
import Darwin
import Foundation

struct TunnelSetupStatus: Equatable, Sendable {
  enum Host: Equatable, Sendable { case installed, notInstalled, unmanaged, needsRepair }
  enum Token: Equatable, Sendable { case valid, missing, invalid }
  enum Reachability: Equatable, Sendable {
    case ok, noHostname, notResolved, tunnelDown, originUnreachable, failed
    case notChecked
  }
  var host: Host
  var tokenFile: URL
  var token: Token
  var tunnelID: UUID? = nil
  var relayLoaded: Bool?
  var tunnelLoaded: Bool?
  var relayHealthy: Bool
  var reachability: Reachability
  var tunnelTurnedOff = false

  var tokenInstalled: Bool { token == .valid && tunnelLoaded == true }
  var isComplete: Bool { tokenInstalled && relayLoaded == true && relayHealthy && reachability == .ok }
  var problem: String? {
    if token != .valid { return "token.\(token)" }
    if tunnelLoaded != true { return tunnelLoaded == nil ? "tunnel.unknown" : "tunnel.stopped" }
    if relayLoaded != true { return relayLoaded == nil ? "relay.unknown" : "relay.stopped" }
    if !relayHealthy { return "relay.unhealthy" }
    if reachability != .ok { return "public.\(reachability)" }
    return nil
  }

  func attention(verified: TunnelVerification?, hostname: String?) -> GuideAttention {
    guard !isComplete, !tunnelTurnedOff, let problem else { return .none }
    if token != .valid { return .setupGap(problem) }
    let configured = host == .installed || host == .unmanaged
      || (verified != nil && verified?.hostname == hostname && verified?.tunnelID == tunnelID)
    if relayLoaded == false || tunnelLoaded == false {
      return configured ? .unhealthy(problem) : .setupGap(problem)
    }
    switch reachability {
    case .ok, .noHostname, .notChecked: break
    case .notResolved, .tunnelDown, .originUnreachable: return configured ? .unhealthy(problem) : .setupGap(problem)
    case .failed: return .unhealthy(problem)
    }
    return relayHealthy && relayLoaded == true && tunnelLoaded == true ? .none : .unhealthy(problem)
  }
}

struct TunnelVerification: Codable, Equatable, Sendable {
  var hostname: String
  var tunnelID: UUID
}

protocol TunnelSetupProbing: Sendable {
  var serviceURL: String { get }
  func status(publicHostname: String?) async -> TunnelSetupStatus
  func store(_ token: CloudflareTunnelToken, at file: URL, keepingBackup: Bool) async throws
  func removeBackup(of file: URL) async -> Bool
  func restartTunnel() async -> Bool
}

final class HostInspectionCache: @unchecked Sendable {
  enum Outcome: Equatable, Sendable { case installed(tokenFile: URL), notInstalled, unmanaged, needsRepair }
  private struct Stamp: Equatable { let device: Int32, inode: UInt64, size: Int64, mode: UInt16, times: [Int] }
  private struct Entry { let paths: [URL]; let stamps: [Stamp?]; let outcome: Outcome }
  private let lock = NSLock()
  private var entry: Entry?
  private var runs = 0
  var inspections: Int { lock.withLock { runs } }

  func outcome(for installation: RelayHostInstallation) -> Outcome {
    if let entry = lock.withLock({ entry }), entry.paths.map(Self.stamp) == entry.stamps { return entry.outcome }
    var paths = installation.observationPaths
    let outcome: Outcome
    do {
      let verified = try installation.inspect()
      paths = verified.observationPaths
      outcome = .installed(tokenFile: verified.tunnelTokenFile)
    } catch RelayAdmissionError.unavailable(.hostNotInstalled) { outcome = .notInstalled }
    catch RelayAdmissionError.unavailable(.hostUnmanaged) { outcome = .unmanaged }
    catch { outcome = .needsRepair }
    let next = Entry(paths: paths, stamps: paths.map(Self.stamp), outcome: outcome)
    lock.withLock { entry = next; runs += 1 }
    return outcome
  }

  private static func stamp(_ url: URL) -> Stamp? {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { return nil }
    return Stamp(device: info.st_dev, inode: info.st_ino, size: info.st_size, mode: info.st_mode,
      times: [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec, info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec])
  }
}

struct LiveTunnelSetupProbe: TunnelSetupProbing {
  typealias Exchange = @Sendable (URLRequest) async throws -> (Data, Int)
  var installation = RelayHostInstallation.current
  var client = RelayAdmissionClient()
  var registered: @Sendable (String) async throws -> Bool = RelayHostInstallation.isRegistered
  var turnedOff: @Sendable () async throws -> Bool = { try await RelayHostInstallation.tunnelTurnedOff() }
  var exchange: Exchange = LiveTunnelSetupProbe.publicExchange
  let inspection = HostInspectionCache()

  var serviceURL: String { (try? installation.httpOrigin.absoluteString) ?? installation.origin.absoluteString }

  func status(publicHostname: String?) async -> TunnelSetupStatus {
    let installation = installation, inspection = inspection
    let outcome = await Task.detached { inspection.outcome(for: installation) }.value
    let host: TunnelSetupStatus.Host
    var tokenFile = installation.defaultTunnelTokenFile
    switch outcome {
    case .installed(let file): host = .installed; tokenFile = file
    case .notInstalled: host = .notInstalled
    case .unmanaged: host = .unmanaged
    case .needsRepair: host = .needsRepair
    }
    let file = tokenFile
    var token = TunnelSetupStatus.Token.valid, tunnelID: UUID?
    do { tunnelID = try await Task.detached { try CloudflareTunnelToken.load(from: file).tunnelID }.value }
    catch RelayAdmissionError.unavailable(.keyMissing) { token = .missing }
    catch { token = .invalid }
    let relayLoaded = try? await registered(RelayHostInstallation.labels[0])
    let tunnelLoaded = try? await registered(RelayHostInstallation.labels[1])
    var off = false
    if tunnelLoaded == false { off = (try? await self.turnedOff()) == true }
    let healthy = (try? await client.supportsAdmission(origin: installation.httpOrigin)) != nil
    var reach = TunnelSetupStatus.Reachability.notChecked
    if !off { reach = await reachability(publicHostname) }
    return TunnelSetupStatus(host: host, tokenFile: tokenFile, token: token, tunnelID: tunnelID,
      relayLoaded: relayLoaded, tunnelLoaded: tunnelLoaded, relayHealthy: healthy,
      reachability: reach, tunnelTurnedOff: off)
  }

  func store(_ token: CloudflareTunnelToken, at file: URL, keepingBackup: Bool) async throws {
    try await Task.detached {
      if keepingBackup {
        do { try CloudflareTunnelToken.backUp(file) } catch { throw CloudflareTunnelToken.StoreError.unwritable }
      }
      try token.write(to: file)
    }.value
  }

  func removeBackup(of file: URL) async -> Bool {
    await Task.detached { CloudflareTunnelToken.removeBackup(of: file) }.value
  }

  func restartTunnel() async -> Bool { (try? await RelayHostInstallation.restartTunnel()) == true }

  func reachability(_ hostname: String?) async -> TunnelSetupStatus.Reachability {
    guard let hostname, let url = URL(string: "https://\(hostname)/health") else { return .noHostname }
    do {
      let (body, status) = try await exchange(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5))
      return Self.classify(status: status, body: body)
    } catch { return Self.classify(error) }
  }

  static func classify(status: Int, body: Data) -> TunnelSetupStatus.Reachability {
    switch status {
    case 200:
      struct Health: Decodable { let status: String }
      if body == Data("ok".utf8) || (try? JSONDecoder().decode(Health.self, from: body))?.status == "ok" { return .ok }
      return .failed
    case 530: return .tunnelDown
    case 502, 503, 504: return .originUnreachable
    default: return .failed
    }
  }
  static func classify(_ error: Error) -> TunnelSetupStatus.Reachability {
    guard let error = error as? URLError else { return .failed }
    return [.cannotFindHost, .dnsLookupFailed].contains(error.code) ? .notResolved : .failed
  }

  static func publicExchange(_ request: URLRequest) async throws -> (Data, Int) {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil; configuration.httpCookieStorage = nil; configuration.urlCredentialStorage = nil
    configuration.timeoutIntervalForResource = request.timeoutInterval
    let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let (bytes, response) = try await session.bytes(for: request)
    guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    var data = Data()
    for try await byte in bytes {
      guard data.count < 4_096 else { break }
      data.append(byte)
    }
    return (data, response.statusCode)
  }
  private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
      completionHandler(nil)
    }
  }
}

@MainActor protocol TunnelHostRepairing: AnyObject {
  var repairSnapshot: TunnelHostRepair { get }
  var repairChanges: AnyPublisher<Void, Never> { get }
  func refreshHostRepair() async
  func repairInterpreter() async
}

struct TunnelHostRepair: Equatable {
  var reason: RelayHostInstallation.RepairReason?
  var canRepair = false
  var state: RelayEnrollmentController.InterpreterRepairState = .idle
}

extension RelayEnrollmentController: TunnelHostRepairing {
  var repairSnapshot: TunnelHostRepair {
    TunnelHostRepair(reason: hostRepairReason, canRepair: canRepairInterpreter, state: interpreterRepairState)
  }
  var repairChanges: AnyPublisher<Void, Never> { objectWillChange.eraseToAnyPublisher() }
}

@MainActor final class TunnelSetupGuide: GuideSource {
  static let id = "cloudflare-tunnel"
  static let hostnameKey = "guides.tunnel.publicHostname.v1"
  static let verificationKey = "guides.tunnel.verified.v1"
  static let dashboardURL = URL(string: "https://dash.cloudflare.com/login")!
  static let tunnelsURL = URL(string: "https://dash.cloudflare.com/?to=/:account/tunnels")!

  enum Step: String, CaseIterable { case signIn, createTunnel, copyToken, installToken, publicHostname, verify }
  enum Event: String, Sendable {
    case checked, verified, tokenRejected, tokenStored, tokenStoreFailed, tunnelRestarted, tunnelRestartFailed
    case replacementPending, replacementCancelled, backupRemoved, hostnameSaved, hostnameRejected
  }

  let guideID = TunnelSetupGuide.id
  let model = GuideOverlayModel(id: TunnelSetupGuide.id, title: "", summary: "")
  private(set) var status: TunnelSetupStatus?
  var onStatusChange: () -> Void = {}
  private let probe: any TunnelSetupProbing
  private let defaults: UserDefaults
  private let fallbackHostname: () -> String?
  private let connectionMode: () -> ProductConnectionMode
  private let open: (URL) -> Void
  private let record: (Event) -> Void
  private var acknowledged: Set<Step> = []
  private var tokenError: String?
  private var restartError: String?
  private var hostnameError: String?
  private var errorContext: TunnelSetupStatus?
  private var errorAwaitsContext = false
  private var replacementDecision: CheckedContinuation<Bool, Never>?
  private var tokenSubmission = UUID()
  private var backupMayExist = true
  var remoteChecksAllowed: Bool
  private var requestedChecks = 0, completedChecks = 0, checking = false
  private var tokenRevision = 0
  private var tokenFileBusy = false
  private var tokenFileWaiters: [CheckedContinuation<Void, Never>] = []
  private var checkWaiters: [(ticket: Int, continuation: CheckedContinuation<Void, Never>)] = []
  private let hostRepair: (any TunnelHostRepairing)?
  private var hostRepairChanges: AnyCancellable?
  private var repairInFlight = false

  init(probe: any TunnelSetupProbing = LiveTunnelSetupProbe(),
       defaults: UserDefaults = UserDefaults(suiteName: RelayIdentity.current.scoped("local.androidrelay.product")) ?? .standard,
       fallbackHostname: @escaping () -> String? = { nil },
       connectionMode: @escaping () -> ProductConnectionMode = { .local },
       remoteChecksAllowed: Bool = false,
       open: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
       record: @escaping (Event) -> Void = { _ in },
       hostRepair: (any TunnelHostRepairing)? = nil) {
    self.probe = probe; self.defaults = defaults; self.fallbackHostname = fallbackHostname
    self.connectionMode = connectionMode; self.remoteChecksAllowed = remoteChecksAllowed
    self.open = open; self.record = record; self.hostRepair = hostRepair
    model.perform = { [weak self] step, action in self?.perform(step, action) }
    model.submit = { [weak self] step, _, text in self?.submit(step, text) }
    hostRepairChanges = hostRepair?.repairChanges.sink { [weak self] in Task { @MainActor in self?.rebuild() } }
    rebuild()
  }

  var attention: GuideAttention {
    status.map { $0.attention(verified: verification, hostname: publicHostname) } ?? .none
  }

  var autoShowEligible: Bool {
    guard let status else { return false }
    return status.host != .notInstalled || connectionMode() == .mobileData
  }

  var publicHostname: String? {
    defaults.string(forKey: Self.hostnameKey).flatMap(Self.hostname(from:))
      ?? fallbackHostname().flatMap(Self.hostname(from:))
  }

  var verification: TunnelVerification? {
    defaults.data(forKey: Self.verificationKey).flatMap { try? JSONDecoder().decode(TunnelVerification.self, from: $0) }
  }

  func refresh() async {
    requestedChecks += 1
    let ticket = requestedChecks
    if checking {
      await withCheckedContinuation { checkWaiters.append((ticket, $0)) }
      return
    }
    checking = true; model.isChecking = true
    while completedChecks < requestedChecks {
      let target = requestedChecks
      guard await check() else { continue }
      completedChecks = target
      let ready = checkWaiters.filter { $0.ticket <= target }
      checkWaiters.removeAll { $0.ticket <= target }
      ready.forEach { $0.continuation.resume() }
    }
    checking = false; model.isChecking = false
  }

  private func check() async -> Bool {
    let hostname = publicHostname, remote = remoteChecksAllowed, revision = tokenRevision
    var next = await probe.status(publicHostname: remote ? hostname : nil)
    if next.host == .needsRepair, status?.host != .needsRepair, let hostRepair { await hostRepair.refreshHostRepair() }
    await beginTokenFileOperation()
    defer { endTokenFileOperation() }
    guard revision == tokenRevision else { return false }
    if !remote { next.reachability = .notChecked }
    status = next
    record(.checked)
    if next.tokenInstalled { tokenError = nil }
    if errorAwaitsContext {
      errorAwaitsContext = false; errorContext = next
    } else if next.tokenInstalled, next != errorContext {
      restartError = nil; errorContext = nil
    }
    if next.isComplete, let hostname, let tunnelID = next.tunnelID {
      let verified = TunnelVerification(hostname: hostname, tunnelID: tunnelID)
      if verification != verified, let data = try? JSONEncoder().encode(verified) {
        defaults.set(data, forKey: Self.verificationKey); record(.verified)
      }
      if backupMayExist {
        let removed = await probe.removeBackup(of: next.tokenFile)
        guard revision == tokenRevision else { return false }
        if removed { backupMayExist = false; record(.backupRemoved) }
      }
    }
    rebuild()
    onStatusChange()
    return true
  }

  func perform(_ stepID: String, _ action: String) {
    guard let step = Step(rawValue: stepID) else { return }
    switch action {
    case "open": open(step == .signIn ? Self.dashboardURL : Self.tunnelsURL)
    case "done": acknowledged.insert(step); rebuild()
    case "restart": Task { await restart(); await refresh() }
    case "check": Task { await refresh() }
    case "replace": confirmReplacement()
    case "keep": cancelReplacement()
    case "repair":
      guard hostRepair != nil, !repairInFlight else { return }
      repairInFlight = true
      Task { await hostRepair?.repairInterpreter(); await refresh(); repairInFlight = false; rebuild() }
    default: break
    }
  }

  @discardableResult func submit(_ stepID: String, _ text: String) -> Task<Bool, Never>? {
    switch Step(rawValue: stepID) {
    case .installToken: submitToken(text)
    case .publicHostname: submitHostname(text)
    default: nil
    }
  }

  var isConfirmingReplacement: Bool { replacementDecision != nil }

  private func submitToken(_ text: String) -> Task<Bool, Never>? {
    let submission = UUID(); tokenSubmission = submission
    decideReplacement(false)
    let token: CloudflareTunnelToken
    do { token = try CloudflareTunnelToken(parsing: text) } catch {
      setError(token: Self.message(for: error as? CloudflareTunnelToken.ValidationError ?? .notAToken))
      record(.tokenRejected); rebuild(); return nil
    }
    tokenError = nil
    return Task {
      if status == nil { await refresh() }
      guard tokenSubmission == submission, var status else { return false }
      if status.token == .valid, let current = status.tunnelID, current != token.tunnelID {
        record(.replacementPending)
        let confirmed = await withCheckedContinuation { decision in
          decideReplacement(false)
          replacementDecision = decision; rebuild()
        }
        guard confirmed, tokenSubmission == submission, let latest = self.status else { return false }
        status = latest
      }
      return await install(token, over: status)
    }
  }

  func confirmReplacement() { decideReplacement(true) }

  func cancelReplacement() {
    guard replacementDecision != nil else { return }
    record(.replacementCancelled); decideReplacement(false)
  }

  private func decideReplacement(_ confirmed: Bool) {
    guard let decision = replacementDecision else { return }
    replacementDecision = nil; rebuild()
    decision.resume(returning: confirmed)
  }

  private func install(_ token: CloudflareTunnelToken, over status: TunnelSetupStatus) async -> Bool {
    let stored: Bool
    tokenRevision += 1
    await beginTokenFileOperation()
    do {
      let backup = status.token == .valid
      try await probe.store(token, at: status.tokenFile, keepingBackup: backup)
      if backup { backupMayExist = true }
      stored = true
      record(.tokenStored)
    } catch {
      stored = false
      setError(token: L10n.render("토큰을 저장하지 못했어요. 다시 시도해 주세요."))
      record(.tokenStoreFailed)
    }
    tokenRevision += 1
    endTokenFileOperation()
    if stored, status.tunnelLoaded == true { await restart() }
    await refresh()
    return stored
  }

  private func beginTokenFileOperation() async {
    if tokenFileBusy {
      await withCheckedContinuation { tokenFileWaiters.append($0) }
    } else { tokenFileBusy = true }
  }

  private func endTokenFileOperation() {
    if tokenFileWaiters.isEmpty { tokenFileBusy = false }
    else { tokenFileWaiters.removeFirst().resume() }
  }

  private func restart() async {
    if await probe.restartTunnel() {
      tokenError = nil; restartError = nil; errorContext = nil; errorAwaitsContext = false
      record(.tunnelRestarted)
    } else {
      restartError = L10n.render("터널을 다시 시작하지 못했어요. 잠시 후 ‘터널 다시 시작’을 눌러 주세요.")
      errorAwaitsContext = true
      record(.tunnelRestartFailed)
    }
    rebuild()
  }

  private func setError(token message: String) {
    tokenError = message
  }

  private func submitHostname(_ text: String) -> Task<Bool, Never>? {
    guard let hostname = Self.hostname(from: text) else {
      hostnameError = L10n.render("호스트 이름을 확인해 주세요. 예: relay.example.com")
      record(.hostnameRejected); rebuild(); return nil
    }
    hostnameError = nil
    defaults.set(hostname, forKey: Self.hostnameKey)
    record(.hostnameSaved)
    return Task { await refresh(); return true }
  }

  private func rebuild() {
    let complete = status?.isComplete == true
    model.title = L10n.render("Cloudflare 터널 설정")
    model.summary = complete
      ? L10n.render("터널 설정이 끝났어요. 휴대폰이 인터넷으로 이 Mac의 릴레이에 연결할 수 있어요.")
      : L10n.render("휴대폰이 밖에서도 이 Mac의 릴레이에 연결하려면 Cloudflare 터널이 필요해요.")
    model.isComplete = complete
    var repair = hostRepair?.repairSnapshot ?? TunnelHostRepair()
    if repairInFlight, repair.state == .succeeded {
      repair = TunnelHostRepair(reason: .interpreterDigestChanged, state: .running(.inspectingInstallation))
    }
    model.steps = Self.steps(status: status, acknowledged: acknowledged, tokenError: tokenError,
      hostnameError: hostnameError, hostname: publicHostname, serviceURL: probe.serviceURL,
      restartError: restartError, confirmingReplacement: isConfirmingReplacement, hostRepair: repair)
  }

  static func steps(status: TunnelSetupStatus?, acknowledged: Set<Step>, tokenError: String?,
                    hostnameError: String?, hostname: String?, serviceURL: String,
                    restartError: String? = nil, confirmingReplacement: Bool = false,
                    hostRepair: TunnelHostRepair = TunnelHostRepair()) -> [GuideStep] {
    let manual: [Step] = [.signIn, .createTunnel, .copyToken]
    let tokenSaved = status?.token == .valid
    let completed: [Bool] = Step.allCases.map { step in
      if let index = manual.firstIndex(of: step) {
        return tokenSaved || manual[index...].contains { acknowledged.contains($0) }
      }
      switch step {
      case .installToken: return status?.tokenInstalled == true
      case .publicHostname: return status?.reachability == .ok
      default: return status?.isComplete == true
      }
    }
    let problems: [String?] = Step.allCases.map { step in
      switch step {
      case .installToken: status.flatMap { installProblem($0, repair: hostRepair) }
      case .publicHostname: status.flatMap { verifyProblem($0) ?? reachabilityProblem($0.reachability) }
      case .verify: status.flatMap(verifyProblem)
      default: nil
      }
    }
    let done = GuideStep.Action(id: "done", title: L10n.render("완료"))
    let repairAction: GuideStep.Action? = {
      guard let status, status.host == .needsRepair, status.token == .valid, status.tunnelLoaded == false else { return nil }
      if case .running = hostRepair.state {
        return .init(id: "repair", title: RelayHostRepairPresentation.repairingTitle, prominent: true, enabled: false)
      }
      return hostRepair.canRepair ? .init(id: "repair", title: RelayHostRepairPresentation.repairTitle, prominent: true) : nil
    }()
    let installActions: [GuideStep.Action] = confirmingReplacement
      ? [.init(id: "keep", title: L10n.render("취소")), .init(id: "replace", title: L10n.render("바꾸기"), prominent: true)]
      : repairAction.map { [$0] } ?? (status?.token == .valid && status?.tunnelLoaded == true
        ? [.init(id: "restart", title: L10n.render("터널 다시 시작"))] : [])
    let steps = [
      GuideStep(id: Step.signIn.rawValue, title: L10n.render("Cloudflare에 로그인"),
        detail: L10n.render("Cloudflare 대시보드를 열고 터널을 만들 계정으로 로그인하세요."),
        actions: [.init(id: "open", title: L10n.render("Cloudflare 열기"), prominent: true), done]),
      GuideStep(id: Step.createTunnel.rawValue, title: L10n.render("터널 만들기"),
        detail: L10n.render("Networking → Tunnels에서 Create a tunnel을 누르고 Cloudflared를 선택하세요."),
        actions: [.init(id: "open", title: L10n.render("Tunnels 열기"), prominent: true), done]),
      GuideStep(id: Step.copyToken.rawValue, title: L10n.render("이름 정하고 토큰 복사"),
        detail: L10n.render("터널 이름(예: android-relay)을 저장한 뒤, 설치 명령에 있는 긴 토큰을 복사하세요. 명령 전체를 복사해도 돼요."),
        actions: [done]),
      GuideStep(id: Step.installToken.rawValue, title: L10n.render("토큰 붙여 넣기"),
        detail: L10n.render("복사한 토큰을 붙여 넣으면 이 Mac에 안전하게 저장하고 터널을 다시 시작해요. 토큰은 화면이나 로그에 남지 않아요."),
        accessories: [.entry(id: "token", placeholder: L10n.render("터널 토큰"), submitTitle: L10n.render("저장"),
          secure: true, initial: "")],
        actions: installActions),
      GuideStep(id: Step.publicHostname.rawValue, title: L10n.render("Published application 경로 추가"),
        detail: L10n.render("터널의 Routes에서 Add route → Published application을 고르고, 사용할 호스트 이름을 정한 뒤 Service URL에 아래 주소를 넣으세요. 추가한 호스트 이름을 입력하면 연결을 확인해요."),
        accessories: [.copyValue(label: L10n.render("서비스 URL"), value: serviceURL),
          .entry(id: "hostname", placeholder: "relay.example.com", submitTitle: L10n.render("확인"),
            secure: false, initial: hostname ?? "")]),
      GuideStep(id: Step.verify.rawValue, title: L10n.render("연결 확인"),
        detail: L10n.render("릴레이 서비스, 터널, 공개 주소가 모두 응답하는지 확인해요."),
        actions: [.init(id: "check", title: L10n.render("다시 확인"), prominent: true)]),
    ]
    var resolved = GuideStep.resolve(steps, completed: completed, problems: problems)
    let replacing = confirmingReplacement
      ? L10n.render("다른 터널의 토큰이 이미 저장돼 있어요. 바꾸면 지금 토큰은 같은 폴더에 백업 하나로 남겨 두고, 새 터널 연결이 확인되면 지워요.") : nil
    for (step, message) in [(Step.installToken, replacing ?? tokenError ?? restartError), (.publicHostname, hostnameError)] {
      if let message, let index = Step.allCases.firstIndex(of: step) { resolved[index].state = .failed(message) }
    }
    return resolved
  }

  private static func installProblem(_ status: TunnelSetupStatus, repair: TunnelHostRepair) -> String? {
    if status.token == .invalid { return L10n.render("저장된 터널 토큰을 읽지 못했어요. 토큰을 다시 붙여 넣어 주세요.") }
    guard status.token == .valid else { return nil }
    switch status.tunnelLoaded {
    case .some(true): return nil
    case .none: return L10n.render("터널 서비스 상태를 확인하지 못했어요.")
    case .some(false):
      switch status.host {
      case .notInstalled: return L10n.render("토큰을 저장했어요. 이제 이 Mac에 릴레이 서비스를 설치해야 터널이 실행돼요.")
      case .needsRepair:
        guard repair.reason == .interpreterDigestChanged else { return L10n.render("이 Mac의 릴레이 파일을 복구해야 해요.") }
        if case .failed(let failure) = repair.state {
          return RelayHostRepairPresentation.needed + " " + RelayHostRepairPresentation.failure(failure)
        }
        return RelayHostRepairPresentation.needed
      case .installed, .unmanaged:
        return status.tunnelTurnedOff ? L10n.render("터널을 꺼 두었어요. 기기와 연결의 인터넷 연결에서 켜면 다시 실행돼요.")
          : L10n.render("터널 서비스가 실행 중이 아니에요.")
      }
    }
  }

  private static func reachabilityProblem(_ value: TunnelSetupStatus.Reachability) -> String? {
    switch value {
    case .ok, .noHostname, .notChecked: nil
    case .notResolved: L10n.render("이 호스트 이름을 찾지 못했어요. Published application 경로를 추가했는지, DNS가 반영됐는지 확인해 주세요.")
    case .tunnelDown: L10n.render("Cloudflare가 터널에 연결하지 못했어요. 토큰과 터널 서비스를 확인해 주세요.")
    case .originUnreachable: L10n.render("터널은 연결됐지만 릴레이에 닿지 못했어요. 서비스 URL을 확인해 주세요.")
    case .failed: L10n.render("이 주소에서 릴레이가 응답하지 않았어요. 호스트 이름과 서비스 URL을 확인해 주세요.")
    }
  }

  private static func verifyProblem(_ status: TunnelSetupStatus) -> String? {
    if status.relayLoaded == false { return L10n.render("이 Mac의 릴레이가 실행 중이 아니에요.") }
    if !status.relayHealthy { return L10n.render("이 Mac의 릴레이에 연결하지 못했어요.") }
    return nil
  }

  static func message(for error: CloudflareTunnelToken.ValidationError) -> String {
    switch error {
    case .empty: L10n.render("토큰을 붙여 넣어 주세요.")
    case .ambiguous: L10n.render("서로 다른 토큰이 여러 개 들어 있어요. 토큰 하나만 붙여 넣어 주세요.")
    case .tooLong, .notAToken: L10n.render("Cloudflare 터널 토큰 형식이 아니에요. 설치 명령의 토큰을 다시 복사해 주세요.")
    }
  }

  static func hostname(from text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.utf8.count <= 2_048 else { return nil }
    let isURL = trimmed.contains("://")
    guard let parts = URLComponents(string: isURL ? trimmed : "https://" + trimmed),
      ["https", "wss"].contains(parts.scheme?.lowercased() ?? ""),
      parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
      parts.port == nil || parts.port == 443, isURL || parts.path.isEmpty,
      let host = parts.host?.lowercased(), host.utf8.count <= 253 else { return nil }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count >= 2, !labels.allSatisfy({ $0.allSatisfy(\.isNumber) }),
      labels.allSatisfy({ label in
        (1...63).contains(label.utf8.count) && !label.hasPrefix("-") && !label.hasSuffix("-")
          && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
      }) else { return nil }
    return host
  }
}
