import AnalysisFramework

/// The report in plain Chinese. The sentences say no more than the report does, so they can be passed on word for word.
enum SymmetryWording {
    static func lines(_ report: SymmetryReport) -> [String] {
        var lines = [answer(report)]
        for part in report.components {
            var line = "\(part.fold) 重成分：幅度\(part.peakDeg == nil ? "至少 " : " ")\(number(part.amplitude))"
            if let error = part.amplitudeError { line += " ± \(number(error))" }
            line += part.peakDeg.map { "，第一个峰在 \(number($0))°" + (part.peakErrorDeg.map { " ± \(number($0))°" } ?? "") } ?? "，这些角度定不出峰的位置"
            lines.append(line)
        }
        lines.append(rule(report))
        lines += opposites(report)
        lines += devices(report)
        if let mirror = report.mirror { lines.append("对折轴：" + axes(mirror)) }
        lines += standing(report)
        lines += besides(report)
        lines += doubts(report)
        lines += basis(report)
        let next = report.nextAngles
        if !next.repeated.isEmpty { lines.append("重复测量能定下来的：\(degrees(next.repeated))") }
        if !next.new.isEmpty {
            let side = report.input.halfTurn == nil ? "" : "（转 180° 的位置是同一个方向）"
            lines.append((next.errorsFirst == true ? "30° 一格的方向都测过了。能分清的是每个方向的重复误差，其次是这些角度：" : "能分清的角度：") + degrees(next.new) + side)
        }
        return lines
    }

    /// Which rule for half a turn was used, with the condition it stands on.
    private static func rule(_ report: SymmetryReport) -> String {
        let condition = "这条规则来自谐波次数（奇数次相同，偶数次相反）或表里写的 half_turn，不是从数据看出来的；前提是引线跟着电流一起转，磁场和磁化状态不变"
        return switch report.input.halfTurn {
        case .same: "角度规则：θ 和 θ+180° 是同一个测量，数值相同，所以 1、3 重不可能，2 重是必然有的、不说明晶体有 2 重轴。\(condition)"
        case .opposite: "角度规则：θ 和 θ+180° 的值大小相同、符号相反，所以 2、4、6 重不可能。\(condition)，而且电流的正负方向没有接反"
        case nil: "角度规则：没有声明，θ 和 θ+180° 当作两个方向。转 180° 如果有规律，声明后重算，答案会不同"
        }
    }

    private static func opposites(_ report: SymmetryReport) -> [String] {
        guard let pairs = report.opposites else { return [] }
        let wrong = pairs.filter { !$0.agree }
        guard !wrong.isEmpty else { return ["检查：转 180° 的 \(pairs.count) 对都和规则一致"] }
        let found = wrong.map { "\(number($0.angleDeg))° 是 \(number($0.value))，\(number($0.oppositeDeg))° 是 \(number($0.oppositeValue))" }.joined(separator: "；")
        let expected = report.input.halfTurn == .same ? "相同" : "大小相同、符号相反"
        return ["检查没通过：\(found)，按规则应该\(expected)。这不是角度依赖，可能是接线、样品装歪，或者两个器件本来就不同"]
    }

    private static func devices(_ report: SymmetryReport) -> [String] {
        guard let devices = report.devices else { return [] }
        guard let difference = devices.largestDifference, let at = devices.atDeg else {
            return ["器件：每个方向只有一个器件，分不开这是角度造成的，还是器件本身的差别。能分开的是同一方向的第二个器件" + (report.input.halfTurn == nil ? "" : "（转 180° 的也算）")]
        }
        var line = "器件：同一方向的不同器件最多相差 \(number(difference))（\(number(at))°），各方向之间最多相差 \(number(devices.betweenDirections))"
        if difference >= 0.5 * devices.betweenDirections { line += "。器件差别这么大，还说明不了有角度依赖" }
        if !devices.single.isEmpty { line += "。只有一个器件的方向：\(degrees(devices.single))" }
        return [line]
    }

    private static func answer(_ report: SymmetryReport) -> String {
        let parts = report.components.map { "\($0.fold) 重" }.joined(separator: "和 ")
        let what: String
        switch report.kind {
        case .fold where report.components.count > 1: what = "\(report.fold ?? 0) 重（由 \(parts)成分组成）"
        case .fold: what = report.fold == 1 ? "1 重（转一整圈才重复）" : "\(report.fold ?? 0) 重"
        case .mainly:
            let others = report.components.filter { $0.fold != report.fold }.map { "\($0.fold) 重" }.joined(separator: "、")
            what = "以 \(report.fold ?? 0) 重为主，" + (others.isEmpty ? "很可能还有别的成分，但还定不下来是几重" : "另有 \(others)成分，严格说不完全对称")
        case .mixed: what = "\(parts)混在一起，没有单一的旋转对称"
        case .flat:
            let limit = (report.hiddenAmplitude ?? 0) / max(abs(report.mean), .leastNormalMagnitude) * 100
            what = "没有角度依赖（就算有，幅度也不超过平均值的 \(number(limit))%）"
        case nil: what = ""
        }
        let confidence = "可信度 \(number(report.support * 100))%"
        switch report.state {
        case .conclusion: return report.kind == .flat ? "结论：\(what)" : "结论：\(what)，\(confidence)"
        case .leaning: return "判断不了：最像 \(what)，\(confidence)，还不能当结论。\(why(report))"
        case .candidate: return "候选：\(what)，\(confidence)。排除一些测量点才成立，不能当结论"
        case .cannotJudge: return "判断不了。\(why(report))"
        }
    }

