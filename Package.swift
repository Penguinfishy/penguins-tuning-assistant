// swift-tools-version:5.10
// Penguins Tuning Assistant — GPLv3. See LICENSE.
//
// Module boundaries (handout §15):
//   TuningCore  – portable analysis, fitting, scoring, sessions, file formats. Foundation only, so Windows can follow.
//   AudioIO     – thin Core Audio / AVFoundation layer (devices, meters, playback, capture).
//   PenguinsTuningAssistant – the SwiftUI Mac app.
import PackageDescription
let package = Package(
    name: "PenguinsTuningAssistant",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "PenguinsTuningAssistant", targets: ["PenguinsTuningAssistant"]),
        .library(name: "TuningCore", targets: ["TuningCore"]),
    ],
    targets: [
        .target(name: "TuningCore", path: "Sources/TuningCore"),
        .target(
            name: "AudioIO",
            dependencies: ["TuningCore"],
            path: "Sources/AudioIO",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("IOKit"),
            ]
        ),
        .executableTarget(
            name: "PenguinsTuningAssistant",
            dependencies: ["TuningCore", "AudioIO"],
            path: "Sources/PenguinsTuningAssistant",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("AVKit"),
                .linkedFramework("Network"),
            ]
        ),
        // Core checks: `swift run CoreChecks` (works with only the Command Line Tools installed).
        .executableTarget(name: "CoreChecks", dependencies: ["TuningCore"], path: "Sources/CoreChecks"),
    ]
)
