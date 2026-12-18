# 3ω AHE Physics Derivation

> This document follows the full physics derivation chain of the 3ω anomalous Hall effect measurement,
> and serves as the reference for checking that `ThreeOmegaFitUseCase` / `ThreeOmegaScalingUseCase` are implemented correctly.

---

## 0. Raw Data and Where It Comes From

The experiment produces 6 raw quantities; every derived quantity starts from these 6:

| Raw quantity | Meaning | File | Column |
|---|---|---|---|
| `V3w_xy(H)` | Third-harmonic transverse voltage | field sweep | col5 |
| `Vw_xy(H)` | First-harmonic transverse voltage | field sweep | col1 |
| `R1w_xy(H)` | First-harmonic transverse resistance (computed by the instrument) | field sweep | col9 |
| `Vxx(T)` | Longitudinal voltage vs temperature | RT | col1 |
| `Rxx(T)` | Longitudinal resistance vs temperature (computed by the instrument) | RT | col9 |
| `H` | Applied magnetic field | field sweep | col0 |

Geometry parameters (fixed device values, not measured): `Lxx` (μm), `Lxy` (μm), `d` (nm)

**Derived quantities:**

```
Ixx     = Vw_xy / R1w_xy            [A]   back-calculated from the field sweep, per temperature
R3w_xy  = V3w_xy / Ixx              [Ω]   not raw data
```

---

## 1. Signal Structure and Linear Background Subtraction

The two transverse voltage signals Vw_xy and V3w_xy use the same scheme.

### 1.1 Signal structure (common to both signals)

In the high-field saturated region, any transverse voltage V(H) can be written as:

```
H > 0 high field:  V(H) = +V_sat + k·H + C
H < 0 high field:  V(H) = -V_sat + k·H + C
```

| Term | Meaning |
|---|---|
| ±V_sat | AHE saturation value, reverses when H changes sign |
| k·H | Linear background (ordinary Hall, etc.), odd in H |
| C | Constant instrument offset |

### 1.2 The problem with reading the zero-field value directly

At H=0, k·0 = 0, so the background seems not to matter, but:

- The H=0 point is affected by hysteresis; the magnetisation state is not necessarily determined
- It does not use statistical averaging over the high-field region, so the signal-to-noise ratio is poor

### 1.3 Scheme A (adopted): high-field linear extrapolation to the y-axis intercept

Fit a line to the positive high-field region (H > f·Hmax, f = 0.70):

```
V(H) = k+·H + b+
```

Fit a line to the negative high-field region (H < -f·Hmax):

```
V(H) = k-·H + b-
```

Meaning of the intercepts:

```
b+ = +V_sat + C
b- = -V_sat + C
```

The slope k is absorbed by the fit and C cancels in the difference, giving the AHE voltage at H=0:

```
V_AHE = (b+ - b-) / 2 = V_sat
```

**Why scheme A rather than the perpendicular distance V_sat/sqrt(1+k²):**
The physical definition of V_AHE is the voltage in the Hall direction at H=0, which is the y-axis intercept.
The perpendicular distance is a geometric construction with no corresponding experimental measurement.

### 1.4 Applying it to both signals

Run the same procedure independently on Vw_xy(H) and V3w_xy(H):

**Step 1: high-field linear fit (once on each of the positive and negative branches)**

```
Positive branch (H > f·Hmax): V = k+·H + b+
Negative branch (H < -f·Hmax): V = k-·H + b-
Background slope: k = (k+ + k-) / 2
```

**Step 2: subtract the linear background (for plotting)**

```
V_corrected(H) = V(H) - k·H
```

After background subtraction the signal is flat in the high-field region, the hysteresis loop is square, and Hc and V_AHE can be read directly.

**Step 3: extract the AHE value**

```
V_AHE = mean of V_corrected over the positive high-field region
      = (b+ - b-) / 2          ← mathematically equivalent
```

Steps 2 and 3 share the same fit; nothing is computed twice.

```
Vw_AHE  = (b+_Vw  - b-_Vw)  / 2
V3w_AHE = (b+_V3w - b-_V3w) / 2
```

Everything operates on the raw voltage, with no round trip of dividing by Ixx and multiplying back.

---

## 2. One (X, Y) Data Point Per Temperature

### 2.1 Input

```
field sweep at T: V3w_xy(H), Vw_xy(H), R1w_xy(H)
RT file:          Rxx(T)
Geometry:         Lxx, Lxy, d
```

