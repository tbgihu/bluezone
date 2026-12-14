import AppKit

/// The fan's speed over the chip's temperature: 30 to 120 °C across (so a chip macOS lets run hotter than a curve's
/// 110 °C still shows where it is), and percent of the fan's maximum up. The chosen preset's curve is solid and
/// filled, drawn exactly as the controller runs it: straight between the points, level beyond the ends, and nowhere
/// below the limit (`Curve.enforced`). The other curves are thin, each in its own colour and dashes (`Series`,
/// `Palette`); the legend below names them (`Legend`), so the plot itself holds no words. The operating point is a
/// dot: the controller's filtered temperature and the speed set for the fan, gliding from one reading to the next.
///
/// Gridlines and the baseline are hairlines on whole device pixels, at round ticks: every 10 °C and every 20 %.
///
/// Editing is for the Custom curve alone (`editable`), and only then does the line have handles. Drag one, in half
/// steps, or hold Option to move it at a fifth of the pointer's speed in tenths; click the line to add a point. A
/// selected point moves with the arrow keys, by 0.5, by 0.1 with Option and by 5 with Shift; Delete removes it and Tab
/// moves between points. Every edit is kept valid (`Curve.moving`) and handed to `onEdit` when it is complete: a drag
/// on release, keys after a short pause. The readout shows exactly the values that are applied, and the rpm the fan is
/// given. For VoiceOver each point is an element, adjustable while it can be edited.
@MainActor
final class CurveView: NSView {
    /// The curve in effect, as the controller has it.
    var curve: Curve? {
        didSet {
            guard curve != oldValue else { return }
            if draft == nil, let selected, selected >= (curve?.points.count ?? 0) { self.selected = nil }
            changed()
        }
    }
    /// The preset `curve` belongs to.
    var preset = Preset.off { didSet { if preset != oldValue { changed() } } }
    /// The user's own curve, as saved.
    var custom: Curve? { didSet { if custom != oldValue { changed() } } }
    /// The controller's filtered temperature and the percent of its maximum the fan is set to.
    var operating: (temperature: Double, percent: Double)? {
        didSet {
            guard operating?.temperature != oldValue?.temperature || operating?.percent != oldValue?.percent else { return }
            place(animated: oldValue != nil)
        }
    }
    /// Fan 1, for its minimum and the readout's rpm.
    var fan: FanStatus? { didSet { if fan != oldValue { changed() } } }
    /// What macOS typically runs fan 1 at on this Mac; `nil` from a controller that doesn't say. Nothing is
    /// drawn or said until there is something to draw.
    var measured: Measured? { didSet { if measured != oldValue { changed() } } }
    var editable = false {
        didSet {
            guard editable != oldValue else { return }
            if !editable { cancelEdit() }
            window?.invalidateCursorRects(for: self)
            changed()
        }
    }
    /// A completed edit.
    var onEdit: ((Curve) -> Void)?
    /// The lines drawn, whenever they change: the legend names them.
    var onSeries: (([Series]) -> Void)? { didSet { onSeries?(series) } }
    private var series: [Series] = [] { didSet { if series != oldValue { onSeries?(series) } } }

    private var draft: Curve?
    private var selected: Int? { didSet { if selected != oldValue { changed() } } }
    private var dragging: Int?
    /// Where a drag is measured from: the pointer and the point there, and whether Option was held. Moving the
    /// point by the pointer's travel, not to the pointer, means grabbing a handle off centre doesn't jump it, and
    /// pressing or releasing Option mid-drag starts again from where it is.
    private var anchor: (location: NSPoint, point: CurvePoint, fine: Bool)?
    private var hover: NSPoint? { didSet { if hover != oldValue { overlay.needsDisplay = true } } }
    private var commit: DispatchWorkItem?
    private var shown: Curve? { draft ?? curve }
    private var chosen: Series? { series.first(where: \.chosen) }
    private var color: NSColor { Palette.color(chosen?.preset ?? preset) }

    /// Handles and the readout, above the operating point.
    private let overlay = Overlay()
    private let dot = Dot()
    private let across = Guide()
    private let up = Guide()

