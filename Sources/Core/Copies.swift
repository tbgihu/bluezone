import Foundation

/// The copies of a downloaded Bluezone on this Mac. Its one place is /Applications (`Paths.app`): the controller
/// answers only the copy there, and launchd runs the jobs from inside it. A copy anywhere else is moved there or
/// put in the Trash, so there is never more than one to open.
public enum Copies {
    /// A copy of Bluezone: where it is and its version.
    public struct Copy: Equatable, Sendable {
        public var url: URL
        public var version: String

        public init(url: URL, version: String) {
            self.url = url.resolvingSymlinksInPath().standardizedFileURL
            self.version = version
        }
    }

    /// What to do about the copies found.
    public struct Plan: Equatable, Sendable {
        /// The copy to use: the newest, else the one in /Applications, else this one.
        public var keeper: Copy
        /// The others to put in the Trash now: never the copy in /Applications, which only a newer copy moved over
        /// it replaces, and never one outside the folders looked in, such as a disk image's.
        public var trash: [URL]
    }

    /// The folders looked in, and only at their top: /Applications and ~/Applications.
    public static var folders: [URL] {
        [Paths.app.deletingLastPathComponent(),
         FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications", directoryHint: .isDirectory)]
    }

    /// Every downloaded copy of Bluezone at the top of `folders`, by its bundle identifier, whatever it is named, and
    /// the one in /Applications however it was installed.
    public static func find(in folders: [URL]) -> [Copy] {
        let manager = FileManager.default
        return folders.flatMap { folder in
            let items = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            return items.filter { $0.pathExtension == "app" }.compactMap(copy(at:))
        }
    }

    /// The copy at `app`, if it is a downloaded Bluezone or the one in /Applications.
    public static func copy(at app: URL) -> Copy? {
        let standard = { (url: URL) in url.resolvingSymlinksInPath().standardizedFileURL }
        guard Setup.isDownloaded(app) || standard(app) == standard(Paths.app),
              let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == Paths.identifier else { return nil }
        return Copy(url: app, version: info["CFBundleShortVersionString"] as? String ?? "")
    }

    /// Of `found` and `this` (the copy running), which to use and which to put in the Trash. The newest version
    /// wins; at the same version the copy in /Applications (`canonical`), then this one.
    public static func plan(found: [Copy], this: Copy, canonical: URL = Paths.app, in folders: [URL] = folders) -> Plan {
        let canonical = canonical.resolvingSymlinksInPath().standardizedFileURL
        var all = found
        if !all.contains(where: { $0.url == this.url }) { all.append(this) }
        let rank = { (copy: Copy) in (copy.url == canonical ? 2 : 0) + (copy.url == this.url ? 1 : 0) }
        // A version that isn't one counts as older than any that is.
        let number = { (copy: Copy) in Setup.isOlder(copy.version, than: "999999.0.0") ? copy.version : "0.0.0" }
        let keeper = all.max { a, b in
            if Setup.isOlder(number(a), than: number(b)) { return true }
            if Setup.isOlder(number(b), than: number(a)) { return false }
            return rank(a) < rank(b)
        }!
        let looked = Set(folders.map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
        let trash = all.map(\.url).filter { url in
            url != keeper.url && url != canonical && looked.contains(url.deletingLastPathComponent().path)
        }
        return Plan(keeper: keeper, trash: trash)
    }

    /// The argument a copy is opened with by another on its way out (`Move.open`): it doesn't yield to that one.
    public static let handedOver = "--handed-over"

    /// The argument a copy told to switch to the release opens the one it moved to /Applications with: that one goes
    /// on to switch without asking again (`Channel.arrival`).
    public static let switching = "--switch"

    /// Which of the other running copies with a window this one, newly opened, brings forward before it quits, as one
    /// runs at a time: the one in /Applications first. None when there is none, or this one was handed over to.
    public static func yields(to others: [URL], handedOver: Bool, canonical: URL = Paths.app) -> URL? {
        guard !handedOver else { return nil }
        let canonical = canonical.resolvingSymlinksInPath().standardizedFileURL
        return others.first { $0.resolvingSymlinksInPath().standardizedFileURL == canonical } ?? others.first
    }

    /// The one sentence that says what went to the Trash, or nil for nothing.
    public static func trashed(_ urls: [URL]) -> String? {
        switch urls.count {
        case 0: nil
        case 1: "An older copy of Bluezone, in \(folder(urls[0])), is in the Trash."
        default: "\(urls.count) older copies of Bluezone are in the Trash."
        }
    }

    /// A folder as people know it: ~/Applications for the one in the home folder.
    public static func folder(_ url: URL) -> String {
        let folder = url.deletingLastPathComponent().path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return folder.hasPrefix(home + "/") ? "~" + folder.dropFirst(home.count) : folder
    }

    /// Removes the quarantine macOS puts on what was downloaded from `app` and everything in it: this copy was
    /// opened, so it was allowed already, and the copy moved to /Applications must not ask again. Whether every
    /// item is clear.
    @discardableResult
    public static func clearQuarantine(at app: URL) -> Bool {
        var paths = [app.path]
        if let items = FileManager.default.enumerator(atPath: app.path) {
            paths += items.compactMap { $0 as? String }.map { app.appending(path: $0).path }
        }
        var clear = true
        for path in paths where removexattr(path, "com.apple.quarantine", XATTR_NOFOLLOW) != 0 && errno != ENOATTR {
            clear = false
        }
        return clear
    }
}
