import Foundation
import Testing
@testable import SpinLabApp

@Suite("Growth rules: one effective alias authority (phase A: AC11 underlying, §5.1)")
struct GrowthRulesAuthorityTests {
    private func increment(_ aliases: [GrowthRulesIncrement.Alias] = [], types: [GrowthTypeConfig] = []) -> GrowthRulesIncrement {
        GrowthRulesIncrement(aliases: aliases, types: types)
    }

    @Test("Effective aliases = built-in defaults + user increment, computed at read time")
    func effectiveIsComputed() throws {
        let builtin = GrowthRules.builtin
        #expect(builtin.resolve(header: "氧压", growthTypeID: GrowthTypeID.pld) == .tag("oxygenPressure"))
        #expect(builtin.resolve(header: "Oxygen  Pressure", growthTypeID: GrowthTypeID.pld) == .tag("oxygenPressure"))
        #expect(builtin.resolve(header: "oxygenPressure", growthTypeID: GrowthTypeID.sputtering) == .tag("oxygenPressure"))
        #expect(builtin.resolve(header: "O2压强", growthTypeID: GrowthTypeID.pld) == nil)

        let rules = try GrowthRules.make(increment: increment([.init(header: "O2压强", growthType: nil, target: "oxygenPressure")]))
        #expect(rules.resolve(header: "O2压强", growthTypeID: GrowthTypeID.pld) == .tag("oxygenPressure"))
        #expect(rules.resolve(header: "氧压", growthTypeID: GrowthTypeID.pld) == .tag("oxygenPressure"), "built-in still effective, never copied into the user increment")
        #expect(rules.version != builtin.version)
    }

    @Test("A built-in alias is scoped by process: 厚度 is PLD growth pulses only")
    func contextScopedAlias() {
        #expect(GrowthRules.builtin.resolve(header: "厚度", growthTypeID: GrowthTypeID.pld) == .tag("growthPulseCount"))
        #expect(GrowthRules.builtin.resolve(header: "厚度", growthTypeID: GrowthTypeID.sputtering) == nil)
    }

