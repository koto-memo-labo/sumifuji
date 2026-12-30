// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "SumiFujiApp",
    platforms: [
        .macOS(.v14)
    ],
    dependencies: [
        .package(
            path: "../Packages/IMECore",
            traits: [
                .trait(name: "Zenzai"),
            ]
        ),
    ],
    targets: [
        .executableTarget(
            name: "SumiFuji",
            dependencies: [
                .product(name: "IMECore", package: "IMECore"),
                .product(name: "SumiFujiStorage", package: "IMECore"),
            ],
            path: "Sources",
            swiftSettings: [
                .interoperabilityMode(.Cxx),
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("InputMethodKit"),
                .linkedFramework("Carbon"),
            ]
        ),
        .executableTarget(
            name: "SumiFujiSettings",
            dependencies: [
                .product(name: "SumiFujiStorage", package: "IMECore"),
            ],
            path: "SettingsSources",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
