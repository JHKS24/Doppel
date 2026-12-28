import Foundation

public enum CompanionUpdateContract {
    public static let manifestFormat = "android-relay-companion-update-v1"
    public static let packageName = RelayIdentity.current.companionPackage
    public static let resourceDirectoryName = "Companion"
    public static let manifestFileName = "companion-update.json"
    public static let apkFileName = "DoppelCompanion.apk"
    public static let maximumAPKBytes: Int64 = 256 * 1_048_576
    public static let maximumVersionCode: Int64 = 2_147_483_647
    public static let maximumManifestBytes = 16_384
    public static let rejectionPolicyPrefix = "companionUpdateRejected:" + packageName + ":"
    public static func rejectionPolicyKey(for manifest: CompanionUpdateManifest, resourceID: String? = nil) -> String {
        let artifact = rejectionPolicyPrefix + String(manifest.versionCode) + ":" + manifest.sha256
        return resourceID.map { artifact + ":" + $0 } ?? artifact
    }
    public static let primaryUserGatewayVersion: Int64 = 113
    static let remoteDirectory = "/data/local/tmp/"
    static let remotePrefix = "android-relay-companion-update-"

    public static func bundledDirectory(bundle: Bundle = .main) -> URL? {
        bundle.resourceURL?.appendingPathComponent(resourceDirectoryName, isDirectory: true)
    }

    public static func plan(installedVersionCode: Int64, bundledVersionCode: Int64) -> CompanionUpdatePlan {
        if bundledVersionCode > installedVersionCode { return .install }
        return bundledVersionCode == installedVersionCode ? .alreadyCurrent : .downgrade
    }

    public static func remoteAPKPath(transferID: UUID) -> String {
        remoteDirectory + remotePrefix + transferID.uuidString.lowercased() + ".apk"
    }

    static func isRemoteAPKPath(_ path: String) -> Bool {
        guard path.hasPrefix(remoteDirectory + remotePrefix), path.hasSuffix(".apk") else { return false }
        let id = path.dropFirst(remoteDirectory.count + remotePrefix.count).dropLast(".apk".count)
        guard let uuid = UUID(uuidString: String(id)) else { return false }
        return uuid.uuidString.lowercased() == id
    }

    public static func isValidSerial(_ serial: String) -> Bool {
        guard !serial.isEmpty, serial.utf8.count <= 255, !serial.hasPrefix("-") else { return false }
        return serial.unicodeScalars.allSatisfy { scalar in
            (48...57).contains(scalar.value) || (65...90).contains(scalar.value)
                || (97...122).contains(scalar.value) || "._:-[]%".unicodeScalars.contains(scalar)
        }
    }

    public static func installedVersionArguments(serial: String) throws -> [String] {
        try checked(serial)
        return ["-s", serial, "shell", "pm", "list", "packages", "--show-versioncode", "--user", "0", packageName]
    }

    public static func pushArguments(serial: String, localAPK: URL, remotePath: String) throws -> [String] {
        try checked(serial, remotePath)
        guard localAPK.isFileURL, localAPK.lastPathComponent == apkFileName else {
            throw CompanionUpdateError.manifestInvalid
        }
        return ["-s", serial, "push", localAPK.path, remotePath]
    }

    public static func remoteHashArguments(serial: String, remotePath: String) throws -> [String] {
        try checked(serial, remotePath)
        return ["-s", serial, "shell", "sha256sum", remotePath]
    }

    public static func installArguments(serial: String, remotePath: String) throws -> [String] {
        try checked(serial, remotePath)
        return ["-s", serial, "shell", "pm", "install", "-r", "--user", "0", remotePath]
    }

    public static func removeArguments(serial: String, remotePath: String) throws -> [String] {
        try checked(serial, remotePath)
        return ["-s", serial, "shell", "rm", "-f", remotePath]
    }

    public static func parseInstalledVersionCode(_ output: String) -> Int64? {
        var found: Int64?
        for line in output.split(whereSeparator: \.isNewline) {
            let tokens = line.split(whereSeparator: \.isWhitespace)
            guard tokens.count == 2, tokens[0] == "package:" + packageName,
                tokens[1].hasPrefix("versionCode:"),
                let value = Int64(tokens[1].dropFirst("versionCode:".count)), value > 0
            else { continue }
            if let found, found != value { return nil }
            found = value
        }
        return found
    }

    public static func listsCompanion(_ output: String) -> Bool {
        output.split(whereSeparator: \.isNewline).contains {
            $0.split(whereSeparator: \.isWhitespace).first == "package:" + packageName
        }
    }

