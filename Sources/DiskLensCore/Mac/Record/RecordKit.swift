#if os(macOS)
import AVFoundation
import AppKit
import CoreImage
import CoreMedia
import Foundation

// MARK: - Options

/// What a recording captures. Audio (computer and/or microphone) is chosen separately.
public enum RecordingMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case screen, camera, screenAndCamera
    public var id: Self { self }
    public var includesScreen: Bool { self != .camera }
    public var includesCamera: Bool { self != .screen }
}

public enum OverlayShape: String, CaseIterable, Codable, Sendable, Identifiable {
    case circle, square, rectangle
    public var id: Self { self }
    /// Circles and squares keep equal sides in pixels.
    public var isSquare: Bool { self != .rectangle }
}

/// Where the camera sits on top of the screen recording, in fractions of the output (origin top-left).
/// Circles and squares are drawn with equal sides: the largest square that fits `frame`, centred in it.
public struct CameraOverlay: Codable, Equatable, Sendable {
    public var shape: OverlayShape
    public var frame: CGRect
    /// Shows the camera like a mirror (as in a video call). Off records it as others see you.
    public var mirrored: Bool

    public init(shape: OverlayShape = .circle, frame: CGRect, mirrored: Bool = true) {
        self.shape = shape
        self.frame = frame
        self.mirrored = mirrored
    }

    /// Bottom-right corner, about a quarter of the height (rectangles are 4:3).
    public static func standard(shape: OverlayShape = .circle, aspect: CGFloat) -> CameraOverlay {
        let a = max(0.2, aspect)
        let h: CGFloat = shape == .rectangle ? 0.28 : 0.3
        let w = shape == .rectangle ? h * 4 / 3 / a : h / a
        let margin: CGFloat = 0.035
        return CameraOverlay(shape: shape, frame: CGRect(x: 1 - w - margin / a, y: 1 - h - margin, width: w, height: h))
    }

    /// The overlay in pixels (origin top-left) inside an output of `size`.
    public func pixelRect(in size: CGSize) -> CGRect {
        var r = CGRect(x: frame.minX * size.width, y: frame.minY * size.height,
                       width: frame.width * size.width, height: frame.height * size.height)
        if shape.isSquare {
            let side = min(r.width, r.height)
            r = CGRect(x: r.midX - side / 2, y: r.midY - side / 2, width: side, height: side)
        }
        return r.integral.intersection(CGRect(origin: .zero, size: size))
    }

    /// Kept inside the output, at least 6% of the shorter side, and square in pixels for circles and squares.
    public func normalized(aspect: CGFloat) -> CameraOverlay {
        let a = max(0.2, aspect)
        var f = frame.standardized
        let minH: CGFloat = a >= 1 ? 0.06 : 0.06 * a
        f.size.height = min(1, max(minH, f.height))
        f.size.width = min(1, max(minH / a, f.width))
        if shape.isSquare {
            // Equal pixel sides: width * aspect == height.
            let side = min(f.width * a, f.height)
            f.size = CGSize(width: side / a, height: side)
        }
        f.origin.x = min(max(0, f.minX), 1 - f.width)
        f.origin.y = min(max(0, f.minY), 1 - f.height)
        var copy = self
        copy.frame = f
        return copy
    }

    /// Same place and size, new shape.
    public func reshaped(to new: OverlayShape, aspect: CGFloat) -> CameraOverlay {
        var copy = self
        copy.shape = new
        if new == .rectangle, shape.isSquare {
            // Widen to 4:3 around the same centre.
            let w = frame.height * 4 / 3 / max(0.2, aspect)
            copy.frame = CGRect(x: frame.midX - w / 2, y: frame.minY, width: w, height: frame.height)
        }
        return copy.normalized(aspect: aspect)
    }
}

