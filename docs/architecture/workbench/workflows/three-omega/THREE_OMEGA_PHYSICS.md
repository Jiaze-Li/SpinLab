# 3ω AHE Physics

What `ThreeOmegaFitUseCase` and `ThreeOmegaScalingUseCase` compute, and why. Workflow
wiring (inputs, tabs, pack, save) is in [ASSEMBLY.md](ASSEMBLY.md); axis labels and display
units are in [specs/05](../../../../../specs/05_PLOT_RULES.md#axis-labels-and-units).

## 1. Inputs

| Quantity | Meaning | LVM column |
|---|---|---|
| `H` | applied field; Oe in the file, converted to T once at fit entry | sweep col 0 |
| `V1ω` | 1ω in-phase transverse voltage | sweep col 1 |
| `Vnω` | transverse voltage of the analysed harmonic n: in-phase X for 3ω, quadrature Y for 2ω | sweep col 5 (V3ω X; an LVM file has no 2ω) |
| `R1ω_xy` | 1ω Hall resistance computed by the lock-in | sweep col 9 |
| `Rxx(T)` | longitudinal resistance vs temperature | RT col 9 |

Geometry per device: `Lxx`, `Lxy` (μm), thickness `d` (nm).

`Ixx = I_rms = mean(V1ω / R1ω_xy)` over the first 20 valid rows (`iRmsAveragingRows`); the
ratio is constant to ~1e-11. Standard (V2) Datasets read the excitation-current column
instead. All currents and voltages are lock-in rms values (§6).

**Which lock-in component is the signal.** With `I = I₀ sin ωt` as the reference, a response of order n in the
current gives

```
sin²ωt = (1 − cos 2ωt) / 2           2ω is 90° from the reference: Y
sin³ωt = (3 sin ωt − sin 3ωt) / 4    3ω is in phase (or opposite): X
```

so 1ω and 3ω are read from X and 2ω from Y, with the recorded sign. The other component is a phase diagnostic: a
swing there of at least half the signal's is reported and never fitted, and it never replaces a signal that was not
recorded. This assumes the lock-in reference phase is set to the current. In standard Datasets the rule lives in
`SignalComponent.carrying(harmonic:)`, and figures, extractions and the harmonic report all use it.

## 2. Preprocessing (every loop-derived quantity)

Every channel (`V3ω`, `R1ω = V1ω/I`, `R3ω = V3ω/I`, `R1ω_xy`) goes through the same two steps
before any extraction, so plot, WA, HFE and Hc differ only in how they read the corrected loop:

1. **Centre:** subtract `(max + min) / 2`.
2. **Linear background** (`EnvelopeBackgroundSlope`, shared with the AHE workflow): take
   `|H| ≥ 0.8·Hmax`, split it into the four segments ±H × up/down sweep, pick the two with the
   largest and smallest mean signal, fit each with a line, and subtract
   `k = (k_high + k_low)/2` times `H`. Choosing segments by signal extreme, not by field sign,
   keeps the slope right when the two branches at one field sign have already separated.
   Fallback when fewer than two segments have ≥ 3 points: one line per field sign at
   `|H| > 0.7·Hmax`, slopes averaged.

## 3. AHE value of one loop

**HFE (high-field extrapolation, primary).** Fit `V = k±·H + b±` on `H > 0.7·Hmax` and
`H < −0.7·Hmax`, on each side only over the points the scan visits on its way back from the
largest field (≥ 3 points each), and take

```
V_AHE = (b⁺ − b⁻) / 2
```

The constant offset cancels in the difference and any linear background is absorbed by the
free slopes, so HFE does not depend on the §2 background choice. It is the zero-field
intercept of the saturated state, not the perpendicular distance between the two lines.

The way out to the largest field is not fitted: a loop that switches above `0.7·Hmax` is still in
the opposite state there, and mixing the two branches can even reverse the sign. HFE needs a
saturated loop, so it does not exist when

- at 90 % of `Hmax` (mean over ±5 %) the way out still differs from the fitted line, averaged over
  both sides, by more than 10 % of `|b⁺ − b⁻|`: the loop is still open, or lost in noise;
- the scan does not return from the largest field on one side (one scan direction only).

HFE stays an extrapolation. On synthetic tanh loops scanned to 1.2 T it is within 2 % when the
transition is sharp (width up to 0.1 T); a transition spread over 0.3 T to 0.5 T can pass the 10 %
limit and still be off by 20 % to 30 %, because the curve is not yet straight in the fit range.

**WA (window average, cross-check).** Split the sweep in scan order at its first two zero
crossings; on each near-zero branch average the 3 points closest to H = 0
(`zeroBranchAveragePoints`) of the corrected signal; `WA = (M⁺ branch − M⁻ branch)/2`. The
branch that follows the initial high-field saturation carries that sign, so the polarity
matches HFE for both +H→−H→+H and −H→+H→−H scans. WA reads the remanent state, so it differs
from HFE when the loop is not square or the background estimate is off; the scaling step
warns when the two differ by more than 20 %.

**Quality of one loop** (`ThreeOmegaLoopExtraction.quality`, on the corrected loop). It tells how far the values can be
trusted and changes none of them; `analyze run` reports it and the screening condition `higheronly` uses it.

- Noise of a point: RMS of the second differences `V(i−1) − 2V(i) + V(i+1)` of neighbours beyond `0.7·Hmax` on one side,
  divided by √6.
- Error of HFE: half the quadrature sum of the errors of `b⁺` and `b⁻`, from the larger of that noise and the scatter about
  the two lines. It is the error of one sweep; repeats can scatter more.
- HFE within noise: the value of the two lines also where the 10 % limit above fails, as long as the two branches are apart
  by less than 3 times the error of that distance. HFE itself stays absent there.
- Even part: `|(V(+H) + V(−H))/2 − V(0)|`, averaged over 0.9 to 1.02 of the largest field that both sides reach. It does not
  reverse with the field, as magnetoresistance does.

**Hc.** On the corrected R1ω / R3ω loop, find where each sweep direction crosses the
mid-level `(max + min)/2` (linear interpolation between adjacent samples in scan order).
Crossings within `0.05·Hmax` of each other are one transition and are averaged; farther apart
they are ambiguous and Hc is nil, never 0. `Hc = |H_up − H_down| / 2`, so exchange-biased
loops work.

**RAHE.**

| Quantity | HFE | WA |
|---|---|---|
| RAHE 1ω | HFE on corrected `R1ω_xy` | WA on corrected `R1ω_xy` |
| RAHE 3ω | `V3ω_AHE(HFE) / I_rms` | `V3ω_AHE(WA) / I_rms` |

1ω uses the instrument's resistance column (`R = V1ω / I_rms` when the file has none); 3ω has none, so it divides the voltage result by
`I_rms`. HFE is linear in the signal, so both routes equal `V_AHE / I`.

**No fallback when HFE fails** (Jack's decision). Without a saturated branch to fit, the HFE
value (`rahe1omega` for 1ω, `v3omegaFit` for the analysed harmonic) is nil: it does not exist and is never
replaced by WA. RAHE–T, the sample comparison, the screening overview and the Scaling Law each leave
that temperature out and say so. The sweep result keeps the reason the extraction gave (`raheAbsence`), and
the RAHE–T, comparison and scaling notes repeat it, for 1ω as for the analysed harmonic; a result saved
without reasons says the reason is not recorded.

## 4. Scaling law

Per temperature (Rxx linearly interpolated on the RT curve; beyond its ends only within 5 K,
using the end point):

```
ρxx = Rxx·d·Lxy/Lxx        σxx = 1/ρxx
Exx = I_rms·Rxx/Lxx         E3ω = V3ω_AHE / Lxy        (Exx³ is a cube, not a harmonic)

X = σxx²
Y = E3ω / (Exx³·σxx) = V3ω_AHE·Lxx²·d / (I_rms³·Rxx²)
Y = α·X + β
```

β is the intrinsic (Berry curvature quadrupole) term, α the extrinsic skew-scattering term.
Fits run over the full range or user temperature segments; a segment needs ≥ 2 points.
Values are stored in SI (X in S²/m², Y in Ω·m³/V² = m³/W); display units come from the unit
vocabulary and specs/05. The `V3ω_AHE` method (HFE or WA) and the fit ranges are part of the
scaling chart's identity.

## 5. Literature

These steps follow the standard practice for third-harmonic AHE and AHE loops:

- Linear (ordinary Hall) background removed using high-field data, the AHE value taken as the
  zero-field value of the saturated loop, and `E3ω/(Exx³σxx) = ασxx² + β` with β the Berry
  curvature quadrupole: Sankar et al., FeSn, arXiv:2303.03274 (Phys. Rev. X, 2024); the same
  scaling in Fe3GaTe2, arXiv:2604.21285.
- R_AHE as the saturation value from high-field extrapolation: Garello et al.,
  arXiv:1301.3573.
- Hysteretic Hall data: remove the even (offset) part and read the zero-field value: Moya et
  al., arXiv:2512.19427. Centring plus `(b⁺ − b⁻)/2` takes the same antisymmetric part.

## 6. Current convention (rms vs amplitude)

SpinLab uses rms values throughout (`I_rms`, lock-in V3ω). Papers that quote the current
amplitude `I₀ = √2·I_rms` and amplitude voltages get `Y_amplitude = Y_rms / 2` for the same
sample (Y ∝ V3ω/I³), so α and β differ by a factor of 2. Convert to one convention before
comparing α/β with published values.

## 7. Working guide: screening and explaining higher-order AHE

Read this only to screen devices by 2ω or 3ω, to explain a difference, or to choose the next measurement. It changes no
calculation; how to run the commands and keep the result is in
[Scientific Operations](../../../../SCIENCE_OPERATIONS.md#continuing-a-topic).

**Look in this order**, on the recorded and the processed loops of the same sweeps:

1. 1ω X of both devices: the recorded pair check, both branches, switching fields, closure at the largest field. If it
   fails, the higher orders of this pair compare two different states or geometries.
2. 2ω Y and 3ω X (§1): shape, switching field against 1ω, sign, amplitude. The other component shows the phase.
3. Repeats, then HFE against WA (§3). A difference no larger than the spread of repeats is not established; with one
   sweep per device the spread is unknown, and that is the first thing to measure.
4. The neighbouring temperatures and the counterexample: where does the same pair not show it?

**Device names are not crystal axes.** `30deg` is an angle on the mask until the film's axes are recorded with it. Two
devices give one difference, never a period, a mirror or a point group. In untwinned SrRuO₃ the transverse second-order
signal followed the sine of the angle between current and orthorhombic [001] (arXiv:2307.04482), so without the axes and
the twinning of the film, equal signals at two angles are no evidence for isotropy.

With the axes known, symmetry is a free check. Take a film with point group 4mm, magnetised out of plane, 0° along [100].
The vertical mirror through [110] turns 30° into 60°, reverses the magnetisation and changes the sign of the Hall
signal, so the part odd in the magnetisation is equal at 30° and 60°, and the part even in it is opposite. The mirror
is needed: a fourfold rotation alone relates 30° only to 120°. A real difference in the odd part then means that this
mirror is missing (an orthorhombic or strained film, for example) or that the mask is misoriented.

**Half a turn is no new direction.** The Hall leads of a device turn with its current. Turning the device by 180° reverses
both the current and the lead direction, so a voltage of order n in the current gets the factor (−1)ⁿ⁺¹, whatever the crystal
is: 1ω and 3ω are the same at θ and θ+180°, 2ω changes its sign. An angle dependence of 1ω or 3ω therefore has no 1 or 3-fold
part, and one of 2ω has only odd ones. The condition is one state of the film in both measurements: the field and the
magnetization do not turn with the device (out of plane, or fixed to the film), and the polarity of the current is the one the
angle stands for. Two devices half a turn apart then measure one direction, so a difference between them is a difference of
the devices, the wiring or the mounting. The symmetry analysis (`Analysis/Tools/Symmetry`) holds the rule in code.

**What a measurement can tell apart.** Name the competing explanations before proposing one, and say for each outcome
which of them it removes.

| Explanation | Shares with an intrinsic signal | Told apart by |
|---|---|---|
| Another `Rxx/Lxx` (3ω) | everything: by §4 `V3ω ∝ I³·(Rxx/Lxx)²/d·(ασxx² + β)`, while 1ω R_AHE does not show it | Rxx of both devices at one temperature and their real Lxx, Lxy: a ratio of 0.71 alone halves 3ω |
| Skew scattering (α) instead of the Berry curvature quadrupole (β) (3ω) | cubic in current, hysteresis and switching field of 1ω | α and β of each device from Rxx(T) (§4); only a different β points to the quadrupole |
| Heating at 2ω acting on R_AHE(T) (3ω) | cubic in current, hysteresis and switching field of 1ω | it follows `dR_AHE/dT`, so it is small or changes sign where that does. Size when the film follows: about `½·abs(dR_AHE/dT)·ΔT`, with ΔT the 2ω temperature amplitude; compare it with 1ω at neighbouring temperatures first |
| Thermoelectric voltage of the heated film (2ω) | quadratic in current, switches with the magnetisation ([arXiv:1301.3573](https://arxiv.org/abs/1301.3573) corrects for it) | another heat path: substrate, contacts, geometry |
| Longitudinal signal through misaligned contacts | the harmonic, partly the angle dependence | the part even in field; the longitudinal voltage of the same harmonic |
| Phase or wiring (sign of 2ω Y) | a clean loop of the opposite sign | the phase of 1ω in the same sweep; exchanged leads; a swapped device |
| Another film state or domain pattern | everything in one sweep | the repeat after the same field history; 1ω of the same sweep |

- **No power to decide:** a cubic (3ω) or quadratic (2ω) current dependence alone, the same switching field as 1ω, or a
  replot of the same sweep. A flat frequency dependence over a small range does not exclude heating either: on a thick
  substrate the temperature oscillation falls only slowly with frequency.
- **Direction or device:** one device per angle cannot tell them apart. A regular dependence of β on the angle, seen again
  in a second device at the same angle, is the least that supports an anisotropy of the crystal.
- **Order of cost:** repeat the pair under the same conditions, with the leads exchanged once and, in the same cooldown,
  Rxx and the device dimensions; then Rxx(T) and 3ω at more temperatures for α and β; then more angles and a second
  device; then a new film. More angles come before a repeat only if the repeats already exist.
- **Waiting is an answer.** If no affordable outcome would change the judgment, say so and propose no measurement.

## Code Map

Each section is implemented in the files named and pinned by the test files named (under `Tests/SpinLabAppTests/`). A change to a formula changes this page, its code and its test together; [docs/DOCS_MAP.md](../../../../DOCS_MAP.md) makes Docs Guard ask for this page whenever these files change.

| Section | Implemented in | Pinned by |
|---|---|---|
| §1 Inputs, `I_rms` | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaFitUseCase.swift` | `ThreeOmegaRAHEHandComputedReferenceTests.swift`, `V413ThreeOmegaFitUseCaseTests.swift` |
| §2 Preprocessing | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaFitUseCase.swift`, `Sources/SpinLabApp/Workbench/Shell/Logic/EnvelopeBackgroundSlope.swift` (shared envelope background slope) | `EnvelopeBackgroundSlopeTests.swift` |
| §3 HFE and WA | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaLoopExtraction.swift`, `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaFitUseCase.swift`, `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaFieldSweepResult.swift` (RAHE by harmonic and method) | `ThreeOmegaRAHEHandComputedReferenceTests.swift`, `V413ThreeOmegaFitUseCaseTests.swift` |
| §3 Hc | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaLoopExtraction.swift` | `V413ThreeOmegaHcExtractionTests.swift`, `ThreeOmegaLoopExtractionTests.swift` |
| §4 Scaling law, segments, HFE or WA input | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaScalingUseCase.swift`, `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaScalingResult.swift`, `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaGeometry.swift` | `V41216ThreeOmegaScalingUseCaseTests.swift`, `V4112ThreeOmegaV3MethodTests.swift` |
| §6 rms convention | same as §1 and §4 | `V41216ThreeOmegaScalingUseCaseTests.swift` (a real device's Y value) |
