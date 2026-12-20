import Foundation

/// A sheet that walks you through what only you can do for Bluezone: switch it on in Login Items, give an
/// administrator's password to set it up, switch to a release or use a new copy, or drag it to Applications by hand. Numbered
/// steps, one button that does the first of them, and the window notices by itself when it is done and goes on.
public struct Walkthrough: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Switch the background items on again in System Settings › General › Login Items & Extensions.
        case loginItems
        /// An administrator agrees to set this copy up (`system.sh adopt`).
        case administrator
        /// Drag the app to Applications, as it couldn't be moved there.
        case moveByHand
    }

    public var kind: Kind
    public var title: String
    public var steps: [String]
    /// The button that does the first step.
    public var action: String
    /// Whether the sheet shows the app's icon to drag.
    public var dragsIcon: Bool { kind == .moveByHand }

    public static let loginItems = Walkthrough(
        kind: .loginItems, title: "Turn on Bluezone in Login Items",
        steps: ["Click Open Login Items. System Settings opens at Login Items & Extensions.",
                "In the list of what runs in the background, turn on Bluezone. macOS may list it under its programs’ names.",
                "If macOS asks, enter your password. Bluezone goes on by itself once it is on."],
        action: "Open Login Items")

    /// For a step that needs an administrator: setting Bluezone up, taking over from an install from source, using a
    /// copy dragged over the installed one, or setting this copy up again when it doesn't run.
    public static func administrator(_ step: Setup.Step) -> Walkthrough? {
        let (title, what): (String, String)
        switch step {
        case .setUp:
            (title, what) = ("Set up Bluezone", "Bluezone starts, and updates itself from now on. macOS may say that it "
                + "added background items: there is nothing to do.")
        case .takeOver:
            (title, what) = ("Switch Bluezone to this release", "Bluezone hands the fans to macOS and removes the source "
                + "build. Your settings and history stay.")
        case .replaced:
            (title, what) = ("Use this copy of Bluezone", "Bluezone checks this copy and starts it. Your settings and "
                + "history stay.")
        case .ready:
            (title, what) = ("Start Bluezone again", "Bluezone installs this copy again and starts it. Your settings and "
                + "history stay.")
        case .moveToApplications, .older:
            return nil
        }
        return Walkthrough(kind: .administrator, title: title,
                           steps: ["Click Continue.", "When macOS asks, enter an administrator’s name and password.", what],
                           action: "Continue")
    }

    public static let moveByHand = Walkthrough(
        kind: .moveByHand, title: "Move Bluezone to Applications",
        steps: ["Click Open Applications. A Finder window opens at Applications.",
                "Drag Bluezone below into it. If the Finder asks, replace the copy there.",
                "Bluezone opens from Applications by itself."],
        action: "Open Applications")
}
