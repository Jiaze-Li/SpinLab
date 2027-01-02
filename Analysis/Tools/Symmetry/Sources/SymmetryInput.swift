import AnalysisFramework

/// What the symmetry calculation works on: values at angles, and what half a turn does to them.
struct SymmetryInput: Equatable, Sendable {
    struct Point: Equatable, Sendable {
        var angleDeg: Double
        var value: Double
        /// One standard error, in the unit of `value`.
        var error: Double?
        /// What was measured at this angle: points with the same name are repeats of one device, others are other devices.
        var device: String?
        /// Set while the tool calculates, never given: the point was moved by half a turn (`HalfTurn`).
        var turned = false

        init(angleDeg: Double, value: Double, error: Double? = nil, device: String? = nil) {
            (self.angleDeg, self.value, self.error, self.device) = (angleDeg, value, error, device)
        }

        /// The angle on one turn in thousandths of a degree: points with the same key are repeats of one angle.
        var key: Int {
            let turn = angleDeg.truncatingRemainder(dividingBy: 360)
            return Int(((turn < 0 ? turn + 360 : turn) * 1000).rounded()) % 360_000
        }
    }

    /// What half a turn does to the quantity. Nothing in the values can tell, so the caller has to know it; the tool never assumes one.
    enum HalfTurn: String, Sendable, CaseIterable {
        /// θ and θ+180° are one measurement with the same value.
        case same
        /// They are one measurement, and the value changes its sign.
        case opposite
    }

    var points: [Point]
    /// nil: nobody said, and θ and θ+180° are different directions.
    var halfTurn: HalfTurn?

    init(points: [Point], halfTurn: HalfTurn? = nil) {
        (self.points, self.halfTurn) = (points, halfTurn)
    }

    /// For a resistance the harmonic says what half a turn does: a device is a bar named by the angle of its current, so its leads turn with it,
    /// and half a turn changes the sign of the current and of the lead direction. The voltage of order n in the current then gets the factor
    /// (−1)^(n+1), in every crystal, for one state of the film in a field that does not turn with the device; the methods that read a
    /// Hall resistance from a loop keep it, being linear in the loop.
    init(_ rows: AnalysisRows) throws {
        let said = try rows.textCondition("half_turn").map { text in
            guard let rule = HalfTurn(rawValue: text) else { throw AnalysisRefusal("half_turn is same or opposite, not \(text)") }
            return rule
        }
        let known = try rows.condition("harmonic").map { order in
            guard order >= 1, order == order.rounded(), order < 100 else { throw AnalysisRefusal("harmonic is 1, 2, 3, …, not \(significant(order))") }
            return Int(order) % 2 == 1 ? HalfTurn.same : .opposite
        }
        if let said, let known, said != known { throw AnalysisRefusal("A voltage of this harmonic is \(known.rawValue) after half a turn, and half_turn says \(said.rawValue)") }
        let (angles, values, errors, devices) = try (rows.numbers("angle"), rows.numbers("value"), rows.optionalNumbers("value_error"), rows.texts("device"))
        guard angles.allSatisfy({ abs($0) <= 1e6 }) else { throw AnalysisRefusal("An angle is larger than a million degrees") }
        guard rows.count <= 4000 else { throw AnalysisRefusal("More than 4000 values under one set of conditions") }
        self.init(points: rows.indices.map { .init(angleDeg: angles[$0], value: values[$0], error: errors[$0], device: devices[$0]) }, halfTurn: known ?? said)
        guard Set(points.map { $0.key % 180_000 }).count > 1 else { throw AnalysisRefusal("Only one direction was measured, so there is no angle dependence to look at") }
    }

    /// The points in a fixed order.
    func checked() throws -> [Point] {
        let withError = points.filter { $0.error != nil }.count
        guard withError == 0 || withError == points.count else { throw AnalysisRefusal("Give an error for every value or for none") }
        guard points.allSatisfy({ ($0.error ?? 1) > 0 }) else { throw AnalysisRefusal("An error has to be larger than 0") }
        return points.sorted { Self.inOrder($0, $1) }
    }

    static func inOrder(_ a: Point, _ b: Point) -> Bool {
        (a.key, a.value, a.error ?? 0, a.device ?? "") < (b.key, b.value, b.error ?? 0, b.device ?? "")
    }
}
