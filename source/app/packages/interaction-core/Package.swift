// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RelayInteractionCore", products: [.library(name: "RelayInteractionCore", targets: ["RelayInteractionCore"])],
    targets: [
        .target(
            name: "RelayInteractionCore", path: ".", sources: ["src/interaction_core.c", "src/interaction_adapter.c"],
            publicHeadersPath: "include")
    ])
