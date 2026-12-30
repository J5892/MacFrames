// The app's sign, drawn in code: in the menu bar (black on clear, macOS colours it) and in art/draw.swift.
import AppKit

enum Icon {
    /// Shapes for a square of 18, from its bottom left. `busy` is while windows are in the headset.
    enum Kind: String, CaseIterable { case around, visor, corners }

    static func menuBar(_ kind: Kind = .visor, busy: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            draw(kind, busy: busy)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "MacFrames"
        return image
    }

    static func draw(_ kind: Kind, busy: Bool) {
        switch kind {
        case .around: around(busy)
        case .visor: visor(busy)
        case .corners: corners(busy)
        }
    }

    static func shape(_ points: [(CGFloat, CGFloat)], round: CGFloat) -> NSBezierPath {
        let p = NSBezierPath(), n = points.count
        let at = points.map { NSPoint(x: $0.0, y: $0.1) }
        p.move(to: NSPoint(x: (at[n - 1].x + at[0].x) / 2, y: (at[n - 1].y + at[0].y) / 2))
        for i in 0..<n { p.appendArc(from: at[i], to: at[(i + 1) % n], radius: round) }
        p.close()
        return p
    }

    /// A window, and one to each side turned towards you.
    private static func around(_ busy: Bool) {
        for flip in [false, true] {
            let x = { (v: CGFloat) in flip ? 18 - v : v }
            let side = shape([(x(0.75), 2.9), (x(3.35), 4.7), (x(3.35), 13.3), (x(0.75), 15.1)], round: 0.7)
            side.lineWidth = 1.2
            if busy { side.fill() }
            side.stroke()
        }
        window(NSRect(x: 5.55, y: 4.05, width: 6.9, height: 9.9), round: 1.5, bar: 2.6, busy)
    }

    private static func window(_ r: NSRect, round: CGFloat, bar: CGFloat, _ busy: Bool) {
        let frame = NSBezierPath(roundedRect: r, xRadius: round, yRadius: round)
        frame.lineWidth = 1.2
        NSGraphicsContext.saveGraphicsState()
        frame.addClip()
        NSRect(x: r.minX, y: r.maxY - bar, width: r.width, height: bar).fill()
        if busy { NSRect(x: r.minX, y: r.minY, width: r.width, height: r.height - bar - 1).fill() }
        NSGraphicsContext.restoreGraphicsState()
        frame.stroke()
    }

    /// A headset from the front, with a window's three buttons.
    private static func visor(_ busy: Bool) {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 4.5, y: 14))
        p.line(to: NSPoint(x: 13.5, y: 14))
        p.curve(to: NSPoint(x: 17.2, y: 10.2), controlPoint1: NSPoint(x: 16, y: 14), controlPoint2: NSPoint(x: 17.2, y: 12.6))
        p.line(to: NSPoint(x: 17.2, y: 7.6))
        p.curve(to: NSPoint(x: 13.6, y: 4), controlPoint1: NSPoint(x: 17.2, y: 5.4), controlPoint2: NSPoint(x: 15.8, y: 4))
        p.curve(to: NSPoint(x: 9, y: 6.2), controlPoint1: NSPoint(x: 11.2, y: 4), controlPoint2: NSPoint(x: 10.9, y: 6.2))
        p.curve(to: NSPoint(x: 4.4, y: 4), controlPoint1: NSPoint(x: 7.1, y: 6.2), controlPoint2: NSPoint(x: 6.8, y: 4))
        p.curve(to: NSPoint(x: 0.8, y: 7.6), controlPoint1: NSPoint(x: 2.2, y: 4), controlPoint2: NSPoint(x: 0.8, y: 5.4))
        p.line(to: NSPoint(x: 0.8, y: 10.2))
        p.curve(to: NSPoint(x: 4.5, y: 14), controlPoint1: NSPoint(x: 0.8, y: 12.6), controlPoint2: NSPoint(x: 2, y: 14))
        p.close()
        p.lineWidth = 1.3
        let dots = NSBezierPath()
        for x in [4.9, 7.6, 10.3] as [CGFloat] { dots.appendOval(in: NSRect(x: x - 0.9, y: 9.6, width: 1.8, height: 1.8)) }
        if busy { p.append(dots); p.windingRule = .evenOdd; p.fill() } else { dots.fill() }
        if !busy { p.stroke() }
    }

    /// A window in the corners of a frame.
    private static func corners(_ busy: Bool) {
        let p = NSBezierPath()
        for (sx, sy) in [(1, 1), (1, -1), (-1, 1), (-1, -1)] as [(CGFloat, CGFloat)] {
            let at = { (x: CGFloat, y: CGFloat) in NSPoint(x: 9 + sx * x, y: 9 + sy * y) }
            p.move(to: at(8, 4)); p.line(to: at(8, 5.6))
            p.curve(to: at(6.4, 7.2), controlPoint1: at(8, 6.6), controlPoint2: at(7.4, 7.2))
            p.line(to: at(4.6, 7.2))
        }
        p.lineWidth = 1.3; p.lineCapStyle = .round
        p.stroke()
        window(NSRect(x: 4.4, y: 5.2, width: 9.2, height: 7.6), round: 1.4, bar: 2.4, busy)
    }
}
