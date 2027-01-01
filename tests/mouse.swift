// mouse: a mouse for tests/real.js, on stdin: "to X Y" (there in small steps), "by DX DY", "click"; it says where the pointer is after each.
import AppKit
let source = CGEventSource(stateID: .hidSystemState)
source?.localEventsSuppressionInterval = 0
func at() -> CGPoint { CGEvent(source: nil)!.location }
func step(_ dx: Double, _ dy: Double) {
    let p = at()
    let e = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: p.x + dx, y: p.y + dy), mouseButton: .left)!
    e.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx.rounded(.awayFromZero))); e.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy.rounded(.awayFromZero)))
    e.post(tap: .cghidEventTap); usleep(12_000)
}
while let line = readLine() {
    let w = line.split(separator: " ").map(String.init)
    switch w[0] {
    case "by": let n = max(1, Int(max(abs(Double(w[1])!), abs(Double(w[2])!)) / 6)); for _ in 0..<n { step(Double(w[1])! / Double(n), Double(w[2])! / Double(n)) }
    case "to": let p = at(), dx = Double(w[1])! - p.x, dy = Double(w[2])! - p.y, n = max(1, Int(hypot(dx, dy) / 40)); for _ in 0..<n { step(dx / Double(n), dy / Double(n)) }
    case "click": for t in [CGEventType.leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: source, mouseType: t, mouseCursorPosition: at(), mouseButton: .left)!.post(tap: .cghidEventTap); usleep(60_000) }
    default: break
    }
    usleep(40_000); let p = at()
    let menus = (CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []).filter { $0[kCGWindowLayer as String] as? Int == 101 }.map { b in let r = b[kCGWindowBounds as String] as! [String: Double]; return [r["X"]!, r["Y"]!, r["Width"]!, r["Height"]!] }
    print(String(data: try! JSONSerialization.data(withJSONObject: ["x": Double(p.x), "y": Double(p.y), "menus": menus]), encoding: .utf8)!); fflush(stdout)
}
