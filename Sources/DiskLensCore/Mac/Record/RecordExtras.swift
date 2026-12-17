#if os(macOS)
import AVFoundation
import AppKit
import CoreMedia
import Foundation
import ScreenCaptureKit

/// Cuts pauses out of a recording's timeline, the same way for picture and sound, so they stay in step.
public struct PauseMap: Sendable {
    private var gaps: [(start: CMTime, end: CMTime?)] = []
    public init() {}

    public var isPaused: Bool { gaps.last.map { $0.end == nil } ?? false }

    public mutating func pause(at t: CMTime) { if !isPaused { gaps.append((t, nil)) } }
    public mutating func resume(at t: CMTime) {
        guard isPaused else { return }
        gaps[gaps.count - 1].end = CMTimeMaximum(t, gaps[gaps.count - 1].start)
    }

    /// Where `t` belongs in the finished video, or nil when it was captured during a pause.
    public func map(_ t: CMTime) -> CMTime? {
        var out = t
        for g in gaps where CMTimeCompare(t, g.start) >= 0 {
            guard let end = g.end, CMTimeCompare(t, end) >= 0 else { return nil }
            out = out - (end - g.start)
        }
        return out
    }

    /// Like `map`, but a moment inside a pause becomes the moment the pause began.
    public func clamp(_ t: CMTime) -> CMTime {
        if let m = map(t) { return m }
        let inside = gaps.first { CMTimeCompare(t, $0.start) >= 0 && ($0.end == nil || CMTimeCompare(t, $0.end!) < 0) }
        return inside.map { g in gaps.reduce(g.start) { sum, x in x.end != nil && CMTimeCompare(x.end!, g.start) <= 0 ? sum - (x.end! - x.start) : sum } } ?? t
    }
}

extension CMSampleBuffer {
    /// Silence in the same format, in pieces of at most a second.
    func silence(from start: CMTime, seconds: Double) -> [CMSampleBuffer] {
        guard let formatDescription, let rate = formatDescription.audioStreamBasicDescription?.mSampleRate, rate > 0 else { return [] }
        let format = AVAudioFormat(cmAudioFormatDescription: formatDescription)
        var left = Int((seconds * rate).rounded()), at = start, out: [CMSampleBuffer] = []
        while left > 0 {
            let n = min(left, Int(rate))
            guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { break }
            pcm.frameLength = AVAudioFrameCount(n)
            for b in UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList) { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(rate)), presentationTimeStamp: at, decodeTimeStamp: .invalid), made: CMSampleBuffer?
            guard CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: formatDescription, sampleCount: n,
                                       sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &made) == noErr, let made,
                  CMSampleBufferSetDataBufferFromAudioBufferList(made, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: pcm.audioBufferList) == noErr else { break }
            out.append(made)
            at = at + CMTime(value: CMTimeValue(n), timescale: CMTimeScale(rate))
            left -= n
        }
        return out
    }

    /// The same samples at another time.
    func moved(to time: CMTime) -> CMSampleBuffer {
        let by = time - presentationTimeStamp
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(self, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        guard by.value != 0, count > 0 else { return self }
        var timing = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(self, entryCount: count, arrayToFill: &timing, entriesNeededOut: nil)
        for i in timing.indices {
            timing[i].presentationTimeStamp = timing[i].presentationTimeStamp + by
            if timing[i].decodeTimeStamp.isValid { timing[i].decodeTimeStamp = timing[i].decodeTimeStamp + by }
        }
        var copy: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: self, sampleTimingEntryCount: count, sampleTimingArray: &timing, sampleBufferOut: &copy)
        return copy ?? self
    }
}

/// macOS writes a second copy next to a finished video ("name.mp4.sb-1234") to make it start faster online,
/// and can leave it behind at full size.
enum WriterLeftovers {
    static func remove(for output: URL) {
        let folder = output.deletingLastPathComponent(), prefix = output.lastPathComponent + ".sb-"
        // Only names that start with the whole name of the file just written.
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}

// MARK: - Sound levels

public enum AudioLevel {
    /// Anything quieter than this for a whole recording counts as silence.
    public static let silence: Float = -60
    public static let nothing: Float = -120

    public static func decibels(_ samples: UnsafeBufferPointer<Float>) -> Float {
        guard !samples.isEmpty else { return nothing }
        let power = samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count)
        return max(nothing, 10 * log10(max(power, 1e-12)))
    }

