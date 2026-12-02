// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "rbear",
    platforms: [.macOS(.v14)],
    targets: [
        // Shared models, paths and the app <-> daemon protocol.
        .target(name: "RBearCore"),
        // Root daemon (launchd): tunnel, kill switch, DNS, watchdog, stats.
        .executableTarget(name: "rbeard", dependencies: ["RBearCore"]),
        // Menu bar app (runs as the user, no root).
        .executableTarget(name: "RBear", dependencies: ["RBearCore"]),
        .testTarget(name: "RBearCoreTests", dependencies: ["RBearCore"]),
        .testTarget(name: "rbeardTests", dependencies: ["rbeard", "RBearCore"]),
    ]
)
