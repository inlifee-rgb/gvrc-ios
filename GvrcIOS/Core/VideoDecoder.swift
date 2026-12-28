import Foundation
import AVFoundation
import CoreMedia
import VideoToolbox
import UIKit

/// NAL payloads stay in the original array until copied into the final CoreMedia block.
struct AvcPicture {
    let source: [UInt8]
    private(set) var ranges: [Range<Int>] = []
    private(set) var sps: [UInt8]?
    private(set) var pps: [UInt8]?
    private(set) var hasIDR = false
    private(set) var length = 0

    init?(_ bytes: [UInt8]) {
        guard !bytes.isEmpty, bytes.count <= 12 * 1024 * 1024 else { return nil }
        source = bytes
        var start = -1
        var zeros = 0
        var hasSlice = false
        for index in 0...bytes.count {
            let isEnd = index == bytes.count
            if !isEnd && bytes[index] == 0 { zeros += 1; continue }
            if isEnd || (bytes[index] == 1 && zeros >= 2) {
                let end = index - zeros
                if start >= 0 && end > start {
                    guard ranges.count < 2048 else { return nil }
                    let type = bytes[start] & 0x1f
                    if type == 7 || type == 8 {
                        guard end - start <= 65_535 else { return nil }
                        if type == 7 { sps = Array(bytes[start..<end]) }
                        else { pps = Array(bytes[start..<end]) }
                    }
                    if type == 5 { hasIDR = true }
                    if (1...5).contains(type) { hasSlice = true }
                    ranges.append(start..<end)
                    length += end - start + 4
                }
                start = index + 1
            }
            zeros = 0
        }
        guard hasSlice else { return nil }
    }

    func writeAVCC(to dest: UnsafeMutableRawBufferPointer) -> Bool {
        guard dest.count == length, let base = dest.baseAddress else { return false }
        return source.withUnsafeBytes { raw -> Bool in
            guard let bytes = raw.baseAddress else { return false }
            var offset = 0
            for range in ranges {
                let n = range.count
                dest[offset] = UInt8(truncatingIfNeeded: n >> 24)
                dest[offset+1] = UInt8(truncatingIfNeeded: n >> 16)
                dest[offset+2] = UInt8(truncatingIfNeeded: n >> 8)
                dest[offset+3] = UInt8(truncatingIfNeeded: n)
                base.advanced(by: offset + 4).copyMemory(from: bytes.advanced(by: range.lowerBound), byteCount: n)
                offset += n + 4
            }
            return offset == length
        }
    }
}

/// H.264 (Annex-B) 硬件解码并显示：AVSampleBufferDisplayLayer + VideoToolbox。
/// 输入为 GVRC 媒体通道拼好的完整访问单元（AU），首个关键帧带 SPS/PPS（x264 repeat-headers=1），
/// 从流中提取参数集创建 CMVideoFormatDescription，再把 Annex-B 转成 AVCC（4 字节长度前缀）送显。
final class VideoDecoder {
    let layer: AVSampleBufferDisplayLayer
    var onNeedKeyframe: (() -> Void)?
    /// 0.8.51：4:4:4 真彩流解码失败时回调，由会话层切回 4:2:0 并请求关键帧。
    var onCodecFallback: (() -> Void)?
    var onVideoSize: ((Int, Int) -> Void)?

    private var formatDesc: CMVideoFormatDescription?
    private var sps: [UInt8]?
    private var pps: [UInt8]?
    private var width = 0
    private var height = 0
    private var pts: Int64 = 0
    private var lastPts: Int64 = 0
    private var released = false
    private var streamIs444 = false

    init() {
        layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resize   // 0.8.49：视频层与原始像素尺寸 1:1，直接铺满
        layer.backgroundColor = UIColor.black.cgColor
    }

    func setFallbackSize(_ w: Int, _ h: Int) {
        if width == 0 && w > 0 && h > 0 {
            width = w
            height = h
        }
    }

    private func resetDecoderState() {
        layer.flush()
        formatDesc = nil
        sps = nil
        pps = nil
        // 0.8.19：pts 绝不归零——layer 的媒体时间轴不会随 flush 回退，
        // 重连后从 0 重新计数会让新帧被判「迟到」而整段丢弃；只重置帧间隔基准
        lastPts = 0
        streamIs444 = false
    }

