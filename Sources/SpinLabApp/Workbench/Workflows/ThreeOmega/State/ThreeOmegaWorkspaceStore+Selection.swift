import Foundation

/// Clears the 3ω plots, results and RT search.
@MainActor
extension ThreeOmegaWorkspaceStore {
    // MARK: - Clear

    func clearPlot() {
        analysisTask?.cancel()
        scalingTask?.cancel()
        scalingTask = nil
        endStandardRun()
        ingestionResult          = nil
        scalingResult            = nil
        transportDerivedStatus    = .idle
        isRefreshingTransportDerivedPlots = false
        currentRunTrace          = nil
        isAnalyzing              = false
        analysisMessage          = nil
        saveMessage              = nil
        _titleTokens             = [:]
        tabs.clearAll()
        warningLog.clear()
        activePackID             = nil
        temperatureDependenceDisplayState = DualAxisDisplayState()
        cachedSampleKeys         = []
        cachedConditionsBySampleKey = [:]
        cachedInputFiles         = []
        cachedRTFilePath         = nil
    }

    func clearResults() {
        cachedSearchResults        = []
        cachedSampleNumericDisplay = [:]
        rtQuery                    = ""
        persistRTQuery()
        rtSearchResults            = []
        rtSearchMessage            = nil
        isRTSearching              = false
        showRTPopover              = false
        selectedRTHit              = nil
    }
}
