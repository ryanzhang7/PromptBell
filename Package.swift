// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CodexScheduler",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "CodexSchedulerCore", targets: ["CodexSchedulerCore"]),
        .executable(name: "codex-scheduler-runner", targets: ["CodexSchedulerRunner"]),
        .executable(name: "CodexScheduler", targets: ["CodexSchedulerApp"])
    ],
    targets: [
        .target(
            name: "CodexSchedulerCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("IOKit")
            ]
        ),
        .executableTarget(
            name: "CodexSchedulerRunner",
            dependencies: ["CodexSchedulerCore"]
        ),
        .executableTarget(
            name: "CodexSchedulerApp",
            dependencies: ["CodexSchedulerCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("IOKit")
            ]
        ),
        .testTarget(
            name: "CodexSchedulerCoreTests",
            dependencies: ["CodexSchedulerCore"]
        )
    ]
)
