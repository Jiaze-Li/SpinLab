// swift-tools-version: 6.0
// Made by analysis.py from the folders in Tools. Do not edit: change analysis.py.
import PackageDescription

let analyses = ["Background", "Compare", "Heating", "Mixing", "Noise", "Symmetry"]
let strict: [SwiftSetting] = [.enableUpcomingFeature("MemberImportVisibility")]

// Nothing of SpinLab is here, and an analysis sees the framework and nothing else.
let package = Package(
    name: "Analysis",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AnalysisList", targets: ["AnalysisList", "AnalysisFramework"]),
        .executable(name: "analyze", targets: ["analyze"]),
    ],
    targets: analyses.flatMap { name -> [Target] in [
        .target(name: "Analysis\(name)", dependencies: ["AnalysisFramework"], path: "Tools/\(name)/Sources", swiftSettings: strict),
        .testTarget(name: "Analysis\(name)Tests", dependencies: [.init(stringLiteral: "Analysis\(name)"), "AnalysisFramework"], path: "Tools/\(name)/Tests"),
    ] } + [
        .target(name: "AnalysisFramework", path: "Framework", swiftSettings: strict),
        .target(name: "AnalysisList", dependencies: ["AnalysisFramework"] + analyses.map { .init(stringLiteral: "Analysis\($0)") }, path: "List"),
        .executableTarget(name: "analyze", dependencies: ["AnalysisList", "AnalysisFramework"], path: "Program"),
        .testTarget(name: "AnalysisFrameworkTests", dependencies: ["AnalysisList", "AnalysisFramework"], path: "Tests"),
    ]
)
