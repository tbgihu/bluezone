import Foundation
import Testing
@testable import BluezoneCore

/// A downloaded Bluezone's one place: the copies found, which is used, which go to the Trash, and which runs.
@Suite struct CopiesTests {
    private let applications = URL(filePath: "/Applications", directoryHint: .isDirectory)
    private let home = URL(filePath: "/Users/someone/Applications", directoryHint: .isDirectory)
    private var canonical: URL { applications.appending(path: "Bluezone.app") }

    private func copy(_ folder: URL, _ name: String, _ version: String) -> Copies.Copy {
        Copies.Copy(url: folder.appending(path: name), version: version)
    }

    private func plan(_ found: [Copies.Copy], this: Copies.Copy) -> Copies.Plan {
        Copies.plan(found: found, this: this, canonical: canonical, in: [applications, home])
    }

    @Test func theNewestWinsAndTheOthersGoToTheTrash() {
        let installed = copy(applications, "Bluezone.app", "0.1.0")
        let second = copy(applications, "Bluezone 2.app", "0.1.0")
        let mine = copy(home, "Bluezone.app", "0.1.1")
        let result = plan([installed, second, mine], this: installed)
        #expect(result.keeper == mine)
        #expect(result.trash == [second.url], "never the copy in /Applications: only a newer copy moved over it replaces it")
    }

    @Test func atTheSameVersionTheCopyInApplicationsWins() {
        let installed = copy(applications, "Bluezone.app", "0.2.0")
        let mine = copy(home, "Bluezone.app", "0.2.0")
        let result = plan([installed, mine], this: mine)
        #expect(result.keeper == installed)
        #expect(result.trash == [mine.url], "this copy too, once the one to use has opened")
    }

    @Test func aDiskImagesCopyIsMovedNotTrashed() {
        let image = copy(URL(filePath: "/Volumes/Bluezone"), "Bluezone.app", "0.3.0")
        let installed = copy(applications, "Bluezone.app", "0.2.0")
        let result = plan([installed], this: image)
        #expect(result.keeper == image, "it is newer: Move to Applications")
        #expect(result.trash.isEmpty)

        let same = copy(URL(filePath: "/Volumes/Bluezone"), "Bluezone.app", "0.2.0")
        let again = plan([installed], this: same)
        #expect(again.keeper == installed, "the installed one opens instead")
        #expect(again.trash.isEmpty, "outside the folders looked in")
    }

    @Test func aVersionThatIsntOneLosesToAnyThatIs() {
        let installed = copy(applications, "Bluezone.app", "0.1.0")
        let odd = copy(home, "Bluezone.app", "nightly")
        #expect(plan([installed, odd], this: odd).keeper == installed)
        #expect(plan([], this: odd).keeper == odd, "alone, it is the one")
    }

    @Test func versionsCompareByNumber() {
        let installed = copy(applications, "Bluezone.app", "0.9.0")
        let mine = copy(home, "Bluezone.app", "0.10.0")
        #expect(plan([installed, mine], this: installed).keeper == mine)
    }

