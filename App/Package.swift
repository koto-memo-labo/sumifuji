// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "KotoTypeApp",
    platforms: [
        .macOS(.v14)
    ],
    dependencies: [
        .package(path: "../Packages/IMECore"),
    ],
    targets: [
        .executableTarget(
            name: "KotoType",
            dependencies: [
                .product(name: "IMECore", package: "IMECore"),
            ],
            path: "Sources",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("InputMethodKit"),
                .linkedFramework("Carbon"),
            ]
        ),
    ]
)
