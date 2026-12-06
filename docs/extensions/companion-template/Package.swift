// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "PathemCompanionTemplate",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Companion", targets: ["Companion"]),
        .executable(name: "ExampleExtension", targets: ["ExampleExtension"]),
    ],
    targets: [
        .executableTarget(name: "Companion"),
        .executableTarget(
            name: "ExampleExtension",
            linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_EXExtensionMain"])]),
    ])
