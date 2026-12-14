import Foundation
import Testing
@testable import BluezoneCore

@Suite struct ConfigTests {
    /// A fresh install: macOS keeps the fans until a preset is chosen.
    @Test func defaultsLeaveMacOSInControl() {
        let config = Config()
        #expect(config.preset == .off)
        #expect(config.curve == nil)
        #expect(config.updates == .automatic)
        #expect(config.notify)
        #expect(config.problem == nil)
    }

    @Test func roundTrips() throws {
        var config = Config()
        config.preset = .custom
        config.custom = Curve([.init(50, 30), .init(90, 100)])
        config.updates = .manual
        config.notify = false
        let data = config.encoded()
        #expect(try Config.load(data) == config)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["version"] as? Int == 1)
        #expect(object["preset"] as? String == "custom")
    }

    /// A curve saved with points under the limit is shown, and edited, as it runs.
    @Test func aCurveUnderTheLimitIsLiftedOntoIt() throws {
        let config = try Config.load(Data(#"{"version": 1, "preset": "custom", "custom": [[50, 0], [90, 30], [110, 100]]}"#.utf8))
        #expect(config.custom == Curve([.init(50, 20), .init(90, 53), .init(110, 100)]))
        // Not a way past the checks: a curve that falls is still refused.
        #expect(throws: (any Error).self) { try Config.load(Data(#"{"version": 1, "preset": "custom", "custom": [[50, 10], [60, 5]]}"#.utf8)) }
    }

    /// What the controller saved before the tuning was the code's alone, its values at the time among it: the choices
    /// are kept, the tuning is today's, and the next save holds no more than the choices.
    @Test func anEarlierFilesTuningIsIgnored() throws {
        let old = """
            {"custom": [[60, 27], [75, 37], [80, 53], [85, 70], [88, 100]], "hysteresis": 4, "notify": false, "preset": "custom",
             "rampDown": 0.8, "rampUp": 16, "ssdCurve": [[50, 27], [60, 100]], "updates": "download", "version": 1}
            """
        let config = try Config.load(Data(old.utf8))
        #expect(config.preset == .custom && config.updates == .download && !config.notify)
        let custom = try #require(config.custom)
        #expect(custom == Curve([.init(60, 27), .init(75, 37), .init(80, 53), .init(85, 70), .init(88, 100)]))
        // A cool SSD asks for 20 % now, not that file's 27 %: the quietest curve gets there.
        var controller = Controller(curve: ControllerTests.quietest, fans: [ControllerTests.fan], start: [1000])
        _ = controller.step(temperature: 50, ssd: 45, dt: 1)
        #expect(controller.wants == [1000])
        let saved = try #require(try JSONSerialization.jsonObject(with: config.encoded()) as? [String: Any])
        #expect(Set(saved.keys) == ["version", "preset", "custom", "updates", "notify"])
    }

    /// Version 1 changes in place until the first release: a field added later is optional, so a file written
    /// before it still reads, with the field's default.
    @Test func fieldsMissingFromAnOlderVersion1FileTakeTheirDefaults() throws {
        let config = try Config.load(Data(#"{"version": 1, "preset": "everyday", "updates": "download"}"#.utf8))
        #expect(config.preset == .everyday)
        #expect(config.updates == .download)
        #expect(config.notify)
    }

    /// A file from a newer Bluezone is refused as such, so the controller leaves it alone.
    @Test func newerVersionsAreRefused() {
        #expect(throws: Config.LoadError.newer(2)) {
            try Config.load(Data(#"{"version": 2, "preset": "off", "somethingNew": true}"#.utf8))
        }
    }

    @Test(arguments: [
        "",
        "[]",
        #"{"preset": "off"}"#,
        #"{"version": 0, "preset": "off"}"#,
        #"{"version": 1}"#,
        #"{"version": 1, "preset": "turbo"}"#,
        #"{"version": 1, "preset": "custom"}"#,
        #"{"version": 1, "preset": "custom", "custom": [[60, 50], [70, 40]]}"#,
        #"{"version": 1, "preset": "off", "updates": "sometimes"}"#,
    ])
    func invalidFilesAreRefused(_ text: String) {
        #expect(throws: Config.LoadError.self) { try Config.load(Data(text.utf8)) }
    }

    @Test func theCurveInEffect() {
        var config = Config()
        config.custom = Curve([.init(50, 30), .init(90, 100)])
        #expect(config.curve == nil)
        config.preset = .everyday
        #expect(config.curve == Preset.everyday.curve)
        config.preset = .custom
        #expect(config.curve == config.custom)
    }
}
