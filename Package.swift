// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AgentLiveWallpaper",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "AgentLiveWallpaper", targets: ["AgentLiveWallpaper"])
    ],
    targets: [
        .executableTarget(
            name: "AgentLiveWallpaper",
            path: "Sources/AgentLiveWallpaper",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("Network"),
                .linkedFramework("CoreImage")
            ]
        )
    ]
)
