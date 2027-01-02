# 对称性：一条角度依赖是几重

方法版本 4

## 公式

R(θ) = a₀ + Σ [aₙ cos nθ + bₙ sin nθ]，n 取 1、2、3、4、6 中的若干个。

- 每一种组合（包括“没有角度依赖”）都用最小二乘拟合实际测到的角度，不插值。
- 组合之间用贝叶斯因子比较，先验是 hyper-g（a = 3）。没给误差时噪声未知，给了误差时按已知方差算，积分都是数值积分。多一个参数就要付代价，用光所有点的完美拟合不算证据。
- 幅度是 √(aₙ² + bₙ²)，第一个峰在 atan2(bₙ, aₙ)/n。
- 报告里的“可信度”是这个答案在上面这些组合里占的概率，各组合先验相等。

转 180°：电阻 V/I 的 n 次谐波，引线跟着电流一起转时，电流和引线方向同时变号，电压乘 (−1)^(n+1)。所以 1ω、3ω 数值相同（只可能 2、4、6 重），2ω 大小相同、符号相反（只可能 1、3 重）。这由张量的阶数决定，和晶体无关。

## 出处

- F. Liang, R. Paulo, G. Molina, M. A. Clyde, J. O. Berger, *Mixtures of g Priors for Bayesian Variable Selection*, J. Am. Stat. Assoc. 103, 410 (2008)，doi:10.1198/016214507000001337
- 幅度和峰位与 ShgPy 0.8.6 的傅里叶分量（github.com/bfichera/shgpy）在密集角度上一致，测试里有对照。

## 前提

- 表里每一组值是同一个量、同一个温度、电流、频率和谐波。
- 引线跟着电流转；磁场和磁化状态不变。
- 一个方向只有一个器件时，器件之间的差别和角度依赖分不开，报告会说。

## 我们自己的选择

- 只看 1、2、3、4、6 重：晶体允许的旋转。
- “结论”要求可信度至少 80%、除去自己的参数还有至少 3 个角度用来验证、角度走过四分之三个周期、7 个角度以上时不能只靠其中一个。这些界限由编出来的 1600 道考题定：没有一次错误结论。
- 重复值不一致时先让别的角度判断；判断不了就把每一种取舍都算一遍，取舍的次数从可信度里扣掉。没有点会被删。

## 不能回答的

晶体的点群、空间群、反演，信号的起因。曲线有这个对称，晶体可以没有。

## 例子

`example.csv` 是编的：0.002 + 0.0011 cos 2(θ − 5°) Ω，加 0.00005 Ω 的散布。答案应该是 2 重、幅度 0.0011、第一个峰在 5°。拟合给出的就是 a₂ = 0.0011 cos 10°、b₂ = 0.0011 sin 10° 附近的值。

## 写论文可以用

角度依赖用 1、2、3、4、6 重谐波的所有组合做线性回归，并用 hyper-g 先验下的贝叶斯因子比较 (Liang et al. 2008)；奇（偶）数次谐波在 θ 与 θ+180° 的值相同（反号），因此按同一方向处理。

The angular dependence was fitted by linear regression with all combinations of one-, two-, three-, four- and sixfold harmonics, and the models were compared by their Bayes factors under a hyper-g prior (Liang et al. 2008). Values of odd (even) harmonics at θ and θ + 180° are equal (opposite) by symmetry and were treated as one direction.