    public static func parseRemoteSHA256(_ output: String, remotePath: String) -> String? {
        let tokens = output.split(whereSeparator: \.isWhitespace)
        guard tokens.count == 2, tokens[1] == remotePath else { return nil }
        let digest = tokens[0].lowercased()
        return TransferContract.isValidSHA256(digest) ? digest : nil
    }

    public static func installOutcome(_ result: CommandResult) -> CompanionInstallOutcome {
        for line in result.combinedOutput.split(whereSeparator: \.isNewline) {
            let value = line.trimmingCharacters(in: .whitespaces)
            if value == "Success" { return .success }
            if value.hasPrefix("Failure [") {
                let code = value.dropFirst("Failure [".count)
                    .prefix { $0.isLetter || $0.isNumber || $0 == "_" }
                let bounded = String(code.prefix(64))
                return .rejected(bounded.isEmpty ? "UNKNOWN" : bounded)
            }
            if value.hasPrefix("Exception occurred while executing") { return .rejected("PM_EXCEPTION") }
        }
        return .indeterminate
    }

    private static func checked(_ serial: String, _ remotePath: String? = nil) throws {
        guard isValidSerial(serial) else { throw CompanionUpdateError.notConnected }
        if let remotePath, !isRemoteAPKPath(remotePath) { throw CompanionUpdateError.manifestInvalid }
    }
}

public enum CompanionUpdatePlan: Equatable, Sendable {
    case install
    case alreadyCurrent
    case downgrade
}

public enum CompanionInstallOutcome: Equatable, Sendable {
    case success
    case rejected(String)
    case indeterminate
}

public struct CompanionUpdateManifest: Codable, Equatable, Sendable {
    public let format: String
    public let packageName: String
    public let versionCode: Int64
    public let versionName: String
    public let sha256: String
    public let byteCount: Int64
    public let edition: String
    public let apkFileName: String

    public init(
        format: String = CompanionUpdateContract.manifestFormat,
        packageName: String = CompanionUpdateContract.packageName,
        versionCode: Int64, versionName: String, sha256: String, byteCount: Int64,
        edition: String, apkFileName: String = CompanionUpdateContract.apkFileName
    ) {
        self.format = format
        self.packageName = packageName
        self.versionCode = versionCode
        self.versionName = versionName
        self.sha256 = sha256
        self.byteCount = byteCount
        self.edition = edition
        self.apkFileName = apkFileName
    }

    public func validate(recordedInstall: Bool = false) throws {
        guard format == CompanionUpdateContract.manifestFormat,
            (1...CompanionUpdateContract.maximumVersionCode).contains(versionCode),
            Self.isToken(versionName, extra: "._+-", maximum: 64),
            sha256.count == 64, TransferContract.isValidSHA256(sha256), sha256 == sha256.lowercased(),
            (1...CompanionUpdateContract.maximumAPKBytes).contains(byteCount),
            Self.isToken(edition, extra: "-", maximum: 32), edition == edition.lowercased(),
            (apkFileName == CompanionUpdateContract.apkFileName
                || (recordedInstall && apkFileName == "AndroidRelayCompanion.apk"))
        else { throw CompanionUpdateError.manifestInvalid }
        guard packageName == CompanionUpdateContract.packageName else {
            throw CompanionUpdateError.unexpectedPackage
        }
    }

    private static func isToken(_ value: String, extra: String, maximum: Int) -> Bool {
        guard (1...maximum).contains(value.count) else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (48...57).contains(scalar.value) || (65...90).contains(scalar.value)
                || (97...122).contains(scalar.value) || extra.unicodeScalars.contains(scalar)
        }
    }
}

public struct CompanionUpdateArtifact: Equatable, Sendable {
    public let manifest: CompanionUpdateManifest
    public let apkURL: URL

    public static func readManifest(in directory: URL) throws -> CompanionUpdateManifest {
        let url = directory.appendingPathComponent(CompanionUpdateContract.manifestFileName)
        guard try regularFileSize(url) <= Int64(CompanionUpdateContract.maximumManifestBytes) else {
            throw CompanionUpdateError.manifestInvalid
        }
        let manifest: CompanionUpdateManifest
        do { manifest = try JSONDecoder().decode(CompanionUpdateManifest.self, from: Data(contentsOf: url)) } catch {
            throw CompanionUpdateError.manifestInvalid
        }
        try manifest.validate()
        return manifest
    }

    public static func verify(in directory: URL) throws -> CompanionUpdateArtifact {
        let manifest = try readManifest(in: directory)
        let apk = directory.appendingPathComponent(manifest.apkFileName)
        guard try regularFileSize(apk) == manifest.byteCount else { throw CompanionUpdateError.artifactHashMismatch }
        let handle = try FileHandle(forReadingFrom: apk)
        let header = try handle.read(upToCount: 4)
        try? handle.close()
        guard header == Data([0x50, 0x4B, 0x03, 0x04]) else { throw CompanionUpdateError.artifactHashMismatch }
        guard try TransferContract.sha256(at: apk) == manifest.sha256 else {
            throw CompanionUpdateError.artifactHashMismatch
        }
        return CompanionUpdateArtifact(manifest: manifest, apkURL: apk)
    }

