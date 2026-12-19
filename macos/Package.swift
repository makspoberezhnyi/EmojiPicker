// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "EmojiPicker",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "EmojiPickerCore",
            targets: ["EmojiPickerCore"]
        ),
        .executable(
            name: "EmojiPicker",
            targets: ["EmojiPicker"]
        )
    ],
    targets: [
        .target(
            name: "EmojiPickerCore",
            resources: [
                .process("Resources")
            ]
        ),
        .executableTarget(
            name: "EmojiPicker",
            dependencies: ["EmojiPickerCore"]
        ),
        .testTarget(
            name: "EmojiPickerCoreTests",
            dependencies: ["EmojiPickerCore"]
        )
    ]
)
