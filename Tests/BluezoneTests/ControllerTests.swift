import Foundation
import Testing
@testable import BluezoneCore

/// A Mac's thermal behaviour, simply: the die heads for room + power x thermal resistance with time constant `tau`,
/// the resistance falls as the fan speeds up, and the fan reaches a new target with a 1.5 s time constant (about
/// 4 s to settle). The sensor reads the die with noise and single-sample spikes.
struct Plant {
    var tau: Double
    var power: Double
    /// Scales how much the resistance depends on fan speed: the loop's gain.
    var gain: Double
    var room = 22.0
    var temperature = 95.0
    var fan = 2950.0

    func resistance(_ rpm: Double) -> Double { 0.9 + gain * pow(1000 / rpm, 0.7) }

    mutating func step(command: Double) {
        temperature += (room + power * resistance(fan) - temperature) / tau
        fan += (command - fan) * (1 - exp(-1 / 1.5))
    }
}

/// A deterministic random sequence for the simulations.
struct Random {
    var state: UInt64

    mutating func uniform() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 11) / Double(1 << 53)
    }

    mutating func normal() -> Double {
        sqrt(-2 * log(max(uniform(), 1e-12))) * cos(2 * .pi * uniform())
    }
}

@Suite struct ControllerTests {
    static let fan = Fan(index: 0, mode: "F0Md", minimum: 1000, maximum: 4900)

    /// Runs the loop on `plant` for `seconds`; returns the plant temperature's and the command's ranges over the
    /// last half hour.
    static func run(_ curve: Curve, _ plant: inout Plant, seconds: Int = 7200, noise: Double = 0, spikes: Double = 0,
                    seed: UInt64 = 1) -> (temperature: ClosedRange<Double>, command: ClosedRange<Double>) {
        var random = Random(state: seed)
        var filter = TemperatureFilter()
        var controller = Controller(curve: curve, fans: [fan], start: [plant.fan])
        var temperatures: [Double] = [], commands: [Double] = []
        for second in 0..<seconds {
            var raw = plant.temperature + noise * random.normal()
            if random.uniform() < spikes { raw += 14 }
            filter.add(raw, dt: 1)
            let command = controller.step(temperature: filter.value!, ssd: nil, dt: 1)[0]
            plant.step(command: command)
            if second >= seconds - 1800 {
                temperatures.append(plant.temperature)
                commands.append(command)
            }
        }
        return (temperatures.min()!...temperatures.max()!, commands.min()!...commands.max()!)
    }

    /// As quiet as a curve can ask for: only the limit speeds the fan up.
    static let quietest = Curve([.init(30, 0), .init(110, 0)])
    static let steepest = Curve([.init(60, 27), .init(80, 27), .init(80 + 73 / Curve.steepest, 100)])

    /// Settles without hunting: under 1 °C peak to peak after settling, for heatsinks of 20 to 300 s, loads from idle
    /// to beyond what the fan can hold, loop gains of 0.5 to 2 times a Mac mini's, and every curve from the
    /// built-in ones to the steepest allowed, and the limit alone.
    @Test(arguments: [Preset.sustained.curve!, Preset.everyday.curve!, steepest, quietest])
    func settlesWithoutHunting(_ curve: Curve) {
        for tau in [20.0, 60, 120, 300] {
            for power in [5.0, 15, 25, 40, 60] {
                for gain in [0.8, 1.6, 3.2] {
                    var plant = Plant(tau: tau, power: power, gain: gain)
                    let (temperature, command) = Self.run(curve, &plant)
                    #expect(temperature.upperBound - temperature.lowerBound < 1, "tau \(tau) power \(power) gain \(gain)")
                    #expect(command.upperBound - command.lowerBound < 20, "tau \(tau) power \(power) gain \(gain)")
                }
            }
        }
    }

    /// Why the limit is enough. A chip settles where the fan speed the curve asks for and the one its heat needs meet.
    /// Where macOS let a load settle, the limit asks for at least the speed macOS ran: so under any curve the same load
    /// settles there or cooler.
    @Test func noCurveLetsALoadSettleHotterThanMacOSDid() {
        // macOS on a Mac16,10: the coolest, the slowest and the hottest of 206 recorded minutes, and its usual one.
        for (temperature, rpm) in [(95.5, 1928.0), (102.4, 1178), (111.9, 2066), (104, 2950)] {
            #expect(Curve.limit.percent(at: temperature) / 100 * 4900 >= rpm)
            for (tau, gain) in [(20.0, 0.8), (60, 1.6), (300, 3.2)] {
                var plant = Plant(tau: tau, power: 0, gain: gain, temperature: temperature, fan: rpm)
                plant.power = (temperature - plant.room) / plant.resistance(rpm)
                #expect(Self.run(Self.quietest, &plant).temperature.upperBound <= temperature)
            }
        }
        for reading in Recording.swings {
            #expect(Curve.limit.percent(at: reading.temperature) / 100 * 4900 >= reading.target)
        }
    }