/// Output pixel size: the source size, scaled down to fit H.264's limits (3840 × 2160), with even sides.
public enum RecordingSize {
    public static func fit(_ size: CGSize, maxLong: CGFloat = 3840, maxShort: CGFloat = 2160) -> CGSize {
        let long = max(size.width, size.height), short = min(size.width, size.height)
        guard long > 0, short > 0 else { return CGSize(width: 1280, height: 720) }
        let scale = min(1, maxLong / long, maxShort / short)
        func even(_ v: CGFloat) -> CGFloat { max(2, (v * scale / 2).rounded(.down) * 2) }
        return CGSize(width: even(size.width), height: even(size.height))
    }

    /// A bitrate that keeps screen text sharp without making huge files.
    public static func bitrate(for size: CGSize, fps: Int) -> Int {
        let bits = Double(size.width * size.height) * Double(fps) * 0.12
        return Int(min(40_000_000, max(2_500_000, bits)))
    }
}

// MARK: - Compositing

/// Draws the screen (or nothing) with the camera on top, in a circle, square or rectangle with a thin light border.
public final class FrameCompositor {
    private let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private var cache: (key: String, mask: CIImage, ring: CIImage)?

    public init() {}

    /// Renders into `output`. `screen` is stretched to the output (they share an aspect ratio);
    /// with no overlay the camera fills the whole frame.
    public func render(screen: CVPixelBuffer?, camera: CVPixelBuffer?, overlay: CameraOverlay?, mirrored: Bool = true,
                       clicks: [(CGPoint, Double)] = [], keys: String? = nil, into output: CVPixelBuffer) {
        let W = CGFloat(CVPixelBufferGetWidth(output)), H = CGFloat(CVPixelBufferGetHeight(output))
        let bounds = CGRect(x: 0, y: 0, width: W, height: H)
        var image = CIImage(color: .black).cropped(to: bounds)

        if let screen {
            let s = CIImage(cvPixelBuffer: screen)
            image = s.transformed(by: CGAffineTransform(scaleX: W / s.extent.width, y: H / s.extent.height)).composited(over: image)
        }

        if let camera {
            let cam = CIImage(cvPixelBuffer: camera)
            if let overlay {
                let top = overlay.pixelRect(in: bounds.size)
                if top.width >= 4, top.height >= 4 {
                    let r = CGRect(x: top.minX, y: H - top.maxY, width: top.width, height: top.height) // Core Image is bottom-up
                    let filled = Self.aspectFill(cam, in: r, mirrored: overlay.mirrored)
                    let (mask, ring) = shapeImages(shape: overlay.shape, rect: r)
                    let blend = CIFilter(name: "CIBlendWithMask", parameters: [
                        kCIInputImageKey: filled, kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: mask,
                    ])
                    if let out = blend?.outputImage { image = ring.composited(over: out) }
                }
            } else {
                image = Self.aspectFill(cam, in: bounds, mirrored: mirrored).composited(over: image)
            }
        }

        for (p, age) in clicks {
            let side = max(40, min(W, H) * 0.075) * (0.5 + 0.5 * age), dot = clickImage
            image = dot.transformed(by: CGAffineTransform(scaleX: side / dot.extent.width, y: side / dot.extent.height))
                .transformed(by: CGAffineTransform(translationX: p.x * W - side / 2, y: (1 - p.y) * H - side / 2))
                .applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1 - age)])
                .composited(over: image)
        }
        if let keys {
            let pill = keyImage(keys, height: max(28, min(W, H) * 0.06))
            image = pill.transformed(by: CGAffineTransform(translationX: ((W - pill.extent.width) / 2).rounded(), y: (H * 0.06).rounded())).composited(over: image)
        }

        context.render(image.cropped(to: bounds), to: output, bounds: bounds, colorSpace: colorSpace)
    }

    /// A yellow ring, easy to see on light and dark.
    private lazy var clickImage: CIImage = {
        let ctx = CGContext(data: nil, width: 160, height: 160, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let r = CGRect(x: 12, y: 12, width: 136, height: 136)
        ctx.setFillColor(CGColor(red: 1, green: 0.78, blue: 0.1, alpha: 0.35)); ctx.fillEllipse(in: r)
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.35)); ctx.setLineWidth(16); ctx.strokeEllipse(in: r)
        ctx.setStrokeColor(CGColor(red: 1, green: 0.78, blue: 0.1, alpha: 1)); ctx.setLineWidth(10); ctx.strokeEllipse(in: r)
        return CIImage(cgImage: ctx.makeImage()!)
    }()

    private var keyCache: (String, CIImage)?
    private func keyImage(_ text: String, height: CGFloat) -> CIImage {
        if let k = keyCache, k.0 == text { return k.1 }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: height * 0.55, weight: .semibold), .foregroundColor: NSColor.white]))
        let width = CTLineGetTypographicBounds(line, nil, nil, nil) + height * 0.8
        let ctx = CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.78))
        ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: Int(width), height: Int(height)), cornerWidth: height * 0.25, cornerHeight: height * 0.25, transform: nil))
        ctx.fillPath()
        ctx.textPosition = CGPoint(x: height * 0.4, y: height * 0.3)
        CTLineDraw(line, ctx)
        let image = CIImage(cgImage: ctx.makeImage()!)
        keyCache = (text, image)
        return image
    }

    /// Scales `image` to cover `rect` and crops the overflow, centred.
    static func aspectFill(_ image: CIImage, in rect: CGRect, mirrored: Bool) -> CIImage {
        var img = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        if mirrored {
            img = img.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -img.extent.width, y: 0))
        }
        let scale = max(rect.width / img.extent.width, rect.height / img.extent.height)
        img = img.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let dx = rect.midX - img.extent.midX, dy = rect.midY - img.extent.midY
        return img.transformed(by: CGAffineTransform(translationX: dx, y: dy)).cropped(to: rect)
    }

    /// White-on-black mask and a soft border for the shape, cached while the overlay stays put.
    private func shapeImages(shape: OverlayShape, rect: CGRect) -> (CIImage, CIImage) {
        let key = "\(shape.rawValue)-\(rect.integral)"
        if let cache, cache.key == key { return (cache.mask, cache.ring) }
        let w = Int(rect.width), h = Int(rect.height)
        let side = CGFloat(min(w, h))
        let line = max(2, (side * 0.012).rounded())
        let path: (CGRect) -> CGPath = { r in
            switch shape {
            case .circle: CGPath(ellipseIn: r, transform: nil)
            case .square, .rectangle:
                CGPath(roundedRect: r, cornerWidth: side * 0.07, cornerHeight: side * 0.07, transform: nil)
            }
        }
        func draw(_ body: (CGContext) -> Void) -> CIImage {
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            body(ctx)
            return CIImage(cgImage: ctx.makeImage()!).transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
        }
        let local = CGRect(x: 0, y: 0, width: w, height: h)
        let mask = draw { ctx in
            ctx.setFillColor(gray: 0, alpha: 1); ctx.fill(local)
            ctx.setFillColor(gray: 1, alpha: 1); ctx.addPath(path(local)); ctx.fillPath()
        }
        let ring = draw { ctx in
            ctx.setStrokeColor(gray: 1, alpha: 0.85); ctx.setLineWidth(line)
            ctx.addPath(path(local.insetBy(dx: line / 2, dy: line / 2))); ctx.strokePath()
        }
        cache = (key, mask, ring)
        return (mask, ring)
    }
}

