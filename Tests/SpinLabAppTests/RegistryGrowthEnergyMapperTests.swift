import Testing
@testable import SpinLabApp

/// The energy forms found in the real workbook; `GrowthNormalizer` reads energy text through this parser.
@Suite("Registry energy text")
struct RegistryGrowthEnergyMapperTests {
    @Test("Bare primary-only Registry form")
    func parsesBarePrimary() {
        let c = RegistryGrowthEnergyMapper.parseRegistry("160mJ")
        #expect(c == .init(primary: 160, voltage: nil, output: nil))
    }

    @Test("Primary + voltage, no laser reading")
    func parsesPrimaryAndVoltage() {
        let c = RegistryGrowthEnergyMapper.parseRegistry("110mJ (20.2kV) ")
        #expect(c == .init(primary: 110, voltage: 20.2, output: nil))
    }

    @Test("Full canonical triple")
    func parsesFullTriple() {
        let c = RegistryGrowthEnergyMapper.parseRegistry("镜前100mJ，激光238 mJ (24kV)")
        #expect(c == .init(primary: 100, voltage: 24, output: 238))
    }

    @Test("衰减镜-labeled primary (attenuator stands in for mirror-front)")
    func parsesAttenuatorLabeledPrimary() {
        let c = RegistryGrowthEnergyMapper.parseRegistry("衰减镜220mJ (25.1kV)")
        #expect(c == .init(primary: 220, voltage: 25.1, output: nil))
    }

    @Test("Bare 衰减镜 flag (no number) between primary and laser is ignored, not a 4th component")
    func parsesBareAttenuatorFlag() {
        let c = RegistryGrowthEnergyMapper.parseRegistry("镜前48mJ，衰减镜，激光197 mJ (21.8kV)")
        #expect(c == .init(primary: 48, voltage: 21.8, output: 197))
    }

    @Test("Laser number without its own mJ unit")
    func parsesLaserNumberWithoutUnit() {
        let c = RegistryGrowthEnergyMapper.parseRegistry("镜前45mJ，激光90 (20.1kV)")
        #expect(c == .init(primary: 45, voltage: 20.1, output: 90))
    }

    @Test("Decorative trailing remark text does not block parsing")
    func parsesWithTrailingRemark() {
        let c = RegistryGrowthEnergyMapper.parseRegistry("镜前68mJ，激光150mJ，无衰减，")
        #expect(c == .init(primary: 68, voltage: nil, output: 150))
    }

    @Test("Two independent unattributed numbers fail closed, never guessed")
    func parsesTwoIndependentNumbersAsUnparseable() {
        #expect(RegistryGrowthEnergyMapper.parseRegistry("衰减镜220mJ (25.1kV) 镜前57mJ") == nil)
    }
}
