// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CopyCard",
    platforms: [.macOS(.v14)],
    products: [.library(name: "CopyCore", targets: ["CopyCore"])],
    targets: [
        .target(name: "CopyCore"),
        .testTarget(name: "CopyCoreTests", dependencies: ["CopyCore"])
    ]
)