// MARK: - Writing

public enum RecordingError: LocalizedError {
    case nothingRecorded, writer(String), noScreen, noCamera, noMicrophone, permission(String)
    public var errorDescription: String? {
        switch self {
        case .nothingRecorded: "Nothing was recorded. Try again, and keep the recording going for at least a second."
        case let .writer(m): "The video couldn't be saved: \(m)"
        case .noScreen: "That screen or window isn't available any more. Choose it again."
        case .noCamera: "No camera was found. Connect one, or choose Screen only."
        case .noMicrophone: "That microphone isn't available any more. Choose another one."
        case let .permission(m): m
        }
    }
}

/// Writes video frames and up to two audio tracks (computer and microphone) to an MP4.
/// Not thread-safe: call it from one serial queue. Times are host-clock times, as both capture APIs deliver them.
public final class RecordingWriter {
    public let url: URL
    public let size: CGSize
    private let fps: Int
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let systemInput: AVAssetWriterInput?
    private let micInput: AVAssetWriterInput?
    public private(set) var startTime: CMTime?
    public private(set) var lastVideoTime: CMTime = .invalid
    public private(set) var framesWritten = 0
    private var pauses = PauseMap()
    private var soundEnd: [AudioSource: CMTime] = [:]
    /// Sound sources whose next buffer must land exactly (at the start and after a pause).
    private var exact: Set<AudioSource> = [.system, .microphone]