    static let temperatures = 30.0...120.0
    /// The plot's left edge, past the percents.
    static let inset: CGFloat = 30
    private static var span: Double { temperatures.upperBound - temperatures.lowerBound }
    private static let handle: CGFloat = 5.5
    private static let reach: CGFloat = 9
    /// Option's drag: the point moves a fifth as far as the pointer.
    private static let fineTravel = 0.2

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Fan curve")
        up.vertical = true
        for view in [up, across, dot] as [NSView] {
            view.isHidden = true
            addSubview(view)
        }
        overlay.frame = bounds
        overlay.autoresizingMask = [.width, .height]
        overlay.chart = self
        addSubview(overlay)
        changed()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { editable && shown != nil }
    override var focusRingMaskBounds: NSRect { .zero }

    // MARK: - Geometry

    private var plot: NSRect {
        NSRect(x: bounds.minX + Self.inset, y: bounds.minY + 36, width: bounds.width - Self.inset - 14, height: bounds.height - 36 - 24)
    }

    private func x(_ temperature: Double) -> CGFloat {
        plot.minX + plot.width * CGFloat((temperature - Self.temperatures.lowerBound) / Self.span)
    }

    private func y(_ percent: Double) -> CGFloat { plot.minY + plot.height * CGFloat(percent / 100) }

    /// Degrees and percents per point, for a drag's travel.
    private var degreesPerPoint: Double { Self.span / Double(plot.width) }
    private var percentsPerPoint: Double { 100 / Double(plot.height) }

    private func temperature(_ x: CGFloat) -> Double { Self.temperatures.lowerBound + Double(x - plot.minX) * degreesPerPoint }
    private func percent(_ y: CGFloat) -> Double { Double(y - plot.minY) * percentsPerPoint }

    private func position(_ point: CurvePoint) -> NSPoint { NSPoint(x: x(point.temperature), y: y(point.percent)) }

    /// One device pixel, in points, where it is being drawn: half a point on a Retina display.
    private var hairline: CGFloat { Pixels.hairline }
    private func crisp(x: CGFloat) -> CGFloat { Pixels.crisp(NSPoint(x: x, y: 0)).x }
    private func crisp(y: CGFloat) -> CGFloat { Pixels.crisp(NSPoint(x: 0, y: y)).y }

    private func handle(at location: NSPoint) -> Int? {
        guard let shown else { return nil }
        let near = shown.points.indices.map { ($0, hypot(position(shown.points[$0]).x - location.x, position(shown.points[$0]).y - location.y)) }
            .filter { $0.1 <= Self.reach }
        return near.min { $0.1 < $1.1 }?.0
    }

    private func onLine(_ location: NSPoint) -> Bool {
        guard let shown, plot.insetBy(dx: -2, dy: -Self.reach).contains(location) else { return false }
        let points = shown.line(over: Self.temperatures).map(position)
        return zip(points, points.dropFirst()).contains { distance(location, $0, $1) <= Self.reach - 2 }
    }

