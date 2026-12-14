import AppKit

/// A failed fan check's report, shown whole before anything is shared: the user opens an issue with it in the
/// browser, or copies it to send it another way. The app sends nothing.
@MainActor
final class ReportSheet: NSObject {
    let window: NSWindow
    private let report: String
    private let link: ReportLink
    private let copy = NSButton(title: "Copy Report", target: nil, action: nil)

    init(_ report: String) {
        self.report = report
        link = ReportLink(report)
        window = NSWindow(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        super.init()
        window.contentView = build()
        window.contentMinSize = NSSize(width: 480, height: 320)
        window.setContentSize(NSSize(width: 560, height: 420))
    }

    private func build() -> NSView {
        let title = NSTextField(labelWithString: "Report the Fan Check")
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        var words = "Nothing is sent until you submit the issue on GitHub, where it is public."
        if link.cut { words += " The issue holds only the start: copy the report to add the rest." }
        let about = NSTextField(wrappingLabelWithString: words)
        about.textColor = .secondaryLabelColor
        about.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let scroll = NSTextView.scrollableTextView()
        scroll.borderType = .lineBorder
        if let text = scroll.documentView as? NSTextView {
            text.string = report
            text.isEditable = false
            text.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            text.textColor = .labelColor
            text.textContainerInset = NSSize(width: 4, height: 8)
            text.setAccessibilityLabel("Report")
        }

        let done = NSButton(title: "Done", target: self, action: #selector(close))
        done.keyEquivalent = "\u{1b}"
        copy.target = self
        copy.action = #selector(copyReport)
        let open = NSButton(title: "Open GitHub Issue", target: self, action: #selector(openIssue))
        open.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [copy, spacer, done, open])

        let stack = NSStackView(views: [title, about, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(4, after: title)
        stack.setCustomSpacing(16, after: scroll)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        for view in [about, scroll, buttons] { view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true }
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        return stack
    }

    @objc private func copyReport() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        copy.title = "Copied"
    }

    @objc private func openIssue() { NSWorkspace.shared.open(link.url) }

    @objc private func close() { window.sheetParent?.endSheet(window) }
}
