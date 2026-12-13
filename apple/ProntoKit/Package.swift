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
    dependencies: [
        .package(url: "https://github.com/vercel-labs/json-render", from: "0.23.1"),
    ],
    targets: [
        .target(name: "ProntoModels"),
        .target(name: "ProntoClient", dependencies: ["ProntoModels"]),
        .target(
            name: "ProntoState",
            dependencies: [
                "ProntoClient",
                "ProntoModels",
                .product(name: "JSONRenderCore", package: "json-render"),
                .product(name: "JSONRenderSwiftUI", package: "json-render"),
                .product(name: "JSONRenderCatalog", package: "json-render"),
            ]
        ),
        .target(name: "ProntoIntents", dependencies: ["ProntoState", "ProntoClient", "ProntoModels"]),
        .testTarget(name: "ProntoModelsTests", dependencies: ["ProntoModels"]),
        .testTarget(name: "ProntoClientTests", dependencies: ["ProntoClient", "ProntoModels"]),
        .testTarget(name: "ProntoStateTests", dependencies: ["ProntoState", "ProntoClient", "ProntoModels"]),
        .testTarget(name: "ProntoIntentsTests", dependencies: ["ProntoIntents", "ProntoState", "ProntoClient", "ProntoModels"]),
    ]
)