    /// 喂入一个完整访问单元（Annex-B）。在解码线程调用。
    func feed(_ au: [UInt8]) {
        if released { return }
        if layer.status == .failed {
            let was444 = streamIs444
            print("GVRC VideoDecoder failed status=\(layer.status.rawValue) error=\(String(describing: layer.error)) 444=\(was444)")
            resetDecoderState()
            if was444 { onCodecFallback?() } else { onNeedKeyframe?() }
            return
        }
        guard let parsed = AvcPicture(au) else {
            resetDecoderState()
            onNeedKeyframe?()
            return
        }
        let changed = (parsed.sps != nil && parsed.sps != sps) || (parsed.pps != nil && parsed.pps != pps)
        if layer.requiresFlushToResumeDecoding || (formatDesc != nil && changed) {
            resetDecoderState()
            if !parsed.hasIDR { onNeedKeyframe?(); return }
        }
        if let bytes = parsed.sps {
            sps = bytes
            streamIs444 = bytes.count > 3 && bytes[1] == 244
        }
        if let bytes = parsed.pps { pps = bytes }

        if formatDesc == nil {
            guard let s = sps, let p = pps else { return }
            guard let fd = VideoDecoder.makeFormatDescription(sps: s, pps: p) else {
                let was444 = streamIs444
                resetDecoderState()
                if was444 { onCodecFallback?() } else { onNeedKeyframe?() }
                return
            }
            formatDesc = fd
            let dims = CMVideoFormatDescriptionGetDimensions(fd)
            let w = Int(dims.width)
            let h = Int(dims.height)
            if w > 0 && h > 0 && (w != width || h != height) {
                width = w
                height = h
                onVideoSize?(w, h)
            }
        }
        guard let fd = formatDesc else { return }

        // Give the video renderer one short scheduling window on the decode queue.
        // A sustained backlog must resume from a sync sample rather than skipping references.
        if !layer.isReadyForMoreMediaData {
            for _ in 0..<8 {
                if layer.isReadyForMoreMediaData { break }
                Thread.sleep(forTimeInterval: 0.001)
            }
            if !layer.isReadyForMoreMediaData {
                if parsed.hasIDR { layer.flush() }
                else {
                    resetDecoderState()
                    onNeedKeyframe?()
                    return
                }
            }
        }
        // 0.8.19：PTS 取 600 timescale 的绝对单调时钟、duration 取相邻帧真实间隔。
        // 过去 pts 每帧 +1 且 duration 固定 1/600 秒（1.67ms），60fps 下 1 秒画面被压进 0.1 秒时间轴；
        // 首帧或重连后无基准时用 20 ticks（33.3ms ≈ 30fps），间隔限幅到 1 秒防异常跳变。
        let tick = Int64(DispatchTime.now().uptimeNanoseconds / 1_666_667)
        pts = max(pts + 1, tick)
        let durationTicks = lastPts > 0 ? max(1, min(pts - lastPts, 600)) : 20
        lastPts = pts
        guard let sb = VideoDecoder.makeSampleBuffer(picture: parsed, format: fd, pts: pts,
                                                     durationTicks: durationTicks,
                                                     isSync: parsed.hasIDR) else {
            resetDecoderState()
            onNeedKeyframe?()
            return
        }

        if layer.status == .failed {
            let was444 = streamIs444
            resetDecoderState()
            if was444 { onCodecFallback?() } else { onNeedKeyframe?() }
            return
        }
        layer.enqueue(sb)
        if layer.status == .failed {
            let was444 = streamIs444
            print("GVRC VideoDecoder enqueue failed error=\(String(describing: layer.error)) 444=\(was444)")
            resetDecoderState()
            if was444 { onCodecFallback?() } else { onNeedKeyframe?() }
        }
    }

    func release() {
        if released { return }
        released = true
        layer.flush()
    }

    /// 0.8.3：会话重连前清空旧解码状态与图层残留画面，等待新会话关键帧（含 SPS/PPS）重建格式。
    func resetForReconnect() {
        if released { return }
        resetDecoderState()
        width = 0
        height = 0
        layer.flushAndRemoveImage()
    }

    // MARK: - CoreMedia 构造

    private static func makeFormatDescription(sps: [UInt8], pps: [UInt8]) -> CMVideoFormatDescription? {
        var fd: CMVideoFormatDescription?
        let status: OSStatus = sps.withUnsafeBufferPointer { sPtr -> OSStatus in
            pps.withUnsafeBufferPointer { pPtr -> OSStatus in
                guard let sb = sPtr.baseAddress, let pb = pPtr.baseAddress else { return -1 }
                var pointers: [UnsafePointer<UInt8>] = [sb, pb]
                var sizes: [Int] = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: &pointers,
                    parameterSetSizes: &sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &fd
                )
            }
        }
        return status == noErr ? fd : nil
    }

    private static func makeSampleBuffer(picture: AvcPicture, format: CMVideoFormatDescription,
                                         pts: Int64, durationTicks: Int64, isSync: Bool) -> CMSampleBuffer? {
        let length = picture.length
        if length == 0 { return nil }
        var blockBuffer: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: length,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: length,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &blockBuffer
        )
        guard createStatus == kCMBlockBufferNoErr, let bb = blockBuffer else { return nil }
        var capacity = 0
        var address: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(bb, atOffset: 0, lengthAtOffsetOut: &capacity,
                                          totalLengthOut: nil, dataPointerOut: &address) == kCMBlockBufferNoErr,
              let address = address, capacity >= length,
              picture.writeAVCC(to: UnsafeMutableRawBufferPointer(start: address, count: length)) else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: durationTicks, timescale: 600),
            presentationTimeStamp: CMTime(value: pts, timescale: 600),
            decodeTimeStamp: .invalid
        )
        var sampleSize = length
        var sampleBuffer: CMSampleBuffer?
        let status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: bb,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard status == noErr, let sb = sampleBuffer else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) {
            if CFArrayGetCount(attachments) > 0, let ptr = CFArrayGetValueAtIndex(attachments, 0) {
                let dict = unsafeBitCast(ptr, to: CFMutableDictionary.self)
                if !isSync {
                    CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
                }
                CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
        }
        return sb
    }
}
