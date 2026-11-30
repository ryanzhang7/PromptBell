// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PromptBell",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "PromptBellCore", targets: ["PromptBellCore"]),
        .executable(name: "promptbell-runner", targets: ["PromptBellRunner"]),
        .executable(name: "PromptBell", targets: ["PromptBellApp"])
    ],
    targets: [
        .target(
            name: "PromptBellCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("IOKit")
            ]
        ),
        .executableTarget(
            name: "PromptBellRunner",
            dependencies: ["PromptBellCore"]
        ),
        .executableTarget(
            name: "PromptBellApp",
            dependencies: ["PromptBellCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("IOKit")
            ]
        ),
        .testTarget(
            name: "PromptBellCoreTests",
            dependencies: ["PromptBellCore"]
        )
    ]
)
