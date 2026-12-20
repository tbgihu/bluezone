import Foundation
import Testing
@testable import BluezoneCore

@Suite struct DiscoveryTests {
    @Test func aMacMini() throws {
        guard case .supported(let machine) = Discovery.discover(FakeSMC()) else { Issue.record("unsupported"); return }
        #expect(machine.fans == [Fan(index: 0, mode: "F0Md", minimum: 1000, maximum: 4900)])
        #expect(machine.control == .key("TCMz"))
        #expect(machine.ssd == .key("TH0x"))
        #expect(machine.power == "PSTR" && machine.die == "TPDX" && machine.reference == "TVA0")
    }

    @Test func twoFansWithTheLowercaseModeKey() throws {
        let smc = FakeSMC(fans: 2)
        for index in 0..<2 {
            smc.remove(.fan(index, "Md"))
            smc.set(.fan(index, "md"), byte: 0)
        }
        guard case .supported(let machine) = Discovery.discover(smc) else { Issue.record("unsupported"); return }
        #expect(machine.fans.map(\.mode) == ["F0md", "F1md"])
    }

    /// Without `TCMz`, the hottest plausible die sensor; a power-gated sensor's 0 °C never counts.
    @Test func fallsBackToTheHottestDieSensor() throws {
        let smc = FakeSMC(control: nil)
        smc.set("Tp01", 71)
        smc.set("Tg0A", 74.5)
        smc.set("Tp02", 0)
        guard case .supported(let machine) = Discovery.discover(smc) else { Issue.record("unsupported"); return }
        #expect(machine.control.read(smc) == 74.5)
    }

    @Test func noFan() {
        let smc = FakeSMC(fans: 0)
        #expect(Discovery.discover(smc) == .unsupported("This Mac has no fan."))
        smc.remove("FNum")
        #expect(Discovery.discover(smc) == .unsupported("This Mac has no fan Bluezone can find."))
    }

    /// A mode the firmware holds (3) needs an unlock Bluezone doesn't use.
    @Test func aFanTheFirmwareHolds() {
        #expect(Discovery.discover(FakeSMC(mode: 3)) == .unsupported("This Mac doesn’t let Bluezone control its fan."))
    }

    @Test func implausibleFans() {
        let smc = FakeSMC()
        smc.set("F0Mn", 4900)
        if case .supported = Discovery.discover(smc) { Issue.record("a fan whose minimum isn't below its maximum") }
        let noMode = FakeSMC()
        noMode.remove("F0Md")
        if case .supported = Discovery.discover(noMode) { Issue.record("a fan without a mode key") }
        let wrongType = FakeSMC()
        wrongType.set("F0Tg", byte: 1)
        if case .supported = Discovery.discover(wrongType) { Issue.record("a target of the wrong type") }
    }

    @Test func noTemperature() {
        #expect(Discovery.discover(FakeSMC(control: nil)) == .unsupported("This Mac has no die temperature Bluezone can read."))
    }

    /// Only fan mode and target keys can ever be written.
    @Test func onlyFanKeysAreWritable() {
        for key: SMCKey in ["F0Md", "F1md", "F3Tg"] { #expect(SMC.writable(key)) }
        for key: SMCKey in ["Ftst", "F0Mx", "F0Mn", "F0Ac", "FNum", "TCMz", "FS! ", "FaMd"] { #expect(!SMC.writable(key)) }
    }

    @Test func valueLayouts() {
        #expect(SMCValue.float([0x00, 0x60, 0x38, 0x45]) == 2950)
        #expect(SMCValue.bytes(2950) == [0x00, 0x60, 0x38, 0x45])
        #expect(SMCValue.unsigned([0x00, 0x00, 0x05, 0x59]) == 1369)
        #expect(SMCKey("TCMz").description == "TCMz" && SMCKey("TCMz").code == 0x5443_4d7a)
    }
}
