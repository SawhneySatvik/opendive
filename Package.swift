// swift-tools-version: 6.2
// OpenDive — real-time, model-agnostic computer interaction research system.
import PackageDescription

let strict: [SwiftSetting] = [.swiftLanguageMode(.v6)]

// Windows starts with the offline practice engine. CI also compiles this exact
// subset on Mac, without linking the live desktop, provider clients or Keychain.
#if os(Windows)
let practiceOnly = true
#else
let practiceOnly = Context.environment["OPENDIVE_PRACTICE_ONLY"] == "1"
#endif

let practiceExclusions = [
    "Configuration", "Evaluation", "Voice", "Simulation/Oracle.swift",
    "Providers/Anthropic.swift", "Providers/HTTP.swift", "Providers/Mock.swift", "Providers/OpenAI.swift",
]

let package = Package(
    name: "OpenDive",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "OpenDiveCore", targets: ["OpenDiveCore"]),
        .executable(name: "OpenDivePractice", targets: ["OpenDivePractice"]),
    ] + (practiceOnly ? [] : [
        .library(name: "OpenDiveMac", targets: ["OpenDiveMac"]),
        .executable(name: "OpenDiveApp", targets: ["OpenDiveApp"]),
        .executable(name: "opendive", targets: ["opendive"]),
        .executable(name: "OpenDiveHarness", targets: ["OpenDiveHarness"]),
    ]),
    targets: [
        // Platform-neutral core: schemas, perception algorithms, policy, orchestration,
        // routing, providers, telemetry, simulator. No AppKit; testable without TCC permissions.
        .target(
            name: "OpenDiveCore",
            exclude: practiceOnly ? practiceExclusions : [],
            swiftSettings: strict
        ),
        .executableTarget(name: "OpenDivePractice", dependencies: ["OpenDiveCore"], swiftSettings: strict),
    ] + (practiceOnly ? [] : [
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
    ])
)
