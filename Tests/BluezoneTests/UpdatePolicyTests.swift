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

    /// Automatically installs a new version at once.
    @Test func automaticallyInstallsEachCommitOnce() {
        #expect(UpdatePolicy.plan(mode: .automatic, request: nil, status: nil) == .prepare)
        #expect(UpdatePolicy.plan(mode: .automatic, request: nil, status: UpdateStatus(state: .ready, commit: "b")) == .install)
        #expect(UpdatePolicy.plan(mode: .automatic, request: nil, status: UpdateStatus(state: .ready, commit: "b", tried: "a")) == .install)
        #expect(UpdatePolicy.interval == 7200)
    }

    /// One that didn't start is tried again a few times, further apart each time, then only when asked; a newer one
    /// starts afresh.
    @Test func automaticallyTriesAVersionThatDidntStartAgainAFewTimes() {
        let tried = Date(timeIntervalSince1970: 1_800_000_000)
        func plan(_ tries: Int?, after hours: Double, state: UpdateStatus.State = .restored, commit: String = "b",
                  mode: UpdateMode = .automatic, request: UpdateRequest? = nil) -> UpdatePlan {
            UpdatePolicy.plan(mode: mode, request: request,
                              status: UpdateStatus(state: state, commit: commit, tried: "b", tries: tries,
                                                   triedAt: tried.timeIntervalSince1970),
                              now: tried + hours * 3600)
        }
        #expect(plan(1, after: 0.1) == .prepare)
        #expect(plan(1, after: 2) == .install)
        #expect(plan(2, after: 2) == .prepare)
        #expect(plan(2, after: 8) == .install)
        #expect(plan(3, after: 8) == .prepare)
        #expect(plan(3, after: 24) == .install)
        #expect(plan(4, after: 1000) == .prepare, "given up")
        #expect(plan(4, after: 0, request: .install) == .install, "but for a click")
        #expect(plan(nil, after: 2) == .install, "a status from before the tries were counted")
        #expect(plan(1, after: 2, state: .failed) == .install, "neither version ran")
        #expect(plan(1, after: 2, state: .offline) == .prepare)
        #expect(plan(4, after: 0, state: .ready, commit: "c") == .install, "a newer one")
        #expect(plan(1, after: 2, mode: .download) == .prepare)
        #expect(plan(1, after: 2, mode: .manual) == .none)
    }

    @Test func theWindowSaysWhatHappenedToAVersionThatDidntStart() {
        let status = { UpdateStatus(state: .restored, commit: "b", tried: "b", tries: $0, triedAt: 0) }
        let back = "The new version didn’t start, so the previous one is back. "
        #expect(UpdatePolicy.line(status(1), mode: .automatic) == back + "Bluezone tries again by itself.")
        #expect(UpdatePolicy.line(status(4), mode: .automatic) == back + "Install it to try again.")
        #expect(UpdatePolicy.line(status(1), mode: .download) == back + "Install it to try again.")
        #expect(UpdatePolicy.action(status(4)) == .install)
    }

    @Test func statusFileRoundTripsAndReadsAsALine() throws {
        let status = UpdateStatus(state: .restored, commit: "abc", tried: "abc", checked: 1_800_000_000)
        #expect(Wire.decode(UpdateStatus.self, from: Wire.encode(status)) == status)
        // As the updater writes it, by hand.
        let written = try #require(Wire.decode(UpdateStatus.self, from: Data(#"{"state":"current","checked":1800000000}"#.utf8)))
        #expect(UpdatePolicy.line(written, mode: .automatic) == "Bluezone is up to date.")
        #expect(UpdatePolicy.line(nil, mode: .automatic) == "")
    }

    /// An update refused for its signature is said in the window, and only Check Now is offered.
    @Test func anUnsignedUpdateIsShownAndNeverOfferedForInstall() throws {
        let written = try #require(Wire.decode(UpdateStatus.self, from: Data(#"{"state":"unsigned","commit":"b"}"#.utf8)))
        #expect(written.state == .unsigned)
        #expect(UpdatePolicy.line(written, mode: .automatic) == "Update not installed: not signed by a trusted key.")
        #expect(UpdatePolicy.action(written) == .check)
        #expect(UpdatePolicy.plan(mode: .automatic, request: nil, status: written) == .prepare)
    }
}

