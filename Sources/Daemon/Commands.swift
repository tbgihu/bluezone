import Foundation
import notify

/// The subcommands other than the service itself.
enum Commands {
    /// `bluezoned probe`: what discovery finds, read-only, as any user. Exits 0 when Bluezone can drive this Mac's
    /// fans, 2 when it can't (the install refuses then, with this output's reason).
    static func probe() -> Int32 {
        guard let smc = SMC() else {
            print("Bluezone can’t open this Mac’s SMC.")
            return 2
        }
        print("bluezoned \(Version().description) probe (read-only)")
        print("Mac \(Probe.sysctl("hw.model")), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        let keys = smc.allKeys()
        let families = ["Tp", "Tg", "Te", "TH"].map { family in "\(family)* \(keys.filter { $0.description.hasPrefix(family) }.count)" }
        print("SMC keys: \(keys.count) (\(families.joined(separator: ", ")))")
        for line in Probe.fans(smc) + Probe.sensors(smc) { print(line) }
        var token: Int32 = 0
        var level: UInt64 = 0
        if notify_register_check("com.apple.system.thermalpressurelevel", &token) == 0, notify_get_state(token, &level) == 0 {
            print("Thermal pressure: \(level) (0 is nominal)")
        }
        switch Discovery.discover(smc) {
        case .supported(let machine):
            let fans = machine.fans.map { "fan \($0.index + 1) (\($0.mode), \(Format.rpm($0.minimum)) to \(Format.rpm($0.maximum)))" }
            print("Supported: \(fans.joined(separator: ", ")); control temperature \(machine.control.description)"
                  + (machine.control.read(smc).map { " = \(Format.temperature($0, digits: 1))" } ?? "")
                  + "; SSD \(machine.ssd?.description ?? "none")"
                  + "; sniffler extras \([machine.power, machine.die, machine.reference].compactMap { $0?.description }.joined(separator: ", ")).")
            return 0
        case .unsupported(let reason):
            print("Unsupported: \(reason)")
            return 2
        }
    }

    /// `sudo bluezoned release`: hands every fan back to macOS, whatever its mode reads, on a Mac discovery accepts
    /// or not (the uninstaller runs it once the controller is stopped). Exits 0 only when every fan was verified at
    /// mode 0 (`FanControl.handBack`).
    static func release() -> Int32 {
        guard geteuid() == 0 else { return refuse("release") }
        let smc = SMC()
        let released = FanControl.handBack(smc, wait: { usleep(UInt32($0 * 1_000_000)) })
        let why = smc.map { Guard.problem($0) ?? "a fan didn’t stay at mode 0" } ?? "the SMC can’t be opened"
        print(released ? "macOS is controlling the fans."
              : "COULDN’T HAND EVERY FAN BACK TO MACOS: \(why). Try again, or restart the Mac.")
        return released ? 0 : 1
    }

    /// `bluezoned update-plan`: what the updater does on this run (`UpdatePolicy.plan`), from the configuration,
    /// the app's request and the last run's status. The updater removes the request once it has acted on it.
    static func updatePlan() -> Int32 {
        let config = (try? Data(contentsOf: Paths.config)).flatMap { try? Config.load($0) } ?? Config()
        let request = (try? String(contentsOf: Paths.updateRequest, encoding: .utf8))
            .flatMap { UpdateRequest(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let status = (try? Data(contentsOf: Paths.updateStatus)).flatMap { Wire.decode(UpdateStatus.self, from: $0) }
        print(UpdatePolicy.plan(mode: config.updates, request: request, status: status).rawValue)
        return 0
    }

    /// `bluezoned update`: a downloaded install's updater, as its launchd job runs it: the updater script in the app
    /// this program is in, as `update.sh auto`. Exits only where the script can't be run.
    static func update() -> Int32 {
        guard geteuid() == 0 else {
            print("`bluezoned update` installs Bluezone, which needs root: launchd runs it.")
            return 77
        }
        let script = Bundle.main.bundleURL.appending(path: "Contents/Resources/scripts/update.sh").path
        guard FileManager.default.fileExists(atPath: script) else {
            print("This copy of Bluezone has no updater: it was installed from source.")
            return 1
        }
        let arguments = ["/bin/zsh", "-f", script, "auto"]
        var pointers = arguments.map { strdup($0) } + [nil]
        execv("/bin/zsh", &pointers)
        print("Couldn’t run \(script): \(String(cString: strerror(errno))).")
        return 1
    }

    // MARK: - Helpers

    private static func refuse(_ command: String) -> Int32 {
        print("`bluezoned \(command)` writes to the SMC, which needs root: run it with sudo.")
        return 77
    }
}
