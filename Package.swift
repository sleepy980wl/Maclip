// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Maclip",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Maclip", targets: ["Maclip"])
    ],
    targets: [
        .executableTarget(
            name: "Maclip",
            path: "Sources/Maclip",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Accelerate")
            ]
        )
    ]
)
