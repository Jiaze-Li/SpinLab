// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SpinLab",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "SpinLabApp",
            targets: ["SpinLabApp"]
        )
    ],
    targets: [
        .target(
            name: "SpinLabCore",
            path: "Sources/SpinLabCore"
        ),
        .target(
            name: "SpinLabDomain",
            dependencies: [
                "SpinLabCore"
            ],
            path: "Sources/SpinLabDomain"
        ),
        .executableTarget(
            name: "SpinLabApp",
            dependencies: [
                "SpinLabCore",
                "SpinLabDomain"
            ],
            path: "Sources/SpinLabApp",
            resources: [
                .process("config")
            ]
        ),
        .target(
            name: "TestFilesBoundary",
            path: "Tests/TestFilesBoundary"
        ),
        .testTarget(
            name: "SpinLabAppTests",
            dependencies: [
                "TestFilesBoundary",
                "SpinLabApp",
                "SpinLabCore",
                "SpinLabDomain"
            ],
            path: "Tests/SpinLabAppTests",
            exclude: [
                "README.md"
            ],
            resources: [
                .copy("TestData")
            ]
        )
    ],
    swiftLanguageModes: [.v5]
)
