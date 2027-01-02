import AnalysisFramework

/// Deterministic comparison of aligned samples or conditions across a controlled numeric parameter.
public let analysis = Analysis(
    title: "对比",
    answers: "按生长参数或条件对比多个样品的趋势、组间差异与范围重叠；compare samples or conditions across a controlled growth parameter or variable",
    example: "不同激光能量（或氧气压）下，这几个样品的 3ω R_AHE 怎么变化？",
    columns: [
        .number("parameter", unit: "*", .required, "The controlled growth parameter or variable to compare by, with its unit (e.g. parameter_mJ, parameter_mTorr, parameter_K, or parameter_1)"),
        .number("value", unit: "*", .required, "The measured quantity to compare, with its unit (e.g. value_ohm or value_T)"),
        .text("sample", .required, "The name of the Sample each row belongs to"),
        .text("by", .each, "The name of the parameter being compared (e.g. frontEnergy, oxygenPressure)"),
        .text("substrate", .each, "The substrate of the Sample; Samples on different substrates are never mixed"),
        .number("harmonic", unit: "", .each, "Which harmonic this row is (1, 2, or 3)"),
        .text("device", .each, "The name of the device"),
        .number("temperature", unit: "K", .each, "The measurement temperature in K"),
        .number("current", unit: "A", .each, "The rms current in A"),
        .number("frequency", unit: "Hz", .each, "The frequency of the current in Hz"),
    ],
    help: """
    Groups aligned rows that share all conditions by the controlled numeric parameter, summarizes each group, compares every pair of groups, and
    describes the monotonic trend across the group means. At least two distinct parameter values are required in a series; a single group is refused.

    `state`:
      compared  two or more distinct parameter groups were compared.
    `score` is the ordinary least squares R² (from 0 to 1) of the linear fit across the group means. There is none for two groups, since a line
    goes through any two points, and none when all means are equal.

    Taken for granted: rows in one series share the same substrate, harmonic, device, excitation current and frequency, and (for growth parameters)
    temperature. Repeated measurements are kept as separate entries and never dropped. A monotonic trend or slope across a few samples is a
    description of the given data, not proof of causation or statistical significance.
    """,
    methods: [.init(formula: "ρ = 1 − 6Σdᵢ² / (n(n²−1)), OLS slope", paper: "Spearman, Am. J. Psychol. 15, 72 (1904)", doi: "10.2307/1412159")],
    version: 2
) { rows in
    let result = try CompareCalculation.run(rows)
    return .init(state: "compared", score: result.score, summary: result.summary)
}
