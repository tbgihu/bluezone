import AppKit
import UserNotifications

/// sniffler's notifications, and the fan check's when one the controller ran by itself failed. A root controller
/// can't post one, so it opens the app with `--notify` in the logged-in user's session: the app posts one
/// notification per finding or failure not yet delivered, tells the controller
/// which it posted (`delivered`), and quits. While the window is open the app does the same with each status,
/// as the controller can't open a second instance. Permission is asked for when the window opens, never from the
/// background; clicking a notification opens the window.
@MainActor
enum Notify {
    /// What this process posted, so the statuses that arrive before `delivered` lands post nothing twice.
    private static var posted: Set<String> = []

    /// `--notify`: posts what the controller holds, then quits, within 10 seconds whatever happens.
    static func run(_ connection: Connection) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { exit(0) }
        connection.send(.status) { reply in
            guard let status = reply.status else { exit(0) }
            post(status, over: connection) { exit(0) }
        }
    }

    /// Asks for permission the first time the window opens, whatever the setting for findings: a failed check is
    /// told either way.
    static func ask() {
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
    }

    /// Posts what isn't delivered yet, then reports it delivered. With notifications turned off in System Settings it
    /// counts as delivered too, so the controller doesn't open the app hourly for nothing; the window still shows it.
    /// Before permission was ever asked, nothing is posted and the controller tries again later.
    static func post(_ status: Status, over connection: Connection, done: @escaping @MainActor () -> Void = {}) {
        var new: [(id: String, title: String, body: String)] = []
        if status.notify {
            new = status.findings.filter { !$0.delivered }.map { ($0.id, "sniffler noticed a change", $0.text) }
        }
        if let notice = status.check?.notice { new.append((CheckStatus.noticeID, "macOS is controlling the cooling", notice)) }
        new.removeAll { posted.contains($0.id) }
        guard !new.isEmpty else { return done() }
        posted.formUnion(new.map(\.id))
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            var delivered: [String] = []
            switch await center.notificationSettings().authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                for (id, title, body) in new {
                    let content = UNMutableNotificationContent()
                    content.title = title
                    content.body = body
                    let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
                    if (try? await center.add(request)) != nil { delivered.append(id) }
                }
            case .denied:
                delivered = new.map(\.id)
            case .notDetermined:
                break
            @unknown default:
                break
            }
            posted.subtract(new.map(\.id).filter { !delivered.contains($0) })
            guard !delivered.isEmpty else { return done() }
            connection.send(.delivered(delivered)) { reply in
                // Once the controller knows, a later failure of the check is news again.
                if reply.error == nil { posted.remove(CheckStatus.noticeID) }
                done()
            }
        }
    }
}
