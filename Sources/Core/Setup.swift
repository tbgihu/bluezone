import Foundation
import Security

/// A downloaded install: the app holds its launchd jobs (`Paths.bundledJobs`) and registers them with SMAppService,
/// and launchd runs the controller, the guard and the updater from inside it.
public enum Setup {
    /// What macOS says of a registered job (SMAppService's status).
    public enum Job: Sendable {
        case notRegistered, enabled, requiresApproval, notFound
    }

    /// An app as the controller pins it: its designated requirement and its version.
    public struct Pin: Equatable, Sendable {
        public var requirement: String
        public var version: String

        public init(requirement: String, version: String) {
            self.requirement = requirement
            self.version = version
        }
    }

    /// What the window does about the jobs.
    public enum Step: Equatable, Sendable {
        /// Every job is enabled.
        case ready
        /// The app runs from anywhere but /Applications, the only copy the controller answers.
        case moveToApplications
        /// Bluezone is installed from source: this copy takes over once an administrator agrees, as two
        /// controllers would fight over the fans.
        case takeOver
        /// This copy replaced a newer installed version, downloaded or built from source: it is never pinned, and
        /// never takes over.
        case older(installed: String)
        /// A job isn't registered yet: register them all.
        case register
        /// Registered, and waiting for you to allow Bluezone in Login Items.
        case approve
        /// This copy replaced the installed one, whose controller answers only the app it pinned: once an
        /// administrator agrees, it pins this one and starts again.
        case replaced
    }

    /// `installed` is the pinned app, `this` this copy (nil when its signature doesn't verify).
    public static func step(inApplications: Bool, fromSource: Bool, installed: Pin?, this: Pin?, jobs: [Job]) -> Step {
        if !inApplications { return .moveToApplications }
        let other = installed.flatMap { installed in this.map { $0.requirement != installed.requirement } } ?? false
        if other, let installed, let this, isOlder(this.version, than: installed.version) {
            return .older(installed: installed.version)
        }
        if fromSource { return .takeOver }
        if jobs.contains(where: { $0 == .notRegistered || $0 == .notFound }) { return .register }
        if jobs.contains(.requiresApproval) { return .approve }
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

    /// Whether `app` is a downloaded one: it holds its launchd jobs.
    public static func isDownloaded(_ app: URL) -> Bool {
        FileManager.default.fileExists(atPath: app.appending(path: Paths.bundledJobs).path)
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
