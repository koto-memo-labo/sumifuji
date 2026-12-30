// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "IMECore",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "SumiFujiStorage",
            targets: ["SumiFujiStorage"]
        ),
        .library(
            name: "IMECore",
            targets: ["IMECore"]
        ),
    ],
    traits: [
        .trait(name: "Zenzai"),
        .trait(name: "ZenzaiCPU"),
        .default(enabledTraits: [])
    ],
    dependencies: [
        .package(
            url: "https://github.com/ensan-hcl/AzooKeyKanaKanjiConverter",
            branch: "main",
            traits: [
                .trait(name: "Zenzai", condition: .when(traits: ["Zenzai"])),
                .trait(name: "ZenzaiCPU", condition: .when(traits: ["ZenzaiCPU"])),
            ]
        ),
    ],
    targets: [
        .target(
            name: "SumiFujiStorage",
            dependencies: []
        ),
        .target(
            name: "IMECore",
            dependencies: [
                "SumiFujiStorage",
                .product(
                    name: "KanaKanjiConverterModuleWithDefaultDictionary",
                    package: "AzooKeyKanaKanjiConverter"
                ),
            ],
            swiftSettings: [
                .interoperabilityMode(.Cxx, .when(traits: ["Zenzai", "ZenzaiCPU"])),
            ]
        ),
        .testTarget(
            name: "IMECoreTests",
            dependencies: ["IMECore", "SumiFujiStorage"],
            swiftSettings: [
                .interoperabilityMode(.Cxx, .when(traits: ["Zenzai", "ZenzaiCPU"])),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
