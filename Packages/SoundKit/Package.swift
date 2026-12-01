// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SoundKit",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
    ],
    products: [
        .library(name: "SoundCore", targets: ["SoundCore"]),
        .library(name: "SoundEngineMac", targets: ["SoundEngineMac"]),
        .library(name: "SoundUI", targets: ["SoundUI"]),
        .library(name: "SoundRemote", targets: ["SoundRemote"]),
    ],
    targets: [
        // Platform-agnostic models, protocols and app state. Shared by macOS and iOS/iPadOS.
        .target(name: "SoundCore"),

        // Core Audio implementation (process taps + private aggregate devices). macOS only.
        .target(
            name: "SoundEngineMac",
            dependencies: ["SoundCore"],
            linkerSettings: [
                .linkedFramework("CoreAudio", .when(platforms: [.macOS])),
                .linkedFramework("AudioToolbox", .when(platforms: [.macOS])),
                .linkedFramework("AppKit", .when(platforms: [.macOS])),
            ]
        ),

        // Shared SwiftUI components.
        .target(name: "SoundUI", dependencies: ["SoundCore"]),

        // Mac <-> iPhone/iPad remote control: Bonjour discovery, TLS-PSK + WebSocket transport,
        // `RemoteServer` (Mac) and `RemoteAudioEngine` (iOS). Cross-platform.
        .target(name: "SoundRemote", dependencies: ["SoundCore"]),

        .testTarget(name: "SoundCoreTests", dependencies: ["SoundCore"]),
        .testTarget(name: "SoundEngineMacTests", dependencies: ["SoundEngineMac"]),
        .testTarget(name: "SoundRemoteTests", dependencies: ["SoundRemote", "SoundCore"]),
    ]
)
