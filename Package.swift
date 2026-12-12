// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "LensAdaptersAVPlayer",
    platforms: [.iOS(.v13), .tvOS(.v13), .macOS(.v12)],
    products: [.library(name: "LensAdaptersAVPlayer", targets: ["LensAdaptersAVPlayer"])],
    dependencies: [
        .package(url: "https://github.com/Dolby-OptiView/optiview-lens-sdk-swift.git", "1.0.0"..<"2.0.0"),
    ],
    targets: [
        .target(
            name: "LensAdaptersAVPlayer",
            dependencies: [.product(name: "LensSDK", package: "optiview-lens-sdk-swift")]
        ),
        .testTarget(name: "LensAdaptersAVPlayerTests", dependencies: ["LensAdaptersAVPlayer"]),
    ]
)
