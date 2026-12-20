#if DEBUG
import AppKit

/// Debug builds only: `Bluezone --snapshot <dir>` renders the window in each state it can be in, the Settings window
/// and a report, as `<state>-light.png` and `<state>-dark.png` at twice the size, from invented statuses, never this
/// Mac's.
@MainActor
enum Snapshot {
    static func run(to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            func shoot(_ window: NSWindow, _ state: String) {
                write(window, to: folder.appending(path: "\(state)-\(name).png"))
            }
            func shootMain(_ state: String, _ pose: (WindowController) -> Void, smallest: Bool = false) {
                let controller = WindowController(connection: FakeController(), notifies: false)
                controller.window.appearance = NSAppearance(named: appearance)
                controller.window.setContentSize(smallest ? controller.window.contentMinSize : NSSize(width: 680, height: 660))
                pose(controller)
                shoot(controller.window, smallest ? "smallest-\(state)" : state)
            }
            for (state, pose) in poses { shootMain(state, pose) }
            // The smallest window, where the words have the least room.
            for (state, pose) in poses where smallest.contains(state) { shootMain(state, pose, smallest: true) }
            for (state, status) in settings {
                let controller = SettingsController(installed: Channel.release.title,
                                                    source: "Signed releases on github.com/tbgihu/bluezone") { _, _ in }
                controller.window.appearance = NSAppearance(named: appearance)
                controller.show(status)
                shoot(controller.window, "settings-\(state)")
            }
            for (state, guide) in guides {
                let sheet = WalkthroughSheet(guide, perform: { _ in }, done: { false })
                sheet.window.appearance = NSAppearance(named: appearance)
                shoot(sheet.window, "guide-\(state)")
            }
            let long = Array(repeating: FakeController.report, count: 6).joined(separator: "\n")
            for (state, report) in [("report", FakeController.report), ("report-long", long)] {
                let sheet = ReportSheet(report)
                sheet.window.appearance = NSAppearance(named: appearance)
                shoot(sheet.window, state)
            }
        }
    }

    private static let guides: [(String, Walkthrough)] = [
        ("login-items", .loginItems), ("set-up", Walkthrough.administrator(.setUp)!), ("takeover", Walkthrough.administrator(.takeOver)!),
        ("adopt", Walkthrough.administrator(.replaced)!), ("move", .moveByHand),
    ]

    private static let smallest = ["custom-selected", "check-needed", "check-failed", "update-waiting", "sustained-all", "finding"]

    private static func updating(_ mode: UpdateMode, _ state: UpdateStatus.State) -> Status {
        var status = status(.controlling, .everyday, temperature: 74.8, percent: 35)
        status.updates = mode
        status.update = UpdateStatus(state: state, commit: "9d81b2c04e5f")
        return status
    }

    private static let settings: [(String, Status?)] = [
        ("automatic", updating(.automatic, .current)), ("ready", updating(.download, .ready)),
        ("checking", updating(.manual, .checking)), ("failed", updating(.automatic, .failed)), ("unreachable", nil),
    ]

    private static let fan = (minimum: 1000.0, maximum: 4900.0)

    private static func status(_ state: Status.State, _ preset: Preset, temperature: Double, percent: Double,
                               custom: Curve? = nil, known: Bool = true) -> Status {
        let actual = percent / 100 * fan.maximum
        var status = Status(state: state, preset: preset, custom: custom, temperature: temperature,
                            fans: [FanStatus(actual: actual, target: actual, minimum: fan.minimum, maximum: fan.maximum)],
                            update: UpdateStatus(state: .current), version: "0.1.0", build: "12", commit: "4f2a9c1e7b30")
        status.measured = [known ? FakeController.learned : Measured(from: 0, typical: [])]
        status.check = CheckStatus(state: .passed)
        return status
    }

    private static let custom = Curve([.init(55, 25), .init(70, 33.5), .init(80, 52), .init(86.5, 81.5), .init(90, 100)])
    private static let quiet = Curve([.init(50, 20), .init(85, 37), .init(110, 100)])

    private static func checking(_ check: CheckStatus, _ state: Status.State = .off) -> Status {
        var status = status(state, .off, temperature: 58.2, percent: state == .checking ? 65 : check.state == .failed ? 100 : 24, known: false)
        status.check = check
        return status
    }

    private static let since = Date(timeIntervalSince1970: 1_794_700_000)

    private static let poses: [(String, (WindowController) -> Void)] = [
        // Each preset chosen, before macOS's curve is known and with every curve there is.
        ("off", { $0.pose(status(.off, .off, temperature: 97.6, percent: 56, known: false)) }),
        ("off-all", { $0.pose(status(.off, .off, temperature: 97.6, percent: 57.5, custom: custom)) }),
        ("sustained", { $0.pose(status(.controlling, .sustained, temperature: 83.4, percent: 70, known: false)) }),
        // The README's picture.
        ("hero", { $0.pose(status(.controlling, .sustained, temperature: 83.4, percent: 70)) }),
        ("sustained-all", { $0.pose(status(.controlling, .sustained, temperature: 83.4, percent: 70, custom: custom)) }),
        ("everyday", { $0.pose(status(.controlling, .everyday, temperature: 83.4, percent: 48, known: false)) }),
        ("everyday-all", { $0.pose(status(.controlling, .everyday, temperature: 83.4, percent: 48, custom: custom)) }),
        ("custom-default", { $0.pose(status(.controlling, .custom, temperature: 78.2, percent: 47, custom: Preset.sustained.curve)) }),
        ("custom-all", { $0.pose(status(.controlling, .custom, temperature: 78.2, percent: 48.7, custom: custom)) }),
        ("custom-selected", { controller in
            controller.pose(status(.controlling, .custom, temperature: 78.2, percent: 48.7, custom: custom))
            controller.curveView.pose(selected: 3, hoverAt: 86.5)
        }),
        // A curve whose last stretch dips under the limit: drawn on the limit, as it runs.
        ("custom-limit", { controller in
            controller.pose(status(.controlling, .custom, temperature: 78.2, percent: 33.7, custom: quiet))
            controller.curveView.pose(selected: nil, hoverAt: 95)
        }),
        ("off-hover", { controller in
            controller.pose(status(.off, .off, temperature: 97.6, percent: 57.5))
            controller.curveView.pose(selected: nil, hoverAt: 75)
        }),
        ("check-needed", { $0.pose(checking(CheckStatus(state: .needed))) }),
        ("check-running", { $0.pose(checking(CheckStatus(state: .running, step: "Handing the fan back to macOS", progress: 0.7), .checking)) }),
        ("check-failed", { $0.pose(checking(FakeController.ended(.failed))) }),
        ("check-inconclusive", { $0.pose(checking(FakeController.ended(.inconclusive))) }),
        ("check-held", { controller in
            var held = status(.held, .sustained, temperature: 71.3, percent: 100)
            held.reason = HoldReason.check.rawValue
            held.check = FakeController.ended(.failed)
            controller.pose(held)
        }),
        ("finding", { controller in
            var finding = status(.controlling, .sustained, temperature: 86.1, percent: 92)
            finding.findings = [Finding(kind: .warmer, since: since, effect: 11.4)]
            controller.pose(finding)
        }),
        ("connecting", { $0.pose(status(.controlling, .sustained, temperature: 83.4, percent: 70), unreachable: .connecting) }),
        ("not-answering", { $0.pose(nil, unreachable: .notAnswering) }),
        ("stopped", { $0.pose(nil, unreachable: .stopped) }),
        ("set-up", { $0.pose(nil, unreachable: .setUp) }),
        ("error", { $0.pose(nil, unreachable: .loginItems) }),
        ("move", { $0.pose(nil, unreachable: .moveToApplications) }),
        ("tidied", { controller in
            controller.pose(status(.controlling, .sustained, temperature: 83.4, percent: 70))
            controller.tell(("An older copy of Bluezone, in ~/Applications, is in the Trash.", newer: nil))
        }),
        ("unsupported", { $0.pose(Status(state: .unsupported, reason: "This Mac has no fan.", version: "0.1.0")) }),
        ("held", { controller in
            var held = status(.held, .everyday, temperature: 71.3, percent: 31)
            held.reason = HoldReason.reclaimed.rawValue
            held.retry = Date(timeIntervalSince1970: 1_797_015_600)
            controller.pose(held)
        }),
        ("stuck", { controller in
            var stuck = status(.off, .off, temperature: 66.0, percent: 70)
            stuck.fans[0].mode = 1
            controller.pose(stuck)
        }),
        ("refused", { controller in
            controller.pose(status(.off, .off, temperature: 64.0, percent: 22), refusal: "Only an administrator can change this.")
        }),
        ("update-waiting", { $0.pose(updating(.download, .ready)) }),
    ]

    /// The window's content at twice its size, on the window's background.
    private static func write(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView else { return }
        view.layoutSubtreeIfNeeded()
        let size = view.bounds.size
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        (window.appearance ?? NSAppearance.currentDrawing()).performAsCurrentDrawingAppearance {
            view.cacheDisplay(in: view.bounds, to: rep)
            let image = NSImage(size: size)
            image.addRepresentation(rep)
            let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            out.size = size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
            NSColor.windowBackgroundColor.setFill()
            NSRect(origin: .zero, size: size).fill()
            image.draw(in: NSRect(origin: .zero, size: size))
            NSGraphicsContext.restoreGraphicsState()
            try? out.representation(using: .png, properties: [:])?.write(to: url)
        }
    }
}
#endif
