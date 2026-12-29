// HEVC in hardware, one frame in and one out: no reordering, a keyframe only when asked for.
import CoreMedia
import Foundation
import VideoToolbox

final class Encoder {
    let width, height: Int
    private var session: VTCompressionSession?
    private var pts = 0.0, last = 0.0
    private let interval: Double
    private(set) var pending = 0          // on `queue`
    private let queue: DispatchQueue
    private let onFrame: (Data, Double) -> Void
    private let onDone: () -> Void
    private(set) var bitrate: Int

    /// onFrame (an Annex-B access unit, when its picture was captured) and onDone (a frame came out or was
    /// dropped) run on `queue`. `bitrate` is in bits a second.
    init(width: Int, height: Int, fps: Int, bitrate: Int, queue: DispatchQueue,
         onFrame: @escaping (Data, Double) -> Void, onDone: @escaping () -> Void) throws {
        self.width = width; self.height = height; self.queue = queue; self.bitrate = bitrate
        interval = 1 / Double(fps)
        self.onFrame = onFrame; self.onDone = onDone
        var made: VTCompressionSession?
        for lowLatency in [true, false] {  // (low-latency rate control isn't there for HEVC on every Mac)
            var spec: [CFString: Any] = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true]
            if lowLatency { spec[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] = true }
            let status = VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
                codecType: kCMVideoCodecType_HEVC, encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil,
                compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &made)
            if status == noErr, let made {
                log("encoder: \(width)x\(height) HEVC, \(bitrate / 1000) kbit/s\(lowLatency ? ", low latency" : "")")
                VTSessionSetProperty(made, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
                break
            }
            made = nil
        }
        guard let made else { throw WireError("this Mac has no HEVC encoder for \(width)x\(height)") }
        session = made
        let properties: [(CFString, CFTypeRef)] = [
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_HEVC_Main_AutoLevel),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
            (kVTCompressionPropertyKey_ExpectedFrameRate, fps as CFNumber),
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, 1_000_000 as CFNumber),
            (kVTCompressionPropertyKey_AverageBitRate, bitrate as CFNumber),
            (kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2),
            (kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
        ]
        for (key, value) in properties { VTSessionSetProperty(made, key: key, value: value) }
        VTCompressionSessionPrepareToEncodeFrames(made)
    }

    deinit { close() }

    func close() {
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
    }

    func setBitrate(_ bits: Int) {
        guard let session, bits != bitrate else { return }
        bitrate = bits
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bits as CFNumber)
    }

    func encode(_ image: CVPixelBuffer, from captured: Double, keyframe: Bool = false) {
        guard let session else { return }
        // The real time between frames sets a frame's share of the bitrate, but at most two frames'
        // worth: after a pause one frame would get the whole pause's.
        pts += min(max(now() - last, interval / 2), interval * 2)
        last = now()
        let options = keyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        pending += 1
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: image, presentationTimeStamp: CMTime(seconds: pts, preferredTimescale: 90000),
            duration: .invalid, frameProperties: options, infoFlagsOut: nil) { [weak self] status, flags, sample in
            let out = status == noErr && !flags.contains(.frameDropped) ? sample.flatMap(Encoder.annexB) : nil
            self?.queue.async {
                guard let self else { return }
                self.pending -= 1
                if let out { self.onFrame(out, captured) }
                self.onDone()
            }
        }
        if status != noErr {
            pending -= 1
            log("encoder: a frame failed (\(status))")
        }
    }

    /// VideoToolbox's length-prefixed NAL units as Annex B, with the parameter sets before a keyframe.
    static func annexB(_ sample: CMSampleBuffer) -> Data? {
        guard let block = CMSampleBufferGetDataBuffer(sample), let format = CMSampleBufferGetFormatDescription(sample) else { return nil }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let key = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        let start: [UInt8] = [0, 0, 0, 1]
        var out = Data(), lengthSize: Int32 = 4, sets = 0
        CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil,
            parameterSetSizeOut: nil, parameterSetCountOut: &sets, nalUnitHeaderLengthOut: &lengthSize)
        if key {
            for i in 0..<sets {
                var pointer: UnsafePointer<UInt8>?, size = 0
                guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: &pointer,
                    parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let pointer else { return nil }
                out.append(contentsOf: start)
                out.append(pointer, count: size)
            }
        }
        let total = CMBlockBufferGetDataLength(block)
        var bytes = [UInt8](repeating: 0, count: total)
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: total, destination: &bytes) == noErr else { return nil }
        var at = 0
        let prefix = Int(lengthSize)
        while at + prefix <= total {
            let size = bytes[at..<at + prefix].reduce(0) { $0 << 8 | Int($1) }
            at += prefix
            guard size > 0, at + size <= total else { return nil }
            out.append(contentsOf: start)
            out.append(contentsOf: bytes[at..<at + size])
            at += size
        }
        return out.isEmpty ? nil : out
    }
}
