// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "CodexUsage",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "CodexUsage", targets: ["CodexUsage"]),
        .library(name: "CodexUsageCore", targets: ["CodexUsageCore"]),
    ],
    targets: [
        .target(name: "CodexUsageCore"),
        .executableTarget(
            name: "CodexUsage",
            dependencies: ["CodexUsageCore"],
            swiftSettings: [
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
            ]
        ),
        .testTarget(name: "CodexUsageCoreTests", dependencies: ["CodexUsageCore"]),
        .testTarget(name: "CodexUsageAppTests", dependencies: ["CodexUsage"]),
    ],
    swiftLanguageModes: [.v6]
)
