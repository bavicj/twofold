// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Twofold",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Twofold",
            path: "Sources/Twofold",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "TwofoldTests",
            dependencies: ["Twofold"],
            path: "Tests/TwofoldTests",
            exclude: ["Support"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
