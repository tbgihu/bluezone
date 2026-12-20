import AppKit

/// Draws the app icon (seen in the Dock, Finder and notifications): a white five-bladed fan on a deep blue
/// squircle, the blue zone, lit from above. build.sh turns the .iconset into AppIcon.icns.
///
/// It follows Apple's macOS icon grid as far as a drawn .icns can: a 1024-point canvas, an 824-point squircle
/// (continuous corners) centred on it, the artwork inside the grid's central circle, and the drop shadow drawn in.
/// At 32 pixels and less the fan has its own proportions and the shading is dropped, which would only blur.
@MainActor
enum Icon {
    static func write(to iconset: URL) {
        try? FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = points * scale
                let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
                try? png(pixels).write(to: iconset.appending(path: name))
            }
        }
    }

    private static func png(_ pixels: Int) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = NSSize(width: 1024, height: 1024)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        draw(pixels: pixels)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }

    private static func color(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    /// The background, from a bright blue at the top to a deep one below, and the blades' shadow tint.
    private static let top = color(0x3C9BFF)
    private static let bottom = color(0x0B3FA8)
    private static let deep = color(0x06205C)

    /// In a 1024-point canvas.
    private static func draw(pixels: Int) {
        let small = pixels <= 32
        let context = NSGraphicsContext.current!.cgContext
        let body = NSRect(x: 100, y: 100, width: 824, height: 824)
        let shape = squircle(body)
        let centre = CGPoint(x: 512, y: 512)

        // The shape's shadow, then its gradient.
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(0.25)
        shadow.shadowBlurRadius = 18
        shadow.shadowOffset = NSSize(width: 0, height: -8)
        shadow.set()
        bottom.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSGradient(colors: [top, bottom])!.draw(in: body, angle: -90)
        if !small {
            // Light from above: a soft glow behind the fan.
            NSGradient(colors: [NSColor.white.withAlphaComponent(0.22), NSColor.white.withAlphaComponent(0)])!
                .draw(fromCenter: CGPoint(x: 512, y: 600), radius: 0, toCenter: CGPoint(x: 512, y: 600), radius: 420, options: [])
        }

        // The rotor: five blades and a hub as one outline, white, with a deep shadow under it when large.
        let fan = small ? Fan.small : Fan.large
        let rotor = fan.rotor(around: centre)
        if !small {
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: deep.withAlphaComponent(0.55).cgColor)
            context.addPath(rotor)
            context.setFillColor(NSColor.white.cgColor)
            context.fillPath()
            context.restoreGState()
        }
        context.addPath(rotor)
        context.setFillColor(NSColor.white.cgColor)
        context.fillPath()
        // The hub's cap, concentric, a touch of the background in the white.
        context.setFillColor(top.withAlphaComponent(0.9).cgColor)
        context.fillEllipse(in: CGRect(x: centre.x - fan.cap, y: centre.y - fan.cap, width: 2 * fan.cap, height: 2 * fan.cap))
        NSGraphicsContext.restoreGraphicsState()

        // A hairline just inside the edge, so the shape holds its outline on a dark Dock.
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSColor.white.withAlphaComponent(0.18).setStroke()
        shape.lineWidth = small ? 12 : 6
        shape.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// The fan's construction: five broad petal blades with a gentle sweep, nearly touching, around a hub, all one
    /// smooth outline. Lengths are in units of `radius` (272 points); angles in degrees, each blade in its own frame,
    /// its root on the x axis and the rotor turning anticlockwise.
    ///
    /// Each blade is where three simple fields are all positive, each close to the signed distance (points) to its
    /// edge:
    /// - the leading edge, at θ = −18° + 64 (r − 0.35)² degrees: a parabola in r, so it sweeps forward ever faster
    ///   towards the tip with steadily changing curvature (no flat spot);
    /// - the trailing edge, at θ = 44° − 8 (0.28 / r)³: radial at the tip, turning gently into the hub;
    /// - the outer edge, at r = 0.99 − 0.000123 (θ − 12°)²: a parabola in θ, highest at 12°, so the blade's head is
    ///   round and falls away evenly towards the trailing edge.
    /// The three are fitted to the earlier hand drawn blade (three cubic curves with a kink at the leading tip, a
    /// flattened leading edge and creases where the blades met the hub disc), so the silhouette is the same.
    /// They meet in a smooth minimum, −k ln Σ e^(−f/k) with k = `round`, and the hub (a disc of radius `hub`) joins
    /// the five blades in a smooth maximum with k = `fillet`. Both are analytic, so where they meet the outline
    /// turns in a fillet of steadily changing curvature instead of a corner: the whole rotor is one curve, smooth to
    /// every order (G2 and beyond), with no kink, flat spot or crease, and exactly 72° symmetric, as the field is.
    ///
    /// The outline is the field's zero contour, traced along one blade from the middle of a gap (each step a
    /// tangent move, then Newton's method back onto the contour, to a millionth of a point) and repeated five
    /// times. At 32 pixels and less the blades are spread 25 % wider in angle, closing the gaps that would only
    /// blur.
    struct Fan {
        var hub: CGFloat
        var cap: CGFloat
        var spread: CGFloat
        var round: CGFloat
        var fillet: CGFloat
        var radius: CGFloat = 272
        /// Of the traced outline, in points.
        var step: CGFloat = 0.5

        static let large = Fan(hub: 70, cap: 30, spread: 1, round: 8, fillet: 8)
        static let small = Fan(hub: 70, cap: 30, spread: 1.25, round: 10, fillet: 10)

        /// −k ln Σ e^(−x/k): a minimum with its corners rounded, computed without overflow.
        private static func smoothMin(_ values: [CGFloat], _ k: CGFloat) -> CGFloat {
            let low = values.min()!
            return low - k * log(values.reduce(0) { $0 + exp(-($1 - low) / k) })
        }

        /// One blade's field at `p`, in its own frame: positive inside.
        private func blade(_ p: CGPoint) -> CGFloat {
            let r = hypot(p.x, p.y) / radius
            let theta = atan2(p.y, p.x) * 180 / .pi
            let lead = spread * (-18 + 64 * (r - 0.35) * (r - 0.35))
            let trail = spread * (44 - 8 * pow(0.28 / max(r, 0.01), 3))
            let outer = 0.99 - 1.23e-4 * pow(theta / spread - 12, 2)
            let toRadians = CGFloat.pi / 180 * r * radius
            return Self.smoothMin([(theta - lead) * toRadians, (trail - theta) * toRadians, (outer - r) * radius], round)
        }

        /// The rotor's field at `p` (from the centre): positive inside.
        func field(_ p: CGPoint) -> CGFloat {
            var values = [hub - hypot(p.x, p.y)]
            for index in 0..<5 {
                let turn = -(CGFloat(index) * 72 + 90) * .pi / 180
                values.append(blade(CGPoint(x: p.x * cos(turn) - p.y * sin(turn), y: p.x * sin(turn) + p.y * cos(turn))))
            }
            return -Self.smoothMin(values.map { -$0 }, fillet)
        }

        private func gradient(_ p: CGPoint) -> CGVector {
            let h: CGFloat = 1e-4
            return CGVector(dx: (field(CGPoint(x: p.x + h, y: p.y)) - field(CGPoint(x: p.x - h, y: p.y))) / (2 * h),
                            dy: (field(CGPoint(x: p.x, y: p.y + h)) - field(CGPoint(x: p.x, y: p.y - h))) / (2 * h))
        }

        /// Newton's method along the gradient, onto the zero contour.
        private func settle(_ p: CGPoint) -> CGPoint {
            var p = p
            for _ in 0..<8 {
                let f = field(p), g = gradient(p), g2 = g.dx * g.dx + g.dy * g.dy
                p = CGPoint(x: p.x - f * g.dx / g2, y: p.y - f * g.dy / g2)
                if abs(f) < 1e-6 { break }
            }
            return p
        }

        /// The outline, around `centre`.
        func rotor(around centre: CGPoint) -> CGPath {
            // Start in the middle of the gap after blade 0, where the hub's edge shows, and go anticlockwise.
            let start0 = (90 + 44 * spread + (72 - 62 * spread) / 2) * .pi / 180
            var inside: CGFloat = 0, outside = radius
            while outside - inside > 1e-9 {
                let middle = (inside + outside) / 2
                if field(CGPoint(x: middle * cos(start0), y: middle * sin(start0))) > 0 { inside = middle } else { outside = middle }
            }
            var point = CGPoint(x: inside * cos(start0), y: inside * sin(start0))
            var period = [point]
            var turned: CGFloat = 0
            while true {
                let g = gradient(point), length = hypot(g.dx, g.dy)
                let next = settle(CGPoint(x: point.x + step * g.dy / length, y: point.y - step * g.dx / length))
                var change = atan2(next.y, next.x) - atan2(point.y, point.x)
                if change > .pi { change -= 2 * .pi } else if change < -.pi { change += 2 * .pi }
                turned += change
                if turned >= 2 * .pi / 5 { break }
                period.append(next)
                point = next
            }
            var outline: [CGPoint] = []
            for index in 0..<5 {
                let turn = CGFloat(index) * 2 * .pi / 5
                outline += period.map { CGPoint(x: centre.x + $0.x * cos(turn) - $0.y * sin(turn),
                                                y: centre.y + $0.x * sin(turn) + $0.y * cos(turn)) }
            }
            let path = CGMutablePath()
            path.addLines(between: outline)
            path.closeSubpath()
            return path
        }
    }

    /// Apple's icon shape: a rounded square whose corners blend into the sides with continuous curvature, unlike
    /// circular arcs. Each corner is a superellipse arc 1.528 radii long, shaped to pass where a circular corner of
    /// `radius` would at 45°: the macOS template's 824-point shape with its 185.4-point corners.
    static func squircle(_ rect: NSRect, radius: CGFloat = 185.4) -> NSBezierPath {
        let reach = min(radius * 1.528665, rect.width / 2, rect.height / 2)
        let exponent = log(0.5) / log(1 - radius * (1 - 1 / 2.squareRoot()) / reach)
        let corners = [NSPoint(x: rect.maxX - reach, y: rect.maxY - reach), NSPoint(x: rect.minX + reach, y: rect.maxY - reach),
                       NSPoint(x: rect.minX + reach, y: rect.minY + reach), NSPoint(x: rect.maxX - reach, y: rect.minY + reach)]
        let path = NSBezierPath()
        for (index, centre) in corners.enumerated() {
            let start = CGFloat(index) * .pi / 2
            for step in 0...90 {
                let t = start + CGFloat(step) / 90 * .pi / 2
                let c = cos(t), s = sin(t)
                let point = NSPoint(x: centre.x + reach * copysign(pow(abs(c), 2 / exponent), c),
                                    y: centre.y + reach * copysign(pow(abs(s), 2 / exponent), s))
                path.isEmpty ? path.move(to: point) : path.line(to: point)
            }
        }
        path.close()
        return path
    }
}
