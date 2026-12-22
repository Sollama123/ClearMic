// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ClearMic",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "ClearMicCore", targets: ["ClearMicCore"]),
        .executable(name: "clearmic-dsp", targets: ["clearmic-dsp"]),
    ],
    targets: [
        .target(
            name: "CDSP",
            path: "Sources/CDSP",
            exclude: ["rnnoise/x86"],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("src"),
                .headerSearchPath("rnnoise"),
                .headerSearchPath("rnnoise/include"),
                .define("CM_VERSION", to: "\"0.4.0-beta.1\""),
            ],
            linkerSettings: [
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AudioUnit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreFoundation"),
            ]
        ),
        .target(
            name: "ClearMicCore",
            dependencies: ["CDSP"],
            path: "Sources/ClearMicCore",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
            ]
        ),
        .executableTarget(
            name: "clearmic-dsp",
            dependencies: ["ClearMicCore", "CDSP"],
            path: "Sources/clearmic-dsp"
        ),
        .testTarget(
            name: "CDSPTests",
            dependencies: ["CDSP", "ClearMicCore"],
            path: "Tests/CDSPTests",
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "ClearMicCoreTests",
            dependencies: ["ClearMicCore", "CDSP"],
            path: "Tests/ClearMicCoreTests"
        ),
    ]
)
