/// One Sample Registry row found for a file: the Library's Sample Registry produces it, and the
/// Rules' workflow metadata extensions read it to pre-fill an import confirmation.
package struct SampleRegistryLookupResult {
    package let sampleID: String
    package let prefix: String
    package let sheetName: String
    package let metadata: [String: String]

    package init(sampleID: String, prefix: String, sheetName: String, metadata: [String: String]) {
        self.sampleID = sampleID
        self.prefix = prefix
        self.sheetName = sheetName
        self.metadata = metadata
    }
}
