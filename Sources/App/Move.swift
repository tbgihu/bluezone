import AppKit

/// A downloaded Bluezone's one place, /Applications: moving a copy there, one copy running at a time, and the other
/// copies put in the Trash (`Copies`).
@MainActor
enum Move {
    private static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    private static var here: URL { Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL }

    static var inApplications: Bool { here == Paths.app.resolvingSymlinksInPath().standardizedFileURL }

    /// Whether a copy with a window already runs, which is brought forward: then this one quits.
    static func yieldToRunning() -> Bool {
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Paths.identifier).filter {
            $0 != NSRunningApplication.current && $0.activationPolicy == .regular && !$0.isTerminated && $0.bundleURL != nil
        }
        let handedOver = CommandLine.arguments.contains(Copies.handedOver)
        guard let front = Copies.yields(to: others.compactMap(\.bundleURL), handedOver: handedOver),
              let running = others.first(where: { $0.bundleURL == front }) else { return false }
        running.activate()
        return true
    }

    /// What `tidy` did.
    enum Tidied {
        /// Nothing to tell.
        case nothing
        /// The copy to use is another, which opens as this one quits.
        case leaving
        /// A sentence, and the copy to offer when one newer than this, in /Applications, is elsewhere.
        case tell(String, newer: Copies.Copy?)
    }

    /// At launch, for a downloaded copy: puts the older copies in /Applications and ~/Applications in the Trash, and
    /// opens the copy to use instead of this one when it is another.
    static func tidy() -> Tidied {
        let this = Copies.Copy(url: here, version: version)
        let plan = Copies.plan(found: Copies.find(in: Copies.folders), this: this)
        let manager = FileManager.default
        // This copy goes to the Trash only once the one to use has opened.
        let trashed = plan.trash.filter { $0 == this.url || (try? manager.trashItem(at: $0, resultingItemURL: nil)) != nil }
        if plan.keeper.url != this.url, !inApplications {
            open(plan.keeper.url) {
                if trashed.contains(this.url) { try? manager.trashItem(at: this.url, resultingItemURL: nil) }
            }
            return .leaving
        }
        let others = trashed.filter { $0 != this.url }
        if plan.keeper.url != this.url {
            let text = "A newer Bluezone, \(plan.keeper.version), is in \(Copies.folder(plan.keeper.url)). Use it to "
                + "move it here."
            return .tell((Copies.trashed(others).map { $0 + " " } ?? "") + text, newer: plan.keeper)
        }
        return Copies.trashed(others).map { .tell($0, newer: nil) } ?? .nothing
    }

    /// Opens the copy at `app` as a new instance, handed over to, and told to switch to the release where
    /// `switching`, then `before` runs and this one quits.
    static func open(_ app: URL, switching: Bool = false, before: @escaping @MainActor () -> Void = {}) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = [Copies.handedOver] + (switching ? [Copies.switching] : [])
        NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
            Task { @MainActor in
                guard error == nil else { return }
                before()
                NSApp.terminate(nil)
            }
        }
    }

    /// Copies this app to /Applications: checks the copy's signature is this one's, takes the quarantine off it, puts
    /// the copy there in the Trash (with an administrator's password where only one can), opens the new one and
    /// quits, leaving this copy in the Trash too where it can be; the new one goes on to switch to the release where
    /// `switching`. `failed` runs when it couldn't, with why, or nil when the password was cancelled.
    static func toApplications(switching: Bool = false, failed: @escaping @MainActor (String?) -> Void) {
        let manager = FileManager.default
        guard let requirement = Setup.requirement(ofVerified: here) else {
            return failed("This copy of Bluezone is damaged. Download it again.")
        }
        let copy: URL
        do {
            let scratch = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: Paths.app,
                                          create: true)
            copy = scratch.appending(path: Paths.app.lastPathComponent)
            try manager.copyItem(at: here, to: copy)
        } catch {
            return failed("Bluezone couldn’t be copied to Applications.")
        }
        Copies.clearQuarantine(at: copy)
        guard Setup.requirement(ofVerified: copy) == requirement else {
            try? manager.removeItem(at: copy.deletingLastPathComponent())
            return failed("Bluezone couldn’t be copied to Applications.")
        }
        let placed = {
            try? manager.removeItem(at: copy.deletingLastPathComponent())
            let source = here
            open(Paths.app, switching: switching) { try? manager.trashItem(at: source, resultingItemURL: nil) }
        }
        let there = manager.fileExists(atPath: Paths.app.path)
        if !there || (try? manager.trashItem(at: Paths.app, resultingItemURL: nil)) != nil {
            if (try? manager.moveItem(at: copy, to: Paths.app)) != nil { return placed() }
            if !there {
                try? manager.removeItem(at: copy.deletingLastPathComponent())
                return failed("Bluezone couldn’t be copied to Applications.")
            }
        }
        // The copy there is root's, as the controller made it: only an administrator may replace it.
        Task { @MainActor in
            do {
                let authorization = try await NSWorkspace.shared.requestAuthorization(to: .replaceFile)
                _ = try FileManager(authorization: authorization).replaceItemAt(Paths.app, withItemAt: copy)
                placed()
            } catch {
                try? manager.removeItem(at: copy.deletingLastPathComponent())
                let cancelled = (error as? CocoaError)?.code == .userCancelled
                failed(cancelled ? nil : "Bluezone couldn’t replace the copy in Applications.")
            }
        }
    }

    /// Whether this copy is in /Applications now, moved there by hand.
    static func movedByHand() -> Bool {
        guard Copies.copy(at: Paths.app)?.version == version, let there = Setup.requirement(ofVerified: Paths.app) else {
            return false
        }
        return there == Setup.requirement(ofVerified: here)
    }
}

