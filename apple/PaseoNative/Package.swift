// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PaseoNative",
    platforms: [
        .macOS(.v13)
    ],
    dependencies: [
        // json-render: generative UI framework. The repository root is a Swift
        // package from 0.23.1 on; package identity is `json-render`.
        .package(url: "https://github.com/vercel-labs/json-render", from: "0.23.1")
    ],
    targets: [
        .executableTarget(
            name: "PaseoNative",
            dependencies: [
                .product(name: "JSONRenderCore", package: "json-render"),
                .product(name: "JSONRenderSwiftUI", package: "json-render"),
                .product(name: "JSONRenderCatalog", package: "json-render")
            ],
            resources: [
                .process("Resources")
            ]
        )
    ]
)
