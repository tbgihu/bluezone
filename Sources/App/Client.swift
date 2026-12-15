import AppKit
import ServiceManagement
@preconcurrency import XPC

/// The window's line to the controller: a status each second, and the requests that change it. `Client` is the
/// controller's Mach service; debug builds also have a simulated one (`--fake`).
@MainActor
protocol Connection: AnyObject {
    /// Each status as it arrives.
    var onStatus: ((Status) -> Void)? { get set }
    /// The controller stopped answering, and the likely reason.
    var onLost: ((Unreachable) -> Void)? { get set }
    func start()
    /// Sends `request`; `reply` gets the controller's answer, or an error in words.
    func send(_ request: Request, reply: @escaping @MainActor (Reply) -> Void)
}

/// The controller over XPC (`Wire`). It subscribes, and the statuses that follow, one a tick, are its heartbeat:
/// when the subscription is refused, or no status came for 3 seconds whatever the reason (no controller, one
/// restarting, a refused client), it says so and connects again every 3 seconds.
@MainActor
final class Client: Connection {
    var onStatus: ((Status) -> Void)?
    var onLost: ((Unreachable) -> Void)?
    private var connection: xpc_connection_t?
    private var heard = Date.distantPast
    /// Since when no status came: the last one, or the start.
    private var quiet = Date()
    private var connected = Date.distantPast
    /// What was last said about a silence; `nil` while statuses arrive.
    private var lost: Unreachable?
    private var timer: Timer?

    func start() {
        connect()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func connect() {
        if let connection { xpc_connection_cancel(connection) }
        let connection = xpc_connection_create_mach_service(Wire.service, .main, 0)
        xpc_connection_set_event_handler(connection) { [weak self] event in
            MainActor.assumeIsolated {
                // Statuses of the subscription; errors are judged by the heartbeat.
                guard let status = Self.reply(event)?.status else { return }
                self?.heard(status)
            }
        }
        xpc_connection_resume(connection)
        self.connection = connection
        connected = Date()
        deliver(.subscribe) { [weak self] reply in
            if let status = reply?.status { self?.heard(status) } else { self?.silent(reply?.error) }
        }
    }

    private func heard(_ status: Status) {
        heard = Date()
        quiet = heard
        lost = nil
        onStatus?(status)
    }

    /// No status: in the controller's words when it refused, else as told apart by what is on disk. Said again
    /// only when the reason changes.
    private func silent(_ words: String?) {
        let why = words.map(Unreachable.refused) ?? .diagnose(quiet: Date().timeIntervalSince(quiet))
        guard why != lost else { return }
        lost = why
        onLost?(why)
    }

    /// Once a second: after 3 seconds without a status, a new connection.
    private func check() {
        let now = Date()
        guard now.timeIntervalSince(heard) > 3, now.timeIntervalSince(connected) > 3 else { return }
        if lost == nil { silent(nil) }
        connect()
    }

    func send(_ request: Request, reply: @escaping @MainActor (Reply) -> Void) {
        deliver(request) { reply($0 ?? Reply(error: Unreachable.diagnose().text)) }
    }

    /// Sends `request`; `reply` gets `nil` when no answer came.
    private func deliver(_ request: Request, reply: @escaping @MainActor (Reply?) -> Void) {
        guard let connection else { return reply(nil) }
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_int64(message, Wire.versionKey, Wire.version)
        let body = Wire.encode(request)
        body.withUnsafeBytes { xpc_dictionary_set_data(message, Wire.bodyKey, $0.baseAddress!, body.count) }
        xpc_connection_send_message_with_reply(connection, message, .main) { answer in
            MainActor.assumeIsolated { reply(Self.reply(answer)) }
        }
    }

    /// A message's reply; `nil` for an XPC error (no controller, or the connection closed).
    private static func reply(_ message: xpc_object_t) -> Reply? {
        guard xpc_get_type(message) == XPC_TYPE_DICTIONARY else { return nil }
        guard xpc_dictionary_get_int64(message, Wire.versionKey) == Wire.version else {
            return Reply(error: Unreachable.mismatch)
        }
        var length = 0
        guard let bytes = xpc_dictionary_get_data(message, Wire.bodyKey, &length),
              let reply = Wire.decode(Reply.self, from: Data(bytes: bytes, count: length)) else {
            return Reply(error: Unreachable.mismatch)
        }
        return reply
    }
}

/// A downloaded app's launchd jobs, which it registers with SMAppService.
enum Jobs {
    static var downloaded: Bool { Setup.isDownloaded(Bundle.main.bundleURL) }

