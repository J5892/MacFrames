// Where the headset's panels are in the room, as seen from the head: which one is next to which, and which
// one the eyes are on. Only geometry, so tests/room.swift can try it.
import Foundation
import simd

struct Panel: Equatable {
    /// The bottom left corner of the window's picture, its bottom and left edges, and the head, in meters.
    var corner, right, up, head: SIMD3<Double>

    init(corner: SIMD3<Double>, right: SIMD3<Double>, up: SIMD3<Double>, head: SIMD3<Double>) { self.corner = corner; self.right = right; self.up = up; self.head = head }
    init?(_ n: [Double]) {
        guard n.count == 12, n.allSatisfy({ $0.isFinite && abs($0) < 100 }) else { return nil }
        self.init(corner: [n[0], n[1], n[2]], right: [n[3], n[4], n[5]], up: [n[6], n[7], n[8]], head: [n[9], n[10], n[11]])
        guard length(right) > 0.01, length(up) > 0.01 else { return nil }
    }

    /// A point of the picture: 0 to 1 from its left, and from its bottom.
    func at(_ u: Double, _ v: Double) -> SIMD3<Double> { corner + right * u + up * v }

    /// Where a line of sight meets the picture's plane.
    func hit(from eye: SIMD3<Double>, along way: SIMD3<Double>) -> (u: Double, v: Double, far: Double)? {
        let normal = cross(right, up), k = dot(normal, way)
        guard abs(k) > 1e-9 else { return nil }
        let far = dot(normal, corner - eye) / k
        guard far > 0 else { return nil }
        let p = eye + way * far - corner
        return (dot(p, right) / dot(right, right), dot(p, up) / dot(up, up), far)
    }
}

enum Panels {
    enum Edge { case left, right, top, bottom }

    /// The pointer left `from` at (u, v) through that edge: the panel it comes to, and where in it. That's the
    /// nearest one straight on as the head sees it, up to `gap` away, or a little to the side, up to `miss`. All in
    /// angles, so panels that look side by side are, however far away or turned each is.
    static func next<ID: Hashable>(from id: ID, _ u: Double, _ v: Double, through edge: Edge, in panels: [ID: Panel],
                                   gap most: Double = 50, miss: Double = 8) -> (id: ID, u: Double, v: Double)? {
        guard let from = panels[id] else { return nil }
        let head = from.head, ahead = normalize(from.at(u, v) - head)
        let out: SIMD3<Double> = switch edge { case .right: from.right; case .left: -from.right; case .top: from.up; case .bottom: -from.up }
        let way = out - ahead * dot(out, ahead)
        guard length(way) > 1e-6 else { return nil }
        let e1 = normalize(way), e2 = cross(ahead, e1)
        // On a plane in front of the head, with the way out as its x axis. Straight edges stay straight there.
        func flat(_ p: SIMD3<Double>) -> SIMD2<Double>? {
            let d = normalize(p - head), k = dot(d, ahead)
            return k > 0.05 ? [dot(d, e1) / k, dot(d, e2) / k] : nil
        }
        var best: (cost: Double, id: ID, x: Double, y: Double)?
        for (other, panel) in panels where other != id {
            let c = [flat(panel.at(0, 0)), flat(panel.at(1, 0)), flat(panel.at(1, 1)), flat(panel.at(0, 1))].compactMap { $0 }
            guard c.count == 4 else { continue }
            // Where the way out crosses its outline.
            var hits: [Double] = []
            for i in 0..<4 {
                let a = c[i], b = c[(i + 1) % 4]
                if (a.y > 0) != (b.y > 0) { hits.append(a.x + (b.x - a.x) * (0 - a.y) / (b.y - a.y)) }
            }
            let x: Double, y: Double, off: Double
            if let first = hits.min(), let last = hits.max(), last > 0 {
                x = max(0, first); y = 0; off = 0   // (0: it lies over the edge already)
            } else {
                let front = c.filter { $0.x > 0 }
                guard let near = front.min(by: { abs($0.y) < abs($1.y) }) else { continue }
                x = near.x; y = near.y; off = abs(near.y)
            }
            let g = atan(x) * 180 / .pi, m = atan(off) * 180 / .pi, cost = g + 2 * m
            guard g <= most, m <= miss else { continue }
            if best == nil || cost < best!.cost { best = (cost, other, x, y) }
        }
        guard let best, let panel = panels[best.id] else { return nil }
        guard let h = panel.hit(from: head, along: normalize(ahead + e1 * (best.x + 1e-4) + e2 * best.y)) else { return nil }
        return (best.id, min(max(h.u, 0), 1), min(max(h.v, 0), 1))
    }

    /// The panel a line of sight is on: the nearest, if they overlap. `inset`: how far inside its edges, as a part of it.
    static func seen<ID: Hashable>(from eye: SIMD3<Double>, along way: SIMD3<Double>, in panels: [ID: Panel], inset: Double = 0) -> (id: ID, u: Double, v: Double)? {
        panels.compactMap { id, p in p.hit(from: eye, along: way).map { (id, $0) } }
            .filter { (inset...1 - inset).contains($0.1.u) && (inset...1 - inset).contains($0.1.v) }
            .min { $0.1.far < $1.1.far }.map { ($0.0, $0.1.u, $0.1.v) }
    }
}

/// Which panel the eyes rest on. A look has to last, and to move over to another panel it has to be well inside
/// that one: the eyes jump about, and the headset is off by a few degrees.
struct Gaze<ID: Hashable> {
    private(set) var on: (id: ID, u: Double, v: Double, since: Double)?
    private var last = 0.0

    mutating func look(from eye: SIMD3<Double>, along way: SIMD3<Double>, in panels: [ID: Panel], at t: Double) {
        defer { last = t }
        if t - last > 0.3 { on = nil }   // (nothing came for a while)
        if let now = on, let h = panels[now.id]?.hit(from: eye, along: way), (-0.06...1.06).contains(h.u), (-0.06...1.06).contains(h.v),
           Panels.seen(from: eye, along: way, in: panels).map({ $0.id == now.id }) ?? true {
            on = (now.id, now.u + (h.u - now.u) * 0.3, now.v + (h.v - now.v) * 0.3, now.since)
        } else if let new = Panels.seen(from: eye, along: way, in: panels, inset: 0.05) {
            if new.id != on?.id { on = (new.id, new.u, new.v, t) }
        } else { on = nil }
    }
    mutating func stop() { on = nil }

    /// The panel looked at for that long by now.
    func rests(_ t: Double, for time: Double = 0.15) -> (id: ID, u: Double, v: Double)? {
        guard let on, t - last < 0.25, t - on.since >= time else { return nil }
        return (on.id, on.u, on.v)
    }
}
