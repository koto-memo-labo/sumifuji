// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "IMECore",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "IMECore",
            targets: ["IMECore"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/ensan-hcl/AzooKeyKanaKanjiConverter", branch: "main"),
    ],
    targets: [
        .target(
            name: "IMECore",
            dependencies: [
                .product(
                    name: "KanaKanjiConverterModuleWithDefaultDictionary",
                    package: "AzooKeyKanaKanjiConverter"
                ),
            ]
        ),
        .testTarget(
            name: "IMECoreTests",
            dependencies: ["IMECore"]
        ),
    ]
)
