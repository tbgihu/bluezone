import Foundation

/// Where Bluezone keeps things, and the names it is known by. scripts/lib.sh names the same paths and labels for the
/// scripts.
public enum Paths {
    /// The app's bundle identifier, and the subsystem of every log message.
    public static let identifier = "io.github.tbgihu.bluezone"
    /// The controller's launchd label, its Mach service and the name of the installed executable.
    public static let controller = "io.github.tbgihu.bluezone.controller"
    /// The updater's launchd label.
    public static let updater = "io.github.tbgihu.bluezone.updater"

    public static let app = URL(filePath: "/Applications/Bluezone.app", directoryHint: .isDirectory)
    /// Where a downloaded app holds its launchd jobs (`<label>.plist`), which it registers with SMAppService: they
    /// run its programs from inside it. An app built from source has none.
    public static let bundledJobs = "Contents/Library/LaunchDaemons"
    /// The jobs a downloaded app registers, in order: the guard first, so no controller ever runs without it.
    public static var jobs: [String] { [guardian, controller, updater] }
    /// An install from source's controller program, copied out of the app.
    public static let helper = URL(filePath: "/Library/PrivilegedHelperTools/io.github.tbgihu.bluezone.controller")
    /// The updater's log.
    public static let logs = URL(filePath: "/Library/Logs/Bluezone", directoryHint: .isDirectory)
    /// Its rotation.
    public static let newsyslog = URL(filePath: "/etc/newsyslog.d/bluezone.conf")
    /// Where Bluezone is published, and its releases.
    public static let repository = "https://github.com/tbgihu/bluezone"
    public static var releases: URL { URL(string: repository + "/releases/latest")! }
    /// The controller's launchd job, which the window looks for when the controller doesn't answer.
    public static let launchDaemon = URL(filePath: "/Library/LaunchDaemons/io.github.tbgihu.bluezone.controller.plist")
    /// The controller's starts in the last minutes, one time a line. /private/var/run is emptied at boot.
    public static let starts = URL(filePath: "/private/var/run/bluezoned.starts")

    /// /Library/Application Support/Bluezone, root-owned. `BLUEZONE_SUPPORT` points a controller run by hand at
    /// another folder, to measure it without installing it.
    public static var support: URL {
        if let override = ProcessInfo.processInfo.environment["BLUEZONE_SUPPORT"], !override.isEmpty {
            return URL(filePath: override, directoryHint: .isDirectory)
        }
        return URL(filePath: "/Library/Application Support/Bluezone", directoryHint: .isDirectory)
    }

    /// The only configuration, written by the controller alone.
    public static var config: URL { support.appending(path: "config.json") }
    /// What macOS typically runs the fans at (`MacOSLine`).
    public static var macOSLine: URL { support.appending(path: "macos.json") }
    /// What the fan checks found (`FanCheck.Record`).
    public static var check: URL { support.appending(path: "check.json") }
    /// The app's code requirement (`cdhash H"…"`), written at install: the only client the controller answers.
    public static var requirement: URL { support.appending(path: "client.requirement") }
    /// The installed app's version, recorded with its requirement by whatever installed it: no copy older than it is
    /// pinned or takes over.
    public static var pinnedVersion: URL { support.appending(path: "client.version") }
    /// Where the installed app came from (`Channel`), recorded beside its version by whatever installed it.
    public static var channel: URL { support.appending(path: "client.channel") }
    /// The keys updates must be signed by, pinned at install: written by root, and by no update.
    public static var signers: URL { support.appending(path: "allowed_signers") }
    /// What the app asked the updater to do (`check` or `install`), read and removed by the updater.
    public static var updateRequest: URL { support.appending(path: "update/request") }
    /// How the updater's last run went (`UpdateStatus`), written by the updater.
    public static var updateStatus: URL { support.appending(path: "update/status.json") }
    /// An install from source's copy of the source, which updates are built from.
    public static var clone: URL { support.appending(path: "source", directoryHint: .isDirectory) }
    /// sniffler's minute records, daily aggregates and state.
    public static var history: URL { support.appending(path: "history", directoryHint: .isDirectory) }

    /// The guard's launchd label and the name of its installed executable.
    public static let guardian = "io.github.tbgihu.bluezone.guard"
    /// The lock Bluezone's processes that may hold a fan share while they run (`Owners`).
    public static let owners = "/private/var/run/bluezone.owners"
    /// The guard's last fault and when it was logged, so a lasting one is logged once an hour (`Guard.shouldLog`).
    public static let guardFault = "/private/var/run/bluezone.guard"
    /// The notifyd name of their heartbeat (`Heartbeat`).
    public static let heartbeat = "io.github.tbgihu.bluezone.heartbeat"
}
