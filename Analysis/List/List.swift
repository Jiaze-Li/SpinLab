// Made by analysis.py from the folders in Tools. Do not edit.
import AnalysisFramework
import AnalysisHeating
import AnalysisNoise
import AnalysisSymmetry

/// Every analysis there is.
public let analyses: [Analysis] = [
    AnalysisHeating.analysis.named("heating"),
    AnalysisNoise.analysis.named("noise"),
    AnalysisSymmetry.analysis.named("symmetry"),
]
