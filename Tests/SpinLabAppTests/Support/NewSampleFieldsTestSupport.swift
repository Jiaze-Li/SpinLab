// Test-only shortcut for a form with one substrate. The app always asks for `makeDrafts`
// (unused-code rule 6a: code only tests call is not product code).
import Foundation
@testable import SpinLabApp

extension NewSampleFields {
    func makeDraft(sampleUID: String, choices: NativeSampleSubstrateChoices) -> Result<CreateNativeSampleDraft, CreateNativeSampleError> {
        makeDrafts(sampleUID: sampleUID, choices: choices).map { $0[0] }
    }
}
