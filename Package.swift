// swift-tools-version: 6.0
import PackageDescription

// Viewfinder (formerly ZR Remote): a macOS remote for the Nikon ZR (and other Z bodies) over Wi-Fi.
//
// All camera protocol code comes from OpenCine (Apache-2.0), vendored unmodified under
// Vendor/OpenCine at the exact revision OpenZCine pins (see Vendor/OpenCine/VENDORED_REVISION).
// This package only adds the macOS app shell.
let package = Package(
    name: "ZRRemote",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "Vendor/OpenCine")
    ],
    targets: [
        .executableTarget(
            name: "ZRRemote",
            dependencies: [
                .product(name: "OpenCineNikon", package: "OpenCine"),
                .product(name: "OpenCineCore", package: "OpenCine"),
                .product(name: "OpenCineMedia", package: "OpenCine"),
                .product(name: "OpenCineApple", package: "OpenCine"),
            ],
            path: "Sources/ZRRemote",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