    /// The loudness of a buffer of 32-bit float sound, the format both capture sources deliver.
    public static func decibels(_ sample: CMSampleBuffer) -> Float {
        guard let d = sample.formatDescription?.audioStreamBasicDescription, d.mFormatFlags & kAudioFormatFlagIsFloat != 0, d.mBitsPerChannel == 32 else { return nothing }
        return (try? sample.withAudioBufferList { list, _ in
            list.map { b in decibels(UnsafeBufferPointer(start: b.mData?.assumingMemoryBound(to: Float.self), count: b.mData == nil ? 0 : Int(b.mDataByteSize) / 4)) }.max() ?? nothing
        }) ?? nothing
    }

    /// 0 to 1 for a meter.
    public static func meter(_ db: Float) -> Double { Double(min(1, max(0, (db + 60) / 60))) }
}

public struct RecordingLevels: Sendable, Equatable {
    public var system: Float = AudioLevel.nothing
    public var microphone: Float = AudioLevel.nothing
    public var systemPeak: Float = AudioLevel.nothing
    public var microphonePeak: Float = AudioLevel.nothing
    public init() {}

    public mutating func add(_ db: Float, from source: RecordingWriter.AudioSource) {
        if source == .system { system = db; systemPeak = max(systemPeak, db) } else { microphone = db; microphonePeak = max(microphonePeak, db) }
    }

    /// What to say after a recording, or nil when all the sound that was asked for is there.
    public func warning(systemAudio: Bool, microphone useMic: Bool) -> String? {
        let noMic = useMic && microphonePeak < AudioLevel.silence, noSystem = systemAudio && systemPeak < AudioLevel.silence
        if noMic { return "Your microphone was silent for the whole recording. Check that the right one is selected and isn't muted." + (noSystem ? " No computer sound was recorded either." : "") }
        if noSystem { return useMic ? "No computer sound was recorded. That's fine if nothing was playing." : "No sound was recorded: nothing was playing on your Mac." }
        return nil
    }

    /// What to say after a sound test before recording.
    public func testResult(systemAudio: Bool, microphone useMic: Bool) -> (ok: Bool, text: String) {
        var good: [String] = [], bad: [String] = []
        if useMic {
            if microphonePeak < AudioLevel.silence { bad.append("No sound came from the microphone. Choose another one, or check that it isn't muted.") }
            else if microphonePeak < -42 { bad.append("The microphone is very quiet. Move closer, or raise its input level in System Settings → Sound.") }
            else { good.append("The microphone works.") }
        }
        if systemAudio {
            if systemPeak < AudioLevel.silence { bad.append("No computer sound was heard. Play something and test again.") } else { good.append("Computer sound works.") }
        }
        return (bad.isEmpty, (bad + good).joined(separator: " "))
    }
}

/// Listens for a few seconds without recording anything.
public final class SoundTest: NSObject, SCStreamOutput, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "disklens.soundtest")
    private var levels = RecordingLevels()
    private var session: AVCaptureSession?
    private var stream: SCStream?

    public override init() { super.init() }
    public var current: RecordingLevels { queue.sync { levels } }

    public func start(systemAudio: Bool, microphoneID: String?) async throws {
        if let microphoneID {
            guard let device = AVCaptureDevice(uniqueID: microphoneID) else { throw RecordingError.noMicrophone }
            let s = AVCaptureSession(), out = AVCaptureAudioDataOutput()
            s.addInput(try AVCaptureDeviceInput(device: device))
            out.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false]
            out.setSampleBufferDelegate(self, queue: queue)
            s.addOutput(out)
            session = s
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in DispatchQueue.global().async { s.startRunning(); c.resume() } }
        }
        if systemAudio {
            guard let display = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true).displays.first else { throw RecordingError.noScreen }
            let c = SCStreamConfiguration()
            c.width = 16; c.height = 16
            c.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            c.capturesAudio = true
            c.excludesCurrentProcessAudio = true
            let s = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: c, delegate: nil)
            try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            try await s.startCapture()
            stream = s
        }
    }

    public func stop() async {
        try? await stream?.stopCapture()
        stream = nil
        if let s = session { await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in DispatchQueue.global().async { s.stopRunning(); c.resume() } } }
        session = nil
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .audio { levels.add(AudioLevel.decibels(sample), from: .system) }
    }
    public func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        levels.add(AudioLevel.decibels(sample), from: .microphone)
    }
}

