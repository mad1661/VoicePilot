// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VoicePilot",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(name: "VoicePilotCore", targets: ["VoicePilotCore"]),
        .executable(name: "voicepilot-cli", targets: ["VoicePilotCLI"]),
        .executable(name: "voicepilot-mcp", targets: ["VoicePilotMCP"]),
    ],
    targets: [
        .target(
            name: "VoicePilotCore",
            path: "Sources/VoicePilotCore"
        ),
        .testTarget(
            name: "VoicePilotCoreTests",
            dependencies: ["VoicePilotCore"],
            path: "Tests/VoicePilotCoreTests"
        ),
        .testTarget(
            name: "VoicePilotMacTests",
            dependencies: ["VoicePilotMac", "VoicePilotCore"]
        ),
        .target(
            name: "VoicePilotMac",
            dependencies: ["VoicePilotCore"],
            path: "Sources/VoicePilotMac",
            resources: [.copy("Catalog"), .copy("Models")],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Speech"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("CoreML"),
                .linkedFramework("Accelerate"),
                .linkedFramework("Vision"),
                .linkedFramework("Network"),
                .linkedFramework("Carbon"),
            ]
        ),
        .executableTarget(
            name: "VoicePilotMCP",
            dependencies: ["VoicePilotCore"],
            path: "Sources/VoicePilotMCP"
        ),
        .executableTarget(
            name: "VoicePilotApp",
            dependencies: ["VoicePilotMac", "VoicePilotCore"],
            path: "Sources/VoicePilotApp",
            exclude: ["Resources"]
        ),
        .executableTarget(
            name: "VoicePilotCLI",
            dependencies: ["VoicePilotCore"],
            path: "Sources/VoicePilotCLI"
        ),
    ]
)
