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
        resetPersistenceOutcome()
        _titleTokens             = [:]
        tabs.clearAll()
        warningLog.clear()
        activePackID             = nil
        relatedChartsTask?.cancel()
        relatedChartsTask        = nil
        relatedChartsGrouped     = [:]
        temperatureDependenceDisplayState = DualAxisDisplayState()
        cachedSampleKeys         = []
        cachedConditionsBySampleKey = [:]
        cachedInputFiles         = []
        cachedRTFilePath         = nil
        clearScalingTarget()
        pendingSaveQuestion      = nil
        _targetInputFiles        = []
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
