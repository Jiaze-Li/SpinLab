import Foundation

extension SpinLabAppState {

    func openArchivedRecordInWorkbench(_ recordID: UUID) {
        // The record ID travels inside the typed target, so a deferral behind
        // the unsaved-edit prompt still opens exactly this record afterwards.
        navigate(to: .workbenchArchivedRecord(id: recordID))
    }
}
