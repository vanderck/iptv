// swift-tools-version: 5.9
import PackageDescription

// libmpv + FFmpeg as prebuilt frameworks, so Xtream TV can play MKV, AVI, and
// raw TS in-app without Homebrew. Declared only on macOS: the frameworks are
// Apple-only, and resolving them crashes SwiftPM on Linux.
//
// The GPL product is deliberate: MPVKit's LGPL and GPL builds both ship a
// framework named Libavformat, SwiftPM links the GPL one either way, and only
// the GPL product brings the Samba library it needs.
#if os(macOS)
let mpvDependencies: [Package.Dependency] = [
    .package(url: "https://github.com/mpvkit/MPVKit", exact: "1.0.0"),
]
let mpvProducts: [Target.Dependency] = [
    .product(name: "MPVKit-GPL", package: "MPVKit"),
]
#else
let mpvDependencies: [Package.Dependency] = []
let mpvProducts: [Target.Dependency] = []
#endif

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
    dependencies: mpvDependencies,
    targets: [
        .target(name: "M3UKit"),
        .target(name: "M3UPlayback", dependencies: ["M3UKit"]),
        .target(name: "M3UPlayerUI", dependencies: ["M3UKit", "M3UPlayback"]),
        .executableTarget(name: "m3u", dependencies: ["M3UKit", "M3UPlayback"]),
        .executableTarget(name: "M3UPlayerApp", dependencies: ["M3UPlayerUI"]),
        .target(
            name: "XtreamTV",
            dependencies: [
                "M3UKit",
                "M3UPlayback",
            ] + mpvProducts
        ),
        .executableTarget(name: "XtreamTVApp", dependencies: ["XtreamTV"]),
        .testTarget(
            name: "M3UKitTests",
            dependencies: ["M3UKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)

