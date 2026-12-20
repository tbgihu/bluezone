import AppKit
import ServiceManagement

/// Bluezone's main window: the live readings and who drives the fans, anything that needs attention, the preset, its
/// curve beside the others, and a new version waiting to be installed. Everything it shows comes from the controller's status, once a second; every change
/// is a request, applied at once and undoable (⌘Z). The controls show a choice until the controller answers it.
@MainActor
final class WindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let connection: Connection
    /// Whether this window posts and asks for notifications (not for a simulated controller).
    private let notifies: Bool
    private var status: Status?
    private var unreachable: Unreachable?
    /// The last change the controller refused, in its words, until one succeeds.
    private var refusal: String?
    private var pending = 0
    /// The preset just chosen, shown until the controller answers.
    private var chosen: Preset?
    /// Statuses in a row in which macOS should drive the fans but a fan still reads Bluezone's mode.
    private var handingBack = 0
    private var asked = false

    private let temperature = Metric()
    private var fanMetrics: [Metric] = []
    private let metrics = NSStackView()
    private let light = Light()
    private let state = NSTextField(wrappingLabelWithString: "")
    private let problem = Notice()
    /// What was done about other copies of the app at launch (`Move.tidy`), until dismissed.
    private let told = Notice()
    private var tidied: (text: String, newer: Copies.Copy?)?
    /// The guide on the window, while it is shown.
    private var guide: WalkthroughSheet?
    /// The guide that opened by itself was put off: it opens again only from its button.
    private var putOff = false
    /// This copy moves to Applications to switch to the release: the copy there goes on to switch.
    private var switching = false
    private let refused = Notice()
    private let findings = Notice()
    private let notify = NSButton(checkboxWithTitle: "Notify me of findings", target: nil, action: nil)
    private let check = Notice()
    private let progress = NSProgressIndicator()
    /// The fan check was just asked for, until the controller answers.
    private var checking = false
    private let presets = NSSegmentedControl(labels: Preset.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    private let summary = NSTextField(wrappingLabelWithString: "")
    private let chart = CurveView()
    private let legend = Legend()
    private let updateLine = NSTextField(wrappingLabelWithString: "")
    private let updateButton = NSButton(title: "Install", target: nil, action: nil)
    /// A new version waiting for a click, and the line above it.
    private var updates: [NSView] = []
    /// The Settings window, once it was opened.
    private var settings: SettingsController?

    init(connection: Connection, notifies: Bool) {
        self.connection = connection
        self.notifies = notifies
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 660),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Bluezone"
        window.contentMinSize = NSSize(width: 600, height: 540)
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.fullScreenNone]
        window.contentView = build()
        window.center()
        window.setFrameAutosaveName("Bluezone")
        window.delegate = self
        connection.onStatus = { [weak self] status in self?.received(status) }
        connection.onLost = { [weak self] why in self?.lost(why) }
        render()
    }

    func start() { connection.start() }

    func showSettings() {
        let source = notifies ? UpdateSource.line(downloaded: Jobs.downloaded, gitConfig: try? String(
            contentsOf: Paths.clone.appending(path: ".git/config"), encoding: .utf8)) : nil
        let installed = notifies ? Jobs.channel?.title : nil
        let settings = self.settings ?? SettingsController(installed: installed, source: source) { [weak self] in
            self?.request($0, then: $1)
        }
        self.settings = settings
        settings.show(status)
        settings.window.makeKeyAndOrderFront(nil)
    }

    /// Closing it quits the app, with the Settings window open or not.
    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }

    // MARK: - Layout

    private func build() -> NSView {
        temperature.show(nil, caption: "Chip temperature")
        metrics.addArrangedSubview(temperature)
        metrics.spacing = 36
        metrics.alignment = .top

        state.font = .systemFont(ofSize: NSFont.systemFontSize)
        state.textColor = Palette.ink
        state.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let stateRow = NSStackView(views: [light, state])
        stateRow.alignment = .top
        stateRow.spacing = 7
        light.setContentHuggingPriority(.required, for: .horizontal)

        notify.target = self
        notify.action = #selector(notifyChanged)
        notify.controlSize = .small
        notify.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        progress.style = .bar
        progress.minValue = 0
        progress.maxValue = 1
        progress.setAccessibilityLabel("Fan check")
        progress.widthAnchor.constraint(equalToConstant: 280).isActive = true

        presets.segmentDistribution = .fillEqually
        presets.controlSize = .large
        presets.target = self
        presets.action = #selector(presetChosen)
        presets.setAccessibilityLabel("Preset")
        for (index, preset) in Preset.allCases.enumerated() { presets.setToolTip(preset.summary, forSegment: index) }

        summary.font = .systemFont(ofSize: NSFont.systemFontSize)
        summary.textColor = Palette.ink

        chart.onEdit = { [weak self] curve in self?.edited(curve) }
        chart.onSeries = { [weak self] series in self?.legend.show(series) }
        let plot = NSStackView(views: [chart, legend])
        plot.orientation = .vertical
        plot.alignment = .leading
        plot.spacing = 12
        chart.widthAnchor.constraint(equalTo: plot.widthAnchor).isActive = true
        legend.leadingAnchor.constraint(equalTo: plot.leadingAnchor, constant: CurveView.inset).isActive = true
        let box = Panel(plot, insets: NSEdgeInsets(top: 10, left: 6, bottom: 12, right: 6))
        chart.setContentHuggingPriority(.defaultLow, for: .vertical)
        chart.heightAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true

        updates = buildUpdates()

        let stack = NSStackView(views: [metrics, stateRow, problem, told, refused, check, findings, presets, summary, box] + updates)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 24, bottom: 18, right: 24)
        stack.setHuggingPriority(.defaultLow, for: .vertical)
        for (view, after) in [(metrics, 6), (stateRow, 18), (problem, 14), (told, 14), (refused, 14), (check, 14), (findings, 14), (presets, 10),
                              (summary, 14), (box, 14), (updates[0], 12)] as [(NSView, CGFloat)] {
            stack.setCustomSpacing(after, after: view)
        }
        for view in stack.arrangedSubviews where view !== metrics {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true
        }
        stack.setVisibilityPriority(.mustHold, for: box)
        return stack
    }

    private func buildUpdates() -> [NSView] {
        let separator = NSBox()
        separator.boxType = .separator
        updateLine.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        updateButton.target = self
        updateButton.action = #selector(installClicked)
        updateButton.setAccessibilityLabel("Install Update")
        let row = NSStackView(views: [updateLine, updateButton])
        row.distribution = .fill
        updateButton.setContentHuggingPriority(.required, for: .horizontal)
        return [separator, row]
    }

    // MARK: - Status

    private func received(_ status: Status) {
        self.status = status
        unreachable = nil
        handingBack = status.handingBack ? handingBack + 1 : 0
        if notifies {
            if !asked {
                asked = true
                Notify.ask()
            }
            Notify.post(status, over: connection)
        }
        render()
    }

    /// While the controller restarts, the window stays as it is, without readings or anything to click. Setting up, or
    /// Login Items, opens its guide, unless it was put off.
    private func lost(_ why: Unreachable) {
        if why != .connecting { status = nil }
        unreachable = why
        chosen = nil
        render()
        if [.setUp, .loginItems].contains(why), !putOff, let guide = why.guide { show(guide.guide) }
    }

    /// Says what was done about other copies of the app at launch.
    func tell(_ tidied: (text: String, newer: Copies.Copy?)) {
        self.tidied = tidied
        render()
    }

    /// Shows `guide` as a sheet, which closes by itself once what it asks for is done.
    func show(_ guide: Walkthrough) {
        guard self.guide == nil else { return }
        let sheet: WalkthroughSheet
        switch guide.kind {
        case .loginItems:
            sheet = WalkthroughSheet(guide, perform: { _ in SMAppService.openSystemSettingsLoginItems() }, done: Jobs.allowed)
        case .administrator:
            sheet = WalkthroughSheet(guide, perform: { [weak self] sheet in
                sheet.wait("Waiting for macOS…")
                Privileged.adopt { why in
                    switch why {
                    case nil:
                        sheet.close(done: true)
                    case ""?:
                        sheet.wait(nil)                                  // the password prompt was cancelled
                    case let why?:
                        sheet.close()
                        self?.alert("Bluezone couldn’t be set up.", why)
                    }
                }
            }, done: { false })                                          // it closes once `adopt` is done
        case .moveByHand:
            sheet = WalkthroughSheet(guide, perform: { _ in NSWorkspace.shared.open(Paths.app.deletingLastPathComponent()) },
                               done: Move.movedByHand)
        }
        self.guide = sheet
        sheet.begin(on: window) { [weak self] done in
            self?.guide = nil
            if guide.kind != .moveByHand, !done { self?.putOff = true }
            if guide.kind == .moveByHand, done { Move.open(Paths.app, switching: self?.switching ?? false) }
        }
    }

    /// Moves this copy to Applications, or walks you through dragging it there when it can't. Where `switching`, the
    /// copy there goes on to switch to the release.
    func moveToApplications(switching: Bool = false) {
        self.switching = switching
        Move.toApplications(switching: switching) { [weak self] why in
            guard let why else { return }                                // the password prompt was cancelled
            NSLog("Bluezone: \(why)")
            self?.show(.moveByHand)
        }
    }

    private func alert(_ message: String, _ why: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = why
        alert.beginSheetModal(for: window)
    }

    private func render() {
        let connecting = unreachable == .connecting
        let status = connecting ? self.status?.unread : self.status
        let live = status.map { !($0.state == .unsupported && $0.fans.isEmpty) } ?? false

        // The readings and who drives the fans.
        metrics.isHidden = !live
        if let status, live {
            temperature.show(status.temperature.map { Format.temperature($0) }, caption: "Chip temperature")
            while fanMetrics.count < status.fans.count {
                fanMetrics.append(Metric())
                metrics.addArrangedSubview(fanMetrics.last!)
            }
            while fanMetrics.count > status.fans.count { fanMetrics.removeLast().removeFromSuperview() }
            for (index, fan) in status.fans.enumerated() {
                let name = status.fans.count > 1 ? "Fan \(index + 1)" : "Fan"
                fanMetrics[index].show(fan.actual.map(Format.rpm), caption: fan.percent.map { "\(name) at \(Format.percent($0))" } ?? name)
            }
        }
        state.superview?.isHidden = status == nil && !connecting
        if connecting {
            state.stringValue = Unreachable.connecting.text
            light.tone = .neutral
        } else if let status {
            showState(status)
        }

        // What needs attention.
        problem.isHidden = unreachable == nil || connecting
        if let unreachable, !connecting {
            var buttons: [(String, @MainActor () -> Void)] = unreachable.action.map { [($0.title, $0.perform)] } ?? []
            if let (title, walkthrough) = unreachable.guide {
                let show: @MainActor () -> Void = { [weak self] in self?.show(walkthrough) }
                buttons = [(title, show)]
            }
            if unreachable == .moveToApplications {
                buttons = [("Move to Applications", { [weak self] in self?.moveToApplications() })]
            }
            problem.show(symbol: "exclamationmark.triangle.fill", tone: .attention, title: nil, text: unreachable.text,
                         buttons: buttons)
        }
        told.isHidden = tidied == nil
        if let tidied {
            var buttons: [(String, @MainActor () -> Void)] = [("Dismiss", { [weak self] in
                self?.tidied = nil
                self?.render()
            })]
            if let newer = tidied.newer { buttons.insert(("Use It", { Move.open(newer.url) }), at: 0) }
            told.show(symbol: "info.circle.fill", tone: .neutral, title: nil, text: tidied.text, buttons: buttons)
        }
        refused.isHidden = refusal == nil
        if let refusal { refused.show(symbol: "exclamationmark.circle.fill", tone: .failure, title: nil, text: refusal, buttons: []) }
        renderCheck(status)
        renderFindings(status)

        // The preset and its curve.
        let preset = chosen ?? status?.preset ?? .off
        let adjustable = status?.adjustable ?? false
        let unlocked = adjustable && !locked && !connecting
        presets.selectedSegment = status == nil ? -1 : Preset.allCases.firstIndex(of: preset)!
        presets.isEnabled = unlocked
        summary.stringValue = preset.summary
        summary.isHidden = !adjustable || locked
        (presets.superview as? NSStackView)?.setCustomSpacing(summary.isHidden ? 14 : 10, after: presets)
        // Custom starts as the 24/7 curve.
        let curve = preset == .custom ? status?.custom ?? Preset.sustained.curve : preset.curve
        chart.preset = preset
        chart.custom = status?.custom
        chart.curve = curve
        chart.fan = status?.fans.first
        chart.measured = status?.measured?.first
        // The controller's view: its filtered temperature, and the speed set for the fan (its target, which the
        // ramps already smooth), else the speed read.
        chart.operating = status.flatMap { status in
            status.temperature.flatMap { temperature in
                status.fans.first.flatMap { fan in (fan.target ?? fan.actual).map { (temperature, $0 / fan.maximum * 100) } }
            }
        }
        chart.editable = unlocked && preset == .custom       // the presets' curves never change
        chart.superview?.alphaValue = adjustable ? 1 : 0.5
        // A new version, only when it waits for a click, as Automatically installs it by itself, or when it didn't start.
        let waits = status.map {
            UpdatePolicy.action($0.update) == .install && ($0.updates != .automatic || $0.update?.state == .restored)
        } ?? false
        for view in updates { view.isHidden = !waits }
        updateLine.stringValue = status.map { UpdatePolicy.line($0.update, mode: $0.updates) } ?? ""
        settings?.show(status)
    }

    /// Who drives the fans, said only as the controller confirms it: while a change is on its way, that it is;
    /// and macOS drives a fan only once the fan reads macOS's mode. A fan still in Bluezone's mode 3 seconds
    /// after the controller handed it back is said plainly, with what gives it back.
    private func showState(_ status: Status) {
        let fans = status.fans.count > 1 ? "fans" : "fan"
        if pending > 0, let chosen {
            state.stringValue = chosen == .off ? "Handing the \(fans) back to macOS…" : "Applying…"
            light.tone = .neutral
        } else if status.handingBack && handingBack >= 3 {
            state.stringValue = "Bluezone couldn’t hand the \(fans) back to macOS. Restart the Mac."
            light.tone = .failure
        } else if status.handingBack {
            state.stringValue = "Handing the \(fans) back to macOS…"
            light.tone = .neutral
        } else {
            state.stringValue = Format.state(status)
            light.tone = switch status.state {
            case .controlling, .acquiring, .checking: .accent
            case .held: .attention
            case .unsupported: .failure
            case .off, .asleep, .stopped: .neutral
            }
        }
    }

    /// Nothing can be chosen or edited until this Mac's fans passed the check.
    private var locked: Bool { checking || status?.check.map { $0.state != .passed } ?? false }

    /// The fan check, until it passes: what it does and the button that runs it, how far it is, or what it found.
    private func renderCheck(_ status: Status?) {
        check.isHidden = status == nil || !locked
        guard !check.isHidden, let status, let found = checking ? CheckStatus(state: .running) : status.check else { return }
        let (fan, it) = status.fans.count > 1 ? ("fans", "them") : ("fan", "it")
        let again = ("Try Again", { [weak self] in self?.runCheck() }) as (String, @MainActor () -> Void)
        switch found.state {
        case .needed:
            check.show(symbol: "fan.fill", tone: .accent, title: "Check the \(fan) to start",
                       text: "This tests that Bluezone can control the \(fan) and hand \(it) back. It takes about 20 seconds and gets loud briefly.",
                       buttons: [("Check \(fan.capitalized)", again.1)], primary: true)
        case .running, .passed:
            if let done = found.progress {
                progress.isIndeterminate = false
                progress.doubleValue = done
            } else {
                progress.isIndeterminate = true
                progress.startAnimation(nil)
            }
            check.show(symbol: "fan.fill", tone: .accent, title: "Checking the \(fan)", text: (found.step ?? "Starting") + "…", buttons: [], extra: progress)
        case .failed:
            var buttons = [again]
            if let report = found.report { buttons.append(("Report…", { [weak self] in self?.showReport(report) })) }
            check.show(symbol: "exclamationmark.triangle.fill", tone: .attention, title: "The \(fan) check failed",
                       text: found.reason ?? "", buttons: buttons)
        case .inconclusive:
            check.show(symbol: "questionmark.circle.fill", tone: .neutral, title: "The \(fan) check didn’t finish",
                       text: found.reason ?? "", buttons: [again], primary: true)
        }
    }

    private func runCheck() {
        checking = true
        request(.check) { [weak self] refusal in
            self?.refusal = refusal
            self?.checking = false
            self?.render()
        }
        render()
    }

    private func showReport(_ report: String) {
        let sheet = ReportSheet(report)
        window.beginSheet(sheet.window) { _ in withExtendedLifetime(sheet) {} }
    }

    /// sniffler's findings, only when there are any. Dismissing one acknowledges it: the panel turns quiet and
    /// stays until the finding clears.
    private func renderFindings(_ status: Status?) {
        let found = status?.findings ?? []
        findings.isHidden = found.isEmpty
        guard !found.isEmpty, let status else { return }
        let fresh = found.filter { !$0.acknowledged }
        var buttons: [(String, @MainActor () -> Void)] = [("Reset Baseline…", { [weak self] in self?.confirmReset() })]
        if !fresh.isEmpty {
            buttons.append(("Dismiss", { [weak self] in for finding in fresh { self?.request(.acknowledge(finding.id)) } }))
        }
        notify.state = status.notify ? .on : .off
        findings.show(symbol: "nose", tone: fresh.isEmpty ? .quiet : .attention, title: "sniffler",
                      text: found.map(\.text).joined(separator: "\n\n"), buttons: buttons, extra: notify)
    }

    // MARK: - Changes

    /// Sends a change; the controls show it until the controller answers, then its status, or its refusal.
    private func request(_ request: Request, then: (@MainActor (String?) -> Void)? = nil) {
        pending += 1
        connection.send(request) { [weak self] reply in
            guard let self else { return }
            pending -= 1
            // A change made in Settings says there why it was refused.
            if then == nil { refusal = reply.error }
            if let status = reply.status { self.status = status }
            if pending == 0 {
                chosen = nil
                chart.settle()
            }
            updateButton.isEnabled = true
            render()
            then?(reply.error)
        }
    }

    @objc private func presetChosen() {
        chart.flush()                                                // an edit still on its way belongs to Custom
        guard let status, presets.selectedSegment >= 0 else { return }
        let preset = Preset.allCases[presets.selectedSegment]
        guard preset != (chosen ?? status.preset) else { return }
        remember(status, as: "Choose \(preset.title)")
        // Custom with no curve of its own yet starts as the 24/7 curve.
        if preset == .custom, status.custom == nil {
            request(.setCurve(Preset.sustained.curve!))
        } else {
            request(.setPreset(preset))
        }
        chosen = preset
        render()
    }

    private func edited(_ curve: Curve) {
        guard let status else { return }
        remember(status, as: "Edit Curve")
        request(.setCurve(curve))
        render()
    }

    /// What a change replaces, for Undo: the preset and the custom curve.
    private func remember(_ status: Status, as name: String) {
        let preset = chosen ?? status.preset, custom = status.custom
        window.undoManager?.registerUndo(withTarget: self) { controller in
            MainActor.assumeIsolated { controller.restore(preset, custom, name) }
        }
        window.undoManager?.setActionName(name)
    }

    private func restore(_ preset: Preset, _ custom: Curve?, _ name: String) {
        guard let status, !locked else { return }
        remember(status, as: name)
        if let custom, custom != status.custom {
            request(.setCurve(custom))
            if preset != .custom { request(.setPreset(preset)) }
        } else if preset != status.preset {
            request(.setPreset(preset))
        }
        chosen = preset
        render()
    }

    @objc private func installClicked() {
        updateButton.isEnabled = false
        request(.update(.install))
    }

    @objc private func notifyChanged() { request(.setNotify(notify.state == .on)) }

    private func confirmReset() {
        let alert = NSAlert()
        alert.messageText = "Reset sniffler’s baseline?"
        alert.informativeText = "Do this after cleaning the Mac or renewing its thermal paste. sniffler clears its findings and learns again for 14 days."
        alert.addButton(withTitle: "Reset Baseline")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                if response == .alertFirstButtonReturn { self?.request(.resetBaseline) }
            }
        }
    }

    #if DEBUG
    /// For snapshots: shows `status` as if the controller had sent it, or `why` it can't be reached.
    func pose(_ status: Status?, unreachable why: Unreachable? = nil, refusal: String? = nil) {
        self.status = status
        unreachable = why
        self.refusal = refusal
        handingBack = status?.handingBack == true ? 3 : 0
        render()
    }

    var curveView: CurveView { chart }
    #endif
}
