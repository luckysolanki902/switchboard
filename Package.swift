// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Switchboard",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "switchboard", targets: ["switchboard"])],
    targets: [
        // Standard library and Apple frameworks only: no third-party dependencies.
        .target(name: "SwitchboardCore"),
        .executableTarget(name: "switchboard", dependencies: ["SwitchboardCore"]),
        .testTarget(name: "SwitchboardCoreTests", dependencies: ["SwitchboardCore"]),
    ]
)
