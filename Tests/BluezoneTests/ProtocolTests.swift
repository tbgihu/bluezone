import Foundation
import Testing
@testable import BluezoneCore

@Suite struct ProtocolTests {
    static let requests: [Request] = [
        .status, .subscribe, .setPreset(.sustained), .setCurve(Curve([.init(60, 30), .init(90, 100)])),
        .setUpdates(.download), .update(.install), .setNotify(false), .acknowledge("cooling-1"), .resetBaseline,
        .delivered(["stall-2", "drift-3"]), .check,
    ]

    @Test(arguments: requests)
    func requestsRoundTrip(_ request: Request) {
        #expect(Wire.decode(Request.self, from: Wire.encode(request)) == request)
    }

    /// The wire format is flat and readable: an op and its fields.
    @Test func requestsAreFlat() throws {
        let data = Wire.encode(Request.setPreset(.everyday))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(object == ["op": "setPreset", "preset": "everyday"])
    }

    @Test(arguments: [#"{"op": "turbo"}"#, #"{"op": "setPreset"}"#, #"{"op": "setPreset", "preset": "max"}"#, "{}"])
    func unknownRequestsAreRefused(_ text: String) {
        #expect(Wire.decode(Request.self, from: Data(text.utf8)) == nil)
    }

    /// Reading needs only the pinned signature; every change also needs an administrator. Delivering
    /// notifications is the app's own bookkeeping, done for whoever is logged in.
    @Test func onlyChangesNeedAnAdministrator() {
        let mutating = Self.requests.filter(\.mutates)
        #expect(mutating.count == 8)
        #expect(!Request.status.mutates && !Request.subscribe.mutates && !Request.delivered([]).mutates)
    }

    @Test func statusRoundTrips() {
        var status = Status(.held(.fan, until: Date(timeIntervalSince1970: 1_800_000_000)))
        status.preset = .sustained
        status.temperature = 84.2
        status.fans = [FanStatus(actual: 3820, target: 3822, minimum: 1000, maximum: 4900)]
        status.findings = [Finding(kind: .cooling, since: Date(timeIntervalSince1970: 1_800_000_000), effect: 0.17)]
        status.update = UpdateStatus(state: .ready, commit: "abc123def456")
        status.check = CheckStatus(state: .failed, step: "Release", reason: "macOS didn’t take over.", report: "…",
                                   notice: "The fan check failed.")
        let reply = Reply(status: status)
        #expect(Wire.decode(Reply.self, from: Wire.encode(reply)) == reply)
        #expect(status.state == .held && status.reason == "fan")
        #expect(Wire.version == 1 && Wire.service == "io.github.tbgihu.bluezone.controller")
    }

    @Test func stateLines() {
        var status = Status(.held(.fan, until: nil))
        status.fans = [FanStatus(actual: nil, target: nil, minimum: 1000, maximum: 4900)]
        #expect(Format.state(status) == "macOS is controlling the fan: the fan didn’t follow the target.")
        status = Status(.controlling)
        status.fans = Array(repeating: FanStatus(actual: nil, target: nil, minimum: 1200, maximum: 5700), count: 2)
        #expect(Format.state(status) == "Bluezone is controlling the fans.")
        #expect(Format.state(Status(state: .unsupported, reason: "This Mac has no fan.")) == "This Mac has no fan.")
    }
}
