# What the analyses take

Made from what each analysis asks for (`analyze manual`). Do not edit.

The table is a text file. The first line names the columns, every further line is one reading. Cells are separated by commas (semicolons or
tabs work too). A column is called name_unit, for example temperature_K, and has to have exactly the unit that is asked for. Numbers are
written like 0.0021 or 2.1e-3. A cell without a value stays empty. Lines that begin with # are skipped. Columns an analysis does not know
are not used, and the report names them. Anybody may add a text column `source` that says where a row comes from. The order of the rows
means nothing.

## background

```
background (数据体检：3ω 底子), version 1
answers: 这个样品的数据能不能信（数据体检之一，几个体检都要看）：3ω 曲线的底子是不是太高，像不像接触不好、电流源顶到上限；can this data be trusted: third harmonic background, bad contact, distorted current
example: 这个样品的数据能不能信？
method:  D = |⟨V3ω⟩| / (|⟨V1ω⟩| + ½(max V1ω − min V1ω))，比例是我们自己定的；依据：接触处局部发热，电阻随电压平方变，给出三次谐波; Vandamme and Vandamme, Microelectron. Reliab. 40, 1847 (2000), doi:10.1016/S0026-2714(00)00091-3
         发热给的底子：V3ω/V1ω = -½ ΔT (dR/dT)/R; Furuta et al., Phys. Rev. B 110, 174402 (2024), Eq. 9, doi:10.1103/PhysRevB.110.174402

Columns of the table:
  sweep (needed): The name of the sweep of the field. 1ω and 3ω that were recorded together have the same one; every repeat has one of its own
  point (needed): The number of the reading within its sweep. 1ω and 3ω read at the same moment have the same one
  harmonic (needed): Which harmonic the row is. 1 and 3 are used. Only whoever measured can say it. Never tell it from the size of the values
  voltage_V (needed): The Hall voltage of that harmonic in phase with the current (lock-in X), rms, with its sign, as it was read: no offset or slope taken off
  device (if known): The name of the device
  temperature_K (if known): The temperature
  current_A (if known): The current, rms
  frequency_Hz (if known): The frequency of the current

D = |mean of 3ω| / (|mean of 1ω| + half of what 1ω spans), for each sweep: how large the 3ω is that does not belong to the loop. A pure
current through a linear resistance gives no 3ω. Heating gives some: where a film was heated on purpose to measure it, 3ω is 1/1000 to
1/100 of 1ω.

The report also gives two multiples of 1ω: that of the mean 3ω, and that of the part of 3ω that changes with the field along with 1ω.
A current that is not a pure sine makes all of 3ω the same multiple of 1ω, so the two are equal then, and a current cut off at the limit of its source
cannot make it less than 0 or more than 1/3. What does not fit that has another source, or one more.

`state` is always measured: the report gives numbers and draws no line. There is no `score`.

It cannot tell a bad contact from a current source at its limit, nor these from heating in a longitudinal part, from capacitive coupling or
from a 3ω of the film itself that does not change with the field. A small D says nothing about noise, a wrong scale of 1ω or swapped leads.
```

## compare

```
compare (对比), version 2
answers: 按生长参数或条件对比多个样品的趋势、组间差异与范围重叠；compare samples or conditions across a controlled growth parameter or variable
example: 不同激光能量（或氧气压）下，这几个样品的 3ω R_AHE 怎么变化？
method:  ρ = 1 − 6Σdᵢ² / (n(n²−1)), OLS slope; Spearman, Am. J. Psychol. 15, 72 (1904), doi:10.2307/1412159

Columns of the table:
  parameter_<unit> (needed): The controlled growth parameter or variable to compare by, with its unit (e.g. parameter_mJ, parameter_mTorr, parameter_K, or parameter_1)
  value_<unit> (needed): The measured quantity to compare, with its unit (e.g. value_ohm or value_T)
  sample (needed): The name of the Sample each row belongs to
  by (if known; each value gets its own result): The name of the parameter being compared (e.g. frontEnergy, oxygenPressure)
  substrate (if known; each value gets its own result): The substrate of the Sample; Samples on different substrates are never mixed
  harmonic (if known; each value gets its own result): Which harmonic this row is (1, 2, or 3)
  device (if known; each value gets its own result): The name of the device
  temperature_K (if known; each value gets its own result): The measurement temperature in K
  current_A (if known; each value gets its own result): The rms current in A
  frequency_Hz (if known; each value gets its own result): The frequency of the current in Hz

Groups aligned rows that share all conditions by the controlled numeric parameter, summarizes each group, compares every pair of groups, and
describes the monotonic trend across the group means. At least two distinct parameter values are required in a series; a single group is refused.

`state`:
  compared  two or more distinct parameter groups were compared.
`score` is the ordinary least squares R² (from 0 to 1) of the linear fit across the group means. There is none for two groups, since a line
goes through any two points, and none when all means are equal.

Taken for granted: rows in one series share the same substrate, harmonic, device, excitation current and frequency, and (for growth parameters)
temperature. Repeated measurements are kept as separate entries and never dropped. A monotonic trend or slope across a few samples is a
description of the given data, not proof of causation or statistical significance.
```

## heating

