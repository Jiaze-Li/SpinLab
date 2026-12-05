# Task 11 P2b — RT evidence record

Read-only review of local records; derived data only in temporary isolated Libraries. Aggregates only: no experiment files, sample names or private paths. The real Library and Rules Book were not written.

Sources of each statement: **user** (Jack's convention), **file** (declared by the file), **audit** (checked against records here or in #255), **manual** (vendor document).

## Q2a — LVM column units

`Temp` in K and `Position` in deg: **user**. Field unit (Oe or T): not established; RT does not map it, so it does not block RT.

## Q2b — lock-in amplitude conventions

Filename current `Iac` is peak, lock-in X/Y are RMS volts: **user**. In 11 of 11 real RT `.lvm` files `1st R_H` equals X / (I/√2): **audit** of the acquisition program's arithmetic, not an independent current calibration. Filename current in `A` parses to the matching `mA` condition. The standardizer converts units only; it never converts peak/RMS or recomputes `R_H`.

Instruments for `.lvm`: Keithley 6221 current source and SR830 lock-in voltage readout, constant-current voltage measurement: **user**.

## Q6a — channel and role

RT is longitudinal Rxx: **user**. A DAT bridge belongs to a Sample only through its confirmed channel; no other bridge substitutes. No `CN_` naming occurs in the real RT files, so no alias was added: **audit**.

## Q7 — PPMS excitation

All reviewed RT `.dat` files declare Resistivity option 2.1 (MultiVu 1.5.11): **file**. The Resistivity Option User's Manual (Quantum Design 1076-100, §2.2.4) states that the default AC drive mode applies a DC excitation, reverses the current (square wave synchronized to line frequency) and averages the absolute readings; DC mode averages same-polarity readings. At equilibrium the excitation equals the current limit unless a power or voltage limit is reached: **manual**. The files do not state the drive mode of each run.

Each bridge's `Excitation (uA)` column is kept per row as a DC magnitude. Filename currents often differ from the recorded column (some named 1 mA record about 100 µA), so the filename value stays separate provenance: **audit**.

Public copies: [1076-100 Rev. B0](https://www.nanophys.kth.se/nanolab/ppms/4307-004%20Dynacool%20Digital%20User%20Manual%20Set/08%201076-100%20Rev%20B0%20Resistivity%20Option%20User's%20Manual.pdf), [1076-100 Rev. A0](https://web.njit.edu/~tyson/PPMS_Documents/PPMS_Manual/1076-100%20Rev.%20A0%20Resistivity.pdf), [application note 1076-304](https://qdusa.com/siteDocs/appNotes/1076-304.pdf).

## Q8 — harmonic

`.lvm` `1st R_H` is Rxx at 1ω: **user** convention. `.dat` resistance is a current-reversal DC reading (**manual**), which contradicts labelling it 1ω. Decision (Jack, 2026-12-05): record `.dat` as `dc` and `.lvm` as 1ω; the RT workflow analyzes and plots both as linear longitudinal Rxx. The 1st X/Y columns are optional voltages of order 1; 2nd-demodulator columns stay auxiliary.

No reliable same-device `.dat`/`.lvm` pair was established; physical equality of the two methods on real devices is **not verified**. Equivalence is verified with synthetic files carrying the same values.

## Layout coverage

- `.dat`: one 41-column signature with `Ohm` resistivity names in RT (`Ohm-m` names seen only outside RT, accepted as auxiliary); data rows end after the last bridge resistance.
- `.lvm`: one 11-column header with `Temp` first, sweeps between 5 and 300 K.
- Refused by design: 21-column `.lvm`, `.dat` or `.lvm` names marked Rxy / 2w / 3w / 2ω / 3ω, undeclared columns, unconfirmed channel, empty confirmed bridge.

## Isolated real-copy comparison (2026-12-05)

Every real record whose sidecar says RT was copied into a temporary Library with the shipped book, standardized, analyzed through the semantic RT path and compared with the existing path-based RT reader on the same copy. Stored Source bytes equalled the original.

| Input (distinct content and channel) | Outcome |
|---|---|
| `.dat` with one confirmed channel: 21 | 21 curves, 969 points, identical to the existing reader (exact floating-point equality) |
| `.dat` without a confirmed channel: 7 | refused `channel_unconfirmed`; the user supplies the channel, then standardizes again |
| `.lvm`: 11 | 11 curves, 331 points, identical |

One `.dat` curve reports rows left out for missing values; its points match the existing reader. Field and per-run drive mode remain unverified.