    private func distance(_ p: NSPoint, _ a: NSPoint, _ b: NSPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / max(dx * dx + dy * dy, 0.0001)))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// "72", "72.5": a value to the tenth, as it is applied.
    private static func exact(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...1))) }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let plot = self.plot
        guard plot.width > 40, plot.height > 40 else { return }
        drawAxes(plot)
        if let chosen { fill(chosen, plot) }
        drawReferences()
        if let chosen {
            let line = path(chosen.points)
            LineStyle(chosen).stroke(line)
        }
    }

    private static var tickLabels: [NSAttributedString.Key: Any] {
        [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: Palette.ink]
    }

    /// Round ticks, a hairline grid, the baseline a step stronger, and each axis named with its unit.
    private func drawAxes(_ plot: NSRect) {
        let grid = NSBezierPath(), base = NSBezierPath()
        grid.lineWidth = hairline
        base.lineWidth = hairline
        for step in stride(from: 0.0, through: 100, by: 20) {
            let y = crisp(y: y(step))
            (step == 0 ? base : grid).move(to: NSPoint(x: plot.minX, y: y))
            (step == 0 ? base : grid).line(to: NSPoint(x: plot.maxX, y: y))
            let label = NSAttributedString(string: step.formatted(), attributes: Self.tickLabels)
            label.draw(at: NSPoint(x: plot.minX - 6 - label.size().width, y: y - label.size().height / 2))
        }
        for step in stride(from: Self.temperatures.lowerBound, through: Self.temperatures.upperBound, by: 10) {
            let x = crisp(x: x(step))
            grid.move(to: NSPoint(x: x, y: plot.minY))
            grid.line(to: NSPoint(x: x, y: plot.maxY))
            let label = NSAttributedString(string: step.formatted(), attributes: Self.tickLabels)
            label.draw(at: NSPoint(x: x - label.size().width / 2, y: plot.minY - 4 - label.size().height))
        }
        NSColor.labelColor.withAlphaComponent(0.1).setStroke()
        grid.stroke()
        NSColor.labelColor.withAlphaComponent(0.35).setStroke()
        base.stroke()

        let title: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: Palette.ink]
        let speed = NSAttributedString(string: fan.map { "Fan speed, % of \(Format.rpm($0.maximum))" } ?? "Fan speed, % of maximum",
                                       attributes: title)
        speed.draw(at: NSPoint(x: bounds.minX + 2, y: plot.maxY + 10))
        let heat = NSAttributedString(string: "Chip temperature, °C", attributes: title)
        heat.draw(at: NSPoint(x: plot.midX - heat.size().width / 2, y: bounds.minY + 1))
    }

    private func path(_ points: [CurvePoint]) -> NSBezierPath {
        let path = NSBezierPath()
        for (index, point) in points.enumerated() {
            if index == 0 { path.move(to: position(point)) } else { path.line(to: position(point)) }
        }
        return path
    }

    /// Under the chosen curve: the blue zone, in the curve's own colour.
    private func fill(_ chosen: Series, _ plot: NSRect) {
        guard let first = chosen.points.first, let last = chosen.points.last else { return }
        let area = path(chosen.points)
        area.line(to: NSPoint(x: position(last).x, y: plot.minY))
        area.line(to: NSPoint(x: position(first).x, y: plot.minY))
        area.close()
        NSGradient(colors: [color.withAlphaComponent(0.2), color.withAlphaComponent(0.03)])?.draw(in: area, angle: -90)
    }

    /// The other curves, beneath the chosen one. Where some coincide they take turns, a dash each.
    private func drawReferences() {
        let others = series.filter { !$0.chosen }
        for stretch in Stretch.split(others) {
            let line = path(stretch.points)
            for (turn, index) in stretch.lines.enumerated() {
                let style = LineStyle(others[index])
                if stretch.lines.count == 1 { style.stroke(line) } else { style.stroke(line, turn: turn, of: stretch.lines.count) }
            }
        }
    }

    /// The operating point and its guides to the axes. They are views of their own, so moving them redraws nothing.
    /// A new reading (a second apart) is placed at once, and the move is shown as a glide from where the dot was
    /// shown over the next second: an additive animation of each layer's offset to zero, run by Core Animation, so
    /// it costs no frames here, and a reading that comes mid-glide carries on from where the dot is, never jumping.
    /// A move under a quarter point, or any move with Reduce Motion on, is shown at once.
    private func place(animated: Bool) {
        let plot = self.plot
        guard let operating, plot.width > 40, plot.height > 40 else {
            for view in [dot, up, across] as [NSView] { view.isHidden = true }
            return
        }
        let center = NSPoint(x: max(plot.minX, min(plot.maxX, x(operating.temperature))),
                             y: max(plot.minY, min(plot.maxY, y(operating.percent))))
        let far = hypot(center.x - dot.frame.midX, center.y - dot.frame.midY) >= 0.25
        let glides = animated && far && !dot.isHidden && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for view in [dot, up, across] as [NSView] { view.isHidden = false }
        // The guides' views are a few points thick; each draws its hairline on the device pixels at its middle.
        move(dot, to: NSRect(x: center.x - Dot.size / 2, y: center.y - Dot.size / 2, width: Dot.size, height: Dot.size), glides)
        move(up, to: NSRect(x: center.x - Guide.thickness / 2, y: plot.minY, width: Guide.thickness, height: center.y - plot.minY), glides)
        move(across, to: NSRect(x: plot.minX, y: center.y - Guide.thickness / 2, width: center.x - plot.minX, height: Guide.thickness), glides)
    }

    private func move(_ view: NSView, to frame: NSRect, _ glides: Bool) {
        let old = view.frame
        view.frame = frame
        if view is Guide { view.needsDisplay = true }
        guard glides, let layer = view.layer else { return }
        layer.frame = frame
        for (key, offset) in [("position", NSValue(point: NSPoint(x: old.minX - frame.minX, y: old.minY - frame.minY))),
                              ("bounds.size", NSValue(size: NSSize(width: old.width - frame.width, height: old.height - frame.height)))] {
            let animation = CABasicAnimation(keyPath: key)
            animation.isAdditive = true
            animation.fromValue = offset
            animation.toValue = key == "position" ? NSValue(point: .zero) : NSValue(size: .zero)
            animation.duration = Self.glideTime
            animation.timingFunction = CAMediaTimingFunction(name: .linear)
            layer.add(animation, forKey: nil)
        }
    }

    private static let glideTime = 1.0

    /// Drawn by the overlay, above the operating point.
    fileprivate func drawOverlay() {
        guard plot.width > 40, plot.height > 40 else { return }
        if editable, let shown { drawHandles(shown) }
        drawReadout(plot)
    }

    private func drawHandles(_ curve: Curve) {
        let focused = window?.firstResponder === self && window?.isKeyWindow == true
        for (index, point) in curve.points.enumerated() where Self.temperatures.contains(point.temperature) {
            let center = position(point)
            let chosen = index == selected
            let radius = Self.handle + (chosen || index == dragging ? 1.5 : 0)
            if chosen && focused {
                NSColor.keyboardFocusIndicatorColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: center.x - radius - 4, y: center.y - radius - 4, width: 2 * radius + 8,
                                            height: 2 * radius + 8)).fill()
            }
            let circle = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
            (chosen ? color : NSColor.textBackgroundColor).setFill()
            circle.fill()
            color.setStroke()
            circle.lineWidth = 2
            circle.stroke()
        }
    }

    /// The value under the pointer: the point's when on a handle, else the curve's at the pointer's temperature
    /// (in half degrees), marked on the curve, with a ring where a click would add a point.
    private func drawReadout(_ plot: NSRect) {
        let pointing = hover.flatMap { plot.insetBy(dx: -Self.reach, dy: -Self.reach).contains($0) ? $0 : nil }
        let value: CurvePoint
        if let shown, let index = dragging ?? selectedUnderKeyboard ?? pointing.flatMap(handle(at:)) {
            value = shown.points[index]
        } else if let hover = pointing {
            let temperature = max(Self.temperatures.lowerBound, min(Self.temperatures.upperBound, Curve.snap(temperature(hover.x), Curve.step)))
            guard let percent = chosen?.percent(at: temperature) else { return }
            value = CurvePoint(temperature, percent)
            let marker = position(value)
            let adds = editable && onLine(hover) && shown?.adding(at: temperature) != nil
            let ring = NSBezierPath(ovalIn: NSRect(x: marker.x - Self.handle, y: marker.y - Self.handle, width: 2 * Self.handle,
                                                   height: 2 * Self.handle))
            if adds {
                NSColor.textBackgroundColor.setFill()
                ring.fill()
                ring.lineWidth = 1.5
                ring.setLineDash([2, 2], count: 2, phase: 0)
                color.setStroke()
                ring.stroke()
            } else {
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: marker.x - 3, y: marker.y - 3, width: 6, height: 6)).fill()
            }
        } else {
            return
        }
        let text = "\(Self.exact(value.temperature)) °C: \(Self.exact(value.percent)) %" + given(value)
        let label = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.labelColor,
        ])
        let size = label.size()
        let anchor = position(value)
        var box = NSRect(x: anchor.x - size.width / 2 - 8, y: anchor.y + 14, width: size.width + 16, height: size.height + 8)
        if box.maxY > bounds.maxY - 2 { box.origin.y = anchor.y - 14 - box.height }
        box.origin.x = max(bounds.minX + 2, min(bounds.maxX - 2 - box.width, box.minX))
        let bubble = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.12)
        shadow.shadowBlurRadius = 4
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()
        NSColor.controlBackgroundColor.setFill()
        bubble.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor.separatorColor.setStroke()
        bubble.lineWidth = hairline
        bubble.stroke()
        label.draw(at: NSPoint(x: box.minX + 8, y: box.minY + 4))
    }

    /// The speed the fan is given at a point of the chosen line. macOS's is what it is, a fan at rest included.
    private func given(_ point: CurvePoint) -> String {
        guard let fan else { return "" }
        return ", \(Format.rpm(shown == nil ? point.percent / 100 * fan.maximum : fan.rpm(at: point.percent)))"
    }

    /// While keys move a point, the readout follows it.
    private var selectedUnderKeyboard: Int? { commit != nil ? selected : nil }

    // MARK: - Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow,
                                                               .inVisibleRect, .cursorUpdate], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        hover = convert(event.locationInWindow, from: nil)
        cursorUpdate(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        if dragging == nil { hover = nil }
    }

    override func cursorUpdate(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        if editable && handle(at: location) != nil {
            (dragging != nil ? NSCursor.closedHand : NSCursor.openHand).set()
        } else if editable && onLine(location) {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard editable, let shown else { return }
        let location = convert(event.locationInWindow, from: nil)
        window?.makeFirstResponder(self)
        flush()
        if let index = handle(at: location) {
            selected = index
            dragging = index
            draft = shown
            anchor = (location, shown.points[index], event.modifierFlags.contains(.option))
            NSCursor.closedHand.set()
        } else if onLine(location), let added = shown.adding(at: temperature(location.x)) {
            selected = added.index
            finish(added.curve)
        } else {
            selected = nil
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragging, let draft, var anchor else { return }
        let location = convert(event.locationInWindow, from: nil)
        hover = location
        let fine = event.modifierFlags.contains(.option)
        if fine != anchor.fine {
            anchor = (location, draft.points[dragging], fine)
            self.anchor = anchor
        }
        let travel = fine ? Self.fineTravel : 1
        let moved = draft.moving(dragging, to: anchor.point.temperature + Double(location.x - anchor.location.x) * degreesPerPoint * travel,
                                 anchor.point.percent + Double(location.y - anchor.location.y) * percentsPerPoint * travel,
                                 step: fine ? Curve.fineStep : Curve.step)
        if moved != draft {
            self.draft = moved
            changed()
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging != nil, let draft else { return }
        dragging = nil
        anchor = nil
        cursorUpdate(with: event)
        if draft != curve { finish(draft) } else { self.draft = nil; changed() }
    }

    // MARK: - Keys

    override func becomeFirstResponder() -> Bool {
        if selected == nil, shown != nil { selected = 0 }
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        flush()
        needsDisplay = true
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard editable, let shown else { return super.keyDown(with: event) }
        let shift = event.modifierFlags.contains(.shift)
        switch event.specialKey {
        case .tab?, .backTab?:
            let next = (selected ?? -1) + (shift || event.specialKey == .backTab ? -1 : 1)
            guard shown.points.indices.contains(next) else {
                flush()
                return shift || event.specialKey == .backTab ? window?.selectPreviousKeyView(nil) ?? () : window?.selectNextKeyView(nil) ?? ()
            }
            flush()
            selected = next
        case .leftArrow?, .rightArrow?, .upArrow?, .downArrow?:
            let by = shift ? 5 : event.modifierFlags.contains(.option) ? Curve.fineStep : Curve.step
            switch event.specialKey {
            case .leftArrow?: nudge(dt: -by, dp: 0)
            case .rightArrow?: nudge(dt: by, dp: 0)
            case .upArrow?: nudge(dt: 0, dp: by)
            default: nudge(dt: 0, dp: -by)
            }
        case .delete?, .deleteForward?:
            guard let selected, let removed = shown.removing(selected) else { return NSSound.beep() }
            flush()
            self.selected = min(selected, removed.points.count - 1)
            finish(removed)
        default:
            if event.charactersIgnoringModifiers == "\u{1b}" { selected = nil } else { super.keyDown(with: event) }
        }
    }

    /// Moves the selected point by `dt` and `dp` exactly, then hands the edit on after a pause, so holding a key
    /// down sends one change rather than one a step.
    func nudge(_ index: Int? = nil, dt: Double, dp: Double) {
        guard editable, let shown, let index = index ?? selected else { return }
        let point = shown.points[index]
        let moved = shown.moving(index, to: point.temperature + dt, point.percent + dp, step: Curve.fineStep)
        guard moved != shown else { return NSSound.beep() }
        selected = index
        draft = moved
        commit?.cancel()
        let commit = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.flush() } }
        self.commit = commit
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: commit)
        changed()
    }

    /// Hands on a pending keyboard edit now.
    func flush() {
        guard let commit else { return }
        commit.cancel()
        self.commit = nil
        if let draft, dragging == nil { finish(draft) }
    }

    /// A completed edit: shown as it is until the controller's curve arrives (`settle`).
    private func finish(_ edited: Curve) {
        draft = edited
        changed()
        onEdit?(edited)
    }

    /// The controller answered an edit: its curve is shown again.
    func settle() {
        guard dragging == nil, commit == nil else { return }
        draft = nil
        changed()
    }

    private func cancelEdit() {
        commit?.cancel()
        commit = nil
        dragging = nil
        anchor = nil
        draft = nil
        selected = nil
    }

    private func changed() {
        series = Series.all(preset, curve: shown, custom: custom, macOS: measured.flatMap { measured in
            fan.map { fan in measured.seen.map { CurvePoint(Double($0.degree) + 0.5, Double($0.rpm) / fan.maximum * 100) } }
        } ?? [], over: Self.temperatures)
        needsDisplay = true
        overlay.needsDisplay = true
        updateAccessibility()
    }

    // MARK: - Accessibility

    private var elements: [PointElement] = []

    private func updateAccessibility() {
        setAccessibilityHelp(editable ? "Drag a point to move it, with Option for fine steps. Click the line to add a point. Press Delete to remove the selected one." : nil)
        let points = shown?.points ?? []
        if elements.count != points.count {
            elements = points.indices.map { PointElement(view: self, index: $0) }
            setAccessibilityChildren(elements)
        }
        for (index, element) in elements.enumerated() {
            let point = points[index]
            element.setAccessibilityLabel("Point \(index + 1)")
            element.setAccessibilityValue("\(Self.exact(point.temperature)) °C, \(Self.exact(point.percent)) %\(given(point))")
            element.setAccessibilityFrameInParentSpace(NSRect(x: position(point).x - 8, y: position(point).y - 8, width: 16, height: 16))
            element.setAccessibilityRole(editable ? .slider : .staticText)
        }
    }

    /// The bounds the operating point was last placed in: a layout pass that doesn't resize the chart leaves a glide be.
    private var placed = NSRect.zero

    override func layout() {
        super.layout()
        if bounds != placed {
            placed = bounds
            place(animated: false)
        }
        updateAccessibility()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        changed()
        for view in [dot, up, across] as [NSView] { view.needsDisplay = true }
    }

    /// One point of the curve, for VoiceOver: up and down change its percent where it can be edited.
    private final class PointElement: NSAccessibilityElement {
        weak var view: CurveView?
        let index: Int

        init(view: CurveView, index: Int) {
            self.view = view
            self.index = index
            super.init()
            setAccessibilityParent(view)
        }

        override func accessibilityPerformIncrement() -> Bool {
            let (view, index) = (view, index)
            MainActor.assumeIsolated { view?.nudge(index, dt: 0, dp: Curve.step) }
            return true
        }

        override func accessibilityPerformDecrement() -> Bool {
            let (view, index) = (view, index)
            MainActor.assumeIsolated { view?.nudge(index, dt: 0, dp: -Curve.step) }
            return true
        }
    }

    #if DEBUG
    /// For snapshots: a point selected and the pointer over the curve at a temperature.
    func pose(selected: Int?, hoverAt temperature: Double?) {
        self.selected = selected
        layoutSubtreeIfNeeded()
        hover = temperature.map { NSPoint(x: x($0), y: y(chosen?.percent(at: $0) ?? 0)) }
    }
    #endif
}

