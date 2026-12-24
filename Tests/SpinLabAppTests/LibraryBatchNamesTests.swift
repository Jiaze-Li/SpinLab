import Testing
@testable import SpinLabApp

@Suite("Batch names in a Library batch ID")
struct LibraryBatchNamesTests {
    @Test("Each name between slashes counts; anything that is not letters then digits is left out", arguments: [
        ("PN110", ["PN110"]), ("PN110/SRO1", ["PN110", "SRO1"]), (" PN110 / SRO1 ", ["PN110", "SRO1"]),
        ("PN110//SRO1", ["PN110", "SRO1"]), ("PN110/???", ["PN110"]), ("PN11X9/S9", ["S9"]), ("PN@110/A_B1/S9", ["S9"])
    ])
    func namesInAnID(id: String, names: [String]) {
        #expect(LibraryBatchNames.names(of: id) == names)
    }

    @Test("An ID without such a name stays whole", arguments: ["PN", "110", "", "A_B1", "2026-08-01 film"])
    func wholeID(id: String) {
        #expect(LibraryBatchNames.names(of: id) == [id])
    }
}
