import AnalysisFramework
import Testing
@testable import AnalysisCompare

/// Made-up data whose comparison answers are known, and data that cannot be compared.
struct CompareTests {
    private static let head = "parameter_mJ,value_ohm,sample,by,substrate,harmonic,device,temperature_K,current_A,frequency_Hz\n"

    @Test func findsIncreasingTrendWithSlopeAndSpearman() throws {
        let csv = Self.head + """
        1.0,2.0,S1,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        2.0,4.0,S2,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        3.0,6.0,S3,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        """
        let outcome = try analysis.run(.init(csv: csv))
        #expect(outcome.refused.isEmpty)
        #expect(outcome.reports.count == 1)
        let report = try #require(outcome.reports.first)
        #expect(report.state == "compared")
        #expect(report.score == 1)
        let line = report.summary.joined(separator: "\n")
        #expect(line.contains("increasing"))
        #expect(line.contains("span Δ = 4"))
        #expect(line.contains("ρ = 1"))
        #expect(line.contains("slope = 2 ohm/mJ"))
    }

    @Test func findsDecreasingFlatAndNonMonotonicTrends() throws {
        let dec = try analysis.run(.init(csv: Self.head + """
        1.0,5.0,S1,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        2.0,3.0,S2,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        3.0,1.0,S3,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        """))
        #expect(dec.reports.first?.summary.first?.contains("decreasing") == true)
        #expect(dec.reports.first?.summary.first?.contains("ρ = -1") == true)

        let flat = try analysis.run(.init(csv: Self.head + """
        1.0,2.0,S1,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        2.0,2.0,S2,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        3.0,2.0,S3,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        """))
        #expect(flat.reports.first?.summary.first?.contains("flat") == true)

        let nonMono = try analysis.run(.init(csv: Self.head + """
        1.0,1.0,S1,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        2.0,4.0,S2,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        3.0,2.0,S3,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        """))
        #expect(nonMono.reports.first?.summary.first?.contains("non-monotonic") == true)
    }

    /// A line goes through any two points, and equal means leave nothing to explain: full marks there would rank the weakest comparisons first.
    @Test func givesNoScoreWhereALineCannotBeJudged() throws {
        func report(_ values: [(Double, Double)]) throws -> AnalysisReport {
            let rows = values.enumerated().map { "\($1.0),\($1.1),S\($0),frontEnergy,LSAT(001),3,0deg,30,0.001,100" }
            return try #require(try analysis.run(.init(csv: Self.head + rows.joined(separator: "\n"))).reports.first)
        }
        let two = try report([(1, 2), (2, 5)])
        #expect(two.score == nil && two.state == "compared")
        #expect(two.summary.first?.contains("increasing across 2 groups") == true && two.summary.first?.contains("slope = 3 ohm/mJ") == true)
        // Two groups stay two with repeats.
        #expect(try report([(1, 2), (1, 2.5), (2, 5), (2, 5.5)]).score == nil)
        // Equal means, exactly and but for the rounding of the computer: 0.1 + 0.2 is not 0.3.
        #expect(try report([(1, 2), (2, 2), (3, 2)]).score == nil)
        let equal = try report([(1, 0.15), (2, 0.1), (2, 0.2), (3, 0.15), (4, 0.3), (4, 0)])
        #expect(equal.score == nil && equal.summary.first?.contains("flat") == true && equal.summary.first?.contains("ρ") == false, "\(equal.summary)")
        #expect(try report([(1, 0), (2, 0), (3, 0)]).score == nil)
        // Three groups that differ have one, also a bad one.
        #expect(try report([(1, 2), (2, 4), (3, 6)]).score == 1)
        #expect(try report([(1, 1), (2, 4), (3, 1)]).score == 0)
    }

    @Test func handlesTiesInSpearmanRank() throws {
        let csv = Self.head + """
        1.0,2.0,S1,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        2.0,2.0,S2,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        3.0,4.0,S3,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        """
        let report = try #require(try analysis.run(.init(csv: csv)).reports.first)
        // ranks(x) = [1, 2, 3], ranks(y) = [1.5, 1.5, 3] -> cov = 1.5, var_x = 2, var_y = 1.5 -> rho = sqrt(3)/2 ≈ 0.866
        #expect(report.summary.first?.contains("ρ = 0.866") == true)
    }

    @Test func keepsRepeatsDetectsOverlapAndSignChange() throws {
        let csv = Self.head + """
        1.0,-2.0,S1,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        1.0,1.0,S1,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        2.0,0.5,S2,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        2.0,3.5,S2,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        """
        let report = try #require(try analysis.run(.init(csv: csv)).reports.first)
        let text = report.summary.joined(separator: "\n")
        #expect(text.contains("n=2"))
        #expect(text.contains("sign changes"))
        #expect(text.contains("ranges overlap"))
        #expect(text.contains("Repeated measurements"))
    }

    @Test func refusesSingleGroupSeries() throws {
        let csv = Self.head + """
        1.0,2.0,S1,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        1.0,2.5,S1,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        """
        let outcome = try analysis.run(.init(csv: csv))
        #expect(outcome.reports.isEmpty)
        #expect(outcome.refused.count == 1)
        #expect(outcome.refused[0].reason.contains("2"))
    }

    @Test func separatesSeriesByEachCondition() throws {
        let csv = Self.head + """
        1.0,2.0,S1,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        2.0,4.0,S2,frontEnergy,LSAT(001),3,0deg,30,0.001,100
        1.0,3.0,S3,frontEnergy,STO(111),3,0deg,30,0.001,100
        2.0,6.0,S4,frontEnergy,STO(111),3,0deg,30,0.001,100
        1.0,9.0,S5,frontEnergy,LSAT(001),1,0deg,30,0.001,100
        """
        let outcome = try analysis.run(.init(csv: csv))
        #expect(outcome.reports.count == 2)
        #expect(outcome.refused.count == 1)
        #expect(outcome.refused[0].conditions.contains("harmonic 1"))
    }

    @Test func rowOrderDoesNotChangeReport() throws {
        let rows = [
            "1.0,2.0,S1,frontEnergy,LSAT(001),3,0deg,30,0.001,100",
            "2.0,5.0,S2,frontEnergy,LSAT(001),3,0deg,30,0.001,100",
            "3.0,4.0,S3,frontEnergy,LSAT(001),3,0deg,30,0.001,100",
            "2.0,4.5,S2,frontEnergy,LSAT(001),3,0deg,30,0.001,100",
        ]
        let forward = try analysis.run(.init(csv: Self.head + rows.joined(separator: "\n") + "\n"))
        let backward = try analysis.run(.init(csv: Self.head + rows.reversed().joined(separator: "\n") + "\n"))
        #expect(forward == backward)
    }
}
