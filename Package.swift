// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ClaudeTouchBar",
    platforms: [.macOS(.v11)],
    products: [
        .library(name: "TouchBarCore", targets: ["TouchBarCore"]),
        .executable(name: "ctb", targets: ["ctb"]),
        .executable(name: "ClaudeTouchBar", targets: ["ClaudeTouchBar"]),
    ],
    targets: [
        // Pure logic: no AppKit, fully unit tested.
        .target(name: "TouchBarCore"),
        // Tiny helper that Claude Code hooks run; relays events to the app.
        .executableTarget(name: "ctb", dependencies: ["TouchBarCore"]),
        // The background app that draws on the Touch Bar.
        .executableTarget(name: "ClaudeTouchBar", dependencies: ["TouchBarCore"]),
        .testTarget(name: "TouchBarCoreTests", dependencies: ["TouchBarCore"]),
    ]
)
