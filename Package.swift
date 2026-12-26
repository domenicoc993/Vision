// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Vision",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "Vision",
            targets: ["Vision"]
        )
    ],
    dependencies: [],
    targets: [
        .target(
            name: "AppleVisionBridge",
            path: "Sources/AppleVisionBridge",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("Vision"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreImage")
            ]
        ),
        .executableTarget(
            name: "Vision",
            dependencies: ["AppleVisionBridge"],
            path: "Sources/Vision",
            resources: [
                .process("Resources")
            ]
        )
    ]
)
