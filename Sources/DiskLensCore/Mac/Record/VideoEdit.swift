#if os(macOS)
import AVFoundation
import CoreImage
import Foundation

/// Changes sound on its way into a copy. Samples are stereo, 48 kHz, left and right in turn.
public protocol SoundProcessor: AnyObject {
    func process(_ samples: [Float]) -> [Float]
    func flush() -> [Float]
}

/// Trims, shrinks, draws on and cleans up videos, always into a new file next to the original.
public enum VideoEdit {
    public struct Failure: LocalizedError {
        public let errorDescription: String?
        init(_ m: String) { errorDescription = m }
    }

    public struct Info: Sendable {
        public let seconds: Double
        public let size: CGSize
        public let fps: Double
        public let bytes: Int64
        public let bitrate: Int
        public let hasSound: Bool
        /// For demo screens.
        public static let sample = Info(seconds: 184, size: CGSize(width: 1920, height: 1080), fps: 30, bytes: 248_000_000, bitrate: 9_000_000, hasSound: true)
    }

    struct Options {
        var range: ClosedRange<Double>?
        /// nil copies the picture exactly as it is.
        var video: (size: CGSize, bitrate: Int)?
        var audioBitrate = 160_000
        var draw: ((CVPixelBuffer, Double) -> Void)?
        var sound: SoundProcessor?
    }

