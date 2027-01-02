import AnalysisFramework

/// How well the height of a Hall loop stands out of the scatter of its own readings.
public let analysis = Analysis(
    title: "数据体检：信噪比",
    answers: "这个样品的数据能不能信（数据体检之一，几个体检都要看）：噪声多大，霍尔回线的高度比它自己的误差大多少倍，看不出回线的最多可能有多大；can this data be trusted: signal to noise of the Hall loop, error of the loop height, upper limit",
    example: "这个样品的数据能不能信？",
    columns: [
        .text("sweep", .required, "The name of the sweep of the field. Every repeat has one of its own; harmonics recorded together may share it"),
        .number("field", unit: "T", .required, "The applied field, with its sign. The sweep goes to both signs"),
        .number("harmonic", unit: "", .required, "Which harmonic the row is, 1, 2 or 3. Only whoever measured can say it"),
        .number("voltage", unit: "V", .required, "The Hall voltage of that harmonic, rms, with its sign, as it was read: not smoothed, not antisymmetrised"),
        .text("device", .optional, "The name of the device"),
        .number("temperature", unit: "K", .optional, "The temperature"),
        .number("current", unit: "A", .optional, "The current, rms"),
        .number("frequency", unit: "Hz", .optional, "The frequency of the current"),
    ],
    help: """
    A straight line is fitted to each end of the sweep, beyond 0.7 of the largest field. Half the difference of their values at zero field is
    the height of the loop. The scatter of the readings about the two lines gives the noise of one reading and, by least squares, the standard
    error of the height. The signal to noise is the height divided by this error, for each sweep and harmonic.

    A sweep whose height is below twice its error still says something: the height is not larger than about the value given. That is a
    result and no reason to throw it away. Much scatter in a large signal is another matter.

    `state` is always measured: the report gives numbers and draws no line. There is no `score`.

    The error holds only what scatters within one sweep. What changes from one sweep to the next, such as the temperature or a contact, is not
    in it, so repeats often differ by more. A large signal to noise does not say that the signal is the right one: a loop that
    another harmonic or a bad contact brings in has little noise too.
    """,
    methods: [.init(formula: "直线 V = b + kH 的截距：s²(b) = s² ΣHₖ²/[nΣHₖ² − (ΣHₖ)²]，s² = Σ(Vₖ − b − kHₖ)²/(n − 2)；h = (b₊ − b₋)/2，u(h) = ½√[s²(b₊) + s²(b₋)]", paper: "JCGM 100:2008, Guide to the Expression of Uncertainty in Measurement (GUM), H.3.2 and 5.1.2", doi: "10.59161/JCGM100-2008E")],
    version: 1
) { rows in
    try .init(state: "measured", summary: Noises(rows).words)
}
