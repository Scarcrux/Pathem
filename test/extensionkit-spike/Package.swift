// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PathemExtensionKitSpike",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "SpikeProtocol"),
        .executableTarget(name: "SpikeHost", dependencies: ["SpikeProtocol"]),
        .executableTarget(name: "SpikeExtension", dependencies: ["SpikeProtocol"]),
        .executableTarget(name: "SpikeCompanion"),
    ]
)