    public static func info(_ url: URL) async -> Info? {
        let asset = AVURLAsset(url: url)
        guard let v = try? await asset.loadTracks(withMediaType: .video).first, let d = try? await asset.load(.duration).seconds, d > 0,
              let (size, t, fps, rate) = try? await v.load(.naturalSize, .preferredTransform, .nominalFrameRate, .estimatedDataRate) else { return nil }
        let r = CGRect(origin: .zero, size: size).applying(t)
        let sound = (try? await asset.loadTracks(withMediaType: .audio).isEmpty) == false
        return Info(seconds: d, size: CGSize(width: abs(r.width), height: abs(r.height)), fps: Double(fps), bytes: Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0), bitrate: Int(rate), hasSound: sound)
    }

    static func output(_ url: URL, _ suffix: String, ext: String = "mp4") -> URL {
        MediaConverter.uniqueURL(url.deletingLastPathComponent().appendingPathComponent("\(url.deletingPathExtension().lastPathComponent) (\(suffix)).\(ext)"))
    }

    // MARK: Trim, shrink

    public static func trim(_ url: URL, to range: ClosedRange<Double>, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        guard let i = await info(url) else { throw Failure("This video couldn't be opened.") }
        let r = max(0, range.lowerBound)...min(i.seconds, range.upperBound)
        guard r.upperBound - r.lowerBound >= 0.1 else { throw Failure("Keep at least a moment of the video.") }
        let out = output(url, "trimmed")
        // A little above the original's rate, so trimming doesn't visibly soften it.
        try await write(url, to: out, Options(range: r, video: (RecordingSize.fit(i.size), max(2_000_000, min(40_000_000, Int(Double(i.bitrate) * 1.3))))), progress: progress)
        return out
    }

    /// How to fit `seconds` into `bytes`, or nil when the result would be unwatchable.
    static func plan(bytes: Int64, seconds: Double, size: CGSize, fps: Double, sound: Bool, density: Double = 0.03) -> (size: CGSize, video: Int, audio: Int)? {
        let total = Double(bytes) * 8 * 0.95 / max(0.1, seconds)
        let audio: Double = !sound ? 0 : total > 600_000 ? 128_000 : 64_000
        let video = total - audio
        guard video >= 90_000 else { return nil }
        let rate: Double = min(60, max(15, fps))
        let pixels: Double = video / (rate * density)
        let have = Double(size.width * size.height)
        let scale = CGFloat(min(1, (pixels / have).squareRoot()))
        let smaller = CGSize(width: size.width * scale, height: size.height * scale)
        return (RecordingSize.fit(smaller), min(40_000_000, Int(video)), Int(audio))
    }

    public static func smallest(seconds: Double, sound: Bool) -> Int64 {
        let bits: Double = sound ? 154_000 : 90_000
        return Int64(bits * max(0.1, seconds) / 8 / 0.95) + 1000
    }

    private static func fileBytes(_ url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return Int64(attributes?[.size] as? Int ?? 0)
    }

    /// A copy no larger than `bytes`. The size is checked, not assumed.
    public static func shrink(_ url: URL, under bytes: Int64, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        guard let i = await info(url) else { throw Failure("This video couldn't be opened.") }
        guard i.bytes > bytes else { throw Failure("It's already \(ByteFormat.string(i.bytes)), so it fits.") }
        let out = output(url, "under \(ByteFormat.string(bytes))".replacingOccurrences(of: "/", with: "-"))
        var budget = bytes
        for attempt in 0..<4 {
            guard let p = plan(bytes: budget, seconds: i.seconds, size: i.size, fps: i.fps, sound: i.hasSound, density: 0.03 * pow(2, Double(attempt))) else { break }
            // Only ever our own earlier try: the name was free when we started.
            try? FileManager.default.removeItem(at: out)
            try await write(url, to: out, Options(video: (p.size, p.video), audioBitrate: max(64_000, p.audio)), progress: progress)
            let made = fileBytes(out)
            if made <= bytes { return out }
            let over: Double = Double(bytes) / Double(max(1, made))
            budget = Int64(Double(budget) * over * 0.95)
        }
        try? FileManager.default.removeItem(at: out)
        let enough: Int64 = max(bytes, smallest(seconds: i.seconds, sound: i.hasSound)) * 2
        throw Failure("\(ByteFormat.string(bytes)) is too small for a video this long. Try \(ByteFormat.string(enough)) or more, or trim it first.")
    }

    // MARK: Writing

    static let pcm: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
    ]

    static func write(_ input: URL, to output: URL, _ o: Options, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let asset = AVURLAsset(url: input)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure("There's no picture in this file.") }
        let sounds = try await asset.loadTracks(withMediaType: .audio)
        let (natural, transform, nominal, formats) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions)
        let length = try await asset.load(.duration)
        func time(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600_000) }
        let start = o.range.map { time($0.lowerBound) } ?? .zero, end = o.range.map { time($0.upperBound) } ?? length

        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: start, end: end)
        let videoOut: AVAssetReaderOutput
        let bgra: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        if o.video == nil {
            videoOut = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        } else if transform.isIdentity {
            videoOut = AVAssetReaderTrackOutput(track: track, outputSettings: bgra)
        } else {
            // Phone videos are often stored sideways: turn them upright first.
            let c = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: asset)
            c.frameDuration = CMTime(value: 1, timescale: CMTimeScale(min(60, max(24, nominal.rounded()))))
            let v = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: bgra)
            v.videoComposition = c
            videoOut = v
        }
        videoOut.alwaysCopiesSampleData = o.draw != nil
        guard reader.canAdd(videoOut) else { throw Failure("This video's format can't be read.") }
        reader.add(videoOut)
        var audioOut: AVAssetReaderOutput?
        if !sounds.isEmpty {
            let a = AVAssetReaderAudioMixOutput(audioTracks: sounds, audioSettings: pcm)
            guard reader.canAdd(a) else { throw Failure("This video's sound can't be read.") }
            reader.add(a)
            audioOut = a
        }

        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let videoIn: AVAssetWriterInput
        if let v = o.video {
            videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(v.size.width), AVVideoHeightKey: Int(v.size.height),
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: v.bitrate, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
            ])
        } else {
            videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: formats.first)
            videoIn.transform = transform
        }
        _ = natural
        writer.add(videoIn)
        var audioIn: AVAssetWriterInput?
        if audioOut != nil {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: o.audioBitrate])
            writer.add(a)
            audioIn = a
        }
        guard reader.startReading() else { throw Failure(reader.error?.localizedDescription ?? "This video couldn't be read.") }
        guard writer.startWriting() else { throw Failure(writer.error?.localizedDescription ?? "The copy couldn't be written.") }
        writer.startSession(atSourceTime: start)

        let total = max(0.01, (end - start).seconds)
        var first = true
        let nextFrame: () -> CMSampleBuffer? = {
            guard !Task.isCancelled, let s = videoOut.copyNextSampleBuffer() else { return nil }
            let t = s.presentationTimeStamp
            if let draw = o.draw, let pixels = s.imageBuffer { draw(pixels, t.seconds) }
            progress(min(1, max(0, (t - start).seconds / total)))
            // On a still screen the next frame can be far away: the copy still starts with a picture.
            defer { if s.numSamples > 0 { first = false } }
            return first && o.video != nil && s.numSamples > 0 ? s.moved(to: start) : s
        }
        var pending: CMSampleBuffer?, count: Int64 = 0, base: CMTime?, ended = false
        let nextSound: () -> CMSampleBuffer? = {
            guard let audioOut else { return nil }
            guard let sound = o.sound else { return audioOut.copyNextSampleBuffer() }
            _ = pending
            while !ended {
                var samples: [Float]
                if let s = audioOut.copyNextSampleBuffer() {
                    if base == nil { base = s.presentationTimeStamp }
                    samples = sound.process(floats(s))
                } else { ended = true; samples = sound.flush() }
                if samples.isEmpty { continue }
                defer { count += Int64(samples.count / 2) }
                pending = nil
                return buffer(samples, at: base! + CMTime(value: count, timescale: 48_000))
            }
            return nil
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await pump(videoIn, nextFrame) }
            if let audioIn { group.addTask { await pump(audioIn, nextSound) } }
        }
        let failed = reader.status == .failed || writer.status == .failed || Task.isCancelled
        if !failed { writer.endSession(atSourceTime: end) }
        if failed { reader.cancelReading(); writer.cancelWriting() } else { await writer.finishWriting(); WriterLeftovers.remove(for: writer.outputURL) }
        guard !failed, writer.status == .completed else {
            try? FileManager.default.removeItem(at: output)
            throw Failure(Task.isCancelled ? "Stopped. Nothing was saved." : writer.error?.localizedDescription ?? reader.error?.localizedDescription ?? "The copy couldn't be written.")
        }
        progress(1)
    }

    private static func pump(_ input: AVAssetWriterInput, _ next: @escaping () -> CMSampleBuffer?) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var finished = false
            input.requestMediaDataWhenReady(on: DispatchQueue(label: "disklens.edit")) {
                while input.isReadyForMoreMediaData, !finished {
                    if let s = next(), input.append(s) { continue }
                    finished = true
                    input.markAsFinished()
                    done.resume()
                }
            }
        }
    }

    static func floats(_ s: CMSampleBuffer) -> [Float] {
        guard let block = s.dataBuffer, block.dataLength > 0 else { return [] }
        var out = [Float](repeating: 0, count: block.dataLength / 4)
        out.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
        return out
    }

    static func buffer(_ samples: [Float], at time: CMTime) -> CMSampleBuffer? {
        var d = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?, block: CMBlockBuffer?, out: CMSampleBuffer?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &d, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        let bytes = samples.count * 4
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let format, let block else { return nil }
        _ = samples.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) }
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: samples.count / 2, presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &out)
        return out
    }

    /// Reads all the sound in order, a little at a time.
    static func readSound(_ url: URL, _ each: ([Float]) -> Void) async throws {
        let asset = AVURLAsset(url: url), tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw Failure("This video has no sound.") }
        let reader = try AVAssetReader(asset: asset), out = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: pcm)
        reader.add(out)
        guard reader.startReading() else { throw Failure("This video's sound can't be read.") }
        while !Task.isCancelled, let s = out.copyNextSampleBuffer() { each(floats(s)) }
        if Task.isCancelled { throw Failure("Stopped. Nothing was saved.") }
        if reader.status == .failed { throw Failure("This video's sound can't be read.") }
    }
}
#endif
