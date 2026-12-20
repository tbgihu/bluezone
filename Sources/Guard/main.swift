import Foundation
import os

// bluezone-guard: launchd runs it as root every 10 s, apart from the controller and sharing only the SMC layer with
// it. When no owner (a running controller) is alive and well, any fan not at mode 0 goes back to macOS
// (`Guard`). Run by hand as root, it does the same once. Exits 0 when every fan is at mode 0 or an owner has them,
// 1 when a fan couldn't be handed back. `bluezone-guard release` hands every fan back whatever owns it, and exits 0
// only when every one was verified at mode 0: the scripts' last resort when no controller copy can.
// `bluezone-guard check`, as any user, only reads: exits 0 when every fan reads mode 0, 1 when not.

let log = Logger(subsystem: Paths.identifier, category: "guard")

let arguments = CommandLine.arguments.dropFirst()
if arguments == ["check"] { exit(SMC().map(Guard.handedBack) == true ? 0 : 1) }
guard arguments.isEmpty || arguments == ["release"], geteuid() == 0 else {
    FileHandle.standardError.write(Data("""
        usage: sudo bluezone-guard            hands the fans to macOS if no controller has them
               sudo bluezone-guard release    hands them to macOS whatever has them, and checks they're back
               bluezone-guard check           exits 0 when every fan reads macOS's mode, else 1

        """.utf8))
    exit(64)
}
/// A fault, logged at once when it says something new, else once an hour (`Guard.shouldLog`).
func fault(_ what: String) {
    if Guard.shouldLog(what, at: Date()) { log.fault("\(what, privacy: .public)") }
}
let wait: (Double) -> Void = { usleep(UInt32($0 * 1_000_000)) }
if arguments == ["release"] {
    let smc = SMC()
    let released = smc.map { Guard.release($0, wait: wait) } ?? false
    if !released {
        let why = smc.map { Guard.problem($0) ?? "a fan didn’t stay at mode 0" } ?? "the SMC can’t be opened"
        FileHandle.standardError.write(Data("bluezone-guard: couldn’t confirm every fan with macOS: \(why).\n".utf8))
        fault("couldn’t hand every fan to macOS: \(why)")
    }
    exit(released ? 0 : 1)
}
// Held exclusively while it releases, so no owner starts meanwhile; `nil` while an owner holds it.
let lock = Owners.none()
let smc = SMC()
let outcome = Guard.run(locked: lock == nil, heartbeat: Heartbeat.age(), smc: smc, wait: wait)
if let lock { close(lock) }
switch outcome {
case .idle: break
case .released: fault("\(lock == nil ? "the controller stopped ticking" : "no controller ran"): fans handed to macOS")
case .failed: fault("couldn’t hand every fan to macOS: \(smc.map { Guard.problem($0) ?? "a fan didn’t stay at mode 0" } ?? "the SMC can’t be opened")")
}
exit(outcome == .failed ? 1 : 0)
