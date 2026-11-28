// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Voice",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "Voice",
            path: "Sources/Voice",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
