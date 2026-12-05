// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PliwLoader",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "PliwLoaderCore",
            targets: ["PliwLoaderCore"]
        ),
        .executable(
            name: "PliwLoader",
            targets: ["PliwLoader"]
        )
    ],
    dependencies: [],
    targets: [
        .target(
            name: "PliwLoaderCore",
            path: "Sources/PliwLoaderCore",
            linkerSettings: [
                .linkedFramework("Network"),
                .linkedFramework("AppKit"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "PliwLoader",
            dependencies: ["PliwLoaderCore"],
            path: "Sources/PliwLoader"
        ),
        .testTarget(
            name: "PliwLoaderTests",
            dependencies: ["PliwLoaderCore"],
            path: "Tests/PliwLoaderTests"
        )
    ]
)
