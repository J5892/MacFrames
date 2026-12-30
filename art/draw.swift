// Draws the pictures MacFrames is packed with: art/icon.png (the app's icon), headset/icon.png and the
// disk image's background. `art/draw.sh` runs it; "options FILE" draws the menu bar's candidates instead.
import AppKit

func png(_ w: Int, _ h: Int, scale: CGFloat = 1, to path: String, _ body: () -> Void) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: CGFloat(w) / scale, height: CGFloat(h) / scale)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current!.imageInterpolation = .high
    body()
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}
func rgb(_ hex: Int, _ a: CGFloat = 1) -> NSColor { NSColor(deviceRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a) }
func shadowed(_ y: CGFloat, _ blur: CGFloat, _ a: CGFloat, _ body: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let s = NSShadow(); s.shadowOffset = NSSize(width: 0, height: -y); s.shadowBlurRadius = blur; s.shadowColor = NSColor.black.withAlphaComponent(a); s.set()
    body()
    NSGraphicsContext.restoreGraphicsState()
}

/// The icon in a square of 1024, with the margins macOS's own icons have (or none, for the headset).
func icon(margin: CGFloat) {
    let t = NSAffineTransform(), k = (1024 - 2 * margin) / 824
    t.translateX(by: 512, yBy: 512); t.scale(by: k); t.translateX(by: -512, yBy: -512); t.concat()
    let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    if margin > 0 { shadowed(10, 24, 0.3) { rgb(0x17233F).setFill(); plate.fill() } }
    NSGradient(colors: [rgb(0x0E1730), rgb(0x1D3E86), rgb(0x3D7BF2)], atLocations: [0, 0.55, 1], colorSpace: .deviceRGB)!.draw(in: plate, angle: 90)
    NSGraphicsContext.saveGraphicsState()
    plate.addClip()
    // The side windows, turned towards you.
    for flip in [false, true] {
        let x = { (v: CGFloat) in flip ? 1024 - v : v }
        let side = Icon.shape([(x(172), 262), (x(318), 338), (x(318), 686), (x(172), 762)], round: 30)
        shadowed(12, 30, 0.35) { rgb(0x9DBDF8).setFill(); side.fill() }
        NSGradient(starting: rgb(0x7FA6F2), ending: rgb(0xC9DCFF))!.draw(in: side, angle: flip ? 180 : 0)
        NSGraphicsContext.saveGraphicsState()
        side.addClip()
        let bar = NSBezierPath()
        bar.move(to: NSPoint(x: x(172), y: 690)); bar.line(to: NSPoint(x: x(318), y: 626)); bar.line(to: NSPoint(x: x(318), y: 700)); bar.line(to: NSPoint(x: x(172), y: 780)); bar.close()
        rgb(0xF2F6FF).setFill(); bar.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
    let r = NSRect(x: 352, y: 296, width: 320, height: 432), front = NSBezierPath(roundedRect: r, xRadius: 42, yRadius: 42)
    shadowed(18, 44, 0.45) { NSColor.white.setFill(); front.fill() }
    NSGraphicsContext.saveGraphicsState()
    front.addClip()
    NSGradient(starting: rgb(0xDCE7FF), ending: rgb(0xFFFFFF))!.draw(in: r, angle: 90)
    rgb(0xE9EEF8).setFill(); NSRect(x: r.minX, y: r.maxY - 84, width: r.width, height: 84).fill()
    for (i, c) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() { rgb(c).setFill(); NSBezierPath(ovalIn: NSRect(x: r.minX + 34 + CGFloat(i) * 52, y: r.maxY - 59, width: 34, height: 34)).fill() }
    for (i, w) in [220, 160, 190].enumerated() as EnumeratedSequence<[CGFloat]> { rgb(0x3D7BF2, 0.28).setFill(); NSBezierPath(roundedRect: NSRect(x: r.minX + 40, y: r.maxY - 160 - CGFloat(i) * 62, width: w, height: 26), xRadius: 13, yRadius: 13).fill() }
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.restoreGraphicsState()
}

/// The disk image's window, 600 by 400: an arrow from the app (at 160, 190) to Applications (at 440, 190).
func background() {
    NSGradient(starting: rgb(0xE6ECF7), ending: rgb(0xFAFBFE))!.draw(in: NSRect(x: 0, y: 0, width: 600, height: 400), angle: 90)
    func text(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight, _ y: CGFloat, _ c: NSColor) {
        let a = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: c])
        a.draw(at: NSPoint(x: 300 - a.size().width / 2, y: y))
    }
    text("Drag MacFrames to Applications", 20, .semibold, 332, rgb(0x1B2540))
    text("Then open it there. Its icon is at the top right of your screen, in the menu bar.", 12, .regular, 78, rgb(0x5A6684))
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 262, y: 210)); arrow.line(to: NSPoint(x: 334, y: 210))
    arrow.move(to: NSPoint(x: 314, y: 230)); arrow.line(to: NSPoint(x: 336, y: 210)); arrow.line(to: NSPoint(x: 314, y: 190))
    arrow.lineWidth = 7; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
    rgb(0x3D7BF2).setStroke(); arrow.stroke()
}

