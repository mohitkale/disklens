#if os(macOS)
import AppKit
import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

// MARK: - What can be recorded

public enum CaptureTarget: Hashable, Sendable {
    case display(CGDirectDisplayID)
    case window(CGWindowID)
    /// Part of a display, in that display's points with the origin at its top-left.
    case area(CGDirectDisplayID, CGRect)
}

public struct DisplayChoice: Identifiable, Hashable, Sendable {
    public let id: CGDirectDisplayID
    public let name: String
    /// Size in points.
    public let size: CGSize
    public init(id: CGDirectDisplayID, name: String, size: CGSize) {
        self.id = id
        self.name = name
        self.size = size
    }
}

public struct WindowChoice: Identifiable, Hashable, Sendable {
    public let id: CGWindowID
    public let app: String
    public let title: String
    public let size: CGSize
    public var label: String { title.isEmpty ? app : "\(app): \(title)" }
}

public enum CaptureSources {
    /// Screen recording permission (System Settings → Privacy & Security → Screen & System Audio Recording).
    public static var hasScreenAccess: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows the system prompt the first time; afterwards macOS only offers System Settings.
    @discardableResult
    public static func requestScreenAccess() -> Bool { CGRequestScreenCaptureAccess() }

    public static func load() async throws -> (displays: [DisplayChoice], windows: [WindowChoice]) {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let names = await MainActor.run {
            Dictionary(NSScreen.screens.compactMap { s -> (CGDirectDisplayID, String)? in
                guard let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
                return (CGDirectDisplayID(n.uint32Value), s.localizedName)
            }, uniquingKeysWith: { a, _ in a })
        }
        let main = CGMainDisplayID()
        let displays = content.displays
            .sorted { ($0.displayID == main ? 0 : 1, $0.frame.minX) < ($1.displayID == main ? 0 : 1, $1.frame.minX) }
            .map { DisplayChoice(id: $0.displayID, name: names[$0.displayID] ?? "Display \($0.displayID)",
                                 size: CGSize(width: $0.width, height: $0.height)) }
        let me = ProcessInfo.processInfo.processIdentifier
        let windows = content.windows.filter { w in
            w.windowLayer == 0 && w.isOnScreen && w.frame.width >= 160 && w.frame.height >= 100
                && w.owningApplication.map { $0.processID != me && !$0.applicationName.isEmpty } == true
        }
        .map { WindowChoice(id: $0.windowID, app: $0.owningApplication?.applicationName ?? "", title: $0.title ?? "", size: $0.frame.size) }
        .sorted { ($0.app.lowercased(), $0.title) < ($1.app.lowercased(), $1.title) }
        return (displays, windows)
    }

    /// A still of what will be recorded, for positioning the camera (DiskLens's own windows left out).
    public static func preview(of target: CaptureTarget, maxWidth: CGFloat = 1200) async -> CGImage? {
        guard hasScreenAccess, let (filter, config, _) = try? await ScreenRecorder.streamSetup(for: target, fps: 1, showCursor: false) else { return nil }
        let scale = min(1, maxWidth / CGFloat(config.width))
        config.width = max(2, Int(CGFloat(config.width) * scale))
        config.height = max(2, Int(CGFloat(config.height) * scale))
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    public static var cameras: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera],
                                         mediaType: .video, position: .unspecified).devices
    }

    public static var microphones: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
    }
}

// MARK: - Recorder