### 2.2 Steps

```
1. Ixx(T)      = mean( Vw_xy(H) / R1w_xy(H) )   over the first 20 valid rows    [A]
                 (`iRmsAveragingRows`; the ratio is constant across rows to ~1e-11)

2. V3w_AHE(T)  = (b+_V3w - b-_V3w) / 2                              [V]
                 (§1.3 high-field linear extrapolation, done directly on V3w_xy(H))

3. Rxx(T)      = RT file col9 interpolated at temperature T          [Ω]

4. Y(T)        = V3w_AHE · Lxx² · d / ( Ixx³ · Rxx(T)² )

5. X(T)        = Lxx² / ( Rxx(T)² · d² · Lxy² )
```

### 2.3 Output

Each field-sweep temperature gives one point `(X(T), Y(T))`.
Collect the points of all temperatures and fit a line:

```
Y = α · X + β
```

| Coefficient | Physical meaning |
|---|---|
| β | Berry curvature quadrupole Q_xxz (intrinsic contribution, main result) |
| α | Extrinsic skew-scattering contribution |

---

## 3. Scaling Law Expansion

### 3.1 Intermediate quantities

```
Exx      = Ixx · Rxx(T) / Lxx                     [V/m]
E3w_AHE  = V3w_AHE / Lxy                          [V/m]
ρ_xx     = Rxx(T) · d · Lxy / Lxx                 [Ω·m]
σ_xx     = Lxx / (Rxx(T) · d · Lxy)               [S/m]
```

Note: `Exx³` is Exx cubed, not the third harmonic.

### 3.2 Expansion

```
Exx³ · σ_xx = [Ixx³ · Rxx(T)³ / Lxx³] · [Lxx / (Rxx(T) · d · Lxy)]
            = Ixx³ · Rxx(T)² / (Lxx² · d · Lxy)

Y = E3w_AHE / (Exx³ · σ_xx)
  = [V3w_AHE / Lxy] / [Ixx³ · Rxx(T)² / (Lxx² · d · Lxy)]
  = V3w_AHE · Lxx² · d / (Ixx³ · Rxx(T)²)
```

### 3.3 Final form (raw quantities only)

```
Y(T) = V3w_AHE · Lxx² · d / (Ixx³ · Rxx(T)²)

X(T) = σ²_xx = Lxx² / (Rxx(T)² · d² · Lxy²)

Y = α · X + β
```

| Coefficient | Physical meaning |
|---|---|
| β | Berry curvature quadrupole Q_xxz (intrinsic contribution, main result) |
| α | Extrinsic skew-scattering contribution |

Notes:
- The X axis does not contain Ixx
- The Y axis contains Ixx³
- `Ixx` = iRms (RMS value), `I_amp = Ixx · sqrt(2)` (amplitude); Exx uses iRms
- `V3w_AHE` comes from the §1.3 linear background subtraction

### 3.4 Units

**SI derivation:**

```
[X] = (S/m)²
[Y] = m³/W = Ω·m³/V²        (since W = V²/Ω)
```

**Display units (used by the code output):**

```
X: 10⁷ S²/cm²
Y: Ω·μm³·V⁻²
```

Conversion:
```
1 S/cm = 100 S/m  →  (S/cm)² = 10⁴ (S/m)²
1 μm³  = 10⁻¹⁸ m³  →  Ω·μm³/V² = 10⁻¹⁸ Ω·m³/V²
```

---

## 4. RAHE Extraction

### 4.1 Asymmetric data sources

| Harmonic | Raw data | Instrument outputs R directly? |
|---|---|---|
| 1ω | col1 = Vw_xy(H), col9 = R1w_xy(H) | ✅ col9 is output directly by the lock-in amplifier |
| 3ω | col5 = V3w_xy(H) | ❌ R3w = V3w/Ixx is a derived quantity |

### 4.2 RAHE_1ω

col9 = R1w_xy(H) is the raw resistance measured directly by the instrument and needs no V→R conversion.
RAHE_1ω is extracted by HFE or WA directly on col9:

```
HFE: RAHE_1ω = (b+_col9 - b-_col9) / 2
WA:  RAHE_1ω = (col9_desc@H≈0 − col9_asc@H≈0) / 2
```

Deriving R1w as `col1 / iRms` and running HFE gives the same number (because col1/iRms ≈ col9),
but col9 is the more direct data source and avoids depending on Ixx.

