// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Dapplegrim",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "DapplegrimCore"),
        .executableTarget(name: "Dapplegrim", dependencies: ["DapplegrimCore"]),
        .testTarget(name: "DapplegrimCoreTests", dependencies: ["DapplegrimCore"]),
        .testTarget(name: "DapplegrimTests", dependencies: ["Dapplegrim", "DapplegrimCore"]),
    ]
)