    /// This copy as the controller would pin it, once: its signature can't change while it runs.
    private static let this: Setup.Pin? = Setup.requirement(ofVerified: Bundle.main.bundleURL).map {
        Setup.Pin(requirement: $0, version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
    }

    /// What to do about them now.
    static func step() -> Setup.Step {
        let here = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL
        let installed = read(Paths.requirement).flatMap { $0.isEmpty ? nil : $0 }
            .map { Setup.Pin(requirement: $0, version: read(Paths.pinnedVersion) ?? "") }
        return Setup.step(inApplications: here == Paths.app.resolvingSymlinksInPath().standardizedFileURL,
                          fromSource: fromSource, installed: installed, this: this,
                          jobs: Paths.jobs.map { status(of: $0) })
    }

    /// Whether an install from source's controller or its job is there.
    private static var fromSource: Bool {
        [Paths.helper, Paths.launchDaemon].contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Where the installed Bluezone came from (`Channel`).
    static var channel: Channel? {
        Channel.installed(recorded: read(Paths.channel), fromSource: fromSource,
                          downloaded: Setup.isDownloaded(Paths.app))
    }

    /// The version recorded at install.
    static var installedVersion: String? { read(Paths.pinnedVersion).flatMap { $0.isEmpty ? nil : $0 } }

    private static func read(_ url: URL) -> String? {
        (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Registers every job that isn't, the guard first. Each then waits for you to allow Bluezone in Login Items,
    /// once for all of them, and launchd starts them.
    static func register() {
        guard downloaded, step() == .register else { return }
        for label in Paths.jobs where status(of: label) != .enabled {
            do {
                try SMAppService.daemon(plistName: "\(label).plist").register()
            } catch {
                NSLog("Bluezone couldn’t register \(label): \(error)")
            }
        }
    }

    /// `Bluezone --unregister`: removes every job, the guard last, as installing from source does before it replaces
    /// this copy; launchd stops them, and the controller hands the fans to macOS as it stops. Whether none is left.
    static func unregister() -> Bool {
        var done = true
        for label in Paths.jobs.reversed() where ![.notRegistered, .notFound].contains(status(of: label)) {
            do {
                try SMAppService.daemon(plistName: "\(label).plist").unregister()
            } catch {
                FileHandle.standardError.write(Data("Couldn’t remove \(label): \(error)\n".utf8))
                done = false
            }
        }
        return done
    }

    /// Whether macOS lets the controller run: you allowed it in Login Items.
    static func allowed() -> Bool {
        if downloaded { return Walkthrough.allowed(Paths.jobs.map { status(of: $0) }) }
        return SMAppService.statusForLegacyPlist(at: Paths.launchDaemon) != .requiresApproval
    }

    private static func status(of label: String) -> Setup.Job {
        switch SMAppService.daemon(plistName: "\(label).plist").status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        default: .notRegistered
        }
    }
}

/// Runs this app's `system.sh <command>` as root, once macOS has asked for an administrator's password, then `done`
/// with how it went: nil when it was done, else what went wrong in the script's words, or "" when the password
/// prompt was cancelled.
enum Privileged {
    static func run(_ command: String, then done: @escaping @MainActor @Sendable (String?) -> Void) {
        let script = Bundle.main.bundleURL.appending(path: "Contents/Resources/scripts/system.sh").path
        let source = "do shell script \"/bin/zsh -f \" & quoted form of \"\(script)\" & \" \(command) 2>&1\" "
            + "with administrator privileges"
        Task.detached {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(filePath: "/usr/bin/osascript")
            process.arguments = ["-e", source]
            process.standardOutput = pipe
            process.standardError = pipe
            var said = ""
            var code: Int32 = 1
            do {
                try process.run()
                said = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                code = process.terminationStatus
            } catch {
                said = error.localizedDescription
            }
            let result: String? = code == 0 ? nil : said.contains("(-128)") ? "" : Self.why(said)  // -128: cancelled
            await MainActor.run { done(result) }
        }
    }

    /// The script's own words for what failed: its lines that start with ✗, else all it said.
    static func why(_ said: String) -> String {
        let failures = said.components(separatedBy: .newlines).compactMap { line in
            line.range(of: "✗ ").map {
                String(line[$0.upperBound...])
                    .replacingOccurrences(of: #" \(\d+\)$"#, with: "", options: .regularExpression)  // osascript's code
            }
        }
        return failures.isEmpty ? said.trimmingCharacters(in: .whitespacesAndNewlines) : failures.joined(separator: " ")
    }
}

/// Why the controller doesn't answer, in words, with the one action that fixes it. Unless it said why, told apart
/// by what is on disk: the controller's launchd job, whether macOS lets it run (Login Items), and whether this is
/// the installed app, the only one the controller answers. A downloaded app asks macOS about the jobs it registered.
enum Unreachable: Equatable {
    case notInstalled
    case loginItems
    case otherCopy
    /// A downloaded app, run from anywhere but /Applications.
    case moveToApplications
    /// A downloaded app, while Bluezone is installed from source.
    case takeOver
    /// A downloaded app dragged over the installed one, which the controller doesn't answer yet.
    case replaced
    /// A downloaded app dragged over a newer installed one.
    case older(installed: String)
    /// A downloaded app whose jobs couldn't be registered.
    case unregistered
    /// No answer yet, as while the controller restarts.
    case connecting
    case notAnswering
    /// The controller answered, but not with a status: its words.
    case refused(String)

    static let mismatch = "The app and its controller are different versions. Run make install again."

    /// After `quiet` seconds without an answer: a controller that restarts is back well within 15.
    static func diagnose(quiet: TimeInterval = .infinity) -> Unreachable {
        if Jobs.downloaded {
            switch Jobs.step() {
            case .takeOver: return .takeOver
            case .replaced: return .replaced
            case .older(let installed): return .older(installed: installed)
            case .moveToApplications: return .moveToApplications
            case .register: return .unregistered
            case .approve: return .loginItems
            case .ready: return quiet < 15 ? .connecting : .notAnswering
            }
        }
        guard FileManager.default.fileExists(atPath: Paths.launchDaemon.path) else { return .notInstalled }
        if SMAppService.statusForLegacyPlist(at: Paths.launchDaemon) == .requiresApproval { return .loginItems }
        let installed = Paths.app.resolvingSymlinksInPath().standardizedFileURL
        if Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL != installed { return .otherCopy }
        return quiet < 15 ? .connecting : .notAnswering
    }

    var text: String {
        switch self {
        case .notInstalled:
            "Bluezone isn’t installed. Run make install in your clone of it."
        case .loginItems:
            "Allow Bluezone in Login Items, so it can control the fans."
        case .otherCopy:
            "This isn’t the installed copy of Bluezone."
        case .moveToApplications:
            "Bluezone runs only from the Applications folder. Move it there to use it."
        case .takeOver:
            "Bluezone is built from source on this Mac. Switch to this release? Your settings and history stay."
        case .replaced:
            "This copy replaced the installed Bluezone, which doesn’t answer it yet."
        case .older(let installed):
            "This copy is older than the installed Bluezone \(installed). Download the newest and drag it to "
                + "Applications."
        case .unregistered:
            "Bluezone couldn’t add its background items. Quit it and open it again."
        case .connecting:
            "Connecting…"
        case .notAnswering:
            "Bluezone isn’t responding. Run make install again."
        case .refused(let words):
            words
        }
    }

    /// The sheet that walks you through fixing it, and the button that opens it, when it takes steps of yours. The
    /// window moves a copy to Applications itself (`Move`).
    var guide: (title: String, guide: Walkthrough)? {
        switch self {
        case .loginItems: ("Allow in Login Items…", .loginItems)
        case .takeOver: Walkthrough.administrator(.takeOver).map { (Channel.switchButton + "…", $0) }
        case .replaced: Walkthrough.administrator(.replaced).map { ("Use This Copy…", $0) }
        default: nil
        }
    }

    /// The button that fixes it, when a click can.
    var action: (title: String, perform: @MainActor () -> Void)? {
        switch self {
        case .otherCopy:
            ("Open Installed Bluezone", { Move.open(Paths.app) })
        case .older:
            ("Download Bluezone", { NSWorkspace.shared.open(Paths.releases) })
        case .notInstalled, .connecting, .notAnswering, .refused, .unregistered, .loginItems, .takeOver, .replaced,
             .moveToApplications:
            nil
        }
    }
}
