import Foundation
// swift-tools-version: 6.2
import PackageDescription

let rtcLibraryPath =
    ProcessInfo.processInfo.environment["ANDROID_RELAY_RTC_LIBRARY_PATH"]
    ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../.deps/build/rtc-macos/combined").standardizedFileURL.path
let webRTCPath: String
if let input = ProcessInfo.processInfo.environment["ANDROID_RELAY_WEBRTC_INPUTS"] {
    precondition(input.hasPrefix("/"), "ANDROID_RELAY_WEBRTC_INPUTS must be absolute")
    let packageParts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().standardizedFileURL.pathComponents
    let inputParts = URL(fileURLWithPath: input + "/framework/WebRTC.xcframework").standardizedFileURL.pathComponents
    let common = zip(packageParts, inputParts).prefix(while: { $0 == $1 }).count
    webRTCPath = (Array(repeating: "..", count: packageParts.count - common) + inputParts.dropFirst(common)).joined(
        separator: "/")
} else {
    webRTCPath = "../../.deps/google-webrtc-145.17.0/WebRTC.xcframework"
}

let package = Package(
    name: "AndroidRelay",
    defaultLocalization: "ko",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "AndroidRelayCore", targets: ["AndroidRelayCore"]),
        .executable(name: "AndroidRelay", targets: ["AndroidRelay"]),
        .executable(name: "AndroidRelayPhone", targets: ["AndroidRelayPhone"]),
        .executable(name: "AndroidRelayLoginItem", targets: ["AndroidRelayLoginItem"]),
    ],
    dependencies: [.package(path: "../../packages/interaction-core")],
    targets: [
        .binaryTarget(name: "WebRTC", path: webRTCPath),
        .systemLibrary(name: "RelayRTC", path: "Sources/RelayRTC"),
        .target(name: "RelayVideoCore", path: "Sources/RelayVideoCore", publicHeadersPath: "include"),
        .target(
            name: "AndroidRelayCore",
            dependencies: ["RelayRTC", "RelayVideoCore"],
            path: "Sources/AndroidRelayCore",
            resources: [.process("Resources"), .copy("HelperResources")],
            linkerSettings: [.unsafeFlags(["-L", rtcLibraryPath]), .linkedLibrary("RelayRTC"), .linkedLibrary("c++")]
        ),
        .target(
            name: "RelayDesktop",
            dependencies: [
                "AndroidRelayCore",
                "WebRTC",
                "RelayVideoCore",
                .product(name: "RelayInteractionCore", package: "interaction-core"),
            ],
            path: "Sources/AndroidRelay",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("Carbon"),
                .linkedFramework("ScriptingBridge"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("CoreMediaIO"),
                .linkedFramework("SystemExtensions"),
                .linkedFramework("CoreImage"),
            ]
        ),
        .executableTarget(
            name: "AndroidRelay",
            dependencies: ["RelayDesktop"],
            path: "Sources/RelayHost"
        ),
        .executableTarget(
            name: "AndroidRelayPhone",
            dependencies: ["RelayDesktop"],
            path: "Sources/RelayPhoneHost"
        ),
        .executableTarget(
            name: "AndroidRelayLoginItem",
            dependencies: ["AndroidRelayCore"],
            path: "Sources/AndroidRelayLoginItem",
            linkerSettings: [.linkedFramework("AppKit")]
        ),

    ]
)

if ProcessInfo.processInfo.environment["ANDROID_RELAY_IDENTITY"] == "clone" {
    for target in package.targets where target.type != .binary && target.type != .system {
        target.swiftSettings = (target.swiftSettings ?? []) + [.define("ANDROID_RELAY_CLONE")]
    }
}
