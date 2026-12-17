// swift-tools-version:5.5

import PackageDescription

// GHOST: SwiftPM manifest for Telegram-macOS, which builds the shared modules with SwiftPM instead of
// Bazel. Mirrors //Ghostgram/GGCore:GGCore in BUILD; Bazel ignores this file.
// GGCoreTests stays Bazel-only: it compiles Sources and Tests as one module, which SwiftPM can't.
let package = Package(
    name: "GGCore",
    platforms: [.macOS(.v10_13)],
    products: [
        .library(
            name: "GGCore",
            targets: ["GGCore"]),
    ],
    dependencies: [
        .package(name: "SSignalKit", path: "../../submodules/SSignalKit"),
    ],
    targets: [
        .target(
            name: "GGCore",
            dependencies: [.product(name: "SwiftSignalKit", package: "SSignalKit", condition: nil)],
            path: "Sources",
            swiftSettings: [
                .unsafeFlags(["-warnings-as-errors"]),
            ]),
    ]
)
