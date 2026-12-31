// layout VOLUME < ALIAS: how the disk image's window looks in Finder. Finder keeps that in the volume's .DS_Store;
// this writes one, with nothing on screen and no permission to steer Finder. (The format: a file of
// blocks, one of them a B-tree's only leaf, all big-endian.)
// ALIAS is art/alias.c's, to the background.
import AppKit

func be(_ v: UInt32) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }
func plist(_ d: [String: Any]) -> Data { try! PropertyListSerialization.data(fromPropertyList: d, format: .binary, options: 0) }

struct Record { let name: String, id: String, type: String, data: Data }
func blob(_ name: String, _ id: String, _ data: Data) -> Record { Record(name: name, id: id, type: "blob", data: be(UInt32(data.count)) + data) }
func place(_ name: String, _ x: UInt32, _ y: UInt32) -> Record { blob(name, "Iloc", be(x) + be(y) + be(0xFFFF_FFFF) + be(0xFFFF_0000)) }

/// A bookmark has the ids of the disks its file is on, one of them this Mac's own. On any other Mac they fit
/// nothing anyway, so they become zeros.
func unnamed(_ bookmark: Data) -> Data {
    var data = bookmark
    let id = #/[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}/#
    for found in String(decoding: data.map { $0 < 128 ? $0 : 0 }, as: UTF8.self).matches(of: id) {
        while let at = data.range(of: Data(found.output.utf8)) { data.replaceSubrange(at, with: Data("00000000-0000-0000-0000-000000000000".utf8)) }
    }
    return data
}

@main enum Layout {
    static func main() {
        let volume = CommandLine.arguments[1], picture = volume + "/.background/background.tiff"
        let records = [
            blob(".", "bwsp", plist(["WindowBounds": "{{300, 240}, {600, 428}}", "ShowStatusBar": false, "ShowToolbar": false, "ShowTabView": false, "ShowPathbar": false, "ShowSidebar": false, "ContainerShowSidebar": false, "SidebarWidth": 0])),
            blob(".", "icvp", plist(["viewOptionsVersion": 1, "backgroundType": 2, "backgroundImageAlias": FileHandle.standardInput.readDataToEndOfFile(), "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0,
                                     "arrangeBy": "none", "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0, "iconSize": 112.0, "textSize": 13.0, "labelOnBottom": true, "showIconPreview": true, "showItemInfo": false,
                                     "scrollPositionX": 0.0, "scrollPositionY": 0.0])),
            blob(".", "pBBk", unnamed(try! URL(fileURLWithPath: picture).bookmarkData())),
            Record(name: ".", id: "vSrn", type: "long", data: be(1)),
            place("Applications", 440, 190),
            place("MacFrames.app", 160, 190),
        ]
        var leaf = be(0) + be(UInt32(records.count))
        for r in records { leaf += be(UInt32(r.name.utf16.count)) + r.name.data(using: .utf16BigEndian)! + r.id.data(using: .ascii)! + r.type.data(using: .ascii)! + r.data }
        precondition(leaf.count <= 4096, "\(leaf.count) bytes don't fit")
        let tree = be(2) + be(0) + be(UInt32(records.count)) + be(1) + be(4096)
        // Blocks: 0 is this list of them, 1 the tree's head, 2 its leaf. An address is the place and the size's power of two.
        var book = be(3) + be(0) + be(2048 | 11) + be(32 | 5) + be(4096 | 12)
        book += Data(count: 253 * 4) + be(1) + Data([4]) + "DSDB".data(using: .ascii)! + be(1)
        for n in 0..<32 as Range<UInt32> { book += [6, 7, 8, 9, 10].contains(n) || (13...30).contains(n) ? be(1) + be(1 << n) : be(0) }   // (what's free)
        var file = be(1) + "Bud1".data(using: .ascii)! + be(2048) + be(2048) + be(2048) + Data(count: 16)
        func put(_ d: Data, at: Int) { file += Data(count: 4 + at - file.count) + d }
        put(tree, at: 32); put(book, at: 2048); put(leaf, at: 4096); put(Data(), at: 8192)
        try! file.write(to: URL(fileURLWithPath: volume + "/.DS_Store"))
    }
}
