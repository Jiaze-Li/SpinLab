import AnalysisFramework

/// How many-fold the angle dependence of a quantity is.
public let analysis = Analysis(
    title: "对称性",
    answers: "几重对称，角度依赖，对折轴，mirror，同一角度或转 180° 的值对不对得上；how many-fold an angle dependence is, rotation or mirror symmetry",
    example: "这个样品的 3ω AHE 是几重对称？",
    columns: [
        .number("angle", unit: "deg", .required, "The direction of the device, or whatever was turned, in degrees"),
        .number("value", unit: "*", .required, "The measured quantity, in any unit"),
        .number("value_error", unit: "*", .optional, "One standard error of the value, in the same unit"),
        .text("device", .optional, "The name of the device: the same name is a repeat, another one is another device of that direction"),
        .number("harmonic", unit: "", .each, "For a resistance V/I: the order n of the voltage in the current (1, 2, 3)"),
        .text("half_turn", .each, "same or opposite: what turning by 180° does to the quantity, when there is no harmonic to say it"),
        .number("temperature", unit: "K", .each, "The temperature"),
        .number("current", unit: "A", .each, "The current, rms"),
        .number("frequency", unit: "Hz", .each, "The frequency of the current"),
    ],
    help: """
    Give every repeat and every value you doubt; do not average and do not leave any out. Give errors for all values or for none. `device` tells a
    repeat (the same name) from another device of the same direction.

    half_turn is what turning by 180° does to the quantity. With `harmonic` the tool knows it. Otherwise say it whenever you know it; without it θ and
    θ+180° are different directions and the answer says so. For a resistance V/I of order n in the current, with the leads turning with the
    current and the field and the magnetic state left as they are, the current and the lead direction both change sign: n odd (1ω, 3ω) is
    `same`, n even (2ω) is `opposite`. Under these conditions it holds for every crystal, and only under these.
      same      only 2, 4 and 6-fold are possible. 2-fold comes from the rule itself and is no evidence for a 2-fold axis
      opposite  only 1 and 3-fold are possible, and there is no constant part

    `state` says how much the answer is worth:
      conclusion   the data settle it
      leaning      the likeliest answer, not enough evidence: not a result
      candidate    holds only if some values are left out: not a result
      cannotJudge  the values do not decide it
    `score` is the probability of the answer among 1, 2, 3, 4, 6-fold, their combinations and no angle dependence.

    What the tool guarantees: no interpolation; a conclusion needs \(SymmetryJudge.spareAngles) angles beyond its own parameters and, from 7 angles on, may not rest on one;
    repeats of one angle make its value surer and never count as further angles; equal values at angles that cannot show a fold order are never
    read as that fold order; no value is deleted, suspects are named; the number of choices tried is taken off the support. Inversion, point
    groups and the cause are not part of it.
    """,
    methods: [.init(formula: "R(θ) = a₀ + Σ aₙcos nθ + bₙsin nθ，n = 1、2、3、4、6，几种组合用贝叶斯因子（hyper-g 先验）比较", paper: "Liang et al., J. Am. Stat. Assoc. 103, 410 (2008)", doi: "10.1198/016214507000001337")],
    version: 4
) { rows in
    let report = try SymmetryReport(SymmetryInput(rows))
    return .init(state: report.state.rawValue, score: report.support, summary: SymmetryWording.lines(report))
}
