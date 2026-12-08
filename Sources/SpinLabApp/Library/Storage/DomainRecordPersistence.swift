import Foundation
import SpinLabDomain

/// Where the domain repositories load and save pending imports, archived records and projects.
/// App's `SpinLabPersistence` refines it with the interaction snapshot.
protocol DomainRecordPersistence {
    func loadPendingImports() -> [SpinLabDomain.PendingImport]
    func savePendingImports(_ imports: [SpinLabDomain.PendingImport])
    func loadArchivedRecords() -> [SpinLabDomain.ArchivedRecord]
    func saveArchivedRecords(_ records: [SpinLabDomain.ArchivedRecord])
    func loadProjects() -> [SpinLabDomain.Project]
    func saveProjects(_ projects: [SpinLabDomain.Project])
}