    /// Where 100 % can't reach the curve's band (an M4 Pro at full load), the fan stays at its maximum, quietly:
    /// nothing winds up. When the load drops it comes down smoothly to the curve's speed.
    @Test func saturatesAtMaximumWithoutOscillationAndRecovers() {
        var plant = Plant(tau: 60, power: 60, gain: 1.6)
        let (temperature, command) = Self.run(Preset.sustained.curve!, &plant)
        #expect(temperature.lowerBound > 100)
        #expect(command == 4900...4900)

        var filter = TemperatureFilter()
        var controller = Controller(curve: Preset.sustained.curve!, fans: [Self.fan], start: [4900])
        plant.power = 25
        var commands: [Double] = []
        for _ in 0..<3600 {
            filter.add(plant.temperature, dt: 1)
            commands.append(controller.step(temperature: filter.value!, ssd: nil, dt: 1)[0])
            plant.step(command: commands.last!)
        }
        // Down only, never back up, and never faster than the ramp.
        #expect(zip(commands, commands.dropFirst()).allSatisfy { $1 <= $0 + 1e-9 && $0 - $1 <= 0.008 * 4900 + 1e-9 })
        #expect(commands.last! < 3000)
    }

    /// With a noisy sensor and occasional 14 °C spikes, the fan moves less than 10 % of its range over half an hour.
    @Test func ridesOutSensorNoise() {
        for power in [25.0, 40] {
            var plant = Plant(tau: 60, power: power, gain: 1.6)
            let (_, command) = Self.run(Preset.sustained.curve!, &plant, noise: 1.5, spikes: 0.01)
            #expect(command.upperBound - command.lowerBound < 490)
        }
    }

    /// A single 14 °C spike moves the command less than 2 % of the fan's maximum.
    @Test func aSingleSpikeBarelyMovesTheFan() {
        var filter = TemperatureFilter()
        var controller = Controller(curve: Preset.sustained.curve!, fans: [Self.fan], start: [2597])
        for _ in 0..<60 {
            filter.add(80, dt: 1)
            _ = controller.step(temperature: filter.value!, ssd: nil, dt: 1)
        }
        let before = controller.commands[0]
        var highest = before
        for raw in [94.0, 80, 80, 80, 80] {
            filter.add(raw, dt: 1)
            highest = max(highest, controller.step(temperature: filter.value!, ssd: nil, dt: 1)[0])
        }
        #expect(highest - before < 0.02 * 4900)
    }

    @Test func theResearchDefaults() {
        #expect((Controller.hysteresis, Controller.rampUp, Controller.rampDown) == (4, 16, 0.8))
        #expect(Controller.ssdCurve.problem == nil)
        #expect([49, 50, 60].map(Controller.ssdCurve.percent) == [20, 27, 100])
    }

    @Test func rampsAreLimited() {
        var controller = Controller(curve: Preset.sustained.curve!, fans: [Self.fan], start: [1323])
        #expect(controller.step(temperature: 95, ssd: nil, dt: 1)[0] == 1323 + 0.16 * 4900)
        for _ in 0..<10 { _ = controller.step(temperature: 95, ssd: nil, dt: 1) }
        #expect(controller.commands[0] == 4900)
        #expect(controller.step(temperature: 40, ssd: nil, dt: 1)[0] == 4900 - 0.008 * 4900)
    }

    /// The speed follows a falling temperature only once it is the hysteresis (4 °C) below the one that set it, and
    /// then reads the curve 4 °C above it.
    @Test func hysteresisDelaysRampDownByExactlyH() {
        var controller = Controller(curve: Preset.sustained.curve!, fans: [Self.fan], start: [3822])
        _ = controller.step(temperature: 85, ssd: nil, dt: 1)
        #expect(controller.wants[0] == 3822)
        _ = controller.step(temperature: 81.01, ssd: nil, dt: 1)
        #expect(controller.wants[0] == 3822)
        _ = controller.step(temperature: 80, ssd: nil, dt: 1)
        #expect(controller.effective == 84)
        #expect(abs(controller.wants[0] - 73 / 100 * 4900) < 1e-6)
        _ = controller.step(temperature: 86, ssd: nil, dt: 1)
        #expect(controller.effective == 86)
    }

    /// The SSD curve can only raise the speed.
    @Test func theSSDCurveRaisesOnly() {
        var controller = Controller(curve: Preset.sustained.curve!, fans: [Self.fan], start: [1323])
        _ = controller.step(temperature: 50, ssd: 55, dt: 1)
        #expect(abs(controller.wants[0] - 63.5 / 100 * 4900) < 1e-6)
        _ = controller.step(temperature: 88, ssd: 40, dt: 1)
        #expect(controller.wants[0] == 4900)
    }

    @Test func filterDropsImplausibleReadingsAndSpikes() {
        var filter = TemperatureFilter()
        let added = [nil, 5.2, .nan, 80].map { filter.add($0, dt: 1) }
        #expect(added == [false, false, false, true])
        filter.add(80, dt: 1)
        filter.add(108, dt: 1)                                         // the median of 80, 80, 108 is 80
        #expect(filter.value == 80)
    }
}