    private static func regularFileSize(_ url: URL) throws -> Int64 {
        let values: URLResourceValues
        do { values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) } catch {
            throw CompanionUpdateError.artifactMissing
        }
        guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize else {
            throw CompanionUpdateError.artifactMissing
        }
        return Int64(size)
    }
}

public enum CompanionUpdateError: LocalizedError, Equatable, Sendable {
    case artifactMissing
    case manifestInvalid
    case unexpectedPackage
    case artifactHashMismatch
    case notConnected
    case changedDevice
    case downgrade(installed: Int64, bundled: Int64)
    case installedVersionUnknown
    case primaryUserInstallerRequired
    case transferFailed
    case remoteHashMismatch
    case installRejected(String)
    case interrupted
    case reconnectTimedOut
    case verificationFailed

    public var errorDescription: String? {
        switch self {
        case .artifactMissing:
            L10n.render("이 Mac 앱에 폰 앱 업데이트 파일이 포함되어 있지 않아요.")
        case .manifestInvalid:
            L10n.render("포함된 폰 앱 업데이트 정보가 올바르지 않아 설치하지 않았어요.")
        case .unexpectedPackage:
            L10n.render("포함된 APK가 \(RelayIdentity.current.name) 폰 앱이 아니어서 설치하지 않았어요.")
        case .artifactHashMismatch:
            L10n.render("포함된 APK가 업데이트 정보와 일치하지 않아 설치하지 않았어요. Mac 앱을 다시 설치하세요.")
        case .notConnected:
            L10n.render("폰 연결이 끊겼어요. 다시 연결한 뒤 업데이트하세요.")
        case .changedDevice:
            L10n.render("폰이나 연결이 바뀌어 업데이트를 멈췄어요. 새로 선택한 폰에는 설치하지 않았어요.")
        case .downgrade:
            L10n.render("폰에 이 Mac 앱에 포함된 것보다 새로운 버전이 있어요. 이전 버전으로 되돌리지 않았어요.")
        case .installedVersionUnknown:
            L10n.render("폰에 설치된 앱 버전을 확인하지 못해 업데이트하지 않았어요.")
        case .primaryUserInstallerRequired:
            L10n.render("폰 앱을 USB로 한 번 업데이트해 주세요. 이후에는 인터넷으로 업데이트할 수 있어요.")
        case .transferFailed:
            L10n.render("APK를 폰으로 보내지 못했어요. 앱은 바뀌지 않았어요. 연결을 확인한 뒤 다시 시도하세요.")
        case .remoteHashMismatch:
            L10n.render("폰에 전송된 APK가 손상되어 설치하지 않았어요. 다시 시도하세요.")
        case .installRejected(let code):
            switch code {
            case "INSTALL_FAILED_UPDATE_INCOMPATIBLE", "INSTALL_PARSE_FAILED_INCONSISTENT_CERTIFICATES",
                "INSTALL_FAILED_SHARED_USER_INCOMPATIBLE":
                L10n.render("설치된 폰 앱과 서명이 달라 업데이트할 수 없어요. 데이터를 지우는 재설치는 하지 않았어요.")
            case "INSTALL_FAILED_VERSION_DOWNGRADE":
                L10n.render("폰 앱이 더 새로운 버전이라 설치하지 않았어요.")
            case "INSTALL_FAILED_INSUFFICIENT_STORAGE":
                L10n.render("폰 저장 공간이 부족해 업데이트하지 못했어요.")
            case "INSTALL_FAILED_USER_RESTRICTED", "INSTALL_FAILED_ABORTED", "INSTALL_FAILED_VERIFICATION_FAILURE":
                L10n.render("폰에서 설치가 허용되지 않았어요. 폰의 설치 확인 화면이나 제한 설정을 확인하세요.")
            default:
                L10n.render("폰이 업데이트 설치를 거부했어요 (\(code)). 기존 앱은 그대로예요.")
            }
        case .interrupted:
            L10n.render("업데이트를 중단했어요. 폰 앱은 바뀌지 않았어요.")
        case .reconnectTimedOut:
            L10n.render("폰의 업데이트 결과를 확인하지 못했어요. 다시 연결한 뒤 버전을 확인해 주세요.")
        case .verificationFailed:
            L10n.render("다시 연결된 폰 앱의 패키지나 버전이 예상과 달라요. 폰 앱 버전을 확인하세요.")
        }
    }
}
