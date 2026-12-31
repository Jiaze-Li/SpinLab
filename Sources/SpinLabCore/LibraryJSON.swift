import Foundation

/// Creates independent coders for persisted Library records.
package enum LibraryJSON {
    package static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    package enum Format { case record, compactISO, manifest }

    package static func encoder(_ format: Format = .record) -> JSONEncoder {
        let encoder = JSONEncoder()
        if format != .manifest { encoder.dateEncodingStrategy = .iso8601 }
        if format != .compactISO { encoder.outputFormatting = [.prettyPrinted, .sortedKeys] }
        return encoder
    }
}