    private static func why(_ report: SymmetryReport) -> String {
        switch report.reason {
        case .tooFewAngles: "只有 \(report.angles) 个\(report.input.halfTurn == nil ? "角度" : "方向")，不够用来验证"
        case .arcTooShort: "测到的角度范围太窄，没有走完一个周期"
        case .restsOnOneAngle: "去掉其中一个角度，结论就不成立"
        case .flatButNotVisible: "测到的角度上看不出变化，但有的重数在这些角度本来就看不见"
        case .notSeparated: "几种可能都说得通，现有的点分不开"
        case .repeatsDisagree: report.input.halfTurn == nil ? "同一角度重复测的值不一致，选哪个会改变答案" : "同一方向的值不一致（包括转 180° 的），选哪个会改变答案"
        case .withinNoise: "数值和 0 分不开，看不出信号"
        case nil: ""
        }
    }

    private static func axes(_ mirror: SymmetryAxes.Mirror) -> String {
        switch mirror.state {
        case .alwaysThere: "\(degrees(mirror.axesDeg))（只有一种重数时必然有，不能说明有 mirror）"
        case .shared: "\(degrees(mirror.axesDeg))（几种重数共用，是曲线对折对称的证据，还不等于晶体有 mirror）"
        case .none: "没有（几种重数的轴对不上）"
        case .cannotJudge: "这些角度定不出来"
        }
    }

    private static func standing(_ report: SymmetryReport) -> [String] {
        func list(_ wanted: SymmetryReport.Fold.Standing) -> String {
            report.folds.filter { $0.standing == wanted }.map { String($0.fold) }.joined(separator: "、")
        }
        var lines: [String] = []
        let open = report.folds.filter { $0.standing == .open && $0.support >= 0.05 && !($0.fold == report.fold && report.state != .cannotJudge) }
        if report.state != .conclusion, !open.isEmpty || report.noDependence >= 0.05 {
            let words = open.map { "\($0.fold) 重（\(number($0.support * 100))%）" } + (report.noDependence >= 0.05 ? ["没有角度依赖（\(number(report.noDependence * 100))%）"] : [])
            lines.append("还说得通的：" + words.joined(separator: "、"))
        }
        if report.kind != .flat, !list(.ruledOut).isEmpty { lines.append("单独说不通的：\(list(.ruledOut)) 重") }
        if !list(.notVisible).isEmpty { lines.append("这些角度看不见的：\(list(.notVisible)) 重") }
        if report.kind == .flat {
            let partly = report.folds.filter(\.partlyVisible).map { String($0.fold) }.joined(separator: "、")
            if !partly.isEmpty { lines.append("例外：\(partly) 重如果峰正好落在测量角度的正中间，这些角度看不出来") }
        }
        return lines
    }

    /// What a conclusion leaves open beside the parts it names: another one that breaks the rotation, and how large it may be.
    private static func besides(_ report: SymmetryReport) -> [String] {
        func share(_ part: SymmetryReport.Hidden) -> String { "最大可到主成分的 \(number((part.atMost * 100).rounded(.up)))%" }
        let hidden = report.mayHide ?? []
        let likely = hidden.filter { $0.probability >= 0.2 }
        if !likely.isEmpty {
            return ["可能还有的成分：" + likely.map { "\($0.fold) 重（\(number($0.probability * 100))%，\(share($0))）" }.joined(separator: "、")]
        }
        guard let largest = hidden.max(by: { $0.atMost < $1.atMost }) else { return [] }
        return ["没有看到更多的成分，但还不能排除：\(largest.fold) 重，\(share(largest))"]
    }

    private static func doubts(_ report: SymmetryReport) -> [String] {
        report.suspects.map { point in
            let value = "\(number(point.angleDeg))° 的 \(number(point.value))"
            let whose = point.device.map { "（器件 \($0)）" } ?? ""
            let expected = "其他角度预测 \(number(point.expected ?? 0)) ± \(number(point.tolerance ?? 0))"
            return switch point.reason {
            case .otherAnglesExpectAnotherValue: "疑似误测量：\(value)\(whose)。\(expected)，而同一方向的另一个值对得上。没有删除，只是没用它"
            case .notChosen: "这个答案没有用：\(value)\(whose)。其他角度不够判断谁对谁错，所以只是候选"
            case .farFromTheOtherAngles: "可疑：\(value)\(whose)。\(expected)。同一器件的重复测量能定下来"
            }
        }
    }

    private static func basis(_ report: SymmetryReport) -> [String] {
        let what = report.input.halfTurn == nil ? "角度" : "方向"
        var line = "依据：\(report.angles) 个\(what)，\(report.values) 个值"
        if let spare = report.spareAngles { line += "，其中 \(max(spare, 0)) 个\(what)用来验证" }
        line += report.errorsGiven ? "，用了给出的误差" : "，没有给误差"
        if report.restsOnErrors == true { line += "；这个结论靠误差成立，不用误差就还判断不了，只有误差是测出来的才算数" }
        if report.choices > 1 { line += "；试了 \(report.choices) 种取舍，可信度已经扣掉" }
        guard let times = report.errorsTooSmallBy else { return [line] }
        return [line, "给出的误差偏小：点的散布是它的 \(number(times)) 倍，已按实际散布计算"]
    }

    private static func degrees(_ angles: [Double]) -> String { angles.map { "\(number($0))°" }.joined(separator: "、") }

    private static func number(_ value: Double) -> String { significant(value) }
}
