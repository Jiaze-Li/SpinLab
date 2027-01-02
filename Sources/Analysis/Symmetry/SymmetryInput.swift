import Foundation

/// What the symmetry tool is given: values at angles. It does not know what was measured.
package struct SymmetryInput: Codable, Equatable, Sendable {
    package struct Point: Codable, Equatable, Sendable {
        package var angleDeg: Double
        package var value: Double
        /// One standard error, in the unit of `value`.
        package var error: Double?
        /// Where the value comes from (a Dataset id, a file); carried through, never used in the calculation.
        package var source: String?
        /// What was measured at this angle: points with the same name are repeats of one device, others are other devices.
        package var device: String?
        /// Set while the tool calculates, never given or written: the point was moved by half a turn (`HalfTurn`).
        var turned = false

        private enum CodingKeys: String, CodingKey { case angleDeg, value, error, source, device }

        package init(angleDeg: Double, value: Double, error: Double? = nil, source: String? = nil, device: String? = nil) {
            (self.angleDeg, self.value, self.error, self.source, self.device) = (angleDeg, value, error, source, device)
        }

        /// The angle on one turn in thousandths of a degree: points with the same key are repeats of one angle.
        package var key: Int {
            let turn = angleDeg.truncatingRemainder(dividingBy: 360)
            return Int(((turn < 0 ? turn + 360 : turn) * 1000).rounded()) % 360_000
        }
    }

    /// What half a turn does to the quantity. Nothing in the values can tell, so the caller has to know it; the tool never assumes one.
    package enum HalfTurn: String, Codable, Sendable, CaseIterable {
        /// θ and θ+180° are one measurement with the same value.
        case same
        /// They are one measurement, and the value changes its sign.
        case opposite
    }

    package var points: [Point]
    /// nil: nobody said, and θ and θ+180° are different directions.
    package var halfTurn: HalfTurn?

    package init(points: [Point], halfTurn: HalfTurn? = nil) {
        (self.points, self.halfTurn) = (points, halfTurn)
    }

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
        return points.sorted { Self.inOrder($0, $1) }
    }

    static func inOrder(_ a: Point, _ b: Point) -> Bool {
        (a.key, a.value, a.error ?? 0, a.source ?? "", a.device ?? "") < (b.key, b.value, b.error ?? 0, b.source ?? "", b.device ?? "")
    }

    /// Reads `0:100, 120:90±10, 30:60`: angle in degrees, value and, after `±` or `+-`, its error.
    /// `commonError` is the error of every point that names none.
    package static func parse(_ text: String, commonError: Double? = nil, halfTurn: HalfTurn? = nil) throws -> SymmetryInput {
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
        return SymmetryInput(points: points, halfTurn: halfTurn)
    }
}
