// swift-tools-version:5.5

import PackageDescription

// GHOST: SwiftPM manifest for Telegram-macOS, which builds the shared modules with SwiftPM instead of
// Bazel. Mirrors //Ghostgram/Features/Shared:GGFeaturesShared in BUILD; Bazel ignores this file.
let package = Package(
    name: "GGFeaturesShared",
    platforms: [.macOS(.v10_13)],
    products: [
        .library(
            name: "GGFeaturesShared",
            targets: ["GGFeaturesShared"]),
    ],
    dependencies: [
        .package(name: "GGCore", path: "../../GGCore"),
        .package(name: "SSignalKit", path: "../../../submodules/SSignalKit"),
        .package(name: "Postbox", path: "../../../submodules/Postbox"),
        .package(name: "TelegramCore", path: "../../../submodules/TelegramCore"),
    ],
    targets: [
        .target(
            name: "GGFeaturesShared",
            dependencies: [
                .product(name: "GGCore", package: "GGCore", condition: nil),
                .product(name: "SwiftSignalKit", package: "SSignalKit", condition: nil),
                .product(name: "Postbox", package: "Postbox", condition: nil),
                .product(name: "TelegramCore", package: "TelegramCore", condition: nil),
            ],
            // No -warnings-as-errors: the Mac's MediaBox deprecates raw resource paths (its media is
            // encrypted), which the anti-delete media archive still uses. The Mac doesn't offer that feature.
            path: "Sources"),
    ]
)