/// Records the screen (a display, a window or part of a display), the camera, or both with the camera
/// on top, plus computer audio and a microphone. DiskLens's own windows (its controls) are never recorded.
/// Everything is written to a local MP4; nothing leaves the Mac.
public final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate,
    AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {

    public struct Settings: Sendable {
        public var mode: RecordingMode
        public var target: CaptureTarget?
        public var systemAudio: Bool
        public var microphoneID: String?
        public var cameraID: String?
        public var overlay: CameraOverlay
        /// For camera-only recordings.
        public var mirrorCamera: Bool
        public var fps: Int
        public var showCursor: Bool

        public init(mode: RecordingMode, target: CaptureTarget?, systemAudio: Bool, microphoneID: String?, cameraID: String?,
                    overlay: CameraOverlay, mirrorCamera: Bool = false, fps: Int = 30, showCursor: Bool = true) {
            self.mode = mode
            self.target = target
            self.systemAudio = systemAudio
            self.microphoneID = microphoneID
            self.cameraID = cameraID
            self.overlay = overlay
            self.mirrorCamera = mirrorCamera
            self.fps = fps
            self.showCursor = showCursor
        }
    }

    /// Called (on a background queue) when capture ends on its own: the window closed, the display went away,
    /// or recording was stopped from the system's menu bar. Call `stop()` to save what was recorded.
    public var onInterrupted: ((Error?) -> Void)?
    public private(set) var outputSize: CGSize = .zero

    private let queue = DispatchQueue(label: "disklens.recorder", qos: .userInteractive)
    private let sessionQueue = DispatchQueue(label: "disklens.recorder.session")
    private var settings: Settings?
    private var stream: SCStream?
    private var session: AVCaptureSession?
    private var sessionClock: CMClock?
    private var writer: RecordingWriter?
    private let compositor = FrameCompositor()
    private var latestScreen: CVPixelBuffer?
    private var latestCamera: CVPixelBuffer?
    private var finalURL: URL?
    private var heard = RecordingLevels()
    private var effects = CaptureEffects()
    private var effectsUsed = false
    private var effectsTimer: DispatchSourceTimer?

    public override init() { super.init() }

    // MARK: Start

    public func start(_ settings: Settings, to url: URL) async throws {
        self.settings = settings
        finalURL = url
        let mic = settings.microphoneID.flatMap { AVCaptureDevice(uniqueID: $0) }
        if settings.microphoneID != nil, mic == nil { throw RecordingError.noMicrophone }
        let camera = settings.mode.includesCamera ? (settings.cameraID.flatMap { AVCaptureDevice(uniqueID: $0) } ?? CaptureSources.cameras.first) : nil
        if settings.mode.includesCamera, camera == nil { throw RecordingError.noCamera }

        // Screen (or, for camera-only with computer audio, a tiny stream that only carries the sound).
        var size = CGSize(width: 1280, height: 720)
        if settings.mode.includesScreen {
            guard let target = settings.target else { throw RecordingError.noScreen }
            let (filter, config, pixels) = try await Self.streamSetup(for: target, fps: settings.fps, showCursor: settings.showCursor)
            size = RecordingSize.fit(pixels)
            config.width = Int(size.width)
            config.height = Int(size.height)
            config.capturesAudio = settings.systemAudio
            configureAudio(config)
            stream = SCStream(filter: filter, configuration: config, delegate: self)
        } else if settings.systemAudio {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard let display = content.displays.first else { throw RecordingError.noScreen }
            let config = SCStreamConfiguration()
            config.width = 16
            config.height = 16
            config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            config.capturesAudio = true
            configureAudio(config)
            stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: config, delegate: self)
        }

        // Camera and microphone.
        if camera != nil || mic != nil {
            let session = AVCaptureSession()
            session.beginConfiguration()
            if let camera {
                for preset in [AVCaptureSession.Preset.hd1920x1080, .hd1280x720, .high] where session.canSetSessionPreset(preset) {
                    session.sessionPreset = preset
                    break
                }
                let input = try AVCaptureDeviceInput(device: camera)
                guard session.canAddInput(input) else { throw RecordingError.noCamera }
                session.addInput(input)
                let out = AVCaptureVideoDataOutput()
                out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                out.alwaysDiscardsLateVideoFrames = true
                out.setSampleBufferDelegate(self, queue: queue)
                if session.canAddOutput(out) { session.addOutput(out) }
            }
            if let mic {
                let input = try AVCaptureDeviceInput(device: mic)
                guard session.canAddInput(input) else { throw RecordingError.noMicrophone }
                session.addInput(input)
                let out = AVCaptureAudioDataOutput()
                out.audioSettings = [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                    AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
                ]
                out.setSampleBufferDelegate(self, queue: queue)
                if session.canAddOutput(out) { session.addOutput(out) }
            }
            session.commitConfiguration()
            if let camera, !settings.mode.includesScreen {
                let d = CMVideoFormatDescriptionGetDimensions(camera.activeFormat.formatDescription)
                size = RecordingSize.fit(CGSize(width: CGFloat(d.width), height: CGFloat(d.height)))
            }
            self.session = session
            sessionClock = session.synchronizationClock
        }

        outputSize = size
        let bothAudio = settings.systemAudio && mic != nil
        let writeURL = bothAudio ? FileManager.default.temporaryDirectory.appendingPathComponent("DiskLens-\(UUID().uuidString).mp4") : url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let writer = try RecordingWriter(url: writeURL, size: size, fps: settings.fps, systemAudio: settings.systemAudio, microphone: mic != nil)
        queue.sync { self.writer = writer }

        if let session {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                sessionQueue.async { session.startRunning(); done.resume() }
            }
        }
        if let stream {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            if settings.systemAudio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
            do {
                try await stream.startCapture()
            } catch {
                await teardown()
                throw RecordingError.permission("Screen recording didn't start: \(error.localizedDescription)")
            }
        }
    }

    private func configureAudio(_ config: SCStreamConfiguration) {
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
    }

    /// Filter, configuration and full pixel size for a target. DiskLens's own windows are excluded.
    static func streamSetup(for target: CaptureTarget, fps: Int, showCursor: Bool) async throws -> (SCContentFilter, SCStreamConfiguration, CGSize) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let config = SCStreamConfiguration()
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.showsCursor = showCursor
        config.queueDepth = 6
        let filter: SCContentFilter
        let points: CGSize
        switch target {
        case let .display(id):
            guard let d = content.displays.first(where: { $0.displayID == id }) else { throw RecordingError.noScreen }
            filter = SCContentFilter(display: d, excludingApplications: me, exceptingWindows: [])
            points = CGSize(width: d.width, height: d.height)
        case let .window(id):
            guard let w = content.windows.first(where: { $0.windowID == id }) else { throw RecordingError.noScreen }
            filter = SCContentFilter(desktopIndependentWindow: w)
            points = w.frame.size
        case let .area(id, rect):
            guard let d = content.displays.first(where: { $0.displayID == id }) else { throw RecordingError.noScreen }
            filter = SCContentFilter(display: d, excludingApplications: me, exceptingWindows: [])
            let r = rect.intersection(CGRect(x: 0, y: 0, width: d.width, height: d.height))
            guard r.width >= 16, r.height >= 16 else { throw RecordingError.noScreen }
            config.sourceRect = r
            points = r.size
        }
        let scale = CGFloat(filter.pointPixelScale)
        let pixels = CGSize(width: points.width * scale, height: points.height * scale)
        config.width = Int(pixels.width)
        config.height = Int(pixels.height)
        return (filter, config, pixels)
    }

    // MARK: Stop

    /// Stops capturing and saves the file (mixing computer audio and microphone into one track when both were on).
    public func stop() async throws -> URL {
        await teardown()
        let writer: RecordingWriter? = queue.sync {
            effectsTimer?.cancel()
            effectsTimer = nil
            let w = self.writer
            self.writer = nil
            latestScreen = nil
            latestCamera = nil
            return w
        }
        guard let writer, let finalURL else { throw RecordingError.nothingRecorded }
        try await writer.finish(at: CMClockGetTime(CMClockGetHostTimeClock()))
        if writer.url != finalURL {
            defer { try? FileManager.default.removeItem(at: writer.url) }
            try await AudioMixdown.mix(writer.url, to: finalURL)
        }
        return finalURL
    }

    private func teardown() async {
        if let stream { try? await stream.stopCapture() }
        stream = nil
        if let session {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                sessionQueue.async { session.stopRunning(); done.resume() }
            }
        }
        session = nil
    }

    // MARK: Samples (all on `queue`)

    public func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let writer, let settings, sample.isValid else { return }
        switch type {
        case .screen:
            guard settings.mode.includesScreen, Self.isCompleteFrame(sample), let pixels = sample.imageBuffer else { return }
            let time = sample.presentationTimeStamp
            latestScreen = pixels
            if settings.mode == .screen {
                if effects.isEmpty { writer.appendFrame(pixels, at: effectsUsed ? writer.nextTime(time) : time) } else { composeEffects(at: time) }
            } else {
                composeScreenAndCamera(at: time)
            }
        case .audio:
            if !writer.isPaused { heard.add(AudioLevel.decibels(sample), from: .system) }
            writer.appendAudio(sample, from: .system)
        default:
            break
        }
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        onInterrupted?(error)
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let writer, let settings else { return }
        if output is AVCaptureVideoDataOutput {
            guard let pixels = sample.imageBuffer else { return }
            latestCamera = pixels
            let time = hostTime(sample.presentationTimeStamp)
            if settings.mode == .camera {
                let mirror = settings.mirrorCamera
                writer.appendFrame(at: time) { out in compositor.render(screen: nil, camera: pixels, overlay: nil, mirrored: mirror, into: out) }
            } else {
                composeScreenAndCamera(at: time)
            }
        } else if output is AVCaptureAudioDataOutput {
            if !writer.isPaused { heard.add(AudioLevel.decibels(sample), from: .microphone) }
            writer.appendAudio(retimedToHost(sample), from: .microphone)
        }
    }

    /// Driven by both screen and camera frames, so the camera keeps moving while the screen is still.
    private func composeScreenAndCamera(at time: CMTime) {
        guard let writer, let settings, let screen = latestScreen, writer.wantsFrame(at: time) else { return }
        let camera = latestCamera, seen = effects.visible(at: time.seconds)
        writer.appendFrame(at: time) { out in compositor.render(screen: screen, camera: camera, overlay: settings.overlay, clicks: seen.clicks, keys: seen.keys, into: out) }
    }

    private func composeEffects(at captured: CMTime) {
        guard let writer, let screen = latestScreen else { return }
        let time = writer.nextTime(captured), seen = effects.visible(at: time.seconds)
        writer.appendFrame(at: time) { out in compositor.render(screen: screen, camera: nil, overlay: nil, clicks: seen.clicks, keys: seen.keys, into: out) }
    }

    // MARK: Pause, levels, clicks and shortcuts

    public func pause() { let t = CMClockGetTime(CMClockGetHostTimeClock()); queue.async { self.writer?.pause(at: t) } }

    public func resume() {
        let t = CMClockGetTime(CMClockGetHostTimeClock())
        queue.async {
            self.writer?.resume(at: t)
            // The screen may have changed during the pause and be still now.
            guard self.settings?.mode.includesScreen == true else { return }
            self.redraw()
        }
    }

    public var levels: RecordingLevels { queue.sync { heard } }
    /// How big the file is so far.
    public var bytesWritten: Int64 {
        queue.sync { writer?.url }.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.size] as? Int64 } ?? 0
    }
    public var captureSession: AVCaptureSession? { session }

    /// `point` is in screen coordinates from the top left of the main display.
    public func click(at point: CGPoint) {
        guard let frame = targetFrame, frame.width > 0, frame.height > 0 else { return }
        let p = CGPoint(x: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height)
        show { $0.click(p, at: $1) }
    }
    public func press(_ shortcut: String) { show { $0.press(shortcut, at: $1) } }

    private func show(_ add: @escaping (inout CaptureEffects, Double) -> Void) {
        let t = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        queue.async {
            self.effectsUsed = true
            add(&self.effects, t)
            guard self.effectsTimer == nil, !self.effects.isEmpty else { return }
            // A still screen sends no frames, so the ring needs its own until it has faded.
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: 1.0 / 30)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                self.redraw()
                if self.effects.isEmpty { self.effectsTimer?.cancel(); self.effectsTimer = nil }
            }
            self.effectsTimer = timer
            timer.resume()
        }
    }

    private func redraw() {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        if settings?.mode == .screen { composeEffects(at: now) } else { composeScreenAndCamera(at: now) }
    }

    /// Where the recorded part is on screen right now (windows move).
    private var targetFrame: CGRect? {
        switch settings?.target {
        case let .display(id): CGDisplayBounds(id)
        case let .area(id, rect): rect.offsetBy(dx: CGDisplayBounds(id).minX, dy: CGDisplayBounds(id).minY)
        case let .window(id):
            (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first?[kCGWindowBounds as String]
                .flatMap { CGRect(dictionaryRepresentation: $0 as! CFDictionary) }
        case nil: nil
        }
    }

    private static func isCompleteFrame(_ sample: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }

    // Camera and microphone times come from the capture session's clock; the screen's from the host clock.
    private func hostTime(_ t: CMTime) -> CMTime {
        guard let clock = sessionClock else { return t }
        let host = CMClockGetHostTimeClock()
        return CFEqual(clock, host) ? t : CMSyncConvertTime(t, from: clock, to: host)
    }

    private func retimedToHost(_ sample: CMSampleBuffer) -> CMSampleBuffer {
        sample.moved(to: hostTime(sample.presentationTimeStamp))
    }
}
#endif