    public var audioTrackCount: Int { (systemInput == nil ? 0 : 1) + (micInput == nil ? 0 : 1) }

    public init(url: URL, size: CGSize, fps: Int, systemAudio: Bool, microphone: Bool) throws {
        self.url = url
        self.size = size
        self.fps = fps
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: RecordingSize.bitrate(for: size, fps: fps),
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: fps,
            ],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        videoInput.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ])
        guard writer.canAdd(videoInput) else { throw RecordingError.writer("video track") }
        writer.add(videoInput)

        func audio() -> AVAssetWriterInput {
            var layout = AudioChannelLayout()
            layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 160_000,
                AVChannelLayoutKey: Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size),
            ])
            input.expectsMediaDataInRealTime = true
            return input
        }
        systemInput = systemAudio ? audio() : nil
        micInput = microphone ? audio() : nil
        for input in [systemInput, micInput].compactMap({ $0 }) where writer.canAdd(input) { writer.add(input) }
        guard writer.startWriting() else { throw RecordingError.writer(writer.error?.localizedDescription ?? "couldn't start") }
    }

    /// Frames closer together than this are skipped (keeps the rate near `fps` when two sources drive it).
    private var minGap: CMTime { CMTime(seconds: 0.7 / Double(max(1, fps)), preferredTimescale: 600_000) }

    public var isPaused: Bool { pauses.isPaused }
    /// Nothing between a pause and the next resume is in the file; picture and sound continue together after it.
    public func pause(at time: CMTime) { pauses.pause(at: time) }
    public func resume(at time: CMTime) { pauses.resume(at: time); exact = [.system, .microphone] }

    /// Moves a late frame just after the last one, so the newest picture is never lost.
    func nextTime(_ time: CMTime) -> CMTime {
        guard lastVideoTime.isValid, let t = pauses.map(time), CMTimeCompare(t, lastVideoTime + minGap) < 0 else { return time }
        return time + (lastVideoTime + minGap - t)
    }

    /// Whether a frame at `time` would be written (so the caller can skip compositing).
    public func wantsFrame(at time: CMTime) -> Bool {
        guard writer.status == .writing, videoInput.isReadyForMoreMediaData, let time = pauses.map(time) else { return false }
        if lastVideoTime.isValid, CMTimeCompare(time, lastVideoTime + minGap) < 0 { return false }
        return true
    }

    /// Fills a fresh buffer with `draw` and appends it.
    @discardableResult
    public func appendFrame(at time: CMTime, draw: (CVPixelBuffer) -> Void) -> Bool {
        guard wantsFrame(at: time), let pool = adaptor.pixelBufferPool else { return false }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return false }
        draw(buffer)
        return append(buffer, at: time)
    }

    /// Appends a ready buffer of the output size (screen-only recordings skip compositing).
    @discardableResult
    public func appendFrame(_ buffer: CVPixelBuffer, at time: CMTime) -> Bool {
        guard wantsFrame(at: time) else { return false }
        return append(buffer, at: time)
    }

    private func append(_ buffer: CVPixelBuffer, at captured: CMTime) -> Bool {
        guard let time = pauses.map(captured) else { return false }
        if startTime == nil {
            writer.startSession(atSourceTime: time)
            startTime = time
        }
        guard adaptor.append(buffer, withPresentationTime: time) else { return false }
        lastVideoTime = time
        framesWritten += 1
        return true
    }

    public enum AudioSource: Sendable { case system, microphone }

    /// Audio before the first video frame is dropped, so sound and picture start together.
    public func appendAudio(_ sample: CMSampleBuffer, from source: AudioSource) {
        guard let start = startTime, writer.status == .writing,
              let input = source == .system ? systemInput : micInput, input.isReadyForMoreMediaData else { return }
        // Sound that reaches into a pause is left out whole, so it can't overlap what comes after.
        let pts = sample.presentationTimeStamp
        guard let time = pauses.map(pts), pauses.map(pts + sample.duration) != nil, CMTimeCompare(time, start) >= 0 else { return }
        // The encoder closes small gaps in sound, which would slowly pull it ahead of the picture. Fill them with silence.
        let from = soundEnd[source] ?? start, gap = (time - from).seconds
        // Exact after a pause; otherwise a few milliseconds of clock difference are left alone until they add up.
        let slack = exact.contains(source) ? 0.0005 : 0.02
        if gap < -slack { return }
        exact.remove(source)
        if gap > slack {
            for part in sample.silence(from: from, seconds: gap) { guard input.isReadyForMoreMediaData, input.append(part) else { return } ; soundEnd[source] = part.presentationTimeStamp + part.duration }
        }
        if input.isReadyForMoreMediaData, input.append(sample.moved(to: time)) { soundEnd[source] = time + sample.duration }
    }

    /// Ends the file at `end` (so a still screen at the end isn't cut short) and closes it.
    public func finish(at end: CMTime?) async throws {
        guard startTime != nil, framesWritten > 0 else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw RecordingError.nothingRecorded
        }
        var stop = lastVideoTime
        if let end = end.map(pauses.clamp), CMTimeCompare(end, stop) > 0 { stop = end }
        writer.endSession(atSourceTime: stop)
        videoInput.markAsFinished()
        systemInput?.markAsFinished()
        micInput?.markAsFinished()
        await writer.finishWriting(); WriterLeftovers.remove(for: writer.outputURL)
        if writer.status != .completed { throw RecordingError.writer(writer.error?.localizedDescription ?? "unknown error") }
    }
}

