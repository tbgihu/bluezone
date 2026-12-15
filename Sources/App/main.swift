import AppKit

// Bluezone's window: it shows the controller's status and changes it, and exists only while open. No menu bar
// item: closing the window quits the app, and with it its Dock icon.
//
//   Bluezone                     the window
//   Bluezone --notify            posts sniffler's new findings as notifications and quits (the controller opens it so)
//   Bluezone --icon <dir>        writes the app icon as an .iconset (build.sh)
//   Bluezone --unregister        a downloaded app: removes its launchd jobs (installing from source runs it)
//   Bluezone --fake              debug builds: the window on a simulated controller
//   Bluezone --snapshot <dir>    debug builds: the window in each state, light and dark, as PNGs

let arguments = CommandLine.arguments
if arguments.count > 2, arguments[1] == "--icon" {
    MainActor.assumeIsolated { Icon.write(to: URL(filePath: arguments[2])) }
    exit(0)
}
if arguments.count == 2, arguments[1] == "--unregister" {
    exit(Jobs.downloaded && Jobs.unregister() ? 0 : 1)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    #if DEBUG
    if arguments.count > 2, arguments[1] == "--snapshot" {
        app.setActivationPolicy(.prohibited)
        Snapshot.run(to: URL(filePath: arguments[2]))
        exit(0)
    }
    let connection: Connection = arguments.contains("--fake") ? FakeController() : Client()
    #else
    let connection: Connection = Client()
    #endif
    if arguments.contains("--notify") {
        app.setActivationPolicy(.prohibited)
        connection.start()
        Notify.run(connection)
        app.run()
    }
    let delegate = AppDelegate(connection: connection, notifies: connection is Client)
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.mainMenu = menu()
    withExtendedLifetime(delegate) { app.run() }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let controller: WindowController
    private let connection: Connection

    init(connection: Connection, notifies: Bool) {
        self.connection = connection
        controller = WindowController(connection: connection, notifies: notifies)
    }

    /// One copy runs at a time, and a downloaded one only from /Applications: the others are put in the Trash, and
    /// a copy elsewhere opens the one there instead (`Move`). A release opened where Bluezone is built from source
    /// asks first whether to switch to it (`Switching`): it moves to /Applications, then takes over.
    func applicationDidFinishLaunching(_ notification: Notification) {
        var switching = false
        if connection is Client {
            switch Jobs.downloaded ? Switching.ask() : .proceed {
            case .keep: return NSApp.terminate(nil)
            case .switchToRelease: switching = true
            case .proceed: break
            }
            if Move.yieldToRunning() { return NSApp.terminate(nil) }
            if switching, !Move.inApplications {
                show()
                return controller.moveToApplications(switching: true)
            }
            switch Jobs.downloaded ? Move.tidy() : .nothing {
            case .leaving: return
            case .tell(let text, let newer): controller.tell((text, newer))
            case .nothing: break
            }
            Jobs.register()
        }
        show()
        if switching, let guide = Walkthrough.administrator(.takeOver) { controller.show(guide) }
    }

    private func show() {
        controller.start()
        controller.window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc func showSettings(_ sender: Any?) { controller.showSettings() }

    /// Opening Bluezone again brings back its window, minimised or not.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        controller.window.makeKeyAndOrderFront(nil)
        return false
    }
}

/// The menus a window app needs: Quit and Hide, Undo for the curve, Copy for the words, Close and Minimize.
@MainActor
private func menu() -> NSMenu {
    func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let menu = NSMenu(title: title)
        for item in items { menu.addItem(item) }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
    func item(_ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
    let main = NSMenu()
    main.addItem(submenu("Bluezone", [
        item("Settings…", #selector(AppDelegate.showSettings(_:)), ","),
        .separator(),
        item("Hide Bluezone", #selector(NSApplication.hide(_:)), "h"),
        item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
        item("Show All", #selector(NSApplication.unhideAllApplications(_:)), ""),
        .separator(),
        item("Quit Bluezone", #selector(NSApplication.terminate(_:)), "q"),
    ]))
    main.addItem(submenu("Edit", [
        item("Undo", Selector(("undo:")), "z"),
        item("Redo", Selector(("redo:")), "z", [.command, .shift]),
        .separator(),
        item("Copy", #selector(NSText.copy(_:)), "c"),
        item("Select All", #selector(NSText.selectAll(_:)), "a"),
    ]))
    main.addItem(submenu("Window", [
        item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
        item("Close", #selector(NSWindow.performClose(_:)), "w"),
    ]))
    return main
}
