import Foundation
import SpinLabDomain

extension SpinLabAppState {

    func importFiles(from urls: [URL]) {
        inboxFacade.importFiles(from: urls)
    }

    func clearPendingImports() {
        inboxFacade.clearPendingImports()
    }

    func clearSelectedPendingImport() {
        inboxFacade.clearSelectedPendingImport()
    }

    func recomputeAllPendingParsedHints() {
        inboxFacade.recomputeAllPendingParsedHints()
    }
}