// MARK: - Mixing computer audio and microphone into one track

public enum AudioMixdown {
    /// Rewrites a recording with several audio tracks so it has one mixed track (many players and sites
    /// only play the first). The video is copied as is, not re-encoded.
    public static func mix(_ input: URL, to output: URL, volumes: [Float] = [0.8, 1.0]) async throws {
        let asset = AVURLAsset(url: input)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let video = videoTracks.first, !audioTracks.isEmpty else { throw RecordingError.writer("no tracks to mix") }

        let reader = try AVAssetReader(asset: asset)
        let videoOut = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
        videoOut.alwaysCopiesSampleData = false
        let audioOut = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        let mix = AVMutableAudioMix()
        mix.inputParameters = audioTracks.enumerated().map { i, track in
            let p = AVMutableAudioMixInputParameters(track: track)
            p.setVolume(i < volumes.count ? volumes[i] : 1, at: .zero)
            return p
        }
        audioOut.audioMix = mix
        guard reader.canAdd(videoOut), reader.canAdd(audioOut) else { throw RecordingError.writer("can't read the recording") }
        reader.add(videoOut)
        reader.add(audioOut)

        try? FileManager.default.removeItem(at: output)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let formatHint = try await video.load(.formatDescriptions).first
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: formatHint)
        if let transform = try? await video.load(.preferredTransform) { videoIn.transform = transform }
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        let audioIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000,
            AVChannelLayoutKey: Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size),
        ])
        guard writer.canAdd(videoIn), writer.canAdd(audioIn) else { throw RecordingError.writer("can't write the mixed file") }
        writer.add(videoIn)
        writer.add(audioIn)

        guard reader.startReading() else { throw RecordingError.writer(reader.error?.localizedDescription ?? "read failed") }
        guard writer.startWriting() else { throw RecordingError.writer(writer.error?.localizedDescription ?? "write failed") }
        writer.startSession(atSourceTime: .zero)

        await withTaskGroup(of: Void.self) { group in
            for (input, output, label) in [(videoIn, videoOut as AVAssetReaderOutput, "v"), (audioIn, audioOut as AVAssetReaderOutput, "a")] {
                group.addTask {
                    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                        let queue = DispatchQueue(label: "disklens.mixdown.\(label)")
                        var finished = false
                        input.requestMediaDataWhenReady(on: queue) {
                            while input.isReadyForMoreMediaData, !finished {
                                if let sample = output.copyNextSampleBuffer(), input.append(sample) { continue }
                                finished = true
                                input.markAsFinished()
                                done.resume()
                            }
                        }
                    }
                }
            }
        }
        await writer.finishWriting(); WriterLeftovers.remove(for: writer.outputURL)
        if reader.status == .failed || writer.status != .completed {
            try? FileManager.default.removeItem(at: output)
            throw RecordingError.writer(writer.error?.localizedDescription ?? reader.error?.localizedDescription ?? "mixing failed")
        }
    }
}