/// The chart's colours, for the window's panel in light and dark. Each line keeps its own whatever is chosen. They
/// were chosen together with a validator: every two of them, the dot's gold included, are told apart with full
/// colour vision (OKLab ΔE 15 or more) and with any of the three colour blindnesses (8 or more, simulated at full
/// severity), and each is 3:1 or more on the panel, the axes' ink 4.5:1 or more (WCAG). macOS's is grey, as it is the
/// one curve that isn't Bluezone's. The dashes tell the lines apart without colour (`LineStyle`).
@MainActor
enum Palette {
    static let blue = pair(0x007AFF, 0x0A84FF)
    /// The operating point. Gold is too light for a light panel, so the dot has a darker edge, and its guides take it.
    static let gold = pair(0xF0A800, 0xFFB300)
    static let goldEdge = pair(0xA86A00, 0xFFB300)
    private static let teal = pair(0x147D6E, 0x50DCAA)
    private static let magenta = pair(0xC724B1, 0xEF73CD)
    private static let grey = pair(0x48484C, 0x8E8E93)

    static func color(_ preset: Preset) -> NSColor {
        switch preset {
        case .off: grey
        case .sustained: blue
        case .everyday: teal
        case .custom: magenta
        }
    }

    /// Axis text: secondary label colour is 3.9:1 on a light panel, so a touch darker.
    static let ink = NSColor(name: nil) { appearance in
        let high = appearance.bestMatch(from: [.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) != nil
        return dark(appearance) ? .white.withAlphaComponent(high ? 0.8 : 0.6) : .black.withAlphaComponent(high ? 0.8 : 0.6)
    }

    private nonisolated static func dark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private static func pair(_ light: Int, _ dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = self.dark(appearance) ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
    }
}

/// How a line is drawn, in the plot and in its legend key alike: the chosen one thick and solid, each other one thin
/// in its own dashes.
@MainActor
struct LineStyle {
    private let color: NSColor
    private let width: CGFloat
    private let dashes: [CGFloat]
    private let cap: NSBezierPath.LineCapStyle

