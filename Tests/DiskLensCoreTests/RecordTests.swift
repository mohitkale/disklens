#if os(macOS)
import AVFoundation
import CoreMedia
@testable import DiskLensCore
import XCTest

/// Recorder pieces that don't need screen, camera or microphone permission: layout, compositing, writing, mixing.
final class RecordTests: XCTestCase {
    // MARK: Layout

    func testSquareShapesStaySquareInPixels() {
        let o = CameraOverlay.standard(shape: .circle, aspect: 16.0 / 9).normalized(aspect: 16.0 / 9)
        let r = o.pixelRect(in: CGSize(width: 1920, height: 1080))
        XCTAssertEqual(r.width, r.height, accuracy: 1)
        XCTAssertGreaterThan(r.minX, 1920 / 2, "starts bottom-right")
        XCTAssertGreaterThan(r.minY, 1080 / 2)
        XCTAssertLessThanOrEqual(r.maxX, 1920)
        XCTAssertLessThanOrEqual(r.maxY, 1080)
    }

    func testNormalizeKeepsOverlayInside() {
        let wild = CameraOverlay(shape: .rectangle, frame: CGRect(x: 0.9, y: -0.3, width: 0.5, height: 0.4)).normalized(aspect: 16.0 / 9)
        XCTAssertGreaterThanOrEqual(wild.frame.minX, 0)
        XCTAssertGreaterThanOrEqual(wild.frame.minY, 0)
        XCTAssertLessThanOrEqual(wild.frame.maxX, 1.0001)
        XCTAssertLessThanOrEqual(wild.frame.maxY, 1.0001)
        let tiny = CameraOverlay(shape: .square, frame: CGRect(x: 0.5, y: 0.5, width: 0.001, height: 0.001)).normalized(aspect: 16.0 / 9)
        XCTAssertGreaterThanOrEqual(tiny.frame.height, 0.06 - 0.0001)
    }

    func testReshapeToRectangleWidens() {
        let a: CGFloat = 16.0 / 9
        let circle = CameraOverlay.standard(shape: .circle, aspect: a)
        let rect = circle.reshaped(to: .rectangle, aspect: a)
        let px = rect.pixelRect(in: CGSize(width: 1600, height: 900))
        XCTAssertEqual(px.width / px.height, 4.0 / 3, accuracy: 0.05)
        let back = rect.reshaped(to: .square, aspect: a).pixelRect(in: CGSize(width: 1600, height: 900))
        XCTAssertEqual(back.width, back.height, accuracy: 1)
    }

    func testSizeFitsH264Limits() {
        let s = RecordingSize.fit(CGSize(width: 5120, height: 2880))
        XCTAssertLessThanOrEqual(s.width, 3840)
        XCTAssertLessThanOrEqual(s.height, 2160)
        XCTAssertEqual(Int(s.width) % 2, 0)
        XCTAssertEqual(Int(s.height) % 2, 0)
        XCTAssertEqual(RecordingSize.fit(CGSize(width: 1001, height: 601)), CGSize(width: 1000, height: 600))
    }

