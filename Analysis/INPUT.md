# What the analyses take

Made from what each analysis asks for (`analyze manual`). Do not edit.

The table is a text file. The first line names the columns, every further line is one reading. Cells are separated by commas (semicolons or
tabs work too). A column is called name_unit, for example temperature_K, and has to have exactly the unit that is asked for. Numbers are
written like 0.0021 or 2.1e-3. A cell without a value stays empty. Lines that begin with # are skipped. Columns an analysis does not know
are not used, and the report names them. Anybody may add a text column `source` that says where a row comes from. The order of the rows
means nothing.

## symmetry

```
symmetry (对称性), version 4
answers: 几重对称，角度依赖，对折轴，mirror，同一角度或转 180° 的值对不对得上；how many-fold an angle dependence is, rotation or mirror symmetry
example: 这个样品的 3ω AHE 是几重对称？
method:  R(θ) = a₀ + Σ aₙcos nθ + bₙsin nθ，n = 1、2、3、4、6，几种组合用贝叶斯因子（hyper-g 先验）比较; Liang et al., J. Am. Stat. Assoc. 103, 410 (2008), doi:10.1198/016214507000001337

Columns of the table:
  angle_deg (needed): The direction of the device, or whatever was turned, in degrees
  value_<unit> (needed): The measured quantity, in any unit
  value_error_<unit> (if known): One standard error of the value, in the same unit
  device (if known): The name of the device: the same name is a repeat, another one is another device of that direction
  harmonic (if known; each value gets its own result): For a resistance V/I: the order n of the voltage in the current (1, 2, 3)
  half_turn (if known; each value gets its own result): same or opposite: what turning by 180° does to the quantity, when there is no harmonic to say it
  temperature_K (if known; each value gets its own result): The temperature
  current_A (if known; each value gets its own result): The current, rms
  frequency_Hz (if known; each value gets its own result): The frequency of the current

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

What the tool guarantees: no interpolation; a conclusion needs 3 angles beyond its own parameters and, from 7 angles on, may not rest on one;
repeats of one angle make its value surer and never count as further angles; equal values at angles that cannot show a fold order are never
read as that fold order; no value is deleted, suspects are named; the number of choices tried is taken off the support. Inversion, point
groups and the cause are not part of it.
```
