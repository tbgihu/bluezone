import Foundation

/// Where the installed Bluezone came from: a build from source (`make install`) or a release from GitHub (its disk
/// image). One is installed at a time, as each runs its own controller on the same fans. Whatever installs it records
/// it beside the installed version (`Paths.channel`), and updates and rollbacks keep it with the version. `make
/// install` replaces a release only with SWITCH=1, and a release opened where a build from source is installed asks
/// once whether to switch (`arrival`).
public enum Channel: String, Equatable, Sendable {
    case source, release

    /// The channel recorded, else the one what is installed says: an install from source's programs or jobs, else a
    /// downloaded app in /Applications. Nil when Bluezone isn't installed.
    public static func installed(recorded: String?, fromSource: Bool, downloaded: Bool) -> Channel? {
        if let recorded, let channel = Channel(rawValue: recorded.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return channel
        }
        if fromSource { return .source }
        return downloaded ? .release : nil
    }

    /// Settings' "Installed from" line.
    public var title: String {
        switch self {
        case .source: "Source build"
        case .release: "Release from GitHub"
        }
    }

    /// What a release does as it opens.
    public enum Arrival: Equatable, Sendable {
        /// Nothing to ask.
        case proceed
        /// Bluezone is built from source here: switch to this release, or keep the source build.
        case ask
        /// Built from source here, and newer than this copy, which never takes over.
        case older(installed: String)
    }

    /// `switching`: this copy was opened by one told to switch (`Copies.switching`), so it doesn't ask again.
    /// `version` is this copy's, `installedVersion` the one recorded at install.
    public static func arrival(installed: Channel?, switching: Bool, version: String, installedVersion: String?) -> Arrival {
        guard installed == .source, !switching else { return .proceed }
        if let installedVersion, Setup.isOlder(version, than: installedVersion) {
            return .older(installed: installedVersion)
        }
        return .ask
    }

    /// Where the release that asks is.
    public enum Place: Sendable {
        /// /Applications, where it replaced the source build's app.
        case applications
        /// Its disk image, or anywhere else it can't be moved from.
        case readOnly
        /// Any other folder, from which Keep Source Build puts it in the Trash.
        case elsewhere
    }

    public static let switchButton = "Switch to Release"
    public static let keepButton = "Keep Source Build"

    /// What the release asks, and its buttons: Switch to Release first, unless it is older.
    public struct Question: Equatable, Sendable {
        public var message: String
        public var text: String
        public var buttons: [String]
    }

    public static func question(_ arrival: Arrival, place: Place) -> Question? {
        let keep = switch place {
        case .applications: "Keep Source Build puts this copy in the Trash. Then run make install in your clone to "
            + "put the source build’s app back."
        case .readOnly: "Keep Source Build quits."
        case .elsewhere: "Keep Source Build puts this copy in the Trash."
        }
        switch arrival {
        case .proceed:
            return nil
        case .ask:
            return Question(message: "Bluezone is built from source on this Mac. Switch to this release?",
                            text: "Switching hands the fans to macOS and removes the source build. Your settings and "
                                + "history stay, and the release updates from GitHub. " + keep,
                            buttons: [switchButton, keepButton])
        case .older(let installed):
            return Question(message: "This copy is older than Bluezone \(installed), built from source on this Mac.",
                            text: "An older copy never replaces a newer one. " + keep, buttons: [keepButton])
        }
    }
}