    func testFileNamesNeverOverwrite() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dl-names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let first = RecordingFiles.newURL(in: dir, date: date)
        FileManager.default.createFile(atPath: first.path, contents: Data([1]))
        let second = RecordingFiles.newURL(in: dir, date: date)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(second.lastPathComponent.hasSuffix(" (2).mp4"))
    }

    func testRenameKeepsExtensionAndNeverOverwrites() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dl-rename-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("Recording A.mp4"), b = dir.appendingPathComponent("Demo.mp4")
        try Data("aaaa".utf8).write(to: a)
        try Data("bbbb".utf8).write(to: b)

        let renamed = try RecordingFiles.rename(a, to: "  Team update.mp4 ")
        XCTAssertEqual(renamed.lastPathComponent, "Team update.mp4")
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.path))
        XCTAssertEqual(try Data(contentsOf: renamed), Data("aaaa".utf8), "contents untouched")

        XCTAssertThrowsError(try RecordingFiles.rename(renamed, to: "Demo"), "must not replace another recording")
        XCTAssertEqual(try Data(contentsOf: b), Data("bbbb".utf8), "the other file is unchanged")
        XCTAssertEqual(try Data(contentsOf: renamed), Data("aaaa".utf8))

        let recased = try RecordingFiles.rename(renamed, to: "TEAM UPDATE")
        XCTAssertEqual(recased.lastPathComponent, "TEAM UPDATE.mp4")
        XCTAssertEqual(try Data(contentsOf: recased), Data("aaaa".utf8))

        for bad in ["", "   ", "a/b", "a:b", ".hidden"] {
            XCTAssertThrowsError(try RecordingFiles.rename(recased, to: bad), "rejects \(bad)")
        }
        XCTAssertEqual(try RecordingFiles.rename(recased, to: "TEAM UPDATE"), recased, "same name is a no-op")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(), ["Demo.mp4", "TEAM UPDATE.mp4"])
    }

    // MARK: Compositing

    func testCircleOverlayComposite() throws {
        let screen = try Self.solid(width: 640, height: 360, bgra: (255, 0, 0)) // blue
        let camera = try Self.solid(width: 320, height: 240, bgra: (0, 0, 255)) // red
        let out = try Self.solid(width: 640, height: 360, bgra: (0, 0, 0))
        let overlay = CameraOverlay(shape: .circle, frame: CGRect(x: 0.5, y: 0.2, width: 0.3, height: 0.6), mirrored: true)
            .normalized(aspect: 640.0 / 360)
        FrameCompositor().render(screen: screen, camera: camera, overlay: overlay, into: out)
        let r = overlay.pixelRect(in: CGSize(width: 640, height: 360))
        XCTAssertTrue(Self.isRed(Self.pixel(out, Int(r.midX), Int(r.midY))), "camera inside the circle")
        XCTAssertTrue(Self.isBlue(Self.pixel(out, Int(r.minX) + 3, Int(r.minY) + 3)), "screen in the circle's corner")
        XCTAssertTrue(Self.isBlue(Self.pixel(out, 20, 20)), "screen elsewhere")
    }

    func testRectangleOverlayFillsCorners() throws {
        let screen = try Self.solid(width: 640, height: 360, bgra: (255, 0, 0))
        let camera = try Self.solid(width: 320, height: 240, bgra: (0, 0, 255))
        let out = try Self.solid(width: 640, height: 360, bgra: (0, 0, 0))
        let overlay = CameraOverlay(shape: .rectangle, frame: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.4)).normalized(aspect: 640.0 / 360)
        FrameCompositor().render(screen: screen, camera: camera, overlay: overlay, into: out)
        let r = overlay.pixelRect(in: CGSize(width: 640, height: 360))
        XCTAssertTrue(Self.isRed(Self.pixel(out, Int(r.minX) + 12, Int(r.minY) + 12)), "rectangle reaches close to its corners")
        XCTAssertTrue(Self.isRed(Self.pixel(out, Int(r.midX), Int(r.midY))))
    }

    func testCameraOnlyFillsFrame() throws {
        let camera = try Self.solid(width: 320, height: 240, bgra: (0, 0, 255))
        let out = try Self.solid(width: 640, height: 360, bgra: (0, 0, 0))
        FrameCompositor().render(screen: nil, camera: camera, overlay: nil, mirrored: true, into: out)
        XCTAssertTrue(Self.isRed(Self.pixel(out, 1, 1)))
        XCTAssertTrue(Self.isRed(Self.pixel(out, 638, 358)))
    }

    // MARK: Writing and mixing

    /// Writes 2 s of video with computer and microphone tracks (host-clock style times), then mixes them into one track.
    func testWriteThenMixToOneTrack() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dl-rec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let raw = dir.appendingPathComponent("raw.mp4"), final = dir.appendingPathComponent("final.mp4")
        let size = CGSize(width: 320, height: 180)
        let writer = try RecordingWriter(url: raw, size: size, fps: 30, systemAudio: true, microphone: true)
        let base = CMTime(seconds: 5000, preferredTimescale: 1_000_000_000)
        let camera = try Self.solid(width: 160, height: 120, bgra: (0, 0, 255))
        let screen = try Self.solid(width: 320, height: 180, bgra: (255, 0, 0))
        let compositor = FrameCompositor()
        let overlay = CameraOverlay.standard(aspect: 16.0 / 9)

        // Audio that starts before the first frame must be dropped, not shift the timeline.
        writer.appendAudio(try Self.tone(at: base - CMTime(seconds: 0.5, preferredTimescale: 48_000), hz: 440), from: .system)
        var audioT = base
        for i in 0..<60 {
            let t = base + CMTime(seconds: Double(i) / 30, preferredTimescale: 600)
            XCTAssertTrue(writer.appendFrame(at: t) { compositor.render(screen: screen, camera: camera, overlay: overlay, into: $0) } || i > 0)
            while CMTimeCompare(audioT, t + CMTime(seconds: 1.0 / 30, preferredTimescale: 600)) < 0 {
                writer.appendAudio(try Self.tone(at: audioT, hz: 440), from: .system)
                writer.appendAudio(try Self.tone(at: audioT, hz: 880), from: .microphone)
                audioT = audioT + CMTime(value: 1024, timescale: 48_000)
            }
            try await Task.sleep(for: .milliseconds(2)) // real-time inputs want a moment
        }
        XCTAssertGreaterThan(writer.framesWritten, 50)
        try await writer.finish(at: base + CMTime(seconds: 2, preferredTimescale: 600))

        let rawAsset = AVURLAsset(url: raw)
        let rawAudio = try await rawAsset.loadTracks(withMediaType: .audio).count
        XCTAssertEqual(rawAudio, 2)
        let rawDuration = try await rawAsset.load(.duration).seconds
        XCTAssertEqual(rawDuration, 2, accuracy: 0.15, "timeline starts at the first frame")

        try await AudioMixdown.mix(raw, to: final)
        let asset = AVURLAsset(url: final)
        let videos = try await asset.loadTracks(withMediaType: .video)
        let audios = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(videos.count, 1)
        XCTAssertEqual(audios.count, 1, "computer and microphone mixed into one track")
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, rawDuration, accuracy: 0.15)
        let dims = try await videos[0].load(.naturalSize)
        XCTAssertEqual(dims, size)
    }

    func testNothingRecordedThrows() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dl-empty-\(UUID().uuidString).mp4")
        let writer = try RecordingWriter(url: url, size: CGSize(width: 64, height: 64), fps: 30, systemAudio: false, microphone: false)
        do {
            try await writer.finish(at: nil)
            XCTFail("expected nothingRecorded")
        } catch RecordingError.nothingRecorded {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: Helpers

    static func solid(width: Int, height: Int, bgra: (UInt8, UInt8, UInt8)) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        guard let pb else { throw RecordingError.writer("buffer") }
        CVPixelBufferLockBaseAddress(pb, [])
        let row = CVPixelBufferGetBytesPerRow(pb)
        let p = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * row + x * 4
                p[i] = bgra.0; p[i + 1] = bgra.1; p[i + 2] = bgra.2; p[i + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        return pb
    }

    /// (r, g, b) at a top-left-origin pixel.
    static func pixel(_ pb: CVPixelBuffer, _ x: Int, _ y: Int) -> (Int, Int, Int) {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let p = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
        let i = y * CVPixelBufferGetBytesPerRow(pb) + x * 4
        return (Int(p[i + 2]), Int(p[i + 1]), Int(p[i]))
    }

    static func isRed(_ c: (Int, Int, Int)) -> Bool { c.0 > 200 && c.2 < 60 }
    static func isBlue(_ c: (Int, Int, Int)) -> Bool { c.2 > 200 && c.0 < 60 }

    /// 1024 frames of a stereo float sine at 48 kHz.
    static func tone(at time: CMTime, hz: Double) throws -> CMSampleBuffer {
        let frames = 1024
        var asbd = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                                               mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
                                               mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        var samples = [Float](repeating: 0, count: frames * 2)
        let start = time.seconds
        for i in 0..<frames {
            let v = Float(sin(2 * .pi * hz * (start + Double(i) / 48_000)) * 0.3)
            samples[2 * i] = v; samples[2 * i + 1] = v
        }
        let bytes = samples.count * 4
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block)
        guard let block, let format else { throw RecordingError.writer("audio") }
        _ = samples.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format,
                                                             sampleCount: frames, presentationTimeStamp: time,
                                                             packetDescriptions: nil, sampleBufferOut: &sample)
        guard let sample else { throw RecordingError.writer("audio sample") }
        return sample
    }
}
#endif