/// A downloaded install: what the window does about its launchd jobs, and the pin its controller takes.
@Suite struct SetupTests {
    private func step(inApplications: Bool = true, channel: Channel? = .release, installed: Setup.Pin? = nil,
                      this: Setup.Pin? = nil, placed: Bool = true) -> Setup.Step {
        Setup.step(inApplications: inApplications, channel: channel, installed: installed, this: this, placed: placed)
    }

    @Test func aDownloadedCopyIsSetUpOnceItIsInApplications() {
        let pin = Setup.Pin(requirement: "cdhash H\"aa\"", version: "0.2.0")
        #expect(step(inApplications: false, placed: false) == .moveToApplications)
        #expect(step(channel: nil, this: pin, placed: false) == .setUp, "the first time")
        #expect(step(installed: pin, this: pin) == .ready)
        #expect(step(installed: Setup.Pin(requirement: "cdhash H\"bb\"", version: "0.1.2"), this: pin, placed: false) == .setUp,
                "over the test releases, whose jobs ran from inside the app")
    }

    @Test func onlyTheCopyInApplicationsTakesOverFromAnInstallFromSource() {
        #expect(step(inApplications: false, channel: .source) == .moveToApplications,
                "moved there, it replaces the app built from source")
        #expect(step(channel: .source) == .takeOver)
        let source = Setup.Pin(requirement: "cdhash H\"aa\"", version: "0.2.0")
        let older = Setup.Pin(requirement: "cdhash H\"bb\"", version: "0.1.9")
        let newer = Setup.Pin(requirement: "cdhash H\"bb\"", version: "0.2.1")
        #expect(step(channel: .source, installed: source, this: older) == .older(installed: "0.2.0"),
                "an older copy never takes over")
        #expect(step(channel: .source, installed: source, this: newer) == .takeOver)
    }

    @Test func aCopyDraggedOverTheInstalledOneIsSetUpUnlessItIsOlder() {
        let installed = Setup.Pin(requirement: "cdhash H\"aa\"", version: "0.2.0")
        let dragged = { Setup.Pin(requirement: "cdhash H\"bb\"", version: $0) }
        #expect(step(installed: installed, this: installed) == .ready, "the same download again: the same pin")
        #expect(step(installed: installed, this: dragged("0.3.0")) == .replaced)
        #expect(step(installed: installed, this: dragged("0.2.0")) == .replaced)
        #expect(step(installed: installed, this: dragged("0.1.9")) == .older(installed: "0.2.0"))
        #expect(step(installed: installed, this: dragged("0.1.9"), placed: false) == .older(installed: "0.2.0"))
        #expect(step(installed: installed, this: nil) == .ready, "a copy whose signature doesn't verify is never pinned")
        #expect(step(installed: Setup.Pin(requirement: "cdhash H\"aa\"", version: ""), this: dragged("0.1.0")) == .replaced)
    }

    /// The updaters of the test releases ask a release they staged whether it can run, and must be told no.
    @Test func aReleaseStagedByAnOldUpdaterRefuses() throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "Support-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: support) }
        for stage in ["update/stage", "update/release"] {
            let app = support.appending(path: "\(stage)/Bluezone.app")
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            #expect(Setup.stagedRefusal(app, support: support) == nil, "built from source, it is installed as before")
            try FileManager.default.createDirectory(at: app.appending(path: Paths.bundledJobs), withIntermediateDirectories: true)
            #expect(Setup.stagedRefusal(app, support: support) != nil)
            #expect(Setup.stagedRefusal(app, support: support.appending(path: "other")) == nil, "in Applications")
        }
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
