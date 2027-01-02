import AnalysisFramework

/// How much of the 3ω Hall resistance the heating by the current can account for.
public let analysis = Analysis(
    title: "发热",
    answers: "3ω（三阶）里有多少可能是电流发热，热贡献、热效率贡献有多大，剩下多少，在哪个温度；how much of the third harmonic Hall resistance Joule heating can explain",
    example: "这批数据的 3ω 里，发热可能贡献多少？",
    columns: [
        .number("temperature", unit: "K", .required, "The temperature of the film. At least three different ones. Only whoever measured can say them"),
        .number("harmonic", unit: "", .required, "Which harmonic this row is. 1 and 3 are used, and each temperature needs both; others may be there. Only whoever measured can say it. Never tell it from the size of the values: a 2ω taken for the 3ω gives a number that means nothing"),
        .number("R_AHE", unit: "ohm", .required, "The Hall resistance of that harmonic, V/I: rms voltage by rms current. The 3ω one is the part in phase with the current (lock-in X), with its sign"),
        .number("R_xx", unit: "ohm", .optional, "The longitudinal resistance of that harmonic of the same device, V/I in the same way. With it the heating is predicted and not fitted"),
        .text("device", .each, "The name of the device"),
        .number("current", unit: "A", .each, "The current, rms"),
        .number("frequency", unit: "Hz", .each, "The frequency of the current"),
    ],
    help: """
    The film is hotter and colder twice in every period of the current, by ΔT. Its 1ω Hall resistance follows, and that gives a 3ω voltage
    R3(heating) = -½ ΔT dR1/dT. The report says how much of the measured 3ω that can be, what is left, and where.

    `state` says where ΔT comes from:
      fitted     from this 3ω itself, one value for all temperatures. So the share is what heating can explain at most, not a proof of heating
      predicted  from the 3ω of the longitudinal resistance, at each temperature. The share then is a prediction
    `score` is the share of the squared 3ω that heating explains.

    Taken for granted: 1ω and 3ω are on the same scale and measured at the same temperatures; ΔT is small beside the temperature over which R1
    changes; the lead and lock-in signs are right. A fitted ΔT is the same at all temperatures. It is not at low temperature, near 10 K above
    all, so what is left there can still be heating where the sign agrees.
    """,
    methods: [.init(formula: "R3 = -½ ΔT dR1/dT", paper: "Furuta et al., Phys. Rev. B 110, 174402 (2024), Eq. 9", doi: "10.1103/PhysRevB.110.174402")],
    version: 2
) { rows in
    let heating = try Heating(HeatingCurve(rows))
    return .init(state: heating.predicted ? "predicted" : "fitted", score: rounded(max(heating.share, 0), 3), summary: heating.words)
}
