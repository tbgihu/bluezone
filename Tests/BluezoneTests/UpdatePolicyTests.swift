import Foundation
import Testing
@testable import BluezoneCore

@Suite struct UpdatePolicyTests {
    @Test func automaticallyIsTheDefault() {
        #expect(Config().updates == .automatic)
        #expect(UpdateMode.allCases.map(\.title) == ["Automatically", "Download Only", "Manually"])
    }

    @Test func manuallyDoesNothingUnlessAsked() {
        #expect(UpdatePolicy.plan(mode: .manual, request: nil, status: nil) == .none)
        #expect(UpdatePolicy.plan(mode: .manual, request: .check, status: nil) == .check)
        #expect(UpdatePolicy.plan(mode: .manual, request: .install, status: UpdateStatus(state: .available, commit: "b")) == .install)
    }

    @Test func downloadOnlyPreparesButNeverInstallsByItself() {
        let ready = UpdateStatus(state: .ready, commit: "b")
        #expect(UpdatePolicy.plan(mode: .download, request: nil, status: nil) == .prepare)
        #expect(UpdatePolicy.plan(mode: .download, request: nil, status: ready) == .prepare)
        #expect(UpdatePolicy.plan(mode: .download, request: .check, status: nil) == .prepare)
        #expect(UpdatePolicy.plan(mode: .download, request: .install, status: ready) == .install)
    }

    /// Automatically installs a built commit once: one that didn't start (put back) isn't tried again by itself.
    @Test func automaticallyInstallsEachCommitOnce() {
        #expect(UpdatePolicy.plan(mode: .automatic, request: nil, status: nil) == .prepare)
        #expect(UpdatePolicy.plan(mode: .automatic, request: nil, status: UpdateStatus(state: .ready, commit: "b")) == .install)
        #expect(UpdatePolicy.plan(mode: .automatic, request: nil, status: UpdateStatus(state: .ready, commit: "b", tried: "a")) == .install)
        #expect(UpdatePolicy.plan(mode: .automatic, request: nil, status: UpdateStatus(state: .ready, commit: "b", tried: "b")) == .prepare)
        #expect(UpdatePolicy.plan(mode: .automatic, request: .install, status: UpdateStatus(state: .ready, commit: "b", tried: "b")) == .install)
        #expect(UpdatePolicy.interval == 7200)
    }

    @Test func statusFileRoundTripsAndReadsAsALine() throws {
        let status = UpdateStatus(state: .restored, commit: "abc", tried: "abc", checked: 1_800_000_000)
        #expect(Wire.decode(UpdateStatus.self, from: Wire.encode(status)) == status)
        // As the updater writes it, by hand.
        let written = try #require(Wire.decode(UpdateStatus.self, from: Data(#"{"state":"current","checked":1800000000}"#.utf8)))
        #expect(UpdatePolicy.line(written) == "Bluezone is up to date.")
        #expect(UpdatePolicy.line(status) == "The update didn’t start. The previous version is back.")
        #expect(UpdatePolicy.line(nil) == "")
    }

    /// An update refused for its signature is said in the window, and only Check Now is offered.
    @Test func anUnsignedUpdateIsShownAndNeverOfferedForInstall() throws {
        let written = try #require(Wire.decode(UpdateStatus.self, from: Data(#"{"state":"unsigned","commit":"b"}"#.utf8)))
        #expect(written.state == .unsigned)
        #expect(UpdatePolicy.line(written) == "Update not installed: not signed by a trusted key.")
        #expect(UpdatePolicy.action(written) == .check)
        #expect(UpdatePolicy.plan(mode: .automatic, request: nil, status: written) == .prepare)
    }
}

/// A downloaded install: what the window does about its launchd jobs, and the pin its controller takes.
@Suite struct SetupTests {
    @Test func theWindowRegistersThenAsksForApprovalThenIsReady() {
        let step = { (jobs: [Setup.Job]) in
            Setup.step(inApplications: true, fromSource: false, installed: nil, this: nil, jobs: jobs)
        }
        #expect(step([.notRegistered, .notRegistered, .notRegistered]) == .register)
        #expect(step([.enabled, .notFound, .enabled]) == .register)
        #expect(step([.requiresApproval, .requiresApproval, .requiresApproval]) == .approve)
        #expect(step([.enabled, .requiresApproval, .enabled]) == .approve)
        #expect(step([.enabled, .enabled, .enabled]) == .ready)
        #expect(Paths.jobs == [Paths.guardian, Paths.controller, Paths.updater], "the guard first")
    }

