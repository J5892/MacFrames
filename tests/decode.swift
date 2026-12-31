// decode FILE.hevc OUT.png: decodes an Annex-B HEVC file, prints how many pictures and their size,
// and writes the last one. With a third argument it also prints, for each picture, how many in a thousand of
// its pixels differ clearly from the first's: all but the edges and the bottom 40 rows, then the edges. With "parts" and
// a JSON list of [x, y, width, height], instead: each one's middle color in the last picture, and how many in a million
// of the pixels outside them aren't black. OUT "-" writes nothing.
import AppKit
import VideoToolbox

let data = [UInt8](FileManager.default.contents(atPath: CommandLine.arguments[1])!)
var starts: [Int] = [], i = 0
while i + 4 <= data.count { if data[i] == 0, data[i+1] == 0, data[i+2] == 0, data[i+3] == 1 { starts.append(i); i += 4 } else { i += 1 } }
let units = starts.enumerated().map { n, s in Array(data[(s + 4)..<(n + 1 < starts.count ? starts[n + 1] : data.count)]) }
func type(_ u: [UInt8]) -> Int { Int(u[0] >> 1) & 63 }
var sets: [[UInt8]] = [], format: CMFormatDescription?, session: VTDecompressionSession?, count = 0, failed = 0, last: CVPixelBuffer?
var first: [UInt8] = []
func compare(_ image: CVPixelBuffer) {
    CVPixelBufferLockBaseAddress(image, .readOnly); defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
    let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image), row = CVPixelBufferGetBytesPerRow(image)
    let p = CVPixelBufferGetBaseAddress(image)!.assumingMemoryBound(to: UInt8.self)
    var green = [UInt8](repeating: 0, count: w * h)
    for y in 0..<h { for x in 0..<w { green[y * w + x] = p[y * row + x * 4 + 1] } }
    if first.isEmpty { first = green }
    var inside = 0, edge = 0, n = 0, m = 0
    for y in 0..<h - 40 { for x in 0..<w {
        let off = abs(Int(green[y * w + x]) - Int(first[y * w + x])) > 8 ? 1 : 0
        if x < 2 || x >= w - 2 || y < 2 { edge += off; m += 1 } else { inside += off; n += 1 }
    } }
    print("picture", count, inside * 1000 / n, edge * 1000 / m)
}
for u in units {
    if (32...34).contains(type(u)) {
        if type(u) == 32 { sets = [] }
        sets.append(u)
        if sets.count == 3 {
            let ptrs = sets.map { s in let p = UnsafeMutablePointer<UInt8>.allocate(capacity: s.count); p.initialize(from: s, count: s.count); return UnsafePointer(p) }
            CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: 3, parameterSetPointers: ptrs,
                parameterSetSizes: sets.map(\.count), nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &format)
            session = nil
            VTDecompressionSessionCreate(allocator: nil, formatDescription: format!, decoderSpecification: nil,
                imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary, outputCallback: nil, decompressionSessionOut: &session)
        }
        continue
    }
    guard type(u) < 32, let format, let session else { continue }
    var bytes = withUnsafeBytes(of: UInt32(u.count).bigEndian) { Array($0) } + u
    var block: CMBlockBuffer?, sample: CMSampleBuffer?, size = bytes.count
    CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: size, flags: 0, blockBufferOut: &block)
    CMBlockBufferReplaceDataBytes(with: &bytes, blockBuffer: block!, offsetIntoDestination: 0, dataLength: size)
    CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
    let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample!, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
        if status == noErr, let image { count += 1; last = image; if CommandLine.arguments.count == 4 { compare(image) } } else { failed += 1 }
    }
    if status != noErr { failed += 1 }
}
guard let last else { print("nothing decoded, \(failed) failed"); exit(1) }
print("decoded \(count), failed \(failed), \(CVPixelBufferGetWidth(last))x\(CVPixelBufferGetHeight(last))")
if CommandLine.arguments.count > 4, let parts = try JSONSerialization.jsonObject(with: Data(CommandLine.arguments[4].utf8)) as? [[Int]] {
    CVPixelBufferLockBaseAddress(last, .readOnly)
    let w = CVPixelBufferGetWidth(last), h = CVPixelBufferGetHeight(last), row = CVPixelBufferGetBytesPerRow(last), p = CVPixelBufferGetBaseAddress(last)!.assumingMemoryBound(to: UInt8.self)
    for r in parts { let q = p + (r[1] + r[3] / 2) * row + (r[0] + r[2] / 2) * 4; print("part", q[2], q[1], q[0]) }
    var lit = 0, all = 0
    for y in 0..<h { for x in 0..<w where !parts.contains(where: { x >= $0[0] - 24 && x < $0[0] + $0[2] + 24 && y >= $0[1] - 12 && y < $0[1] + $0[3] + 24 }) { let q = p + y * row + x * 4; all += 1; if max(q[0], q[1], q[2]) > 24 { lit += 1 } } }
    print("outside", lit * 1_000_000 / max(1, all))
}
if CommandLine.arguments[2] == "-" { exit(0) }
let rep = NSBitmapImageRep(ciImage: CIImage(cvPixelBuffer: last))
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