    init(_ series: Series) {
        color = Palette.color(series.preset)
        if series.chosen {
            (width, dashes, cap) = (2.5, [], .round)
        } else {
            (width, dashes, cap) = switch series.preset {
            case .sustained: (1.5, [8, 4], .butt)
            case .everyday: (2, [0.01, 4], .round)
            case .off: (1.5, [3.5, 2.5], .butt)
            case .custom: (1.5, [8, 3, 2, 3], .butt)
            }
        }
    }

    func stroke(_ path: NSBezierPath) { stroke(path, dashes, 0) }

    /// Its turn among `count` lines along one path: a dash each, one after the other.
    func stroke(_ path: NSBezierPath, turn: Int, of count: Int) {
        let dash: CGFloat = 8, step = dash + 3, period = step * CGFloat(count)
        stroke(path, [dash, period - dash], period - step * CGFloat(turn), cap: .butt, width: 1.5)
    }

    private func stroke(_ path: NSBezierPath, _ dashes: [CGFloat], _ phase: CGFloat, cap: NSBezierPath.LineCapStyle? = nil,
                        width: CGFloat? = nil) {
        path.lineWidth = width ?? self.width
        path.lineCapStyle = cap ?? self.cap
        path.lineJoinStyle = .round
        path.setLineDash(dashes, count: dashes.count, phase: phase)
        color.setStroke()
        path.stroke()
    }
}

/// Draws the chart's handles and readout, above the operating point; it lets every click through to the chart.
@MainActor
private final class Overlay: NSView {
    weak var chart: CurveView?
    override func draw(_ dirtyRect: NSRect) { chart?.drawOverlay() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The operating point: a dot with a ring of the background colour, so it stands clear of the line it sits on.
@MainActor
final class Dot: NSView {
    static let size: CGFloat = 16

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2))
        NSColor.textBackgroundColor.setStroke()
        ring.lineWidth = 4
        ring.stroke()
        Self.draw(in: bounds.insetBy(dx: 2, dy: 2))
    }