```
heating (发热), version 2
answers: 3ω（三阶）里有多少可能是电流发热，热贡献、热效率贡献有多大，剩下多少，在哪个温度；how much of the third harmonic Hall resistance Joule heating can explain
example: 这批数据的 3ω 里，发热可能贡献多少？
method:  R3 = -½ ΔT dR1/dT; Furuta et al., Phys. Rev. B 110, 174402 (2024), Eq. 9, doi:10.1103/PhysRevB.110.174402

Columns of the table:
  temperature_K (needed): The temperature of the film. At least three different ones. Only whoever measured can say them
  harmonic (needed): Which harmonic this row is. 1 and 3 are used, and each temperature needs both; others may be there. Only whoever measured can say it. Never tell it from the size of the values: a 2ω taken for the 3ω gives a number that means nothing
  R_AHE_ohm (needed): The Hall resistance of that harmonic, V/I: rms voltage by rms current. The 3ω one is the part in phase with the current (lock-in X), with its sign
  R_xx_ohm (if known): The longitudinal resistance of that harmonic of the same device, V/I in the same way. With it the heating is predicted and not fitted
  device (if known; each value gets its own result): The name of the device
  current_A (if known; each value gets its own result): The current, rms
  frequency_Hz (if known; each value gets its own result): The frequency of the current

The film is hotter and colder twice in every period of the current, by ΔT. Its 1ω Hall resistance follows, and that gives a 3ω voltage
R3(heating) = -½ ΔT dR1/dT. The report says how much of the measured 3ω that can be, what is left, and where.

`state` says where ΔT comes from:
  fitted     from this 3ω itself, one value for all temperatures. So the share is what heating can explain at most, not a proof of heating
  predicted  from the 3ω of the longitudinal resistance, at each temperature. The share then is a prediction
`score` is the share of the squared 3ω that heating explains.

Taken for granted: 1ω and 3ω are on the same scale and measured at the same temperatures; ΔT is small beside the temperature over which R1
changes; the lead and lock-in signs are right. A fitted ΔT is the same at all temperatures. It is not at low temperature, near 10 K above
all, so what is left there can still be heating where the sign agrees.
```

## mixing

```
mixing (数据体检：混入 XX), version 1
answers: 这个样品的数据能不能信（数据体检之一，几个体检都要看）：霍尔曲线里混进了多少纵向 XX 信号，高场两头平不平行，回线高度还能不能用；can this data be trusted: longitudinal resistance mixed into the Hall signal, misaligned contacts, even in field
example: 这个样品的数据能不能信？
method:  V(H) = I [Ryx,odd(H) + Ryx,even(H) + Rxx,even(H)]，奇的部分 = [V(+H) − V(−H)]/2，偶的部分 = [V(+H) + V(−H)]/2，互为时间反演的两段配对; Moya et al., Measuring the Hall effect in hysteretic materials, arXiv:2512.19427 (2025), Sec. I and Eq. 1, doi:10.48550/arXiv.2512.19427

Columns of the table:
  sweep (needed): The name of the sweep of the field. Every repeat has one of its own; harmonics recorded together may share it
  field_T (needed): The applied field, with its sign. The sweep goes to both signs
  harmonic (needed): Which harmonic the row is, 1, 2 or 3. Only whoever measured can say it
  voltage_V (needed): The Hall voltage of that harmonic, rms, with its sign, as it was read: not antisymmetrised, no offset or slope taken off
  device (if known): The name of the device
  temperature_K (if known): The temperature
  current_A (if known): The current, rms
  frequency_Hz (if known): The frequency of the current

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
```

## noise

```
noise (数据体检：信噪比), version 1
answers: 这个样品的数据能不能信（数据体检之一，几个体检都要看）：噪声多大，霍尔回线的高度比它自己的误差大多少倍，看不出回线的最多可能有多大；can this data be trusted: signal to noise of the Hall loop, error of the loop height, upper limit
example: 这个样品的数据能不能信？
method:  直线 V = b + kH 的截距：s²(b) = s² ΣHₖ²/[nΣHₖ² − (ΣHₖ)²]，s² = Σ(Vₖ − b − kHₖ)²/(n − 2)；h = (b₊ − b₋)/2，u(h) = ½√[s²(b₊) + s²(b₋)]; JCGM 100:2008, Guide to the Expression of Uncertainty in Measurement (GUM), H.3.2 and 5.1.2, doi:10.59161/JCGM100-2008E

Columns of the table:
  sweep (needed): The name of the sweep of the field. Every repeat has one of its own; harmonics recorded together may share it
  field_T (needed): The applied field, with its sign. The sweep goes to both signs
  harmonic (needed): Which harmonic the row is, 1, 2 or 3. Only whoever measured can say it
  voltage_V (needed): The Hall voltage of that harmonic, rms, with its sign, as it was read: not smoothed, not antisymmetrised
  device (if known): The name of the device
  temperature_K (if known): The temperature
  current_A (if known): The current, rms
  frequency_Hz (if known): The frequency of the current

A straight line is fitted to each end of the sweep, beyond 0.7 of the largest field. Half the difference of their values at zero field is
the height of the loop. The scatter of the readings about the two lines gives the noise of one reading and, by least squares, the standard
error of the height. The signal to noise is the height divided by this error, for each sweep and harmonic.

A sweep whose height is below twice its error still says something: the height is not larger than about the value given. That is a
result and no reason to throw it away. Much scatter in a large signal is another matter.

`state` is always measured: the report gives numbers and draws no line. There is no `score`.

The error holds only what scatters within one sweep. What changes from one sweep to the next, such as the temperature or a contact, is not
in it, so repeats often differ by more. A large signal to noise does not say that the signal is the right one: a loop that
another harmonic or a bad contact brings in has little noise too.
```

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