    @Test("The same header mapped to two different Tags is rejected, wherever the second mapping comes from")
    func conflictsAreRejected() {
        // against a built-in mapping, same context
        #expect(throws: GrowthRulesError.self) {
            try GrowthRules.make(increment: increment([.init(header: "厚度", growthType: GrowthTypeID.pld, target: "prePulseCount")]))
        }
        // against a built-in mapping, user alias for all types vs built-in PLD alias
        #expect(throws: GrowthRulesError.self) {
            try GrowthRules.make(increment: increment([.init(header: "氧压", growthType: nil, target: "workingPressure")]))
        }
        // two user aliases disagreeing
        #expect(throws: GrowthRulesError.self) {
            try GrowthRules.make(increment: increment([
                .init(header: "压强", growthType: nil, target: "oxygenPressure"),
                .init(header: " 压强 ", growthType: nil, target: "workingPressure")
            ]))
        }
        // restating a built-in mapping identically is harmless
        #expect(throws: Never.self) {
            try GrowthRules.make(increment: increment([.init(header: "氧压", growthType: nil, target: "oxygenPressure")]))
        }
    }

    @Test("Unknown Tags, unknown Growth Types, invalid defaults and broken required lists never take effect")
    func invalidRulesAreRejectedWhole() {
        #expect(throws: GrowthRulesError.unknownAliasTarget(header: "x", target: "madeUpTag")) {
            try GrowthRules.make(increment: increment([.init(header: "x", growthType: nil, target: "madeUpTag")]))
        }
        #expect(throws: GrowthRulesError.unknownGrowthType("mbe")) {
            try GrowthRules.make(increment: increment([.init(header: "x", growthType: "mbe", target: "material")]))
        }
        #expect(throws: GrowthRulesError.unknownTag("madeUpTag")) {
            try GrowthRules.make(increment: increment(types: [GrowthTypeConfig(id: "mbe", label: "MBE", tagIDs: ["material", "madeUpTag"])]))
        }
        #expect(throws: GrowthRulesError.defaultNotValid(typeID: "mbe", tagID: "growthPulseCount")) {
            try GrowthRules.make(increment: increment(types: [
                GrowthTypeConfig(id: "mbe", label: "MBE", tagIDs: ["growthPulseCount"], defaults: ["growthPulseCount": .text("many")])
            ]))
        }
        #expect(throws: GrowthRulesError.requiredNotInType(typeID: "mbe", tagID: "lab")) {
            try GrowthRules.make(increment: increment(types: [GrowthTypeConfig(id: "mbe", label: "MBE", tagIDs: ["material"], requiredTagIDs: ["lab"])]))
        }
        #expect(throws: GrowthRulesError.emptyHeader) {
            try GrowthRules.make(increment: increment([.init(header: " : ", growthType: nil, target: "material")]))
        }
    }

    @Test("A new Growth Type can compose existing Tags without defining any new Tag")
    func newTypeComposesExistingTags() throws {
        let rules = try GrowthRules.make(increment: increment(types: [
            GrowthTypeConfig(id: "mbe", label: "MBE", tagIDs: ["material", "growthTemperature", "growthDate"], requiredTagIDs: ["material"])
        ]))
        let result = GrowthNormalizer.normalize(
            fields: [GrowthRawField("material", "SRO"), GrowthRawField("growthTemperature", "650 ℃")],
            growthTypeID: "mbe", origin: .interactive, rules: rules, enforceRequired: true)
        #expect(result.isValid && result.parameters["growthTemperature"] == .double(650))
    }

    @Test("The rules file version decides whether Growth rules exist: a version-1 file contributes nothing")
    func rulesFileVersionGate() throws {
        let aliases = #"{"aliases":[{"header":"O2压强","target":"oxygenPressure"}]}"#
        let v1 = Data(#"{"version":1,"growthRules":\#(aliases)}"#.utf8)
        let v2 = Data(#"{"version":2,"growthRules":\#(aliases)}"#.utf8)
        #expect(try GrowthRules.load(rulesFileData: nil).version == GrowthRules.builtin.version)
        #expect(try GrowthRules.load(rulesFileData: v1).resolve(header: "O2压强", growthTypeID: GrowthTypeID.pld) == nil)
        #expect(try GrowthRules.load(rulesFileData: v2).resolve(header: "O2压强", growthTypeID: GrowthTypeID.pld) == .tag("oxygenPressure"))
        let bad = Data(#"{"version":2,"growthRules":{"aliases":[{"header":"x","target":"nope"}]}}"#.utf8)
        #expect(throws: GrowthRulesError.self) { try GrowthRules.load(rulesFileData: bad) }
    }

    @Test("Registry energy and pulse semantics are the ones the normaliser uses (no second parser)")
    func existingMappersAreReused() {
        let pulse = RegistryGrowthPulseMapper.parseDetailed("1000/3000")
        #expect(pulse?.pulse == .init(preCount: 1000, preHz: 2, growthCount: 3000, growthHz: 2))
        #expect(pulse?.preHzOmitted == true && pulse?.growthHzOmitted == true)
        #expect(RegistryGrowthPulseMapper.parseDetailed("1000 (2Hz)/3000 (5Hz)")?.preHzOmitted == false)
        #expect(RegistryGrowthPulseMapper.defaultHz == 2)
    }

    @Test("A user alias cannot repoint a Tag's own ID or label; the dictionary stays the authority")
    func aliasCannotRepointCanonicalTag() {
        #expect(throws: GrowthRulesError.self) {
            try GrowthRules.make(increment: increment([.init(header: "growthTemperature", growthType: nil, target: "oxygenPressure")]))
        }
        #expect(throws: GrowthRulesError.self) {
            try GrowthRules.make(increment: increment([.init(header: "Growth Temperature", growthType: GrowthTypeID.pld, target: "@energy")]))
        }
        #expect(GrowthRules.builtin.resolve(header: "growthTemperature", growthTypeID: GrowthTypeID.pld) == .tag("growthTemperature"))
    }

    @Test("Rules Book defaults obey the same range, whole-number and date rules as typed input")
    func defaultsUseTheSameContract() {
        func config(_ tag: String, _ value: GrowthValue) -> GrowthTypeConfig {
            GrowthTypeConfig(id: "custom", label: "Custom", tagIDs: [tag], defaults: [tag: value])
        }
        let bad: [(String, GrowthValue)] = [
            ("growthPulseFrequency", .double(0)), ("oxygenPressure", .double(-1)), ("growthTemperature", .double(-300)),
            ("growthPulseCount", .double(2.5)), ("growthPulseCount", .integer(-1)), ("growthTemperature", .double(.infinity)),
            (GrowthTagDictionary.growthDateTagID, .text("2026-02-30")), (GrowthTagDictionary.growthDateTagID, .text("6/1"))
        ]
        for (tag, value) in bad {
            #expect(throws: GrowthRulesError.self, "\(tag)=\(value)") { try GrowthRules.make(increment: increment(types: [config(tag, value)])) }
        }
        #expect(throws: Never.self) {
            try GrowthRules.make(increment: increment(types: [config("growthPulseFrequency", .double(2)), config("growthPulseCount", .integer(100))]))
        }
    }
}

@MainActor
@Suite("Growth rules file version gate for the launcher", .serialized, .rulesGlobalState)
struct GrowthRulesBootstrapperGateTests {
    @Test("A rules file at the Growth version is never backfilled or backed up; a version-1 file keeps today's seeding")
    func launcherFollowsFileVersion() throws {
        try withTempRulesBook(prefix: "SL-growth-gate-v2") { paths, _ in
            let v2 = Data(#"{"version":2,"registry":{"numericKeyAliases":{}},"growthRules":{"aliases":[{"header":"O2压强","target":"oxygenPressure"}]}}"#.utf8)
            try v2.write(to: paths.libraryImportRulesURL)
            RulesBootstrapper.seedLibraryImportRulesIfNeeded(paths: paths)
            #expect(try Data(contentsOf: paths.libraryImportRulesURL) == v2)
            let backups = try FileManager.default.contentsOfDirectory(atPath: paths.configDirectoryURL.path).filter { $0.hasPrefix("library_import_rules_backup_") }
            #expect(backups.isEmpty)
            #expect(try GrowthRules.load(rulesFileData: v2).resolve(header: "O2压强", growthTypeID: GrowthTypeID.pld) == .tag("oxygenPressure"))
        }
        try withTempRulesBook(prefix: "SL-growth-gate-v1") { paths, _ in
            let v1 = Data(#"{"version":1,"registry":{"numericKeyAliases":{}}}"#.utf8)
            try v1.write(to: paths.libraryImportRulesURL)
            RulesBootstrapper.seedLibraryImportRulesIfNeeded(paths: paths)
            #expect(try Data(contentsOf: paths.libraryImportRulesURL) != v1, "V1 files are still completed by the launcher")
        }
    }
}
