// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Lanes",
    platforms: [.macOS("14.4")],
    targets: [
        .executableTarget(
            name: "Lanes",
            path: "Sources/Lanes",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
