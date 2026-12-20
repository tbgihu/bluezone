import Foundation

/// How updates arrive. Automatically: the updater checks every 2 hours, builds what is new at low priority and
/// installs it, putting the previous version back if the new one doesn't start, and tries that again a few times. Download Only: it checks and
/// builds, then installs when you click Install Update. Manually: it checks only when you click Check Now.
public enum UpdateMode: String, Codable, CaseIterable, Sendable {
    case automatic, download, manual

    public var title: String {
        switch self {
        case .automatic: "Automatically"
        case .download: "Download Only"
        case .manual: "Manually"
        }
    }
}

/// What the app asked the updater for (`update/request`).
public enum UpdateRequest: String, Codable, Sendable {
    case check, install
}

/// How the updater's last run went: `update/status.json`, written by the updater, read by the controller for the
/// window.
public struct UpdateStatus: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        /// Up to date after a check.
        case current
        case checking
        /// Fetching and building a newer commit.
        case preparing
        /// A newer commit exists, not built (Manually).
        case available
        /// A newer commit is built and waits to be installed.
        case ready
        case installing
        /// The source couldn't be reached.
        case offline
        /// The clone's history differs from its source's: only resetting it can update it, never done by itself.
        case diverged
        /// A newer commit, or one before it, isn't signed by a key pinned at install, or changes the keys: nothing
        /// is built or installed until it is, or Bluezone is installed again.
        case unsigned
        /// The last run failed; the update log says why.
        case failed
        /// The new version didn't start, so the previous one was put back.
        case restored
    }

    public var state: State
    /// The commit found newer, or built (`available`, `ready`): for a downloaded install, the version.
    public var commit: String?
    /// The last commit an install was tried for, how many times in a row, and when last, seconds since 1970.
    public var tried: String?
    public var tries: Int?
    public var triedAt: Double?
    /// When the last check finished, seconds since 1970.
    public var checked: Double?

    public init(state: State, commit: String? = nil, tried: String? = nil, tries: Int? = nil,
                triedAt: Double? = nil, checked: Double? = nil) {
        self.state = state
        self.commit = commit
        self.tried = tried
        self.tries = tries
        self.triedAt = triedAt
        self.checked = checked
    }
}

/// What the updater does on one run.
public enum UpdatePlan: String, Sendable {
    /// Nothing.
    case none
    /// Fetch and report whether a newer commit exists.
    case check
    /// Fetch and build a newer commit, without installing it.
    case prepare
    /// Install the newer commit, building it first if it isn't built.
    case install
}

/// The decisions behind updates, apart from the scripts that carry them out. `bluezoned update-plan` prints `plan`
/// for the updater.
public enum UpdatePolicy {
    /// How often the updater runs: its launchd `StartInterval`.
    public static let interval: TimeInterval = 2 * 3600

    /// How long Automatically waits before it tries a version that didn't start again, after each try. After the last,
    /// only a newer version or Install Update is tried. Each a little under a whole number of `interval`s, as the
    /// updater runs only so often.
    public static let delays: [TimeInterval] = [3600, 7 * 3600, 23 * 3600]

    /// When Automatically tries the version that didn't start again; nil when it doesn't.
    public static func retry(_ status: UpdateStatus) -> Date? {
        let tries = max(status.tries ?? 1, 1)
        guard tries <= delays.count else { return nil }
        return Date(timeIntervalSince1970: (status.triedAt ?? 0) + delays[tries - 1])
    }

    /// One run's plan: a click in the window first, then the mode. Automatically installs a new version at once, and
    /// one that didn't start again only when it is time to (`retry`), so it isn't installed over and over.
    public static func plan(mode: UpdateMode, request: UpdateRequest?, status: UpdateStatus?, now: Date = .now) -> UpdatePlan {
        switch request {
        case .install: return .install
        case .check: return mode == .manual ? .check : .prepare
        case nil: break
        }
        switch mode {
        case .manual:
            return .none
        case .download:
            return .prepare
        case .automatic:
            guard let status, let commit = status.commit else { return .prepare }
            if commit != status.tried { return status.state == .ready ? .install : .prepare }
            guard [.ready, .restored, .failed].contains(status.state), let retry = retry(status) else { return .prepare }
            return now >= retry ? .install : .prepare
        }
    }

    /// The window's line about updates, which arrive as `mode` says.
    public static func line(_ status: UpdateStatus?, mode: UpdateMode) -> String {
        switch status?.state {
        case nil: ""
        case .current: "Bluezone is up to date."
        case .checking: "Checking for updates…"
        case .preparing: "Downloading update…"
        case .available: "A new version is available."
        case .ready: "A new version is ready to install."
        case .installing: "Installing update…"
        case .offline: "Couldn’t check for updates."
        case .diverged: "Couldn’t update. Run make install in a new clone."
        case .unsigned: "Update not installed: not signed by a trusted key."
        case .failed: "Couldn’t update. See /Library/Logs/Bluezone/update.log."
        case .restored:
            "The new version didn’t start, so the previous one is back. "
                + (mode == .automatic && status.flatMap(retry) != nil ? "Bluezone tries again by itself."
                    : "Install it to try again.")
        }
    }
}

/// Where updates come from, as Settings says it: a downloaded copy from the signed releases, one built from source
/// from the signed commits of the repository it was installed from (its copy of the source's `origin`).
public enum UpdateSource {
    /// Settings' "Updates from" line; nil when it can't be told.
    public static func line(downloaded: Bool, gitConfig: String?) -> String? {
        if downloaded { return "Signed releases on " + plain(Paths.repository) }
        guard let origin = gitConfig.flatMap(origin(in:)) else { return nil }
        return origin.hasPrefix("/") ? "Signed commits in \(origin)" : "Signed commits on " + plain(origin)
    }

    /// The URL of the remote `origin` in the text of a git config file.
    public static func origin(in config: String) -> String? {
        var inOrigin = false
        for raw in config.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inOrigin = line.replacingOccurrences(of: " ", with: "") == "[remote\"origin\"]"
            } else if inOrigin, let equals = line.firstIndex(of: "="),
                      line[..<equals].trimmingCharacters(in: .whitespaces) == "url" {
                let url = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
                return url.isEmpty ? nil : url
            }
        }
        return nil
    }

    /// An address without its scheme or `.git`: github.com/tbgihu/bluezone.
    private static func plain(_ url: String) -> String {
        var text = url.replacingOccurrences(of: #"^[a-z+]+://"#, with: "", options: .regularExpression)
        if text.hasSuffix(".git") { text.removeLast(4) }
        return text
    }
}