    @Test func oneCopyRunsAtATime() {
        let mine = home.appending(path: "Bluezone.app")
        #expect(Copies.yields(to: [], handedOver: false, canonical: canonical) == nil)
        #expect(Copies.yields(to: [mine], handedOver: false, canonical: canonical) == mine)
        #expect(Copies.yields(to: [mine, canonical], handedOver: false, canonical: canonical) == canonical,
                "the installed one comes forward first")
        #expect(Copies.yields(to: [mine], handedOver: true, canonical: canonical) == nil,
                "opened by another copy on its way out, as Move to Applications does")
    }

    @Test func whatWentToTheTrashIsOneSentence() {
        #expect(Copies.trashed([]) == nil)
        let home = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications/Bluezone.app")
        #expect(Copies.trashed([home]) == "An older copy of Bluezone, in ~/Applications, is in the Trash.")
        #expect(Copies.trashed([home, canonical]) == "2 older copies of Bluezone are in the Trash.")
        #expect(Copies.folder(canonical) == "/Applications")
    }

    /// With real folders: a copy is a downloaded Bluezone, found by its bundle identifier whatever it is named.
    @Test func copiesAreFoundByTheirIdentifier() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Copies-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        func app(_ name: String, _ identifier: String, downloaded: Bool = true) throws {
            let contents = folder.appending(path: "\(name).app/Contents")
            try FileManager.default.createDirectory(at: contents.appending(path: downloaded ? "Library/LaunchDaemons" : "MacOS"),
                                                    withIntermediateDirectories: true)
            let info: [String: Any] = ["CFBundleIdentifier": identifier, "CFBundleShortVersionString": "0.1.1"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: contents.appending(path: "Info.plist"))
        }
        try app("Bluezone", Paths.identifier)
        try app("Bluezone copy", Paths.identifier)
        try app("Built", Paths.identifier, downloaded: false)
        try app("Other", "com.example.other")
        let found = Copies.find(in: [folder]).map(\.url.lastPathComponent).sorted()
        #expect(found == ["Bluezone copy.app", "Bluezone.app"])
        #expect(Copies.find(in: [folder]).allSatisfy { $0.version == "0.1.1" })
    }

    /// With a real extended attribute: the copy moved to /Applications doesn't ask again.
    @Test func theQuarantineComesOffEveryItem() throws {
        let app = FileManager.default.temporaryDirectory.appending(path: "Quarantine-\(UUID().uuidString).app")
        defer { try? FileManager.default.removeItem(at: app) }
        let program = app.appending(path: "Contents/MacOS/Bluezone")
        try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: program)
        let value = Array("0083;00000000;Safari;".utf8)
        for path in [app.path, program.path] {
            #expect(setxattr(path, "com.apple.quarantine", value, value.count, 0, 0) == 0)
        }
        #expect(Copies.clearQuarantine(at: app))
        for path in [app.path, program.path] {
            #expect(getxattr(path, "com.apple.quarantine", nil, 0, 0, 0) == -1)
        }
        #expect(Copies.clearQuarantine(at: app), "nothing to take off is fine")
    }
}

/// The sheets that walk you through what only you can do.
@Suite struct WalkthroughTests {
    @Test func everyWalkthroughHasNumberedStepsAndOneButton() {
        let all = [Walkthrough.loginItems, .moveByHand] + [Setup.Step.takeOver, .replaced].compactMap(Walkthrough.administrator)
        #expect(all.count == 4)
        for walkthrough in all {
            #expect((2...4).contains(walkthrough.steps.count), "\(walkthrough.title)")
            #expect(walkthrough.steps.allSatisfy { $0.hasSuffix(".") })
            #expect(!walkthrough.action.isEmpty)
        }
        #expect(Walkthrough.loginItems.action == "Open Login Items")
        #expect(Walkthrough.administrator(.ready) == nil)
        #expect(Walkthrough.administrator(.takeOver)?.kind == .administrator(command: "takeover"))
        #expect(Walkthrough.administrator(.replaced)?.kind == .administrator(command: "adopt"))
    }

    @Test func onlyMovingByHandShowsTheIconToDrag() {
        #expect(Walkthrough.moveByHand.dragsIcon)
        #expect(!Walkthrough.loginItems.dragsIcon, "macOS lists the background items by itself")
        #expect(Walkthrough.administrator(.takeOver)?.dragsIcon == false)
    }

    @Test func loginItemsAreDoneOnceEveryJobIsEnabled() {
        #expect(Walkthrough.allowed([.enabled, .enabled, .enabled]))
        #expect(!Walkthrough.allowed([.enabled, .requiresApproval, .enabled]))
        #expect(!Walkthrough.allowed([.enabled, .notRegistered, .enabled]))
        #expect(!Walkthrough.allowed([]))
    }

    @Test func noWordHoldsADashOrMiddleDot() {
        let all = [Walkthrough.loginItems, .moveByHand] + [Setup.Step.takeOver, .replaced].compactMap(Walkthrough.administrator)
        for text in all.flatMap({ [$0.title, $0.action] + $0.steps }) {
            #expect(!text.contains { "\u{2014}\u{2013}\u{00B7}".contains($0) }, "\(text)")
        }
    }
}

/// Settings' "Updates from" line.
@Suite struct UpdateSourceTests {
    @Test func aDownloadedCopyUpdatesFromTheReleases() {
        #expect(UpdateSource.line(downloaded: true, gitConfig: nil) == "Signed releases on github.com/tbgihu/bluezone")
    }

