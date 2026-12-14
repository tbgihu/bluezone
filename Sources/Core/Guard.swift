import Foundation
import notify

/// The processes of Bluezone's that may hold a fan in mode 1 (running controllers) are its owners. Each holds
/// a shared lock on `Paths.owners` from its start (the kernel lets go of it when the process ends, however it ends)
/// and posts a heartbeat at least once a second (`Heartbeat`). The guard takes them as alive and well only with both.
/// The file is root's alone (0600, in a folder only root writes), so no other user can hold the lock.
public enum Owners {
    /// Joins the owners until this process exits: a shared lock, waited for while the guard is releasing. Returns
    /// the file it holds, kept open; `nil` when the lock can't be taken (only root can: a controller run by hand as
    /// yourself writes nothing anyway).
    @discardableResult
    public static func join(_ path: String = Paths.owners) -> Int32? {
        let file = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard file >= 0 else { return nil }
        guard flock(file, LOCK_SH) == 0 else { close(file); return nil }
        return file
    }

    /// When no owner holds the lock: it, held exclusively until `close`, so no owner starts meanwhile. `nil` while
    /// an owner holds it (or it can't be opened).
    public static func none(_ path: String = Paths.owners) -> Int32? {
        let file = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard file >= 0 else { return nil }
        guard flock(file, LOCK_EX | LOCK_NB) == 0 else { close(file); return nil }
        return file
    }
}

/// An owner's heartbeat: the uptime of its last tick, in notifyd's state for `Paths.heartbeat`, in memory only (no
/// write to disk every second). Uptime stops while the Mac sleeps, so a sleep never ages it. Any process can set the
/// state: at worst it makes the guard hand the fans to macOS early (safe), or wait on a hung controller, whose own
/// watchdog releases them first. notifyd keeps a name's state only while a process is registered for it, so the owner
/// keeps one `Heartbeat` for as long as it runs: registered only to post, each beat would be gone before the guard
/// could read it.
public final class Heartbeat {
    private let token: Int32

    /// Registers for `name` until this is let go of; `nil` if notifyd refuses.
    public init?(_ name: String = Paths.heartbeat) {
        var token: Int32 = 0
        guard notify_register_check(name, &token) == 0 else { return nil }
        self.token = token
    }

    deinit { notify_cancel(token) }

    public func post() { notify_set_state(token, DispatchTime.now().uptimeNanoseconds) }

    /// Seconds since the last heartbeat, `nil` if no process that posted one still runs.
    public static func age(_ name: String = Paths.heartbeat) -> Double? {
        var token: Int32 = 0
        var state: UInt64 = 0
        guard notify_register_check(name, &token) == 0 else { return nil }
        defer { notify_cancel(token) }
        guard notify_get_state(token, &state) == 0, state > 0 else { return nil }
        return Double(DispatchTime.now().uptimeNanoseconds &- state) / 1e9
    }
}

/// `bluezone-guard`, which launchd runs every 10 s apart from the controller: when no owner is alive and well, any
/// fan not at mode 0 goes back to macOS. It covers a controller that died and can't start again (a broken build, a
/// crash at start, a crash loop, a missing file) and one that hangs past its own watchdog. A fan held by a process
/// that died keeps its last target for good (W4 measured it), so this is what hands it back without the controller.
public enum Guard {
    /// How old an owner's heartbeat may be before it counts as hung, seconds: past the controller's own watchdog
    /// (10 s), which goes first, and its start (a release that may take 13 s).
    public static let stale = 30.0

    public enum Outcome: Equatable, Sendable {
        /// An owner is alive and well, or every fan is at mode 0 already: nothing written.
        case idle
        /// Every fan was handed back, and reads 0.
        case released
        /// A fan doesn't read 0 after the release, or the SMC can't be read.
        case failed
    }

    /// Whether an owner is alive and well: one holds the lock, and its heartbeat is recent.
    public static func ownerAlive(locked: Bool, heartbeat age: Double?) -> Bool {
        locked && (age.map { $0 >= 0 && $0 < stale } ?? false)
    }

