// Made by analysis.py from the folders in Tools. Do not edit.
import AnalysisFramework
import AnalysisBackground
import AnalysisHeating
import AnalysisMixing
import AnalysisNoise
import AnalysisSymmetry

/// Every analysis there is.
public let analyses: [Analysis] = [
    AnalysisBackground.analysis.named("background"),
    AnalysisHeating.analysis.named("heating"),
    AnalysisMixing.analysis.named("mixing"),
    AnalysisNoise.analysis.named("noise"),
    AnalysisSymmetry.analysis.named("symmetry"),
]
