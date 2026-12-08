import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// Gives every test case of a tagged suite its own `LibraryWriteLease.shared`.
///
/// The process lease is re-acquired by any test that builds `SpinLabAppState` or
/// `LibraryFeatureStore`, so a suite that asserts on the lease must not use that instance:
/// `.serialized` only orders tests inside one suite. Lock files go to a temporary folder, never
/// to the user's data folder. Code reached through `Task.detached` or GCD does not inherit the
/// scope and still sees the process lease.
struct IsolatedWriteLeaseTrait: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        guard testCase != nil, LibraryWriteLease.testScoped == nil else {
            try await function()
            return
        }
        let lockDirectory = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-test-lease-\(UUID().uuidString)", directoryHint: .isDirectory)
        let lease = LibraryWriteLease(lockDirectory: lockDirectory)
        defer {
            lease.release()
            try? FileManager.default.removeItem(at: lockDirectory)
        }
        try await LibraryWriteLease.$testScoped.withValue(lease) {
            try await function()
        }
    }
}

extension Trait where Self == IsolatedWriteLeaseTrait {
    static var isolatedWriteLease: Self { Self() }
}
