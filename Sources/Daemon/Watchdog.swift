import Foundation
import Synchronization

/// When the control tick last ran, uptime nanoseconds: written by the tick, read by the watchdog. Uptime stops
/// while the Mac sleeps, so a sleep is never a hang.
let heartbeat = Atomic<UInt64>(0)

/// Hang detection on a queue of its own: every 5 s it checks that the control tick ran in the last 10 s. If it
/// didn't, it hands the fans to macOS through an SMC connection of its own and aborts, and launchd starts a fresh
/// controller.
enum Watchdog {
    static func start(fans: [Fan]) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "\(Paths.controller).watchdog"))
        timer.setEventHandler {
            let last = heartbeat.load(ordering: .relaxed)
            guard last > 0, DispatchTime.now().uptimeNanoseconds - last > 10_000_000_000 else { return }
            if let smc = SMC() { FanControl(smc: smc, wait: { usleep(UInt32($0 * 1_000_000)) }).releaseLast(fans) }
            log.fault("the control tick stopped: fans handed to macOS, restarting")
            abort()
        }
        timer.schedule(deadline: .now() + 5, repeating: 5, leeway: .seconds(1))
        timer.resume()
        return timer
    }
}
