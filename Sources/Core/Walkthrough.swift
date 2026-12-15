import Foundation

/// A sheet that walks you through what only you can do for Bluezone: allow it in Login Items, give an
/// administrator's password to switch to a release or use a new copy, or drag it to Applications by hand. Numbered
/// steps, one button that does the first of them, and the window notices by itself when it is done and goes on.
public struct Walkthrough: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Allow the background items in System Settings › General › Login Items & Extensions.
        case loginItems
        /// An administrator agrees to switch to this copy (`system.sh <command>`).
        case administrator(command: String)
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
        kind: .loginItems, title: "Allow Bluezone in Login Items",
        steps: ["Click Open Login Items. System Settings opens at Login Items & Extensions.",
                "In the apps allowed in the background, turn on Bluezone.",
                "If macOS asks, enter your password. Bluezone goes on by itself once it is allowed."],
        action: "Open Login Items")

    /// For a step that needs an administrator: taking over from an install from source, or using a copy dragged
    /// over the installed one.
    public static func administrator(_ step: Setup.Step) -> Walkthrough? {
        let (command, title, what): (String, String, String)
        switch step {
        case .takeOver:
            (command, title, what) = ("takeover", "Switch Bluezone to this release",
                                      "Bluezone hands the fans to macOS and removes the source build. Your settings "
                                        + "and history stay.")
        case .replaced:
            (command, title, what) = ("adopt", "Use this copy of Bluezone",
                                      "Bluezone checks this copy and starts it. Your settings and history stay.")
        default:
            return nil
        }
        return Walkthrough(kind: .administrator(command: command), title: title,
                     steps: ["Click Continue.", "When macOS asks, enter an administrator’s name and password.", what],
                     action: "Continue")
    }

    public static let moveByHand = Walkthrough(
        kind: .moveByHand, title: "Move Bluezone to Applications",
        steps: ["Click Open Applications. A Finder window opens at Applications.",
                "Drag Bluezone below into it. If the Finder asks, replace the copy there.",
                "Bluezone opens from Applications by itself."],
        action: "Open Applications")

    /// Whether what the guide asks for is done: every job enabled, for Login Items.
    public static func allowed(_ jobs: [Setup.Job]) -> Bool { !jobs.isEmpty && jobs.allSatisfy { $0 == .enabled } }
}
