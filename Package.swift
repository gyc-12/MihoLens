// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "MihoLens",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .executable(name: "MihoLens", targets: ["MihoLens"]),
        .executable(name: "MihoLensProxyHelper", targets: ["MihoLensProxyHelper"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.1.0"),
    ],
    targets: [
        .target(
            name: "ProxyHelperShared",
            path: "Sources/ProxyHelperShared"),
        .executableTarget(
            name: "MihoLens",
            dependencies: ["ProxyHelperShared", .product(name: "Yams", package: "Yams")],
            path: "Sources/MihoLens",
            resources: [
                .process("Resources"),
            ]),
        .executableTarget(
            name: "MihoLensProxyHelper",
            dependencies: ["ProxyHelperShared"],
            path: "Sources/ProxyHelper/Daemon"),
        .testTarget(name: "MihoLensTests", dependencies: ["MihoLens"]),
    ])