/// A release opened where Bluezone is built from source asks once: Switch to Release or Keep Source Build
/// (`Channel.arrival`). One install, one set of jobs and one copy running, whichever is chosen.
@MainActor
enum Switching {
    enum Answer {
        /// Nothing was asked.
        case proceed
        /// Switch to Release: every other copy has quit, and the takeover comes next.
        case switchToRelease
        /// Keep Source Build: this copy is in the Trash where it could be, and quits.
        case keep
    }

    /// Asks, unless this copy was told to switch already or there is nothing to ask.
    static func ask() -> Answer {
        let switching = CommandLine.arguments.contains(Copies.switching)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let arrival = Channel.arrival(installed: Jobs.channel, switching: switching, version: version,
                                      installedVersion: Jobs.installedVersion)
        guard let question = Channel.question(arrival, place: place) else {
            return switching && Jobs.channel == .source ? .switchToRelease : .proceed
        }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = question.message
        alert.informativeText = question.text
        for title in question.buttons { alert.addButton(withTitle: title) }
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        if question.buttons.count == 2, alert.runModal() == .alertFirstButtonReturn {
            quitOthers()
            return .switchToRelease
        }
        if question.buttons.count == 1 { alert.runModal() }
        if place != .readOnly { try? FileManager.default.trashItem(at: Bundle.main.bundleURL, resultingItemURL: nil) }
        return .keep
    }

    /// Where this copy is: a disk image, or a translocated copy, is read-only.
    private static var place: Channel.Place {
        if Move.inApplications { return .applications }
        let values = try? Bundle.main.bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey])
        return values?.volumeIsReadOnly == false ? .elsewhere : .readOnly
    }

    /// Quits the other copies running, the source build's window among them: one copy runs at a time.
    private static func quitOthers() {
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Paths.identifier).filter {
            $0 != NSRunningApplication.current
        }
        for other in others { other.terminate() }
        for _ in 0..<50 where others.contains(where: { !$0.isTerminated }) { RunLoop.current.run(until: .now + 0.1) }
    }
}
