// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "voice-input-mac",
    platforms: [
        .macOS(.v14),
        .iOS(.v16),
    ],
    products: [
        .executable(name: "VoiceInputMac", targets: ["VoiceInputMac"]),
        .library(name: "VoiceInputCore", targets: ["VoiceInputCore"]),
        .library(name: "VoiceInputShared", targets: ["VoiceInputShared"]),
        .library(name: "LocalLLMKit", targets: ["LocalLLMKit"]),
    ],
    dependencies: [
        .package(path: "../../../一芥产品/voice_type/Vendor/TranscribeKit"),
        .package(path: "../../../工具应用/ModelHubKit"),
    ],
    targets: [
        .binaryTarget(
            name: "llama",
            path: "Vendor/llama.xcframework"
        ),
        .target(
            name: "LocalLLMKit",
            dependencies: ["llama"],
            path: "Sources/LocalLLMKit",
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedFramework("Accelerate"),
                .linkedFramework("Foundation"),
                .linkedFramework("Metal"),
            ]
        ),
        .target(
            name: "VoiceInputShared",
            dependencies: [
                .product(name: "TranscribeKit", package: "TranscribeKit"),
                .product(name: "ModelHubKit", package: "ModelHubKit"),
                "LocalLLMKit",
            ],
            path: "Sources/VoiceInputShared",
            resources: [
                .copy("Resources/SileroVAD.mlmodelc"),
            ],
            linkerSettings: [
                .linkedFramework("CoreML"),
            ]
        ),
        .target(
            name: "VoiceInputCore",
            dependencies: [
                "VoiceInputShared",
                "LocalLLMKit",
            ],
            path: "Sources/VoiceInputCore",
            linkerSettings: [
                .linkedFramework("AppKit", .when(platforms: [.macOS])),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AudioToolbox", .when(platforms: [.macOS])),
                .linkedFramework("CoreAudio", .when(platforms: [.macOS])),
                .linkedFramework("Carbon", .when(platforms: [.macOS])),
                .linkedFramework("ApplicationServices", .when(platforms: [.macOS])),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Network", .when(platforms: [.macOS])),
            ]
        ),
        .executableTarget(
            name: "VoiceInputMac",
            dependencies: ["VoiceInputCore"],
            path: "Sources/VoiceInputMac",
            linkerSettings: [
                .linkedFramework("AppKit", .when(platforms: [.macOS])),
                .linkedFramework("SwiftUI"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Carbon", .when(platforms: [.macOS])),
                .linkedFramework("ApplicationServices", .when(platforms: [.macOS])),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Network", .when(platforms: [.macOS])),
            ]
        ),
        .testTarget(
            name: "VoiceInputMacTests",
            dependencies: [
                "VoiceInputCore",
                "VoiceInputShared",
                "LocalLLMKit",
            ],
            path: "Tests/VoiceInputMacTests"
        ),
    ]
)
