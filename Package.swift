// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "macos-screenshots",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "ScreenshotsCore"),
        .executableTarget(name: "macos-screenshots", dependencies: ["ScreenshotsCore"], path: "Sources/App"),
        .testTarget(name: "ScreenshotsCoreTests", dependencies: ["ScreenshotsCore"]),
    ],
    swiftLanguageModes: [.v5]
)
