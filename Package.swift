// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Lookout",
    platforms: [.macOS(.v14)],
    targets: [
        // Sampling, history, baselines, orphan detection, explanations, SMC. No UI.
        .target(name: "LookoutCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        // The menu bar app.
        .executableTarget(name: "Lookout", dependencies: ["LookoutCore"]),
        // Root helper for fan writes. Installed once to /Library/PrivilegedHelperTools.
        .executableTarget(name: "lookout-fanctl", dependencies: ["LookoutCore"]),
        .testTarget(name: "LookoutCoreTests", dependencies: ["LookoutCore"]),
    ]
)
