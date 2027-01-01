// swift-tools-version: 6.0
import PackageDescription

// Isolate SwiftUI and AppKit from the CLI's dependency graph and deployment target.
let package = Package(
    name: "SweepPkgDesktop",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "SweepPkg", targets: ["SweepPkgMac"])],
    dependencies: [.package(name: "SweepPkg", path: "..")],
    targets: [
        .executableTarget(
            name: "SweepPkgMac",
            dependencies: [
                .product(name: "SweepPkgCore", package: "SweepPkg"),
                .product(name: "SweepPkgPresentation", package: "SweepPkg"),
            ]
        ),
        .testTarget(name: "SweepPkgMacTests", dependencies: ["SweepPkgMac"]),
    ]
)
