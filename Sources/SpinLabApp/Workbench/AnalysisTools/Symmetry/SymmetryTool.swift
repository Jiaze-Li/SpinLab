import Foundation

/// The symmetry tool: angles and values in, `SymmetryReport` out. It stands alone. It knows no measurement type, reads no
/// Library and no file, keeps nothing, and calls no other part of SpinLab.
enum SymmetryTool {
    static func run(_ input: SymmetryInput) throws -> SymmetryReport { try SymmetryReport(input.checked()) }

    static let question = "How many-fold is an angle dependence, and about which axes does it mirror?"

    /// How to use it and what the answer means. Kept with the code so that both change together.
    static let help = """
    symmetry: \(question)

    Input: --points '0:100, 60:58±5, 120:91±5' (angle in degrees : value ± one standard error), or --in <file.json> with
    {"points":[{"angleDeg":0,"value":100,"error":5,"source":"<dataset id>"}]}. --error <e> is the error of every point without one.
    Give errors for all points or for none. Give every repeat as a point of its own; do not average and do not leave any out.
    The values must share one quantity, sample and measurement condition. What they are does not matter to the tool.

    Answer: `summary` is the whole answer in words. `state` says how much it is worth:
      conclusion   the data settle it
      leaning      the likeliest answer, not enough evidence: not a result
      candidate    holds only if some points are left out (`suspects`): not a result
      cannotJudge  the points do not decide it; `nextAngles` says what to measure
    `kind`: fold (repeats every 360/fold degrees), mainly (one main fold order, broken by others; they may be known only as likely, see `mayHide`), mixed, flat (no angle dependence).
    `support` is the probability of the answer among 1, 2, 3, 4, 6-fold, their combinations and no angle dependence.
    For `flat` it may be low: what counts there is how large an angle dependence could still hide, which `summary` states.
    `mirror.alwaysThere`: one fold order alone always has mirror axes, so they show nothing about the crystal.
    `mayHide`: what could still break the rotation of a conclusion, how likely it is and how large it may be. Never call a symmetry exact.
    `restsOnErrors`: the conclusion holds only with the errors given. Say so, and check where they come from.

    What the tool guarantees: no interpolation; a conclusion needs \(SymmetryJudge.spareAngles) angles beyond its own parameters and, from 7 angles on, may not rest on one;
    repeats of one angle make its value surer and never count as further angles;
    equal values at angles that cannot show a fold order are never read as that fold order; no point is deleted, suspects are named;
    the number of choices tried is taken off the support. Inversion, point groups and the cause are not part of it.
    """
}
