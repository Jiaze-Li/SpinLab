import Foundation

/// The symmetry tool: angles and values in, `SymmetryReport` out. It stands alone. It knows no measurement type, reads no
/// Library and no file and keeps nothing; the compiler and `scripts/check_analysis_boundary.py` hold it to that.
package enum SymmetryTool {
    package static func run(_ input: SymmetryInput) throws -> SymmetryReport { try SymmetryReport(input.checked(), halfTurn: input.halfTurn) }

    package static let question = "How many-fold is an angle dependence, and about which axes does it mirror?"

    /// How to use it and what the answer means. Kept with the code so that both change together.
    package static let help = """
    symmetry: \(question)

    Input: --points '0:100, 60:58±5, 120:91±5' (angle in degrees : value ± one standard error), or --in <file.json> with
    {"halfTurn":"same","points":[{"angleDeg":0,"value":100,"error":5,"source":"<dataset id>","device":"<name>"}]}. --error <e> is the error
    of every point without one. `device` tells a repeat (the same name) from another device of the same direction.
    Give errors for all points or for none. Give every repeat as a point of its own; do not average and do not leave any out.
    The values must share one quantity, sample and measurement condition. What they are does not matter to the tool, except for:

    --half-turn same | opposite (`halfTurn`): what turning by 180° does to the quantity. The tool cannot see it, so say it whenever you
    know it; without it θ and θ+180° are different directions and the answer says so. For a Hall resistance V/I of order n in the
    current, with the Hall leads turning with the current and the field and the magnetic state left as they are, the current and the lead
    direction both change sign: n odd (1ω, 3ω) is `same`, n even (2ω) is `opposite`. This holds for every crystal.
      same      only 2, 4 and 6-fold are possible. 2-fold comes from the rule itself and is no evidence for a 2-fold axis
      opposite  only 1 and 3-fold are possible, and there is no constant part
    Values at θ and θ+180° then are values of one direction, never two. `opposites` says whether they agree: when they do not, look at
    the wiring, the mounting and the devices, not at the crystal.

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
    `devices`: with one device for each direction an angle dependence and a difference between devices look alike; the answer then
    describes the curve, not yet the material.
    `restsOnErrors`: the conclusion holds only with the errors given. Say so, and check where they come from.

    What the tool guarantees: no interpolation; a conclusion needs \(SymmetryJudge.spareAngles) angles beyond its own parameters and, from 7 angles on, may not rest on one;
    repeats of one angle make its value surer and never count as further angles;
    nor do θ and θ+180° with --half-turn, and no angle is suggested that only repeats a direction;
    equal values at angles that cannot show a fold order are never read as that fold order; no point is deleted, suspects are named;
    the number of choices tried is taken off the support. Inversion, point groups and the cause are not part of it.
    """
}
