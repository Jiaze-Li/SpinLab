// swift-tools-version: 6.0
// A small package for scripts/tests/test_check_unused_code.py: every declaration here is used
// by the system or by other code, except those named `unused…`, which the check must report.
import PackageDescription

let package = Package(
    name: "UnusedCodeFixture",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Fixture", path: "Sources/Fixture"),
        .testTarget(name: "FixtureTests", dependencies: ["Fixture"], path: "Tests/FixtureTests")
    ],
    swiftLanguageModes: [.v5]
)
