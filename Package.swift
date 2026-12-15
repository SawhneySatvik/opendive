// swift-tools-version: 6.2
// OpenDive — real-time, model-agnostic computer interaction research system.
import PackageDescription

let strict: [SwiftSetting] = [.swiftLanguageMode(.v6)]

let package = Package(
    name: "OpenDive",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "OpenDiveCore", targets: ["OpenDiveCore"]),
        .library(name: "OpenDiveMac", targets: ["OpenDiveMac"]),
        .executable(name: "OpenDiveApp", targets: ["OpenDiveApp"]),
        .executable(name: "opendive", targets: ["opendive"]),
        .executable(name: "OpenDiveHarness", targets: ["OpenDiveHarness"]),
    ],
    targets: [
        // Platform-neutral core: schemas, perception algorithms, policy, orchestration,
        // routing, providers, telemetry, simulator. No AppKit; testable without TCC permissions.
        .target(
            name: "OpenDiveCore",
            swiftSettings: strict
        ),
        // macOS system integration: ScreenCaptureKit, Accessibility, CGEvent, Vision, Speech,
        // Keychain, hotkeys, overlays.
        .target(
            name: "OpenDiveMac",
            dependencies: ["OpenDiveCore"],
            swiftSettings: strict,
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "OpenDiveApp",
            dependencies: ["OpenDiveCore", "OpenDiveMac"],
            swiftSettings: strict
        ),
        .executableTarget(
            name: "opendive",
            dependencies: ["OpenDiveCore", "OpenDiveMac"],
            swiftSettings: strict
        ),
        // Deterministic native test application with objective, file-based postconditions.
        .executableTarget(
            name: "OpenDiveHarness",
            swiftSettings: strict
        ),
        .testTarget(
            name: "OpenDiveCoreTests",
            dependencies: ["OpenDiveCore"],
            swiftSettings: strict,
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "OpenDiveMacTests",
            dependencies: ["OpenDiveCore", "OpenDiveMac"],
            swiftSettings: strict
        ),
    ]
)
