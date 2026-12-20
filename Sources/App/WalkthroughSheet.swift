import AppKit

/// A `Walkthrough` as a sheet on the window: its numbered steps, the app's icon to drag where the guide needs it, Not Now,
/// and the button that does the first step. Once a second it asks `done`, and when it is, it closes by itself and
/// the window goes on.
@MainActor
final class WalkthroughSheet: NSObject {
    let window: NSWindow
    let guide: Walkthrough
    private let perform: @MainActor (WalkthroughSheet) -> Void
    private let done: @MainActor () -> Bool
    private let button: NSButton
    private let spinner = NSProgressIndicator()
    private let waiting = NSTextField(labelWithString: "")
    private var timer: Timer?
    private var closed: (@MainActor (Bool) -> Void)?

    /// `perform` is the button's action; `done` says whether what the guide asks for has happened.
    init(_ guide: Walkthrough, perform: @escaping @MainActor (WalkthroughSheet) -> Void, done: @escaping @MainActor () -> Bool) {
        self.guide = guide
        self.perform = perform
        self.done = done
        button = NSButton(title: guide.action, target: nil, action: nil)
        window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        window.contentView = build()
    }

    private func build() -> NSView {
        let title = NSTextField(wrappingLabelWithString: guide.title)
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        var rows: [NSView] = [title], steps: [NSView] = []
        for (index, step) in guide.steps.enumerated() {
            let number = NSImageView()
            number.image = NSImage(systemSymbolName: "\(index + 1).circle.fill", accessibilityDescription: "Step \(index + 1)")
            number.symbolConfiguration = .init(pointSize: 17, weight: .regular)
            number.contentTintColor = Tone.accent.color
            number.setContentHuggingPriority(.required, for: .horizontal)
            let text = NSTextField(wrappingLabelWithString: step)
            let row = NSStackView(views: [number, text])
            row.alignment = .top
            row.spacing = 10
            rows.append(row)
            steps.append(row)
        }
        if guide.dragsIcon { rows.append(DraggableApp()) }

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        waiting.textColor = Palette.ink
        waiting.isHidden = true
        let later = NSButton(title: "Not Now", target: self, action: #selector(dismiss))
        later.keyEquivalent = "\u{1b}"
        button.target = self
        button.action = #selector(clicked)
        button.keyEquivalent = "\r"
        let gap = NSView()
        gap.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [spinner, waiting, gap, later, button])
        buttons.spacing = 8
        rows.append(buttons)

        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.setCustomSpacing(18, after: title)
        stack.setCustomSpacing(22, after: rows[rows.count - 2])
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 20, right: 24)
        // The sheet's width is set, and the rows fill it: the steps alone don't hold it open, and ran over its edges.
        stack.widthAnchor.constraint(equalToConstant: 420).isActive = true
        for row in steps + [buttons] { row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true }
        if guide.dragsIcon { rows[rows.count - 2].centerXAnchor.constraint(equalTo: stack.centerXAnchor).isActive = true }
        return stack
    }

    /// Shows the sheet on `parent`; `closed` runs as it closes, with whether what it asked for is done.
    func begin(on parent: NSWindow, closed: @escaping @MainActor (Bool) -> Void) {
        self.closed = closed
        parent.beginSheet(window) { _ in withExtendedLifetime(self) {} }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.done() else { return }
                self.close(done: true)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Says what it waits for, with the button off, or nil to offer the steps again.
    func wait(_ text: String?) {
        waiting.stringValue = text ?? ""
        waiting.isHidden = text == nil
        button.isEnabled = text == nil
        if text == nil { spinner.stopAnimation(nil) } else { spinner.startAnimation(nil) }
    }

    func close(done: Bool = false) {
        timer?.invalidate()
        timer = nil
        window.sheetParent?.endSheet(window)
        let closed = self.closed
        self.closed = nil
        closed?(done)
    }

    @objc private func clicked() { perform(self) }

    @objc private func dismiss() { close() }
}

/// This app's icon and name, to drag into a Finder window: it copies the app there.
@MainActor
final class DraggableApp: NSStackView, NSDraggingSource {
    private let app = Bundle.main.bundleURL

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        spacing = 4
        let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: app.path))
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 64).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 64).isActive = true
        icon.unregisterDraggedTypes()
        addArrangedSubview(icon)
        addArrangedSubview(NSTextField(labelWithString: "Bluezone"))
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Bluezone. Drag it to Applications.")
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The whole of it starts a drag, the icon and the name alike.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

    override func mouseDown(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: app as NSURL)
        item.setDraggingFrame(bounds, contents: NSWorkspace.shared.icon(forFile: app.path))
        beginDraggingSession(with: [item], event: event, source: self)
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
        -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }
}
