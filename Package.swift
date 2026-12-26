// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AIUsageBar",
    platforms: [.macOS("27.0")],
    targets: [
        .target(name: "UsageCore"),
        // 用到 AppKit，所以不放在 UsageCore，免得 aiusage 每次執行都要載入。
        .target(name: "MenuIcons"),
        .executableTarget(name: "AIUsageBar", dependencies: ["UsageCore", "MenuIcons"]),
        .executableTarget(name: "aiusage", dependencies: ["UsageCore"]),
        // 小工具是 app extension，進入點由系統提供。Style.swift 與 PaceBar.swift 是指向 app 的符號連結。
        .executableTarget(name: "AIUsageWidget", dependencies: ["UsageCore"],
                          swiftSettings: [.unsafeFlags(["-application-extension"])],
                          linkerSettings: [.unsafeFlags(["-application-extension", "-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]),
        .testTarget(name: "UsageCoreTests", dependencies: ["UsageCore", "MenuIcons"], resources: [.copy("Fixtures")]),
    ]
)
