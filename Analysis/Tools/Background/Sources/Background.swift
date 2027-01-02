import AnalysisFramework

/// How large the part of a 3ω Hall voltage is that does not change with the field, beside the 1ω voltage of the same sweep.
public let analysis = Analysis(
    title: "数据体检：3ω 底子",
    answers: "这个样品的数据能不能信（数据体检之一，几个体检都要看）：3ω 曲线的底子是不是太高，像不像接触不好、电流源顶到上限；can this data be trusted: third harmonic background, bad contact, distorted current",
    example: "这个样品的数据能不能信？",
    columns: [
        .text("sweep", .required, "The name of the sweep of the field. 1ω and 3ω that were recorded together have the same one; every repeat has one of its own"),
        .number("point", unit: "", .required, "The number of the reading within its sweep. 1ω and 3ω read at the same moment have the same one"),
        .number("harmonic", unit: "", .required, "Which harmonic the row is. 1 and 3 are used. Only whoever measured can say it. Never tell it from the size of the values"),
        .number("voltage", unit: "V", .required, "The Hall voltage of that harmonic in phase with the current (lock-in X), rms, with its sign, as it was read: no offset or slope taken off"),
        .text("device", .optional, "The name of the device"),
        .number("temperature", unit: "K", .optional, "The temperature"),
        .number("current", unit: "A", .optional, "The current, rms"),
        .number("frequency", unit: "Hz", .optional, "The frequency of the current"),
    ],
    help: """
    D = |mean of 3ω| / (|mean of 1ω| + half of what 1ω spans), for each sweep: how large the 3ω is that does not belong to the loop. A pure
    current through a linear resistance gives no 3ω. Heating gives some: where a film was heated on purpose to measure it, 3ω is 1/1000 to
    1/100 of 1ω.

    The report also gives two multiples of 1ω: that of the mean 3ω, and that of the part of 3ω that changes with the field along with 1ω.
    A current that is not a pure sine makes all of 3ω the same multiple of 1ω, so the two are equal then, and a current cut off at the limit of its source
    cannot make it less than 0 or more than 1/3. What does not fit that has another source, or one more.

    `state` is always measured: the report gives numbers and draws no line. There is no `score`.

    It cannot tell a bad contact from a current source at its limit, nor these from heating in a longitudinal part, from capacitive coupling or
    from a 3ω of the film itself that does not change with the field. A small D says nothing about noise, a wrong scale of 1ω or swapped leads.
    """,
    methods: [
        .init(formula: "D = |⟨V3ω⟩| / (|⟨V1ω⟩| + ½(max V1ω − min V1ω))，比例是我们自己定的；依据：接触处局部发热，电阻随电压平方变，给出三次谐波", paper: "Vandamme and Vandamme, Microelectron. Reliab. 40, 1847 (2000)", doi: "10.1016/S0026-2714(00)00091-3"),
        .init(formula: "发热给的底子：V3ω/V1ω = -½ ΔT (dR/dT)/R", paper: "Furuta et al., Phys. Rev. B 110, 174402 (2024), Eq. 9", doi: "10.1103/PhysRevB.110.174402"),
    ],
    version: 1
) { rows in
    try .init(state: "measured", summary: Backgrounds(rows).words)
}
