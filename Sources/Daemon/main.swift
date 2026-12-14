import Foundation
import os

// bluezoned, Bluezone's controller: a root LaunchDaemon that drives the fans by the chosen curve, hands them to
// macOS whenever anything is wrong, keeps sniffler's history, and answers the app over XPC. `run` starts it, so a
// mistyped or bare command can never start a second controller; the other subcommands are tools.

let log = Logger(subsystem: Paths.identifier, category: "controller")

switch CommandLine.arguments.dropFirst().first {
case "run":
    // macOS gets the fans before anything else, whatever an earlier run left (a mode 1 it wrote just before it died
    // lands within `FanControl.settle`, hence `releaseLast`), on a Mac discovery turns down too: a run that fails
    // later still starts from macOS. The supervisor releases again as it starts.
    if !FanControl.handBack(SMC(), wait: { usleep(UInt32($0 * 1_000_000)) }) {
        log.fault("couldn’t hand every fan to macOS at start")
    }
    Adopt.run()
case "probe":
    exit(Commands.probe())
case "release":
    exit(Commands.release())
case "update-plan":
    exit(Commands.updatePlan())
case "update":
    exit(Commands.update())
default:
    FileHandle.standardError.write(Data("""
        usage: bluezoned run            the controller (launchd runs it as root)
               bluezoned probe          what Bluezone finds on this Mac, read-only, as any user
               bluezoned release        hand the fans back to macOS (root)
               bluezoned update-plan    what the updater does on this run
               bluezoned update         a downloaded install's updater (launchd runs it as root)

        """.utf8))
    exit(64)
}

let daemon = Daemon()
Daemon.shared = daemon
// An owner of the fans (`Owners`) only with fans to drive: the guard leaves them to this process while it ticks. A
// controller that found none holds no lock and posts no heartbeat, so the guard goes on handing back a fan an
// earlier run left in mode 1.
// The heartbeat comes first, so the guard never finds an owner without one.
let beat = daemon.supervising ? Heartbeat() : nil
if daemon.supervising {
    if beat == nil { log.fault("couldn’t register the heartbeat: the guard will take the fans for macOS") }
    beat?.post()
    Owners.join()
}
let service = Service(daemon: daemon)
Power.observe(daemon)
let watchdog = Watchdog.start(fans: daemon.fans)

// SIGTERM (bootout, update, uninstall, shutdown) and SIGINT (a run by hand): macOS gets the fans, then exit.
var signals: [DispatchSourceSignal] = []
for number in [SIGTERM, SIGINT] {
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler {
        MainActor.assumeIsolated { daemon.stop() }
        exit(0)
    }
    source.resume()
    signals.append(source)
}

let ticker = DispatchSource.makeTimerSource(queue: .main)
ticker.setEventHandler {
    MainActor.assumeIsolated {
        daemon.tick()
        beat?.post()
    }
}
ticker.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(100))
ticker.resume()
dispatchMain()
