// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "x-island",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "x-island", targets: ["CodexIsland"])
    ],
    targets: [
        .executableTarget(
            name: "CodexIsland",
            resources: [
                .process("Resources")
            ]
        )
    ],
    swiftLanguageModes: [.v5]
)