    @Test func onlyTheCopyInApplicationsTakesOverFromAnInstallFromSource() {
        let enabled: [Setup.Job] = [.enabled, .enabled, .enabled]
        let step = { (inApplications: Bool, fromSource: Bool, jobs: [Setup.Job]) in
            Setup.step(inApplications: inApplications, fromSource: fromSource, installed: nil, this: nil, jobs: jobs)
        }
        #expect(step(false, false, enabled) == .moveToApplications)
        #expect(step(false, true, []) == .moveToApplications, "moved there, it replaces the app built from source")
        #expect(step(true, true, enabled) == .takeOver)
        #expect(step(true, true, []) == .takeOver, "never registered beside it: two controllers would fight")
        let source = Setup.Pin(requirement: "cdhash H\"aa\"", version: "0.2.0")
        let older = Setup.Pin(requirement: "cdhash H\"bb\"", version: "0.1.9")
        let newer = Setup.Pin(requirement: "cdhash H\"bb\"", version: "0.2.1")
        #expect(Setup.step(inApplications: true, fromSource: true, installed: source, this: older, jobs: [])
                == .older(installed: "0.2.0"), "an older copy never takes over")
        #expect(Setup.step(inApplications: true, fromSource: true, installed: source, this: newer, jobs: []) == .takeOver)
    }

    @Test func aCopyDraggedOverTheInstalledOneIsPinnedUnlessItIsOlder() {
        let enabled: [Setup.Job] = [.enabled, .enabled, .enabled]
        let installed = Setup.Pin(requirement: "cdhash H\"aa\"", version: "0.2.0")
        let step = { (this: Setup.Pin?, jobs: [Setup.Job]) in
            Setup.step(inApplications: true, fromSource: false, installed: installed, this: this, jobs: jobs)
        }
        #expect(step(installed, enabled) == .ready, "the same download again: the same pin")
        #expect(step(Setup.Pin(requirement: "cdhash H\"bb\"", version: "0.3.0"), enabled) == .replaced)
        #expect(step(Setup.Pin(requirement: "cdhash H\"bb\"", version: "0.2.0"), enabled) == .replaced)
        #expect(step(Setup.Pin(requirement: "cdhash H\"bb\"", version: "0.3.0"), [.requiresApproval]) == .approve,
                "registration follows first")
        #expect(step(Setup.Pin(requirement: "cdhash H\"bb\"", version: "0.1.9"), enabled) == .older(installed: "0.2.0"))
        #expect(step(Setup.Pin(requirement: "cdhash H\"bb\"", version: "0.1.9"), []) == .older(installed: "0.2.0"),
                "never registered either")
        #expect(step(nil, enabled) == .ready, "a copy whose signature doesn't verify is never pinned")
        let unversioned = Setup.Pin(requirement: "cdhash H\"aa\"", version: "")
        #expect(Setup.step(inApplications: true, fromSource: false, installed: unversioned,
                           this: Setup.Pin(requirement: "cdhash H\"bb\"", version: "0.1.0"), jobs: enabled) == .replaced)
    }

    @Test func versionsCompareByNumberNotByText() {
        #expect(Setup.isOlder("0.1.0", than: "0.2.0"))
        #expect(Setup.isOlder("0.9.0", than: "0.10.0"))
        #expect(Setup.isOlder("1.2.3", than: "2.0.0"))
        #expect(!Setup.isOlder("0.2.0", than: "0.2.0"))
        #expect(!Setup.isOlder("0.10.0", than: "0.9.9"))
        #expect(!Setup.isOlder("0.1.0", than: ""))
        #expect(!Setup.isOlder("0.1", than: "0.2.0"))
    }

    @Test func aDownloadedAppHoldsItsJobs() throws {
        let app = FileManager.default.temporaryDirectory.appending(path: "Setup-\(UUID().uuidString).app")
        defer { try? FileManager.default.removeItem(at: app) }
        try FileManager.default.createDirectory(at: app.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        #expect(!Setup.isDownloaded(app))
        try FileManager.default.createDirectory(at: app.appending(path: Paths.bundledJobs), withIntermediateDirectories: true)
        #expect(Setup.isDownloaded(app))
    }

    /// With the real codesign: the pin is what `codesign -d -r-` says, and an app changed after signing has none.
    @Test func thePinIsTheVerifiedAppsDesignatedRequirementAndAChangedAppHasNone() throws {
        let app = FileManager.default.temporaryDirectory.appending(path: "Pin-\(UUID().uuidString).app")
        defer { try? FileManager.default.removeItem(at: app) }
        let macOS = app.appending(path: "Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try run("/usr/bin/lipo", "/usr/bin/true", "-thin", "arm64e", "-output", macOS.appending(path: "Bluezone").path)
        try run("/usr/bin/lipo", "/usr/bin/true", "-thin", "arm64e", "-output", macOS.appending(path: "bluezoned").path)
        let info: [String: Any] = ["CFBundleExecutable": "Bluezone", "CFBundleIdentifier": Paths.identifier]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appending(path: "Contents/Info.plist"))
        try run("/usr/bin/codesign", "--force", "--sign", "-", macOS.appending(path: "bluezoned").path)
        try run("/usr/bin/codesign", "--force", "--sign", "-", app.path)

        let pin = try #require(Setup.requirement(ofVerified: app))
        #expect(pin.hasPrefix("cdhash H\""))
        let said = try run("/usr/bin/codesign", "-d", "-r-", app.path)
        #expect(said.contains("designated => \(pin)"))

        try Data("changed".utf8).write(to: macOS.appending(path: "bluezoned"))
        #expect(Setup.requirement(ofVerified: app) == nil)
    }

    @discardableResult
    private func run(_ program: String, _ arguments: String...) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(filePath: program)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "\(program) \(arguments)")
        return String(decoding: data, as: UTF8.self)
    }
}
