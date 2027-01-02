// swift-tools-version: 6.0
import PackageDescription

// The analyses, one target for each folder of Sources/Analysis. All get the same single dependency here, so none can see
// SpinLab or another analysis. scripts/check_analysis_boundary.py keeps this block as it is; a new analysis adds its name.
let analyses = ["Symmetry"]
let analysisTargets: [Target] = [.target(name: "AnalysisCommon", path: "Sources/Analysis/Common")]
    + analyses.map { .target(name: "Analysis\($0)", dependencies: ["AnalysisCommon"], path: "Sources/Analysis/\($0)") }
let analysisDependencies: [Target.Dependency] = ["AnalysisCommon"] + analyses.map { .init(stringLiteral: "Analysis\($0)") }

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
    targets: analysisTargets + [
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
            ] + analysisDependencies,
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
            ] + analysisDependencies,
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