// MARK: - Disk space

public enum RecordingSpace {
    /// Always left free. Recording stops and saves before this is touched.
    public static let reserve: Int64 = 2_000_000_000

    /// The most a minute can take; a still screen takes much less.
    public static func bytesPerMinute(size: CGSize, fps: Int, audio: Bool) -> Int64 {
        Int64(Double(RecordingSize.bitrate(for: size, fps: fps) + (audio ? 320_000 : 0)) * 60 / 8)
    }

    public static func free(at folder: URL) -> Int64? {
        var url = folder
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" { url.deleteLastPathComponent() }
        return (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage.flatMap { $0 > 0 ? $0 : nil }
            ?? (try? FileManager.default.attributesOfFileSystem(forPath: url.path))?[.systemFreeSize] as? Int64
    }

    /// Mixing two sound sources needs room for a second copy at the end.
    public static func minutes(free: Int64, perMinute: Int64, needsCopy: Bool) -> Int {
        Int(max(0, free - reserve) / max(1, perMinute * (needsCopy ? 2 : 1)))
    }

    public static func sentence(free: Int64?, perMinute: Int64, needsCopy: Bool) -> String {
        let ten = ByteFormat.string(perMinute * 10)
        guard let free else { return "At this quality, 10 minutes takes up to \(ten). DiskLens couldn't check how much room is left." }
        let m = minutes(free: free, perMinute: perMinute, needsCopy: needsCopy)
        if m < 1 { return "There isn't enough room to record here. Free some space, or choose another folder." }
        let room = m < 120 ? "\(m) minute\(m == 1 ? "" : "s")" : "\(m / 60) hours"
        return "At this quality, 10 minutes takes up to \(ten). You have room for " + (m < 20 ? "only about \(room)." : "about \(room).")
    }

    /// True when a running recording has to stop now to be saved safely.
    public static func mustStop(free: Int64, recorded: Int64, needsCopy: Bool) -> Bool { free - (needsCopy ? recorded : 0) < reserve / 2 }
}

// MARK: - Clicks and shortcuts

/// Clicks and shortcuts to draw into the picture, and for how long.
public struct CaptureEffects: Sendable {
    public struct Click: Sendable { public let at: CGPoint; let time: Double }
    static let clickLength = 0.45, keyLength = 1.6
    private(set) var clicks: [Click] = []
    private(set) var keys: (text: String, time: Double)?

    public init() {}

    /// `point` is a fraction of the recorded part, from the top left. Clicks outside it aren't drawn.
    public mutating func click(_ point: CGPoint, at time: Double) {
        if CGRect(x: 0, y: 0, width: 1, height: 1).contains(point) { clicks.append(Click(at: point, time: time)) }
    }
    public mutating func press(_ text: String, at time: Double) { keys = (text, time) }

    /// What's still visible at `time`; older ones are forgotten.
    mutating func visible(at time: Double) -> (clicks: [(CGPoint, Double)], keys: String?) {
        clicks.removeAll { time - $0.time > Self.clickLength }
        if let k = keys, time - k.time > Self.keyLength { keys = nil }
        return (clicks.map { ($0.at, max(0, (time - $0.time) / Self.clickLength)) }, keys?.text)
    }
    var isEmpty: Bool { clicks.isEmpty && keys == nil }

    /// "⇧⌘S" for shortcuts; nil for ordinary typing, which is never shown, so passwords and messages can't end up in a video.
    public static func shortcut(_ characters: String?, keyCode: UInt16, flags: NSEvent.ModifierFlags) -> String? {
        let f = flags.intersection([.command, .option, .control, .shift])
        guard f.contains(.command) || f.contains(.control) else { return nil }
        let named: [UInt16: String] = [36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋", 123: "←", 124: "→", 125: "↓", 126: "↑"]
        guard let key = named[keyCode] ?? characters?.uppercased(), !key.isEmpty else { return nil }
        return (f.contains(.control) ? "⌃" : "") + (f.contains(.option) ? "⌥" : "") + (f.contains(.shift) ? "⇧" : "") + (f.contains(.command) ? "⌘" : "") + key
    }
}
#endif