/// The menu bar's candidates, large and as they are in a light and a dark menu bar.
func options(to path: String) {
    png(1500, 620, scale: 2, to: path) {
        rgb(0xFFFFFF).setFill(); NSRect(x: 0, y: 0, width: 750, height: 310).fill()
        for (i, kind) in Icon.Kind.allCases.enumerated() {
            let x = CGFloat(i) * 250
            func put(_ size: CGFloat, _ at: NSPoint, _ c: NSColor, _ busy: Bool) {
                NSGraphicsContext.saveGraphicsState()
                let t = NSAffineTransform(); t.translateX(by: at.x, yBy: at.y); t.scale(by: size / 18); t.concat()
                c.set(); Icon.draw(kind, busy: busy)
                NSGraphicsContext.restoreGraphicsState()
            }
            let name = NSAttributedString(string: ["1  Windows around you", "2  Headset with window buttons", "3  Window in a frame"][i], attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: rgb(0x1B2540)])
            name.draw(at: NSPoint(x: x + 125 - name.size().width / 2, y: 276))
            put(84, NSPoint(x: x + 30, y: 160), rgb(0x1B2540), false); put(84, NSPoint(x: x + 136, y: 160), rgb(0x1B2540), true)
            for (j, s) in ["idle", "in use"].enumerated() { let a = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: rgb(0x5A6684)]); a.draw(at: NSPoint(x: x + 72 + CGFloat(j) * 106 - a.size().width / 2, y: 136)) }
            for (j, (back, fore)) in [(0xE9ECF2, 0x000000), (0x23262E, 0xFFFFFF)].enumerated() {
                let y = 84 - CGFloat(j) * 44
                rgb(back).setFill(); NSBezierPath(roundedRect: NSRect(x: x + 25, y: y, width: 200, height: 28), xRadius: 6, yRadius: 6).fill()
                put(18, NSPoint(x: x + 60, y: y + 5), rgb(fore), false); put(18, NSPoint(x: x + 100, y: y + 5), rgb(fore), true)
                NSAttributedString(string: "4:41 PM", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: rgb(fore)]).draw(at: NSPoint(x: x + 145, y: y + 6))
            }
        }
    }
}

@main enum Draw {
    static func main() {
        let a = CommandLine.arguments
        if a.count == 3, a[1] == "options" { return options(to: a[2]) }
        png(1024, 1024, to: "art/icon.png") { icon(margin: 100) }
        png(256, 256, scale: 0.25, to: "headset/icon.png") { icon(margin: 8) }
        png(600, 400, to: "art/background.png") { background() }
        png(1200, 800, scale: 2, to: "art/background@2x.png") { background() }
    }
}
