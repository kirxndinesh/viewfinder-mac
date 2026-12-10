// swift-tools-version: 6.0
import PackageDescription

// Viewfinder (formerly ZR Remote): a macOS remote and monitor for the Nikon ZR (and other Z bodies)
// over Wi-Fi or USB-C.
//
// Everything here is Viewfinder's own: the camera layer (ViewfinderPTP, ViewfinderNikon), the
// picture pipeline (ViewfinderPicture) and the app. No package dependencies. Some picture code and
// the USB device handling are adapted from OpenCine (Apache-2.0); NOTICE lists them.
let package = Package(
    name: "ZRRemote",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "ZRRemote",
            dependencies: [
                "ViewfinderPTP",
                "ViewfinderNikon",
                "ViewfinderPicture",
            ],
            path: "Sources/ZRRemote",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // The camera layer: PTP datasets, PTP-IP, sessions.
        .target(name: "ViewfinderPTP", path: "Sources/ViewfinderPTP"),
        // Nikon on top of it: pairing, live view, events, focus, recording, clock.
        .target(name: "ViewfinderNikon", dependencies: ["ViewfinderPTP"], path: "Sources/ViewfinderNikon"),
        // The picture pipeline: transfer curves, LUTs, assists, geometry, scopes. Apple frameworks
        // only (docs/picture-parity.md).
        .target(name: "ViewfinderPicture", path: "Sources/ViewfinderPicture"),
        // Read-only probe: a first look at a camera that cannot change anything on it.
        .executableTarget(name: "vf-probe", dependencies: ["ViewfinderPTP"], path: "Sources/vf-probe"),
        .testTarget(
            name: "ViewfinderPTPTests", dependencies: ["ViewfinderPTP", "ViewfinderNikon"],
            path: "Tests/ViewfinderPTPTests"),
        .testTarget(
            name: "ViewfinderPictureTests", dependencies: ["ViewfinderPicture"],
            path: "Tests/ViewfinderPictureTests",
            // OpenCine's output, recorded for the parity checks and read through #filePath.
            exclude: ["OpenCineBaselines"]),
        // The app's own logic: saved settings, layouts, warnings.
        .testTarget(
            name: "ViewfinderAppTests", dependencies: ["ZRRemote", "ViewfinderPicture", "ViewfinderNikon"],
            path: "Tests/ViewfinderAppTests"),
    ]
)
