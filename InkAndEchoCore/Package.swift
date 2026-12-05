// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "InkAndEchoCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "InkAndEchoCore", targets: ["InkAndEchoCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.19"),
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", from: "0.9.0"),
        .package(url: "https://github.com/sbooth/ogg-binary-xcframework.git", exact: "0.1.3"),
        .package(url: "https://github.com/sbooth/vorbis-binary-xcframework.git", exact: "0.1.2"),
        .package(url: "https://github.com/sbooth/opus-binary-xcframework.git", exact: "0.3.0"),
    ],
    targets: [
        .target(
            name: "InkAndEchoCore",
            dependencies: [
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
                .product(name: "WhisperKit", package: "WhisperKit"),
                .product(name: "ogg", package: "ogg-binary-xcframework"),
                .product(name: "vorbis", package: "vorbis-binary-xcframework"),
                .product(name: "opus", package: "opus-binary-xcframework"),
            ],
            resources: [.copy("ThirdPartyNotices")]
        ),
        .testTarget(
            name: "InkAndEchoCoreTests",
            dependencies: ["InkAndEchoCore"],
            resources: [.copy("Resources")]
        ),
    ]
)
