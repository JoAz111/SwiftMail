// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "ZenMailCore",
    platforms: [
        .macOS(.v26),
        .iOS(.v26),
        .watchOS(.v26),
    ],
    products: [
        .library(
            name: "ZenMailCore",
            targets: ["ZenMailCore"]
        ),
    ],
    targets: [
        .target(name: "ZenMailCore"),
        .testTarget(
            name: "ZenMailCoreTests",
            dependencies: ["ZenMailCore"]
        ),
    ],
    swiftLanguageModes: [.v5]
)