    @Test func oneBuiltFromSourceUpdatesFromItsOrigin() {
        let config = """
            [core]
            \trepositoryformatversion = 0
            [remote "upstream"]
            \turl = https://example.com/other.git
            [remote "origin"]
            \turl = https://github.com/tbgihu/bluezone.git
            \tfetch = +refs/heads/*:refs/remotes/origin/*
            """
        #expect(UpdateSource.origin(in: config) == "https://github.com/tbgihu/bluezone.git")
        #expect(UpdateSource.line(downloaded: false, gitConfig: config) == "Signed commits on github.com/tbgihu/bluezone")
        #expect(UpdateSource.line(downloaded: false, gitConfig: "[remote \"origin\"]\n\turl = /Users/someone/bluezone\n")
                == "Signed commits in /Users/someone/bluezone")
        #expect(UpdateSource.line(downloaded: false, gitConfig: "[core]\n") == nil)
        #expect(UpdateSource.line(downloaded: false, gitConfig: nil) == nil)
    }
}

/// Where the installed Bluezone came from, and what a release opened over a build from source asks.
@Suite struct ChannelTests {
    @Test func theRecordWinsElseWhatIsInstalledSays() {
        #expect(Channel.installed(recorded: "release\n", fromSource: true, downloaded: false) == .release)
        #expect(Channel.installed(recorded: "source", fromSource: false, downloaded: true) == .source)
        #expect(Channel.installed(recorded: nil, fromSource: true, downloaded: true) == .source,
                "a release dragged over a build from source, before any record")
        #expect(Channel.installed(recorded: "", fromSource: false, downloaded: true) == .release)
        #expect(Channel.installed(recorded: "other", fromSource: false, downloaded: false) == nil)
        #expect(Channel.installed(recorded: nil, fromSource: false, downloaded: false) == nil, "not installed")
    }

    @Test func settingsSaysWhereItCameFrom() {
        #expect(Channel.source.title == "Source build")
        #expect(Channel.release.title == "Release from GitHub")
        #expect(Channel(rawValue: "source") == .source && Channel(rawValue: "release") == .release,
                "the words client.channel holds, as the scripts write them")
    }

    @Test func onlyABuildFromSourceMakesAReleaseAsk() {
        let arrival = { (installed: Channel?, switching: Bool, version: String) in
            Channel.arrival(installed: installed, switching: switching, version: version, installedVersion: "0.1.2")
        }
        #expect(arrival(.source, false, "0.1.2") == .ask)
        #expect(arrival(.source, false, "0.2.0") == .ask)
        #expect(arrival(.source, true, "0.1.2") == .proceed, "told to switch already: asked once")
        #expect(arrival(.release, false, "0.1.2") == .proceed)
        #expect(arrival(nil, false, "0.1.2") == .proceed, "nothing installed")
        #expect(arrival(.source, false, "0.1.1") == .older(installed: "0.1.2"))
        #expect(Channel.arrival(installed: .source, switching: false, version: "0.1.0", installedVersion: nil) == .ask)
    }

    @Test func itAsksSwitchOrKeepAndAnOlderCopyCanOnlyKeep() throws {
        #expect(Channel.question(.proceed, place: .elsewhere) == nil)
        let ask = try #require(Channel.question(.ask, place: .readOnly))
        #expect(ask.buttons == ["Switch to Release", "Keep Source Build"])
        #expect(ask.text.hasSuffix("Keep Source Build quits."), "a disk image's copy stays on it")
        #expect(try #require(Channel.question(.ask, place: .elsewhere)).text
            .hasSuffix("Keep Source Build puts this copy in the Trash."))
        #expect(try #require(Channel.question(.ask, place: .applications)).text.contains("run make install"),
                "it replaced the source build's app")
        let older = try #require(Channel.question(.older(installed: "0.1.2"), place: .readOnly))
        #expect(older.buttons == ["Keep Source Build"])
        #expect(older.message.contains("0.1.2"))
    }

    @Test func noWordHoldsADashOrMiddleDot() {
        let places: [Channel.Place] = [.applications, .readOnly, .elsewhere]
        let questions = places.flatMap { place in
            [Channel.Arrival.ask, .older(installed: "0.1.2")].compactMap { Channel.question($0, place: place) }
        }
        #expect(questions.count == 6)
        for text in questions.flatMap({ [$0.message, $0.text] + $0.buttons }) {
            #expect(!text.contains { "\u{2014}\u{2013}\u{00B7}".contains($0) }, "\(text)")
        }
    }

    @Test func switchingAndUsingACopyAreTwoWalkthroughs() {
        #expect(Walkthrough.administrator(.takeOver)?.title == "Switch Bluezone to this release")
        #expect(Walkthrough.administrator(.replaced)?.title == "Use this copy of Bluezone")
        #expect(Copies.switching != Copies.handedOver)
    }
}
