import AppKit

/// The Settings window (⌘,): how updates arrive and from where, what the updater last did, where Bluezone was
/// installed from, and the version. Like the main window it shows only the controller's status, which the main
/// window hands it.
@MainActor
final class SettingsController: NSObject {
    let window: NSWindow
    /// Sends a request; the closure gets the controller's refusal, if any, in words.
    private let request: (Request, @escaping @MainActor (String?) -> Void) -> Void
    private var status: Status?
    /// The mode just chosen, shown until the controller answers.
    private var chosen: UpdateMode?
    private var refusal: String?

    private let modes = NSPopUpButton()
    private let about = NSTextField(wrappingLabelWithString: "")
    private let line = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private let button = NSButton(title: "Check Now", target: nil, action: nil)

    /// Where the installed Bluezone came from (`Channel`), when it is known.
    private let installed: String?
    /// Where updates come from (`UpdateSource`), when it is known.
    private let source: String?

    init(installed: String?, source: String?,
         request: @escaping (Request, @escaping @MainActor (String?) -> Void) -> Void) {
        self.installed = installed
        self.source = source
        self.request = request
        window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = "Bluezone Settings"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.contentView = build()
        render()
        window.center()
        window.setFrameAutosaveName("Settings")
    }

    private func build() -> NSView {
        for mode in UpdateMode.allCases { modes.addItem(withTitle: mode.title) }
        modes.target = self
        modes.action = #selector(modeChosen)
        modes.setAccessibilityLabel("Updates")
        about.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        about.textColor = Palette.ink
        for text in [about, line] { text.widthAnchor.constraint(equalToConstant: 320).isActive = true }
        button.target = self
        button.action = #selector(clicked)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        let action = NSStackView(views: [button, spinner])
        action.spacing = 8

        let info = Bundle.main.infoDictionary ?? [:]
        let build = [info["CFBundleVersion"], info["BluezoneCommit"]].compactMap { $0 as? String }.joined(separator: ", ")
        let version = NSTextField(labelWithString: "\(info["CFBundleShortVersionString"] as? String ?? "") (\(build))")
        version.isSelectable = true

        var rows: [[NSView]] = [
            [NSTextField(labelWithString: "Updates:"), modes],
            [NSGridCell.emptyContentView, about],
            [NSGridCell.emptyContentView, line],
            [NSGridCell.emptyContentView, action],
        ]
        for (label, value) in [("Installed from:", installed), ("Updates from:", source)] {
            guard let value else { continue }
            let text = NSTextField(wrappingLabelWithString: value)
            text.isSelectable = true
            text.widthAnchor.constraint(equalToConstant: 320).isActive = true
            rows.append([NSTextField(labelWithString: label), text])
        }
        rows.append([NSTextField(labelWithString: "Version:"), version])
        let grid = NSGridView(views: rows)
        grid.rowAlignment = .firstBaseline
        grid.column(at: 0).xPlacement = .trailing
        grid.columnSpacing = 8
        grid.rowSpacing = 8
        grid.row(at: 1).bottomPadding = 8
        grid.row(at: 3).bottomPadding = 12
        grid.translatesAutoresizingMaskIntoConstraints = false
        let view = NSView()
        view.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            grid.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
            grid.topAnchor.constraint(equalTo: view.topAnchor, constant: 22),
            grid.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -24),
        ])
        return view
    }

    func show(_ status: Status?) {
        self.status = status
        render()
    }

    private func render() {
        let mode = chosen ?? status?.updates
        modes.selectItem(at: mode.flatMap(UpdateMode.allCases.firstIndex(of:)) ?? -1)
        modes.isEnabled = status != nil
        about.stringValue = switch mode {
        case .automatic: "Checks every 2 hours and installs new versions."
        case .download: "Checks every 2 hours. You choose when to install."
        case .manual: "Checks only when you ask."
        case nil: ""
        }
        about.isHidden = mode == nil
        line.stringValue = refusal ?? status.map { UpdatePolicy.line($0.update, mode: $0.updates) } ?? "Bluezone isn’t responding."
        line.isHidden = line.stringValue.isEmpty
        // No action while the updater is at work: the button stays, so the window doesn't jump.
        let action = status.flatMap { UpdatePolicy.action($0.update) }
        button.title = action == .install ? "Install Update" : "Check Now"
        button.isEnabled = action != nil
        button.keyEquivalent = action == .install ? "\r" : ""
        if status != nil, action == nil { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    private func send(_ change: Request) {
        refusal = nil
        request(change) { [weak self] refusal in
            self?.refusal = refusal
            self?.chosen = nil
            self?.render()
        }
        render()
    }

    @objc private func modeChosen() {
        let mode = UpdateMode.allCases[max(modes.indexOfSelectedItem, 0)]
        guard mode != status?.updates else { return }
        chosen = mode
        send(.setUpdates(mode))
    }

    @objc private func clicked() {
        guard let action = UpdatePolicy.action(status?.update) else { return }
        send(.update(action))
    }
}
