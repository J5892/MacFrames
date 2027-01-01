// KWin Window Stream's wire format (github.com/utrack/kwin-window-stream, MIT), which Frametop's
// ft-stream speaks: a type byte, a big-endian UInt32 length, then the payload.
//   J  JSON          V  one HEVC Annex-B access unit          C  a UTF-8 command from the headset
// Our own addition, for the headset app's grid (op "grid", which Frametop never asks for):
//   P  a picture: a byte with the length of its name, the name (a window's id, or "icon:" and the
//      app's name), then a JPEG or a PNG
import CoreGraphics
import Foundation

enum Wire {
    static let port: UInt16 = 14501      // Frametop's, with Sunshine's pairing
    static let ownPort: UInt16 = 14502   // the headset app's, with this app's own
    static let maxControl = 4096         // what a client may send in one message
    static let maxVideo = 4 << 20        // what ft-stream takes in one V
    static let maxJSON = 1 << 20

    static func packet(_ type: Character, _ payload: Data) -> Data {
        var out = Data(capacity: payload.count + 5)
        out.append(type.asciiValue!)
        withUnsafeBytes(of: UInt32(payload.count).bigEndian) { out.append(contentsOf: $0) }
        out.append(payload)
        return out
    }

    static func json(_ object: [String: Any]) -> Data {
        packet("J", (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8))
    }

    /// `scale`, or less, so that a window of that size fits the screen the headset draws it on. What sticks out of
    /// that one the laser can't reach. (Taken from the window's full pixels, so on a Retina display it's as sharp.)
    static func fitting(_ size: CGSize, scale: Double, screen: CGSize?) -> Double {
        guard let screen, size.width > 0, size.height > 0 else { return scale }
        // A little less than all of it. gamescope (3.16.30) takes a window that's exactly as high or as wide as its screen
        // for one that fills it: the panel then has the window's shape, but a laser in it is still moved by the edges it
        // would have had, so the pointer is that far to the left of it, or above.
        return min(scale, (screen.width - 4) / size.width, (screen.height - 4) / size.height)
    }

    /// The stream's size for a window: its size in points times `scale`, even (4:2:0) and within
    /// what ft-stream shows (64 to 8192).
    static func streamSize(_ size: CGSize, scale: Double) -> (width: Int, height: Int) {
        var w = max(1, size.width * scale), h = max(1, size.height * scale)
        let fit = min(1, 8192 / max(w, h))
        w *= fit; h *= fit
        return (max(64, Int(w) / 2 * 2), max(64, Int(h) / 2 * 2))
    }

    /// The part of a window of that size that its stream shows, from the top left, in points: all but
    /// what's left of a pixel pair. So a picture's pixels are the window's own, and nothing is scaled
    /// by a hair, which blurs text and comes out a little differently for each way of capturing.
    static func shown(_ size: CGSize, scale: Double) -> CGSize {
        let w = max(1, size.width * scale), h = max(1, size.height * scale)
        let each = scale * min(1, 8192 / max(w, h)), stream = streamSize(size, scale: scale)
        return CGSize(width: min(size.width, Double(stream.width) / each), height: min(size.height, Double(stream.height) / each))
    }

    /// Where a point of the picture is on the Mac's desktop. Kept inside the window, so a click on
    /// the panel's edge can't land on what's beside it.
    static func desktopPoint(x: Double, y: Double, video: (width: Int, height: Int), frame: CGRect, scale: Double) -> CGPoint? {
        guard x.isFinite, y.isFinite, video.width > 0, video.height > 0, frame.width > 1, frame.height > 1 else { return nil }
        let u = min(max(x / Double(video.width), 0), 1), v = min(max(y / Double(video.height), 0), 1), part = shown(frame.size, scale: scale)
        return CGPoint(x: frame.minX + min(u * part.width, frame.width - 1),
                       y: frame.minY + min(v * part.height, frame.height - 1))
    }
}

struct WireError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

func log(_ text: String) {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    print("\(f.string(from: Date())) \(text)")
    fflush(stdout)
}

/// Once the log has grown big, it starts over, and the one before is kept.
func trimLog() {
    guard let file = logFile, let size = (try? FileManager.default.attributesOfItem(atPath: file))?[.size] as? Int, size > 5 << 20 else { return }
    rename(file, file + ".old")
    freopen(file, "a", stdout)
}
var logFile: String?

func now() -> Double { ProcessInfo.processInfo.systemUptime }