    /// One run of the guard: nothing while an owner is alive and well, else a pass.
    public static func run(locked: Bool, heartbeat age: Double?, smc: SMCAccess?, wait: (Double) -> Void) -> Outcome {
        if ownerAlive(locked: locked, heartbeat: age) { return .idle }
        return smc.map { pass($0, wait: wait) } ?? .failed
    }

    /// The most fans a key can number: `F0Md` to `F9Md`.
    public static let mostFans = 10

    /// The mode keys of the fans `FNum` counts, `nil` for one that has none; `nil` when `FNum` can't be read. A
    /// count above `mostFans` can't be right: then every single-digit fan whose mode key exists, and `problem` says
    /// so.
    static func modes(_ smc: SMCAccess) -> [(fan: Int, key: SMCKey?)]? {
        guard let count = smc.byte("FNum") else { return nil }
        let fans = (0..<min(Int(count), mostFans)).map { (fan: $0, key: smc.modeKey($0)) }
        return Int(count) <= mostFans ? fans : fans.filter { $0.key != nil }
    }

    /// One pass with no owner alive: reads every fan's mode; if any isn't 0, or can't be read or found, releases
    /// them all (`release`).
    public static func pass(_ smc: SMCAccess, wait: (Double) -> Void) -> Outcome {
        guard let modes = modes(smc) else { return .failed }
        if modes.allSatisfy({ $0.key.map { smc.byte($0) == 0 } ?? false }) { return .idle }
        return release(smc, wait: wait) ? .released : .failed
    }

    /// Whether macOS has every fan, read only: `FNum` read, and every fan it counts found and reading mode 0 (or no
    /// fan). What the scripts check with `bluezone-guard check` after a guard that can't say so itself.
    public static func handedBack(_ smc: SMCAccess) -> Bool {
        guard let modes = modes(smc) else { return false }
        return modes.allSatisfy { fan in fan.key.flatMap(smc.byte) == 0 }
    }

    /// Hands every fan to macOS by its mode key alone, whatever it reads, with nothing of discovery: the guard's
    /// release, and the one the controller and `bluezoned release` fall back on where discovery doesn't accept this
    /// Mac. `true` only when every fan `modes` names was verified at mode 0, or `FNum` reads 0.
    public static func release(_ smc: SMCAccess, wait: (Double) -> Void) -> Bool {
        guard let modes = modes(smc) else { return false }
        let found = modes.compactMap(\.key)
        return (found.isEmpty || smc.release(modes: found, wait: wait)) && found.count == modes.count
    }

    /// What keeps the fans from being confirmed with macOS, in words, `nil` when every fan reads mode 0: for the log
    /// and for uninstall, which can't go on until it is put right.
    public static func problem(_ smc: SMCAccess) -> String? {
        guard let count = smc.byte("FNum") else { return "FNum (the number of fans) can't be read" }
        var said: [String] = []
        if Int(count) > mostFans { said.append("FNum reads \(count), more fans than a key can number; fans 1 to 10 checked") }
        for (index, mode) in modes(smc) ?? [] {
            guard let mode else {
                said.append("fan \(index + 1) has no mode key (F\(index)Md or F\(index)md)")
                continue
            }
            switch smc.byte(mode) {
            case 0?: break
            case let value?: said.append("fan \(index + 1) reads mode \(value) (\(mode))")
            case nil: said.append("fan \(index + 1)'s mode (\(mode)) can't be read")
            }
        }
        return said.isEmpty ? nil : said.joined(separator: "; ")
    }

    /// Whether the guard logs a fault saying `what` now: at once when it says something else than the last one
    /// logged, else once an hour, so a fault that lasts isn't logged every 10 s. The last one is kept in `path`.
    public static func shouldLog(_ what: String, at now: Date, path: String = Paths.guardFault) -> Bool {
        let last = (try? String(contentsOfFile: path, encoding: .utf8))?.split(separator: "\n", maxSplits: 1)
        if let last, last.count == 2, String(last[1]) == what, let when = Double(last[0]),
           now.timeIntervalSince1970 - when < 3600, now.timeIntervalSince1970 >= when {
            return false
        }
        try? "\(now.timeIntervalSince1970)\n\(what)".write(toFile: path, atomically: true, encoding: .utf8)
        return true
    }
}
