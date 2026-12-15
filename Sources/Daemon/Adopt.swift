import Foundation

/// A downloaded install's start. launchd runs the controller from inside the app, which you copied to /Applications
/// and which is yours until then: the controller makes it root's, so no account but root can change what root runs,
/// then pins it as the only client and its keys as the only ones updates are accepted from, once the app's signature
/// verifies, and records the install as a release's (`Channel`). Later starts pin again only a copy dragged over the
/// pinned one, and never one older than it: otherwise only an update that verified the new version pins it (the
/// updater). A pin is never written for an app whose signature doesn't verify.
enum Adopt {
    static func run() {
        let bundle = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL
        guard Setup.isDownloaded(bundle) else { return }                     // installed from source
        let manager = FileManager.default
        let pinned = (try? String(contentsOf: Paths.requirement, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard bundle == Paths.app.resolvingSymlinksInPath().standardizedFileURL else {
            log.error("not pinned: the controller runs from \(bundle.path, privacy: .public), not the installed app")
            return
        }
        var info = stat()
        // Pinned and still root's: the app the pin names, as only root could have replaced it.
        if pinned != nil, lstat(bundle.path, &info) == 0, info.st_uid == 0 { return }
        // Root's first, then verified: what was verified can't change after.
        guard own(bundle), let requirement = Setup.requirement(ofVerified: bundle) else {
            log.fault("not pinned: \(bundle.path, privacy: .public) couldn’t be made root’s, or its signature doesn’t verify")
            return
        }
        guard requirement != pinned else { return }
        let version = Version().version
        if pinned != nil, let was = try? String(contentsOf: Paths.pinnedVersion, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), Setup.isOlder(version, than: was) {
            log.error("not pinned: \(bundle.path, privacy: .public) is \(version, privacy: .public), older than \(was, privacy: .public)")
            return
        }
        let resources = bundle.appending(path: "Contents/Resources")
        do {
            for folder in [Paths.support, Paths.logs] {
                try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o755])
            }
            for (from, to) in [("allowed_signers", Paths.signers), ("newsyslog.conf", Paths.newsyslog)]
            where !manager.fileExists(atPath: to.path) {
                try write(Data(contentsOf: resources.appending(path: from)), to: to)
            }
            try write(Data((version + "\n").utf8), to: Paths.pinnedVersion)
            try write(Data((Channel.release.rawValue + "\n").utf8), to: Paths.channel)
            try write(Data((requirement + "\n").utf8), to: Paths.requirement)
            log.notice("pinned \(bundle.path, privacy: .public), \(version, privacy: .public): \(requirement, privacy: .public)")
        } catch {
            log.fault("not pinned: \(String(describing: error), privacy: .public)")
        }
    }

    /// Makes everything in `bundle` root's and writable by root alone.
    private static func own(_ bundle: URL) -> Bool {
        var paths = [bundle.path]
        if let items = FileManager.default.enumerator(atPath: bundle.path) {
            paths += items.compactMap { $0 as? String }.map { bundle.appending(path: $0).path }
        }
        for path in paths {
            var info = stat()
            guard lstat(path, &info) == 0, lchown(path, 0, 0) == 0 else { return false }
            if info.st_mode & S_IFMT != S_IFLNK, info.st_mode & 0o022 != 0, chmod(path, info.st_mode & 0o7755) != 0 {
                return false
            }
        }
        return true
    }

    /// Writes `data` to `url`, root's, 0644, through a rename.
    private static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        guard chown(url.path, 0, 0) == 0, chmod(url.path, 0o644) == 0 else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path])
        }
    }
}
