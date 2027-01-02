import Foundation

/// What the symmetry tool is given: values at angles. It does not know what was measured.
struct SymmetryInput: Codable, Equatable, Sendable {
    struct Point: Codable, Equatable, Sendable {
        var angleDeg: Double
        var value: Double
        /// One standard error, in the unit of `value`.
        var error: Double?
        /// Where the value comes from (a Dataset id, a file); carried through, never used in the calculation.
        var source: String?

        /// The angle on one turn in thousandths of a degree: points with the same key are repeats of one angle.
        var key: Int {
            let turn = angleDeg.truncatingRemainder(dividingBy: 360)
            return Int(((turn < 0 ? turn + 360 : turn) * 1000).rounded()) % 360_000
        }
    }

    var points: [Point]

    struct Refusal: LocalizedError, Equatable {
        var errorDescription: String?
        init(_ why: String) { errorDescription = why }
    }

    static let maximumPoints = 4000

    /// The points in a fixed order, so that the order they were given in changes nothing. Refuses what cannot be calculated.
    func checked() throws -> [Point] {
        guard !points.isEmpty else { throw Refusal("No points were given") }
        guard points.count <= Self.maximumPoints else { throw Refusal("More than \(Self.maximumPoints) points: give fewer angles") }
        for point in points {
            guard point.angleDeg.isFinite, abs(point.angleDeg) <= 1e6, point.value.isFinite else { throw Refusal("Every point needs a finite angle and value") }
            if let error = point.error, !(error.isFinite && error > 0) { throw Refusal("An error must be larger than 0") }
        }
        let withError = points.filter { $0.error != nil }.count
        guard withError == 0 || withError == points.count else { throw Refusal("Give an error for every point or for none") }
        return points.sorted { ($0.key, $0.value, $0.error ?? 0, $0.source ?? "") < ($1.key, $1.value, $1.error ?? 0, $1.source ?? "") }
    }

    /// Reads `0:100, 120:90±10, 30:60`: angle in degrees, value and, after `±` or `+-`, its error.
    /// `commonError` is the error of every point that names none.
    static func parse(_ text: String, commonError: Double? = nil) throws -> SymmetryInput {
        let points = try text.split(whereSeparator: { ",;\n".contains($0) }).compactMap { part -> Point? in
            let word = part.replacingOccurrences(of: "+-", with: "±").replacingOccurrences(of: " ", with: "")
            guard !word.isEmpty else { return nil }
            let halves = word.split(separator: ":", omittingEmptySubsequences: false)
            let numbers = halves.count == 2 ? halves[1].split(separator: "±", omittingEmptySubsequences: false) : []
            guard halves.count == 2, let angle = Double(halves[0]), let value = numbers.first.flatMap({ Double($0) }), numbers.count <= 2 else {
                throw Refusal("\"\(part.trimmingCharacters(in: .whitespaces))\" is not angle:value or angle:value±error")
            }
            guard numbers.count == 2 else { return Point(angleDeg: angle, value: value, error: commonError) }
            guard let error = Double(numbers[1]) else { throw Refusal("\"\(numbers[1])\" is not an error") }
            return Point(angleDeg: angle, value: value, error: error)
        }
        return SymmetryInput(points: points)
    }
}
