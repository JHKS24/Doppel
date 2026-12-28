import AndroidRelayCore
import Foundation

enum AppPresentationPolicy {
    static let recentLimit = 8
    static let errorBadgeLifetime: TimeInterval = 5
}

struct RecentAppHistory: Codable, Equatable, Sendable {
    static let storageKey = "app.recentLaunches.v1"
    private(set) var packagesByDevice: [String: [String]] = [:]
    mutating func record(_ package: String, deviceID: String) {
        guard !package.isEmpty, !deviceID.isEmpty else { return }
        var packages = packagesByDevice[deviceID, default: []].filter { $0 != package }
        packages.insert(package, at: 0)
        packagesByDevice[deviceID] = Array(packages.prefix(AppPresentationPolicy.recentLimit))
    }
    func packages(for deviceID: String) -> [String] { packagesByDevice[deviceID, default: []] }

    static func remove(device: String, defaults: UserDefaults) throws {
        guard let data = defaults.data(forKey: storageKey),
            var history = try? JSONDecoder().decode(Self.self, from: data),
            history.packagesByDevice.removeValue(forKey: device) != nil
        else { return }
        if history.packagesByDevice.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else {
            defaults.set(try JSONEncoder().encode(history), forKey: storageKey)
        }
    }
}

enum AppLaunchPhase: Equatable, Sendable { case idle, opening, ready, failed }
enum AppLaunchPresentation {
    static func phase(of state: AndroidAppWindowLauncher.PackageState?) -> AppLaunchPhase {
        switch state {
        case nil: .idle
        case .preparing?, .waitingForFrame?: .opening
        case .live?: .ready
        case .failed?: .failed
        }
    }

    static func phase(for state: String?) -> AppLaunchPhase {
        guard let state, !state.isEmpty else { return .idle }
        if SavedWords.has(state, for: "연결 준비 중", "첫 화면 기다리는 중", "복구 대기", "연결 끊김, 복구 대기") { return .opening }
        if SavedWords.has(state, for: "영상 수신 중") { return .ready }
        return .failed
    }
}

struct AppLaunchFeedback: Equatable, Sendable {
    private(set) var phase: AppLaunchPhase = .idle
    private(set) var errorExpiresAt: Date?
    mutating func update(_ next: AppLaunchPhase, at now: Date) {
        guard next != phase else { return }
        phase = next
        errorExpiresAt = next == .failed ? now.addingTimeInterval(AppPresentationPolicy.errorBadgeLifetime) : nil
    }
    func showsError(at now: Date) -> Bool {
        phase == .failed && errorExpiresAt.map { now < $0 } == true
    }
}