### 4.3 RAHE_3ω

3ω has no resistance output by the instrument. V3w_AHE already has two extractions (§1.3–1.4):

```
v3omegaFit    = V3w_AHE via HFE (high-field linear extrapolation)
v3omegaWindow = V3w_AHE via WA (nearest-to-zero-field point approximation)
```

RAHE_3ω = V3w_AHE / Ixx, where Ixx = iRms.

Exact under HFE (the linear background and constant offset cancel completely in the intercept difference).
Approximate under WA (takes the single point closest to H=0; the residual is ~ k_bg · H_nearest, negligible in practice).

### 4.3.1 WA algorithm definition

WA (Window Approximation) no longer averages several points in a window; it uses the nearest-to-zero-field point:

1. Split the sweep at the zero-field crossings into the descending branch (before the first zero crossing) and the ascending branch (after the second zero crossing)
2. On the descending branch, find the point with the smallest |H| and take its signal value V_desc
3. On the ascending branch, find the point with the smallest |H| and take its signal value V_asc
4. WA = (V_desc − V_asc) / 2

The polarity is aligned with HFE's (b⁺ − b⁻) / 2: the descending branch, swept from positive high field to zero, corresponds to the b⁺ side;
the ascending branch, swept from negative high field to zero, corresponds to the b⁻ side.

### 4.4 Proof of mathematical equivalence (HFE path)

Let V(H) be the raw voltage and R(H) = V(H)/I the resistance. After centering subtracts the constant C and background subtraction removes k_bg·H:

```
R_processed(H) = V(H)/I - C - k_bg·H
```

Running HFE on R_processed and taking the intercept difference:
- the centering constant C cancels in b⁺ - b⁻
- the linear term k_bg·H is absorbed by the fitted slope and does not affect the intercepts

Therefore RAHE(HFE on R) = V_AHE(HFE on V) / I, for any harmonic.

### 4.5 Implementation

#### Fields and computation paths

**R(1ω), for plotting:**

```
r1omega = col1 / iRms → centering → bg subtraction
```

Used for the R(1ω) vs H hysteresis plot, not for RAHE extraction.

**RAHE_1ω, directly on col9 (the instrument's raw R):**

| Field | Method | Computation |
|------|------|------|
| `rahe1omega` | HFE | `_fitRAHE(H, col9)` |
| `rahe1omegaWA` | WA | `_windowV3w(H, col9)` |

col9 is R1w_xy(H) output directly by the lock-in amplifier and agrees numerically with col1/iRms (~1e-11),
but col9 is the raw measured quantity and avoids depending on Ixx.

**R(3ω), for plotting:**

```
r3omega = col5 / iRms → centering → bg subtraction
```

**RAHE_3ω, derived from the existing voltage-level extraction:**

| Method | Computation | Fields used |
|------|------|----------|
| HFE | `v3omegaFit / iRms` | `v3omegaFit`, `iRms` |
| WA | `v3omegaWindow / iRms` | `v3omegaWindow`, `iRms` |

No separate field; computed where used.

**No fallback when HFE fails (decided by Jack, 2026-12-17):** when there are too few high-field points and `v3omegaFit` is nil,
the HFE value of V^(3ω)_AHE simply does not exist, and nothing that uses it substitutes the WA value: the R_AHE–T plot does not draw that temperature point
and notes beside the plot which temperature was not drawn because the HFE fit failed; the sample comparison plot and the screening overview likewise exclude it and say so; the Scaling Law
skips that temperature point and says so in its warnings.

**Fields on `ThreeOmegaFieldSweepResult`:**

| Field | Notes |
|------|------|
| `iRms: Double` | Carried in from the LVM file |
| `rahe1omegaWA: Double?` | WA on col9 |

#### Hiding the asymmetry

`ThreeOmegaFieldSweepResult` provides one method that hides the 1ω/3ω data-source difference:

```
func rahe(harmonic: 1|3, method: HFE|WA) → Double?
```

---

## 5. Open Questions

- [ ] Check dimensions against the literature
- [ ] Whether the high-field threshold f=0.70 should be user-adjustable

---

## Code Map

- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaFieldSweepResult.swift` — captures field-sweep output for 3ω analysis
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaGeometry.swift` — describes 3ω sample geometry
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaScalingResult.swift` — encodes 3ω scaling-law fit output
