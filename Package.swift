// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "M3UPlayer",
    platforms: [
        .macOS(.v13),
        .iOS(.v16),
    ],
    products: [
        .library(name: "M3UKit", targets: ["M3UKit"]),
        .library(name: "M3UPlayback", targets: ["M3UPlayback"]),
        .library(name: "M3UPlayerUI", targets: ["M3UPlayerUI"]),
        .library(name: "XtreamTV", targets: ["XtreamTV"]),
        .executable(name: "m3u", targets: ["m3u"]),
        .executable(name: "M3UPlayerApp", targets: ["M3UPlayerApp"]),
        .executable(name: "XtreamTVApp", targets: ["XtreamTVApp"]),
    ],
    targets: [
        .target(name: "M3UKit"),
        .target(name: "M3UPlayback", dependencies: ["M3UKit"]),
        .target(name: "M3UPlayerUI", dependencies: ["M3UKit", "M3UPlayback"]),
        .executableTarget(name: "m3u", dependencies: ["M3UKit", "M3UPlayback"]),
        .executableTarget(name: "M3UPlayerApp", dependencies: ["M3UPlayerUI"]),
        .target(name: "XtreamTV", dependencies: ["M3UKit", "M3UPlayback"]),
        .executableTarget(name: "XtreamTVApp", dependencies: ["XtreamTV"]),
        .testTarget(
            name: "M3UKitTests",
            dependencies: ["M3UKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
