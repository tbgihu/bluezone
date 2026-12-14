import Foundation
import IOKit
import IOKit.pwr_mgt

/// The root power domain's connection, to allow each sleep. Used on the main queue only.
nonisolated(unsafe) private var rootPort: io_connect_t = 0

/// Sleep and wake: macOS gets the fans back before the Mac sleeps, and the sleep waits for that; control resumes
/// 5 s after the Mac wakes.
enum Power {
    @MainActor
    static func observe(_ daemon: Daemon) {
        // IOMessage.h: iokit_common_msg(x) = 0xE0000000 | x; the macros don't import. The callback must allow
        // sleep promptly, or the Mac waits 30 s for it.
        let callback: IOServiceInterestCallback = { _, _, message, argument in
            switch message {
            case 0xE000_0280:                                          // kIOMessageSystemWillSleep
                MainActor.assumeIsolated { Daemon.shared?.willSleep() }
                IOAllowPowerChange(rootPort, Int(bitPattern: argument))
            case 0xE000_0270:                                          // kIOMessageCanSystemSleep
                IOAllowPowerChange(rootPort, Int(bitPattern: argument))
            case 0xE000_0300:                                          // kIOMessageSystemHasPoweredOn
                MainActor.assumeIsolated { Daemon.shared?.didWake() }
            default:
                break
            }
        }
        var port: IONotificationPortRef?
        var object: io_object_t = 0
        rootPort = IORegisterForSystemPower(nil, &port, callback, &object)
        if rootPort != 0, let port {
            IONotificationPortSetDispatchQueue(port, .main)
        } else {
            log.error("cannot register for sleep notifications: the fans stay with whoever has them across a sleep")
        }
    }
}
