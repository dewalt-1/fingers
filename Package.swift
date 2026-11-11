// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Fingers",
    platforms: [
        .macOS(.v13)
    ],
    targets: [
        // Thin C shim over Apple's private MultitouchSupport framework (loaded at runtime).
        .target(name: "CMultitouch", linkerSettings: [.linkedFramework("IOKit")]),
        .executableTarget(
            name: "Fingers",
            dependencies: ["CMultitouch"],
            exclude: ["Web"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreMIDI"),
                .linkedFramework("Carbon"),
            ]
        ),
        .testTarget(name: "FingersTests", dependencies: ["Fingers", "CMultitouch"]),
    ]
)
