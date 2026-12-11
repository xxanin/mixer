// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Mixer",
    platforms: [.macOS("14.2")],
    targets: [
        .executableTarget(
            name: "Mixer",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
