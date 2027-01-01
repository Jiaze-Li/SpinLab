import CryptoKit
import Foundation
import SpinLabCore

/// Ties a standard figure to SpinLab (#693). When SpinLab draws a figure it records the SHA-256 of the picture and of its
/// data file and a seal: an HMAC, with a key that lives in SpinLab's own data folder on this Mac (never in the Library, a
/// figures folder or a published site), over the figure's whole description. Saving checks the seal, so a different PNG put
/// under the same name, or edited data, references or metadata, does not pass as a standard figure; publishing checks the
/// stored files against the hashes again. This stops substitution by an agent or a script that works with files; it is not a
/// defence against a process that can read SpinLab's data folder.
enum ResearchFigureSeal {
    static let spinlab = "spinlab"
    static let keyFileName = "research-figure-seal.key"

    static func defaultKeyURL(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
        return AppInternalPaths.userDataDirectory(in: appSupport).appending(path: keyFileName, directoryHint: .notDirectory)
    }

    /// The key, created on first use when `create` is set; nil when there is none (and none may be made). There is only ever
    /// one: when several threads or processes make the first key at the same moment, one of them wins and all get its key.
    static func key(at url: URL, create: Bool, fileManager: FileManager = .default) throws -> SymmetricKey? {
        if let stored = try storedKey(at: url, fileManager: fileManager) { return stored }
        guard create else { return nil }
        let made = SymmetricKey(size: .bits256)
        let data = made.withUnsafeBytes { Data($0) }
        if try AtomicFileWriter(fileManager: fileManager).createIfAbsent(data, at: url, permissions: 0o600) { return made }
        guard let first = try storedKey(at: url, fileManager: fileManager) else {
            throw AppError.validation("The key that marks SpinLab's figures cannot be read: \(url.lastPathComponent).")
        }
        return first
    }

    private static func storedKey(at url: URL, fileManager: FileManager) throws -> SymmetricKey? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        guard data.count == 32 else {
            throw AppError.validation("The key that marks SpinLab's figures is damaged: \(url.lastPathComponent).")
        }
        return SymmetricKey(data: data)
    }

    static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// The HMAC over the figure with the file names and the seal itself left out (a save renames the files).
    static func seal(of figure: ResearchFigure, key: SymmetricKey) throws -> String {
        var body = figure
        body.image = ""
        body.data = ""
        body.origin?.seal = ""
        let message = try ResearchTopicStore.makeEncoder().encode(body)
        return HMAC<SHA256>.authenticationCode(for: message, using: key).map { String(format: "%02x", $0) }.joined()
    }

    static let setSealFileName = "figures.seal"

    /// The HMAC over a whole `figures.json`, kept next to it: what the set says beside its figures (coverage, inputs, which
    /// figures there are) is SpinLab's too.
    static func seal(ofSet data: Data, key: SymmetricKey) -> String {
        HMAC<SHA256>.authenticationCode(for: data, using: key).map { String(format: "%02x", $0) }.joined()
    }

    /// Records the origin of every figure of a folder SpinLab has just drawn.
    static func sign(_ set: inout ResearchFigureSet, folder: URL, tool: String, parameters: [String: String], key: SymmetricKey) throws {
        for index in set.figures.indices {
            var figure = set.figures[index]
            let image = try Data(contentsOf: folder.appending(path: figure.image))
            let data = try Data(contentsOf: folder.appending(path: figure.data))
            var figureParameters = parameters
            figureParameters["kind"] = figure.kind.rawValue
            figureParameters["view"] = figure.view.rawValue
            var origin = ResearchFigureOrigin(
                source: spinlab, tool: tool, method: figure.conditions?.method, parameters: figureParameters,
                imageSHA256: sha256(image), dataSHA256: sha256(data), seal: ""
            )
            figure.origin = origin
            origin.seal = try seal(of: figure, key: key)
            figure.origin = origin
            set.figures[index] = figure
        }
    }

    /// Why this figure may not be taken as a standard figure; nil when it may. `key == nil` (no key on this Mac) can only
    /// check the hashes, which is all a stored update needs when it was saved elsewhere; `requireSeal` demands the seal too.
    static func problem(for figure: ResearchFigure, image: Data, data: Data, key: SymmetricKey?, requireSeal: Bool) -> String? {
        guard let origin = figure.origin, origin.source == spinlab else {
            return "Figure \(figure.id) was not drawn by SpinLab. Only figures that `topics submit` drew can be kept as standard figures."
        }
        guard sha256(image) == origin.imageSHA256, sha256(data) == origin.dataSHA256 else {
            return "Figure \(figure.id): the picture or its data is not the one SpinLab drew."
        }
        guard let key else {
            return requireSeal ? "Figure \(figure.id) cannot be checked on this Mac: SpinLab did not draw it here." : nil
        }
        guard (try? seal(of: figure, key: key)) == origin.seal else {
            return "Figure \(figure.id): its description does not match what SpinLab drew."
        }
        return nil
    }
}
