// Kadrları H.264 ilə sıxıb planşetə göndərir.
// Donmaya qarşı əsas qayda: planşet hər göstərdiyi kadrı təsdiqləyir. Təsdiqlənməmiş
// kadr çoxalanda yenisi sıxılmır, yalnız ƏN SON kadr saxlanır. Növbə yaranmır.
import CoreMedia
import Foundation
import ScreenCaptureKit
import VideoToolbox

struct Stats: Equatable { var fps = 0, delay = 0, megabits = 0.0, width = 0, height = 0 }

final class Streamer: NSObject, SCStreamOutput, @unchecked Sendable {
    static let maxInFlight = 4
    let q = DispatchQueue(label: "ekran.stream", qos: .userInteractive)
    var onStats: ((Stats) -> Void)?
    var onDead: (() -> Void)?

    private var link: Link?
    private var session: VTCompressionSession?
    private var size = (0, 0)
    private var latest: CVPixelBuffer?
    private var fresh = false, refresh = 0
    private var encoding = 0, needKey = true
    private var seq: UInt32 = 0, acked: UInt32 = 0
    private var sentAt: [UInt32: Double] = [:]
    private var lastFrame = 0.0, lastEncode = 0.0, lastHeard = 0.0
    private var bitrate = 10_000_000, maxBitrate = 16_000_000
    private var blocked = 0, shown = 0, bytes = 0, delays = 0.0, ticks = 0
    private var timer: DispatchSourceTimer?, probeTimer: DispatchSourceTimer?
    private var probes = 0

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func attach(_ link: Link, sharp: Bool) {
        q.async { [self] in
            // Eyni bağlantıda nömrələr davam edir: yolda olan köhnə təsdiqlər qarışmasın.
            if self.link !== link { seq = 0; acked = 0 } else { acked = seq }
            self.link = link
            maxBitrate = sharp ? 25_000_000 : 16_000_000
            bitrate = sharp ? 15_000_000 : 10_000_000
            sentAt = [:]; encoding = 0; lastHeard = now
            dropSession()
            fresh = latest != nil; refresh = 5
            timer?.cancel()
            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now(), repeating: .milliseconds(100))
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
            probeTimer?.cancel()
            let p = DispatchSource.makeTimerSource(queue: q)
            p.schedule(deadline: .now(), repeating: .milliseconds(25))
            p.setEventHandler { [weak self] in self?.probe() }
            p.resume()
            probeTimer = p
            pump()
        }
    }

    func detach() {
        q.async { [self] in link = nil; timer?.cancel(); timer = nil; probeTimer?.cancel(); probeTimer = nil; dropSession() }
    }
    func clear() { q.async { self.latest = nil; self.fresh = false } }

    private func dropSession() {
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil; size = (0, 0); needKey = true
    }

    // MARK: Giriş

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let pixels = buffer.imageBuffer,
              let info = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        push(pixels)
    }

    /// `q` üzərindən çağırılır.
    func push(_ pixels: CVPixelBuffer) {
        latest = pixels; fresh = true; refresh = 5; lastFrame = now
        pump()
    }

    /// Planşetdən gələn mesaj.
    func handle(_ m: Data) {
        q.async { [self] in
            lastHeard = now; probes = 0
            switch m.first {
            case 5 where m.count == 5:
                let n = m.u32(1)
                guard n > acked, n <= seq else { return }
                if let t = sentAt[n] { delays += now - t }
                shown += Int(n - acked)
                sentAt = sentAt.filter { $0.key > n }
                acked = n
                pump()
            case 6:
                // Köhnə kadrlar göstərilməyəcək, onların təsdiqini gözləmə.
                acked = seq; sentAt = [:]
                dropSession(); fresh = latest != nil
                pump()
            default: break
            }
        }
    }

    // MARK: Sıxma

    private func pump(force: Bool = false) {
        guard link != nil, fresh, let pixels = latest else { return }
        if !force, encoding + Int(seq - acked) >= Self.maxInFlight { blocked += 1; return }
        let w = CVPixelBufferGetWidth(pixels), h = CVPixelBufferGetHeight(pixels)
        if session == nil || size != (w, h) { makeSession(w, h) }
        guard let session else { return }
        fresh = false
        encoding += 1
        lastEncode = now
        let start = now
        let props = needKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        needKey = false
        let time = CMTime(seconds: start, preferredTimescale: 90_000)
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: pixels, presentationTimeStamp: time,
                                                     duration: .invalid, frameProperties: props, infoFlagsOut: nil) { [weak self] status, _, out in
            guard let self else { return }
            self.q.async {
                guard self.session === session else { return }
                self.encoding -= 1
                if status == noErr, let out { self.transmit(out, start) }
            }
        }
        if status != noErr { encoding -= 1; dropSession() }
    }

    private func makeSession(_ w: Int, _ h: Int) {
        dropSession()
        encoding = 0
        let spec = [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true] as CFDictionary
        var s: VTCompressionSession?
        VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h), codecType: kCMVideoCodecType_H264,
                                   encoderSpecification: spec, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                   outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        guard let s else { return }
        func set(_ k: CFString, _ v: Any) { VTSessionSetProperty(s, key: k, value: v as CFTypeRef) }
        set(kVTCompressionPropertyKey_RealTime, true)
        set(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel)
        set(kVTCompressionPropertyKey_AllowFrameReordering, false)
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, 100_000)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, 60)
        set(kVTCompressionPropertyKey_AverageBitRate, bitrate)
        VTCompressionSessionPrepareToEncodeFrames(s)
        session = s; size = (w, h); needKey = true
    }

    private func transmit(_ sample: CMSampleBuffer, _ start: Double) {
        guard let link, let block = sample.dataBuffer, let format = sample.formatDescription else { return }
        var data = Data(count: block.dataLength)
        let copied = data.withUnsafeMutableBytes {
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: block.dataLength, destination: $0.baseAddress!)
        }
        guard copied == noErr else { return }
        // AVCC (uzunluq + NAL) -> Annex B (00 00 00 01 + NAL)
        var at = 0
        while at + 4 <= data.count {
            let n = Int(data.u32(at))
            data.replaceSubrange(at ..< at + 4, with: [0, 0, 0, 1])
            at += 4 + n
        }
        let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        if !(info?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false) {
            func set(_ i: Int) -> Data {
                var p: UnsafePointer<UInt8>?, n = 0
                CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: &p,
                    parameterSetSizeOut: &n, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                return Data([0, 0, 0, 1]) + (p.map { Data(bytes: $0, count: n) } ?? Data())
            }
            let sps = set(0)
            link.send(Data([1]) + Data(u16: size.0) + Data(u16: size.1) + Data(u16: sps.count) + sps + set(1))
        }
        seq += 1
        sentAt[seq] = start
        bytes += data.count
        link.send(Data([2]) + Data(u32: seq) + data)
    }

    /// Wi-Fi-da paket itəndə TCP itkini yalnız arxasınca yeni məlumat gələndə tez hiss edir, yoxsa ~200 ms gözləyir.
    /// Biz isə təsdiqsiz kadr çoxalanda susuruq. Ona görə cavab gecikəndə kiçik siqnal göndəririk; planşet də
    /// cavab verir və bu, əks istiqamətdə itən təsdiqi eyni yolla bərpa edir.
    private func probe() {
        guard let link, seq != acked, now - lastHeard > 0.045, probes < 12 else { return }
        probes += 1
        link.send(Data([4]))
    }

    // MARK: Nəzarət (saniyədə 10 dəfə)

    private func tick() {
        guard let link else { return }
        // Ekran dayananda son kadrı bir neçə dəfə yenilə: yazı tam aydınlaşsın.
        if refresh > 0, !fresh, latest != nil, now - lastFrame > 0.1 { refresh -= 1; fresh = true }
        pump(force: now - lastEncode > 0.5)      // dekoder kadr saxlayırsa, tam dayanmasın

        ticks += 1
        guard ticks % 10 == 0 else { return }
        link.send(Data([4]))
        // Ləngimə olsa bitreyti azalt, hər şey yaxşıdırsa yavaş-yavaş qaldır.
        let slow = blocked > 6 || (shown > 0 && delays / Double(shown) > 0.15)
        let next = slow ? max(2_000_000, bitrate * 3 / 4) : min(maxBitrate, bitrate * 21 / 20)
        if next != bitrate, let session {
            bitrate = next
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: next as CFTypeRef)
        }
        onStats?(Stats(fps: shown, delay: shown > 0 ? Int(delays / Double(shown) * 1000) : 0,
                       megabits: Double(bytes) * 8 / 1e6, width: size.0, height: size.1))
        blocked = 0; shown = 0; bytes = 0; delays = 0
        if now - lastHeard > 5 { self.link = nil; onDead?() }
    }
}