// MARK: - Naming

public enum RecordingFiles {
    public static var defaultFolder: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("DiskLens Recordings")
    }

    /// "Recording 2026-12-03 at 14.05.09.mp4", never overwriting an existing file.
    public static func newURL(in folder: URL, date: Date = Date()) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let base = "Recording \(f.string(from: date))"
        var url = folder.appendingPathComponent(base + ".mp4")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) (\(n)).mp4")
            n += 1
        }
        return url
    }

    public struct RenameError: LocalizedError {
        public let errorDescription: String?
    }

    /// Renames a recording in its folder and returns the new URL. Never replaces another file; ".mp4" is kept.
    @discardableResult
    public static func rename(_ source: URL, to raw: String) throws -> URL {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix(".mp4") { name = String(name.dropLast(4)).trimmingCharacters(in: .whitespaces) }
        guard !name.isEmpty else { throw RenameError(errorDescription: "Enter a name.") }
        guard !name.contains("/"), !name.contains(":"), !name.hasPrefix(".") else {
            throw RenameError(errorDescription: "Names can't contain “/” or “:” or start with a dot.")
        }
        guard name.utf8.count <= 240 else { throw RenameError(errorDescription: "That name is too long.") }
        let dest = source.deletingLastPathComponent().appendingPathComponent(name + "." + (source.pathExtension.isEmpty ? "mp4" : source.pathExtension))
        guard dest.lastPathComponent != source.lastPathComponent else { return source }
        let caseOnly = dest.path.lowercased() == source.path.lowercased()
        if !caseOnly, FileManager.default.fileExists(atPath: dest.path) {
            throw RenameError(errorDescription: "There's already a recording called “\(name)”.")
        }
        // RENAME_EXCL refuses to replace an existing file; a change of capitals alone needs a plain rename.
        let result = source.path.withCString { from in
            dest.path.withCString { to in caseOnly ? Darwin.rename(from, to) : renamex_np(from, to, UInt32(RENAME_EXCL)) }
        }
        guard result == 0 else {
            let reason = errno == EEXIST ? "a file with that name already exists" : String(cString: strerror(errno))
            throw RenameError(errorDescription: "Couldn't rename it: \(reason).")
        }
        return dest
    }
}
#endif
