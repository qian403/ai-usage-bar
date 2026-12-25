// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AIUsageBar",
    platforms: [.macOS("27.0")],
    targets: [
        .target(name: "UsageCore"),
        .executableTarget(name: "AIUsageBar", dependencies: ["UsageCore"]),
        .executableTarget(name: "aiusage", dependencies: ["UsageCore"]),
        .testTarget(name: "UsageCoreTests", dependencies: ["UsageCore"], resources: [.copy("Fixtures")]),
    ]
)
