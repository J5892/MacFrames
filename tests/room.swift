// The geometry of Sources/Panels.swift, with made-up panels: swiftc Sources/Panels.swift tests/room.swift (build.sh does).
import Foundation
import simd

@main enum Test {
    static let head: SIMD3<Double> = [0, 1.2, 0]
    static var bad = 0
    static func check(_ name: String, _ ok: Bool, _ more: String = "") { print(ok ? "ok   " : "FAIL ", name, more); if !ok { bad += 1 } }
    /// A panel that faces the head, its middle at those angles (degrees to the right, and up) and that far away.
    static func panel(_ yaw: Double, _ pitch: Double, _ far: Double = 1.36, width: Double = 0.985, height: Double = 0.554, turned: Double = 0) -> Panel {
        let y = yaw * .pi / 180, p = pitch * .pi / 180, forward: SIMD3<Double> = [sin(y) * cos(p), sin(p), -cos(y) * cos(p)]
        var right = normalize(cross(forward, [0, 1, 0]))
        let up = normalize(cross(right, forward)), t = turned * .pi / 180
        right = right * cos(t) + forward * sin(t)
        return Panel(corner: head + forward * far - right * width / 2 - up * height / 2, right: right * width, up: up * height, head: head)
    }
    static func main() {
        let all = ["A": panel(-22, 0), "B": panel(22, 0), "C": panel(-22, 24, 1.8, width: 0.7, height: 0.394), "hand": panel(20, -35, 0.45, width: 0.3, height: 0.17, turned: 25)]
        func go(_ from: String, _ u: Double, _ v: Double, _ e: Panels.Edge, _ to: String?, _ name: String) {
            let r = Panels.next(from: from, u, v, through: e, in: all)
            check(name, r?.id == to, r.map { String(format: "%@ at %.2f, %.2f", $0.id, $0.u, $0.v) } ?? "nowhere")
        }
        go("A", 1, 0.5, .right, "B", "right of A is B"); go("B", 0, 0.5, .left, "A", "left of B is A")
        go("A", 0.5, 1, .top, "C", "above A is C"); go("C", 0.5, 0, .bottom, "A", "below C is A")
        go("B", 0.5, 0, .bottom, "hand", "below B is the one on the hand"); go("hand", 0.5, 1, .top, "B", "and back")
        go("A", 0, 0.5, .left, nil, "nothing is left of A"); go("B", 1, 0.5, .right, nil, "nothing is right of B"); go("C", 0.5, 1, .top, nil, "nothing is above C")
        let into = Panels.next(from: "A", 1, 0.8, through: .right, in: all)!
        check("it comes in at the near edge and the same height", into.u < 0.02 && abs(into.v - 0.8) < 0.05, String(format: "%.3f, %.3f", into.u, into.v))
        var worst = 0.0
        for i in 1..<20 { let v = Double(i) / 20; if let o = Panels.next(from: "A", 1, v, through: .right, in: all), let b = Panels.next(from: o.id, 0, o.v, through: .left, in: all) { worst = max(worst, abs(b.v - v)) } else { worst = 9 } }
        check("there and back again comes home", worst < 0.05, String(format: "off by %.3f at most", worst))
        // A real layout, measured in the headset: three panels, one of them near and small.
        let one = ["one": all["A"]!]; check("a panel alone leads nowhere", Panels.next(from: "one", 1, 0.5, through: .right, in: one) == nil)
        check("a panel that's gone leads nowhere", Panels.next(from: "gone", 1, 0.5, through: .right, in: all) == nil)
        // The eyes
        func to(_ id: String, _ u: Double, _ v: Double) -> SIMD3<Double> { normalize(all[id]!.at(u, v) - head) }
        var g = Gaze<String>(), t = 10.0
        func look(_ way: SIMD3<Double>, _ time: Double) { let end = t + time; while t < end { g.look(from: head, along: way, in: all, at: t); t += 1.0 / 30 } }
        look(to("A", 0.3, 0.6), 0.1); check("a glance isn't a look", g.rests(t) == nil)
        look(to("A", 0.3, 0.6), 0.2); let r = g.rests(t); check("a look is", r?.id == "A" && abs(r!.u - 0.3) < 0.02 && abs(r!.v - 0.6) < 0.02)
        look(to("A", 1.04, 0.5), 0.5); check("just past the edge is still that panel", g.rests(t)?.id == "A")
        look(to("B", 0.02, 0.5), 0.5); check("the very edge of another isn't it yet", g.rests(t)?.id != "B")
        look(to("B", 0.5, 0.5), 0.3); check("well inside it is", g.rests(t)?.id == "B")
        look([0, 0, 1], 0.1); check("looking away ends it", g.rests(t) == nil)
        look(to("B", 0.5, 0.5), 0.3); t += 1; check("and so does silence", g.rests(t) == nil)
        look(to("hand", 0.5, 0.5), 0.3); check("the one in front counts where two overlap", g.rests(t)?.id == "hand")
        check("bad numbers are no panel", Panel([1, 2]) == nil && Panel(Array(repeating: .nan, count: 12)) == nil && Panel(Array(repeating: 0, count: 12)) == nil)
        exit(bad == 0 ? 0 : 1)
    }
}