    /// The dot alone, as the legend shows it.
    static func draw(in rect: NSRect) {
        let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
        Palette.gold.setFill()
        dot.fill()
        Palette.goldEdge.setStroke()
        dot.stroke()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A guide from the operating point to an axis: a hairline, one device pixel wide, along the middle of the view.
/// Gliding stretches what was drawn rather than drawing it again.
@MainActor
private final class Guide: NSView {
    static let thickness: CGFloat = 4
    var vertical = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let middle = Pixels.crisp(NSPoint(x: bounds.midX, y: bounds.midY)), hair = Pixels.hairline
        Palette.goldEdge.withAlphaComponent(0.75).setFill()
        (vertical ? NSRect(x: middle.x - hair / 2, y: bounds.minY, width: hair, height: bounds.height)
                  : NSRect(x: bounds.minX, y: middle.y - hair / 2, width: bounds.width, height: hair)).fill()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Device pixels in the context being drawn, which knows the true scale, a snapshot's included.
@MainActor
private enum Pixels {
    static var hairline: CGFloat {
        guard let context = NSGraphicsContext.current?.cgContext else { return 1 }
        return 1 / max(1, abs(context.userSpaceToDeviceSpaceTransform.a))
    }

    /// The middle of the device pixel at `point`: a hairline through it lights exactly one row or column.
    static func crisp(_ point: NSPoint) -> NSPoint {
        guard let context = NSGraphicsContext.current?.cgContext else { return point }
        let device = context.convertToDeviceSpace(point)
        return context.convertToUserSpace(CGPoint(x: device.x.rounded(.down) + 0.5, y: device.y.rounded(.down) + 0.5))
    }
}
