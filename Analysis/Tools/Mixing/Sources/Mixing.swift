import AnalysisFramework

/// How much of a Hall voltage is the same for both signs of the field, as a longitudinal part that got mixed in.
public let analysis = Analysis(
    title: "数据体检：混入 XX",
    answers: "这个样品的数据能不能信（数据体检之一，几个体检都要看）：霍尔曲线里混进了多少纵向 XX 信号，高场两头平不平行，回线高度还能不能用；can this data be trusted: longitudinal resistance mixed into the Hall signal, misaligned contacts, even in field",
    example: "这个样品的数据能不能信？",
    columns: [
        .text("sweep", .required, "The name of the sweep of the field. Every repeat has one of its own; harmonics recorded together may share it"),
        .number("field", unit: "T", .required, "The applied field, with its sign. The sweep goes to both signs"),
        .number("harmonic", unit: "", .required, "Which harmonic the row is, 1, 2 or 3. Only whoever measured can say it"),
        .number("voltage", unit: "V", .required, "The Hall voltage of that harmonic, rms, with its sign, as it was read: not antisymmetrised, no offset or slope taken off"),
        .text("device", .optional, "The name of the device"),
        .number("temperature", unit: "K", .optional, "The temperature"),
        .number("current", unit: "A", .optional, "The current, rms"),
        .number("frequency", unit: "Hz", .optional, "The frequency of the current"),
    ],
    help: """
    A longitudinal voltage is the same for +H and -H, the Hall voltage changes its sign. A straight line is fitted to each end of the sweep,
    beyond 0.7 of the largest field. Of their values at zero field half the difference is the height of the loop and half the sum the
    constant even part; half the difference of their slopes, times the largest field, is the even part that changes with the field: the two ends are
    not parallel. The report gives both even parts as multiples of the height of the loop, for each sweep and harmonic.

    Neither is in the height of the loop, which is the difference of both ends: where only this is wrong, the height can be used. It is in every
    value taken from one end or one side alone.

    `state` is always measured: the report gives numbers and draws no line. There is no `score`.

    It cannot tell a longitudinal part from a Hall voltage that is even in the field itself, which crystals of low symmetry have, nor from the constant
    offset of an amplifier. A longitudinal part that has a loop of its own shows near the switching field, where this does not look. A Hall
    voltage that is not linear at high field is the same at both ends and does no harm.
    """,
    methods: [.init(formula: "V(H) = I [Ryx,odd(H) + Ryx,even(H) + Rxx,even(H)]，奇的部分 = [V(+H) − V(−H)]/2，偶的部分 = [V(+H) + V(−H)]/2，互为时间反演的两段配对", paper: "Moya et al., Measuring the Hall effect in hysteretic materials, arXiv:2512.19427 (2025), Sec. I and Eq. 1", doi: "10.48550/arXiv.2512.19427")],
    version: 1
) { rows in
    try .init(state: "measured", summary: Mixings(rows).words)
}
