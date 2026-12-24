import CryptoKit
import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// The key of the figure seal is made once: everyone who asks for it at the same first moment gets the same key, and a key
/// that exists is never replaced. Every test uses its own temporary folder and made-up keys.
@Suite("Research topics: figure seal key")
struct ResearchFigureSealKeyTests {
    /// `body` gets the key's address in a data folder that does not exist yet, as on a first launch.
    static func withNewDataFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "spinlab-seal-key-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder.appending(path: "SpinLab/\(ResearchFigureSeal.keyFileName)"))
    }

    /// What a holder of `key` would sign, so a key can be compared without writing it anywhere.
    static func mark(_ key: SymmetricKey) -> String {
        ResearchFigureSeal.sha256(Data(HMAC<SHA256>.authenticationCode(for: Data("mark".utf8), using: key)))
    }

    /// The one key everybody got is the stored one, readable by its owner only, with nothing else left in the folder.
    static func expectOneKey(_ marks: [String], count: Int, at url: URL) throws {
        #expect(marks.count == count)
        #expect(Set(marks).count == 1, "\(Set(marks).count) different keys were handed out")
        let stored = try #require(try ResearchFigureSeal.key(at: url, create: false))
        #expect(Set(marks) == [mark(stored)])
        #expect(try Data(contentsOf: url).count == 32)
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == [url.lastPathComponent])
    }

    final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var marks: [String] = []
        private var errors: [String] = []
        func add(_ make: () throws -> String) {
            let answer = Result { try make() }
            lock.withLock {
                switch answer {
                case let .success(mark): marks.append(mark)
                case let .failure(error): errors.append("\(error)")
                }
            }
        }
        var all: (marks: [String], errors: [String]) { lock.withLock { (marks, errors) } }
    }

    @Test("Threads that make the first key at the same moment all get the same key")
    func threadsShareTheFirstKey() throws {
        let callers = 8
        for _ in 0..<50 {
            try Self.withNewDataFolder { url in
                let answers = Answers()
                let ready = DispatchSemaphore(value: 0), go = DispatchSemaphore(value: 0), done = DispatchGroup()
                for _ in 0..<callers {
                    done.enter()
                    Thread.detachNewThread {
                        ready.signal()
                        go.wait()
                        answers.add { Self.mark(try #require(try ResearchFigureSeal.key(at: url, create: true))) }
                        done.leave()
                    }
                }
                for _ in 0..<callers { ready.wait() }
                for _ in 0..<callers { go.signal() }
                done.wait()
                #expect(answers.all.errors == [])
                try Self.expectOneKey(answers.all.marks, count: callers, at: url)
            }
        }
    }

    /// The app, the background collector and the command line are separate processes, so no lock inside one of them is enough.
    @Test("Processes that make the first key at the same moment all get the same key")
    func processesShareTheFirstKey() async throws {
        let callers = 4, rounds = 25
        let folder = FileManager.default.temporaryDirectory.appending(path: "spinlab-seal-processes-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.path
        await withTaskGroup(of: Void.self) { group in
            for caller in 0..<callers {
                group.addTask {
                    await #expect(processExitsWith: .success) { [path = path as String, caller = caller as Int, callers = callers as Int, rounds = rounds as Int] in
                        let folder = URL(filePath: path, directoryHint: .isDirectory)
                        for round in 0..<rounds {
                            // Everybody says it is there, and starts when all are.
                            try Data().write(to: folder.appending(path: "ready-\(round)-\(caller)"))
                            let others = (0..<callers).map { folder.appending(path: "ready-\(round)-\($0)").path }
                            let giveUp = Date().addingTimeInterval(120)
                            while !others.allSatisfy({ access($0, F_OK) == 0 }) {
                                try #require(Date() < giveUp, "the other processes did not come")
                            }
                            let url = folder.appending(path: "data-\(round)/\(ResearchFigureSeal.keyFileName)")
                            let key = try #require(try ResearchFigureSeal.key(at: url, create: true))
                            try Data(Self.mark(key).utf8).write(to: folder.appending(path: "mark-\(round)-\(caller)"))
                        }
                    }
                }
            }
        }
        for round in 0..<rounds {
            let marks = try (0..<callers).map { try String(contentsOf: folder.appending(path: "mark-\(round)-\($0)"), encoding: .utf8) }
            try Self.expectOneKey(marks, count: callers, at: folder.appending(path: "data-\(round)/\(ResearchFigureSeal.keyFileName)"))
        }
    }

    @Test("A key that exists is returned as it is: same bytes, same file, same permissions")
    func existingKeyIsKept() throws {
        try Self.withNewDataFolder { url in
            let bytes = Data((0..<32).map { UInt8($0) })
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
            let before = try FileManager.default.attributesOfItem(atPath: url.path)
            for create in [true, false] {
                #expect(try ResearchFigureSeal.key(at: url, create: create) == SymmetricKey(data: bytes))
            }
            let after = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect(try Data(contentsOf: url) == bytes)
            for name in [FileAttributeKey.systemFileNumber, .posixPermissions, .modificationDate] {
                #expect(before[name] as? NSObject == after[name] as? NSObject, "\(name.rawValue)")
            }
        }
    }

    @Test("A damaged or unreadable key is reported and left alone; no new key is made")
    func damagedKeyIsReported() throws {
        for (bytes, permissions) in [(Data(), 0o600), (Data("half a key".utf8), 0o600), (Data(repeating: 7, count: 32), 0o000)] {
            try Self.withNewDataFolder { url in
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try bytes.write(to: url)
                try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
                for create in [true, false] {
                    #expect(throws: (any Error).self) { try ResearchFigureSeal.key(at: url, create: create) }
                }
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                #expect(try Data(contentsOf: url) == bytes)
            }
        }
    }

    @Test("Asking without making a key leaves nothing behind")
    func askingMakesNothing() throws {
        try Self.withNewDataFolder { url in
            let none = try ResearchFigureSeal.key(at: url, create: false)
            #expect(none == nil)
            #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
        }
    }
}
