import AppKit

/// A live reading, large: "72 °C" with its unit smaller, over a caption.
@MainActor
final class Metric: NSStackView {
    private let value = NSTextField(labelWithString: "")
    private let caption = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 0
        caption.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        caption.textColor = .secondaryLabelColor
        addArrangedSubview(value)
        addArrangedSubview(caption)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// `text` as `Format` writes it ("72 °C", "2,450 rpm"), or `nil` for no reading.
    func show(_ text: String?, caption: String) {
        self.caption.stringValue = caption
        let number = Self.font(size: 34, weight: .semibold)
        guard let text, let space = text.lastIndex(of: " ") else {
            value.attributedStringValue = NSAttributedString(string: "--", attributes: [.font: number, .foregroundColor: NSColor.tertiaryLabelColor])
            setAccessibilityLabel("\(caption): no reading")
            return
        }
        let shown = NSMutableAttributedString(string: String(text[..<space]), attributes: [.font: number, .foregroundColor: NSColor.labelColor])
        shown.append(NSAttributedString(string: "\u{2009}" + text[text.index(after: space)...], attributes: [
            .font: Self.font(size: 17, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        value.attributedStringValue = shown
        setAccessibilityLabel("\(caption): \(text)")
    }

    /// The system font's rounded design, with digits of one width so a reading doesn't jiggle as it changes.
    static func font(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let plain = NSFont.systemFont(ofSize: size, weight: weight)
        let descriptor = (plain.fontDescriptor.withDesign(.rounded) ?? plain.fontDescriptor).addingAttributes([
            .featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector]],
        ])
        return NSFont(descriptor: descriptor, size: size) ?? plain
    }
}

/// A small round light before the state line: who drives the fans, at a glance.
@MainActor
final class Light: NSView {
    var color: NSColor = .tertiaryLabelColor { didSet { needsDisplay = true } }

    /// As tall as a line of the state, so it sits by the first line however many there are.
    override var intrinsicContentSize: NSSize { NSSize(width: 8, height: 17) }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: 0.5, y: bounds.midY - 3.5, width: 7, height: 7)).fill()
    }
}

/// The chart's legend: the dot, then each line by name, one below the other, behind a key drawn exactly as the
/// line is.
@MainActor
final class Legend: NSStackView {
    private let lines = NSStackView()
    private var shown: [(Preset, String, Bool)] = []

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 5
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 5
        addArrangedSubview(Self.entry(Key(nil), "Current temperature and fan speed"))
        addArrangedSubview(lines)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ series: [Series]) {
        // Not at each step of a drag, which moves a line and renames none.
        let keys = series.map { ($0.preset, $0.title, $0.chosen) }
        guard !keys.elementsEqual(shown, by: ==) else { return }
        shown = keys
        for view in lines.arrangedSubviews { view.removeFromSuperview() }
        for one in series { lines.addArrangedSubview(Self.entry(Key(one), one.title)) }
    }

    private static func entry(_ key: Key, _ title: String) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let entry = NSStackView(views: [key, label])
        entry.spacing = 7
        return entry
    }

    /// A short piece of a line, or the dot.
    private final class Key: NSView {
        private let series: Series?

        init(_ series: Series?) {
            self.series = series
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError() }

        override var intrinsicContentSize: NSSize { NSSize(width: 28, height: 12) }

        override func draw(_ dirtyRect: NSRect) {
            guard let series else { return Dot.draw(in: NSRect(x: bounds.midX - 6, y: bounds.midY - 6, width: 12, height: 12)) }
            let line = NSBezierPath()
            line.move(to: NSPoint(x: bounds.minX + 1.5, y: bounds.midY))
            line.line(to: NSPoint(x: bounds.maxX - 1.5, y: bounds.midY))
            LineStyle(series).stroke(line)
        }
    }
}

/// A rounded panel on the window's background, as System Settings groups its rows: the chart sits in one, and
/// each notice in a tinted one.
@MainActor
final class Panel: NSView {
    var tint: NSColor? { didSet { needsDisplay = true } }

    init(_ content: NSView, insets: NSEdgeInsets) {
        super.init(frame: .zero)
        wantsLayer = true
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insets.right),
            content.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -insets.bottom),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = (tint?.withAlphaComponent(0.12) ?? NSColor.quaternarySystemFill).cgColor
        layer?.borderWidth = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1 : 0
        layer?.borderColor = NSColor.separatorColor.cgColor
    }
}

/// Something to know, in words, with the buttons that act on it: a problem (and the one action that fixes it),
/// the fan check, or sniffler's findings.
@MainActor
final class Notice: NSView {
    private let symbol = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let text = NSTextField(wrappingLabelWithString: "")
    private let buttons = NSStackView()
    private var actions: [@MainActor () -> Void] = []
    private var shownExtra: NSView?
    private var panel: Panel!

    init() {
        super.init(frame: .zero)
        symbol.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
        symbol.setContentHuggingPriority(.required, for: .horizontal)
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        text.isSelectable = true
        buttons.spacing = 8
        let words = NSStackView(views: [title, text, buttons])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 4
        words.setCustomSpacing(10, after: text)
        let row = NSStackView(views: [symbol, words])
        row.alignment = .top
        row.spacing = 10
        panel = Panel(row, insets: NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))
        panel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(panel)
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: leadingAnchor), panel.trailingAnchor.constraint(equalTo: trailingAnchor),
            panel.topAnchor.constraint(equalTo: topAnchor), panel.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// `buttons` are titles and actions, the first one the window's default when `primary`; `extra` is a control
    /// placed after them (a checkbox, a progress bar).
    func show(symbol name: String, tint: NSColor, title: String?, text: String, buttons: [(String, @MainActor () -> Void)],
              primary: Bool = false, extra: NSView? = nil) {
        symbol.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
        symbol.contentTintColor = tint
        panel.tint = tint
        self.title.stringValue = title ?? ""
        self.title.isHidden = title == nil
        if self.text.stringValue != text { self.text.stringValue = text }
        let titles = buttons.map(\.0)
        let current = self.buttons.arrangedSubviews.compactMap { ($0 as? NSButton).flatMap { $0.target === self ? $0.title : nil } }
        if titles != current || (extra != nil) != (shownExtra != nil) {
            for view in self.buttons.arrangedSubviews { view.removeFromSuperview() }
            for (index, title) in titles.enumerated() {
                let button = NSButton(title: title, target: self, action: #selector(clicked))
                button.tag = index
                button.controlSize = primary ? .regular : .small
                button.keyEquivalent = primary && index == 0 ? "\r" : ""
                self.buttons.addArrangedSubview(button)
            }
            if let extra { self.buttons.addArrangedSubview(extra) }
            shownExtra = extra
        }
        actions = buttons.map(\.1)
        self.buttons.isHidden = buttons.isEmpty && extra == nil
        setAccessibilityElement(false)
    }

    @objc private func clicked(_ sender: NSButton) { actions[sender.tag]() }
}
