import Foundation
import Security

/// A downloaded install: once an administrator agrees, the app's `system.sh adopt` copies its programs to root's folder
/// and loads the same launchd jobs as an install from source.
public enum Setup {
    /// An app as the controller pins it: its designated requirement and its version.
    public struct Pin: Equatable, Sendable {
        public var requirement: String
        public var version: String

        public init(requirement: String, version: String) {
            self.requirement = requirement
            self.version = version
        }
    }

    /// What the window does first.
    public enum Step: Equatable, Sendable {
        /// This copy is set up.
        case ready
        /// The app runs from anywhere but /Applications, the only copy the controller answers.
        case moveToApplications
        /// Bluezone is installed from source: this copy takes over once an administrator agrees, as two
        /// controllers would fight over the fans.
        case takeOver
        /// This copy replaced a newer installed version, downloaded or built from source: it is never pinned, and
        /// never takes over.
        case older(installed: String)
        /// No programs of root's are there yet, or only the jobs the test releases registered with macOS: this copy sets
        /// them up once an administrator agrees.
        case setUp
        /// This copy replaced the installed one, whose controller answers only the app it pinned: once an
        /// administrator agrees, this copy's programs replace its.
        case replaced
    }

    /// `installed` is the pinned app, `this` this copy (nil when its signature doesn't verify), `placed` whether the
    /// controller's program and its job are there.
    public static func step(inApplications: Bool, channel: Channel?, installed: Pin?, this: Pin?, placed: Bool) -> Step {
        if !inApplications { return .moveToApplications }
        let other = installed.flatMap { installed in this.map { $0.requirement != installed.requirement } } ?? false
        if other, let installed, let this, isOlder(this.version, than: installed.version) {
            return .older(installed: installed.version)
        }
        if channel == .source { return .takeOver }
        if !placed { return .setUp }
        return other ? .replaced : .ready
    }

    /// Whether version `version` comes before `other`, both `<major>.<minor>.<patch>`. Neither is older than a
    /// version that isn't one.
    public static func isOlder(_ version: String, than other: String) -> Bool {
        let parts = { (text: String) in text.split(separator: ".").map { Int($0) } }
        let a = parts(version), b = parts(other)
        guard a.count == 3, b.count == 3, !a.contains(nil), !b.contains(nil) else { return false }
        return a.map { $0! }.lexicographicallyPrecedes(b.map { $0! })
    }

    /// Whether `app` is a downloaded one (`Paths.bundledJobs`).
    public static func isDownloaded(_ app: URL) -> Bool {
        FileManager.default.fileExists(atPath: app.appending(path: Paths.bundledJobs).path)
    }

    /// Why `app` can't be installed where an updater staged it, for `bluezoned probe` to say. The updaters of the test
    /// releases swap the app and start its registered jobs again, which macOS refuses once the program changed, and then
    /// for the version they put back too. They ask the new version's probe before they stop anything, so its no keeps
    /// the old version running. Later updaters load the jobs afresh, and say so (`probe --install`).
    public static func stagedRefusal(_ app: URL, support: URL = Paths.support) -> String? {
        guard isDownloaded(app), app.standardizedFileURL.path.hasPrefix(support.standardizedFileURL.path + "/") else {
            return nil
        }
        return "Update it yourself, once: download the new version and drag it to Applications."
    }

    /// The designated requirement of `app` (`cdhash H"…"`, as the controller pins it), once its signature verifies
    /// strictly, every program nested in it too: nil for an app whose signature doesn't. The controller's own
    /// program is one of them, so an app that verifies is the one it ships in, as it was signed.
    public static func requirement(ofVerified app: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        let strict = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(code, strict, nil) == errSecSuccess else { return nil }
        var requirement: SecRequirement?
        var text: CFString?
        guard SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text else { return nil }
        return text as String
    }
}
