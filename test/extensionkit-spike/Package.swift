// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PathemExtensionKitSpike",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "SpikeProtocol"),
        .executableTarget(name: "SpikeHost", dependencies: ["SpikeProtocol"]),
        .executableTarget(
            name: "SpikeExtension", dependencies: ["SpikeProtocol"],
            // Extension executables start at ExtensionFoundation's entry, not at main().
            linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_EXExtensionMain"])]),
        .executableTarget(name: "SpikeCompanion"),
    ]
)
