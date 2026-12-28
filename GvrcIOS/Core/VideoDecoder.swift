import Foundation
import AVFoundation
import CoreMedia
import VideoToolbox
import UIKit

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
        if layer.requiresFlushToResumeDecoding {
            layer.flush()
        }

        let parsed = VideoDecoder.parseAnnexB(au)
        if parsed.nals.isEmpty { return }
        // 切屏、分辨率或 4:4:4 回退时参数集会改变，旧格式不能继续解码新画面。
        if formatDesc != nil && parsed.nals.contains(where: {
            ($0.type == 7 && $0.bytes != sps) || ($0.type == 8 && $0.bytes != pps)
        }) {
            resetDecoderState()
        }
        for nal in parsed.nals {
            if nal.type == 7 && sps == nil {
                sps = nal.bytes
                // H.264 SPS：NAL 头后第 1 字节是 profile_idc，244 = High 4:4:4 Predictive
                streamIs444 = nal.bytes.count > 3 && nal.bytes[1] == 244
            }
            if nal.type == 8 && pps == nil { pps = nal.bytes }
        }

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

        var avcc = [UInt8]()
        avcc.reserveCapacity(au.count + parsed.nals.count * 4)
        for nal in parsed.nals {
            let len = UInt32(nal.bytes.count)
            avcc.append(UInt8((len >> 24) & 0xFF))
            avcc.append(UInt8((len >> 16) & 0xFF))
            avcc.append(UInt8((len >> 8) & 0xFF))
            avcc.append(UInt8(len & 0xFF))
            avcc.append(contentsOf: nal.bytes)
        }
        // 0.8.19：PTS 取 600 timescale 的绝对单调时钟、duration 取相邻帧真实间隔。
        // 过去 pts 每帧 +1 且 duration 固定 1/600 秒（1.67ms），60fps 下 1 秒画面被压进 0.1 秒时间轴；
        // 首帧或重连后无基准时用 20 ticks（33.3ms ≈ 30fps），间隔限幅到 1 秒防异常跳变。
        let tick = Int64(DispatchTime.now().uptimeNanoseconds / 1_666_667)
        pts = max(pts + 1, tick)
        let durationTicks = lastPts > 0 ? max(1, min(pts - lastPts, 600)) : 20
        lastPts = pts
        guard let sb = VideoDecoder.makeSampleBuffer(avcc: avcc, format: fd, pts: pts,
                                                     durationTicks: durationTicks,
                                                     isSync: parsed.hasIDR) else { return }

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

    // MARK: - Annex-B 解析

    private struct Nal {
        let type: Int
        let bytes: [UInt8]
    }

    private struct Parsed {
        let nals: [Nal]
        let hasIDR: Bool
    }

    private static func startCodeLen(_ au: [UInt8], _ idx: Int) -> Int {
        let n = au.count
        if idx + 3 < n && au[idx] == 0 && au[idx + 1] == 0 && au[idx + 2] == 0 && au[idx + 3] == 1 { return 4 }
        if idx + 2 < n && au[idx] == 0 && au[idx + 1] == 0 && au[idx + 2] == 1 { return 3 }
        return 0
    }

    private static func parseAnnexB(_ au: [UInt8]) -> Parsed {
        var nals: [Nal] = []
        var hasIDR = false
        let n = au.count
        var i = 0
        while i < n {
            let sc = startCodeLen(au, i)
            if sc == 0 {
                i += 1
                continue
            }
            let nalStart = i + sc
            if nalStart >= n { break }
            var j = nalStart + 1
            var nalEnd = n
            while j < n {
                if startCodeLen(au, j) > 0 {
                    nalEnd = j
                    break
                }
                j += 1
            }
            if nalEnd > nalStart {
                let type = Int(au[nalStart] & 0x1F)
                nals.append(Nal(type: type, bytes: Array(au[nalStart..<nalEnd])))
                if type == 5 { hasIDR = true }
            }
            i = nalEnd
        }
        return Parsed(nals: nals, hasIDR: hasIDR)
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

    private static func makeSampleBuffer(avcc: [UInt8], format: CMVideoFormatDescription,
                                         pts: Int64, durationTicks: Int64, isSync: Bool) -> CMSampleBuffer? {
        let length = avcc.count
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
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard createStatus == kCMBlockBufferNoErr, let bb = blockBuffer else { return nil }
        let copyStatus: OSStatus = avcc.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: bb, offsetIntoDestination: 0, dataLength: length)
        }
        guard copyStatus == kCMBlockBufferNoErr else { return nil }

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
