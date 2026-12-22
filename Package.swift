// swift-tools-version: 6.0
// Framelift: native macOS port of Veyra's PS5 Remote Play + frame generation path.
// Build libchiaki first: scripts/build_chiaki.sh  (stages build/chiaki-dist)
import PackageDescription

// Absolute: the swiftbuild backend runs compilers from the parent directory, so relative -I/-L break.
let chiakiDist = Context.packageDirectory + "/build/chiaki-dist"

let package = Package(
    name: "Framelift",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "Framelift", targets: ["Framelift"])],
    targets: [
        .target(
            name: "FrameliftCore",
            path: "Sources/FrameliftCore",
            publicHeadersPath: "include",
            cxxSettings: [
                .headerSearchPath("RemotePlay/include"),
                .unsafeFlags(["-I\(chiakiDist)/include"]),
            ],
            linkerSettings: [
                .unsafeFlags(["-L\(chiakiDist)/lib"]),
                .linkedLibrary("chiaki"),
                .linkedLibrary("curl"),
                .linkedLibrary("protobuf-nanopb"),
                .linkedLibrary("jerasure"),
                .linkedLibrary("gf_complete"),
                .linkedLibrary("opus"),
                .linkedLibrary("json-c"),
                .linkedLibrary("miniupnpc"),
                .linkedLibrary("event"),
                .linkedLibrary("event_pthreads"),
                .linkedLibrary("ssl"),
                .linkedLibrary("crypto"),
                .linkedLibrary("z"),
                .linkedFramework("CoreServices"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("Security"),
            ]
        ),
        // Swift targets, lowest layer first. Each one imports only the targets in its dependencies.
        .target(
            name: "RemotePlay",
            dependencies: ["FrameliftCore"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("VideoToolbox"),
                .linkedFramework("AVFoundation"),
            ]
        ),
        .target(
            name: "Presentation",
            dependencies: ["RemotePlay"],
            resources: [.copy("Shaders")],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("VideoToolbox"),
                .linkedFramework("MetalFX"),
                .linkedFramework("Metal"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("AVFoundation"),
            ]
        ),
        .target(
            name: "Controllers",
            dependencies: ["RemotePlay"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("GameController"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("CoreHaptics"),
            ]
        ),
        .target(
            name: "Benchmarks",
            dependencies: ["RemotePlay", "Presentation"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("VideoToolbox"),
                .linkedFramework("Metal"),
            ]
        ),
        .executableTarget(
            name: "Framelift",
            dependencies: ["RemotePlay", "Presentation", "Controllers", "Benchmarks"],
            resources: [.copy("SlipstreamAssets")],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
                .linkedFramework("AVFoundation"),
                .linkedFramework("SceneKit"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .target(
            name: "MotionBenchmarkSupport",
            path: "Tests/MotionBenchmarkSupport",
            publicHeadersPath: "include",
            cxxSettings: [.headerSearchPath("vendor"), .unsafeFlags(["-O3"])]
        ),
        .testTarget(
            name: "FrameliftTests",
            dependencies: ["RemotePlay", "Presentation", "Controllers", "Benchmarks", "Framelift", "MotionBenchmarkSupport"],
            path: "Tests/FrameliftTests"
        ),
    ],
    cxxLanguageStandard: .cxx20
)
