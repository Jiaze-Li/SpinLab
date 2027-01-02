# 数据体检：3ω 底子

方法版本 1

## 公式

对每一次扫描：

D = |⟨V₃⟩| / (|⟨V₁⟩| + ½(max V₁ − min V₁))

V₁、V₃ 是同时读的 1ω 和 3ω 霍尔电压，没有去掉偏移。⟨ ⟩ 是整条扫描的平均。回线正负各一半，平均后抵消，剩下的就是不随磁场变的底子。

再给两个倍数，用来和电流失真对照：

- 平均值的倍数 b = ⟨V₃⟩/⟨V₁⟩
- 回线的倍数 c = Σ(V₁ − ⟨V₁⟩)(V₃ − ⟨V₃⟩) / Σ(V₁ − ⟨V₁⟩)²

为什么这样能对照：线性电阻 R(H) 上，电流若是 I₁ sin ωt + I₃ sin 3ωt，就有 V₃(H) = (I₃/I₁) V₁(H)，所以 b = c = I₃/I₁。正弦被对称削顶时，I₃/I₁ 从 0 开始变大，削成方波时到 1/3（方波的傅里叶级数），所以总在 0 到 1/3 之间。b 是负的或者超过 1/3，光靠削顶做不到。

## 出处

- 接触会产生三次谐波：E. P. Vandamme, L. K. J. Vandamme, Microelectron. Reliab. **40**, 1847 (2000)，doi:10.1016/S0026-2714(00)00091-3。多点接触处电流拥挤，局部温升正比于接触电压的平方，于是有三次谐波。
- 用三次谐波检验接触好坏：K. Hajek, J. Sikula, IEEE Trans. Compon. Packag. Technol. **28**, 717 (2005)，doi:10.1109/TCAPT.2005.859756。
- V = aI + bI³ 这样的非线性给出三次谐波：P. L. Kirby, The Non-linearity of Fixed Resistors (1965)，式 (1) 和表 1。
- 发热给的底子：S. Furuta et al., Phys. Rev. B **110**, 174402 (2024)，doi:10.1103/PhysRevB.110.174402，式 (9)。用在混进来的纵向电阻上就是 b = −½ ΔT (dR/dT)/R。
- 发热能有多大：C. Dames, Measuring the Thermal Conductivity of Thin Films: 3 Omega and Related Electrothermal Methods, Annual Review of Heat Transfer (2013)，7–49 页，第 4 节：3ω 法专门加热薄膜时，1ω 一般是 3ω 的 100 到 1000 倍。

## 前提

- 同一次扫描里 1ω 和 3ω 是一起读的，用的是和电流同相的分量（锁相 X），没有去掉偏移，也没有去掉斜率。
- 正负磁场扫得差不多宽。只扫一边时，回线的一部分会算进平均值。

## 我们自己的选择

- D 这个比例是我们定的，没有找到用它判断霍尔数据的论文。分母加上 1ω 变化幅度的一半，是为了 1ω 平均值碰巧接近 0 时 D 不会变得很大。
- 报告不画线，只给每条的 D 和分布。D 超过 0.01（专门加热时的上限）才写电流失真那一行的对照。
- 一起读的点少于 4 个就不查。

## 不能回答的

- 是接触还是电流源。两者都可能让电流失真，也可能在电压上加一个 3ω。
- 发热混进纵向、电容耦合、薄膜自己不随磁场变的 3ω 也会抬高 D。
- D 低不说明数据没有别的问题：噪声、1ω 的比例错了、接线反了都看不出。

考过的：编的扫描每种 200 条，拿 0.02 数一数。干净的、只有发热的、有真 3ω 回线的、噪声大的，超过 0.02 的都是 0 条（误报 0）。加了底子（1ω 的 5% 到 80%）的 200 条全超过。电流被削掉 10% 到 70% 的 200 条里有 196 条超过，漏掉的 4 条削得很轻。

## 例子

`example.csv` 是编的四个器件，1ω 是 200 µV 的纵向部分加上 30 µV 的回线：

- a 是好的：3ω 是 0.1 µV 的回线，加上发热给的 −0.0005 倍。D 应该约 0.0005 × 200 / 230 = 0.00044。
- b 的电流在 0.7 倍峰值处被削顶，I₃/I₁ = 0.133。D 约 0.133 × 200 / 230 = 0.12，两个倍数相等。
- c 是 a 加上 −50 µV 的 3ω。10 K 时 D 约 50.1 / 230 = 0.22，平均值的倍数是 −0.25，削顶做不到。
- d 没有记录 1ω，报告应该说没查。

## 写论文可以用

每次扫描都检查了三次谐波的本底：不随磁场变的 3ω 电压与同时测得的 1ω 电压之比小于（数值），排除了接触非线性和电流波形失真的主要贡献 (Vandamme and Vandamme 2000)。

For every field sweep the field-independent third-harmonic voltage was compared with the first-harmonic voltage recorded at the same time; the ratio stayed below (value), which leaves no room for a sizeable contribution from non-ohmic contacts (Vandamme and Vandamme 2000) or a distorted excitation current.
