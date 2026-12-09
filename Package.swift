// swift-tools-version: 6.0
import PackageDescription

// Built without Xcode: `swift build` / `swift test` with the Command Line Tools,
// then `scripts/bundle.sh` assembles Discothēcē.app. See README.
let package = Package(
    name: "Discothece",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Discothece", targets: ["Discothece"]),
    ],
    targets: [
        // Everything that can be tested without a window: Discogs, audio maths, tools, settings.
        .target(name: "DiscotheceCore"),
        // The SwiftUI app.
        .executableTarget(name: "Discothece", dependencies: ["DiscotheceCore"]),
        .testTarget(name: "DiscotheceCoreTests", dependencies: ["DiscotheceCore"]),
    ]
)
