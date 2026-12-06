// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "ProntoKit",
    platforms: [.iOS("27.0"), .macOS("27.1")],
    products: [
        .library(name: "ProntoModels", targets: ["ProntoModels"]),
        .library(name: "ProntoClient", targets: ["ProntoClient"]),
        .library(name: "ProntoState", targets: ["ProntoState"]),
        .library(name: "ProntoIntents", targets: ["ProntoIntents"]),
    ],
    targets: [
        .target(name: "ProntoModels"),
        .target(name: "ProntoClient", dependencies: ["ProntoModels"]),
        .target(name: "ProntoState", dependencies: ["ProntoClient", "ProntoModels"]),
        .target(name: "ProntoIntents", dependencies: ["ProntoState", "ProntoClient", "ProntoModels"]),
        .testTarget(name: "ProntoModelsTests", dependencies: ["ProntoModels"]),
        .testTarget(name: "ProntoClientTests", dependencies: ["ProntoClient", "ProntoModels"]),
        .testTarget(name: "ProntoStateTests", dependencies: ["ProntoState", "ProntoClient", "ProntoModels"]),
        .testTarget(name: "ProntoIntentsTests", dependencies: ["ProntoIntents", "ProntoState", "ProntoClient", "ProntoModels"]),
    ]
)
