#if os(macOS)
@testable import DiskLensCore
import AVFoundation
import AppKit
import XCTest

final class RecordEditTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("rec-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func t(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600_000) }

    private func frame(_ gray: UInt8) throws -> CVPixelBuffer {
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, 160, 120, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b)
        let p = try XCTUnwrap(b)
        CVPixelBufferLockBaseAddress(p, [])
        memset(CVPixelBufferGetBaseAddress(p), Int32(gray), CVPixelBufferGetDataSize(p))
        CVPixelBufferUnlockBaseAddress(p, [])
        return p
    }

    /// Host-clock video at 10 fps. Every 7th second the picture flashes white and the sound beeps for half a second.
    private func record(seconds: Int, pauses: [(Double, Double)], mic: Bool = true, system: Bool = false, name: String = "a.mp4", sound: ((Double) -> Float)? = nil) async throws -> URL {
        let url = root.appendingPathComponent(name), base = 5000.0
        let w = try RecordingWriter(url: url, size: CGSize(width: 160, height: 120), fps: 10, systemAudio: system, microphone: mic)
        let black = try frame(20), white = try frame(235)
        func on(_ s: Double) -> Bool { s.truncatingRemainder(dividingBy: 7) >= 6 && s.truncatingRemainder(dividingBy: 7) < 6.5 }
        var chunk = 0, events = pauses.flatMap { [($0.0, true), ($0.1, false)] }
        for i in 0..<seconds * 10 {
            let s = Double(i) / 10
            while let e = events.first, e.0 <= s { if e.1 { w.pause(at: t(base + e.0)) } else { w.resume(at: t(base + e.0)) }; events.removeFirst() }
            var tries = 0
            while !w.wantsFrame(at: t(base + s)), !w.isPaused, tries < 400 { try await Task.sleep(for: .milliseconds(2)); tries += 1 }
            w.appendFrame(on(s) ? white : black, at: t(base + s))
            // Sound arrives just after it was captured, like in real life.
            while Double(chunk + 1) * 0.05 <= s + 0.0001 {
                let at = Double(chunk) * 0.05
                var x: [Float] = []
                for k in 0..<2400 {
                    let m = at + Double(k) / 48_000
                    let v = sound?(m) ?? (on(m) ? 0.5 * sin(Float(m * 880 * 2 * .pi).truncatingRemainder(dividingBy: 2 * .pi)) : 0)
                    x.append(v); x.append(v)
                }
                let b = try XCTUnwrap(VideoEdit.buffer(x, at: CMTime(value: CMTimeValue(base * 48_000) + CMTimeValue(chunk * 2400), timescale: 48_000)))
                if mic { w.appendAudio(b, from: .microphone) }
                if system { w.appendAudio(b, from: .system) }
                chunk += 1
                if chunk % 20 == 0 { try await Task.sleep(for: .milliseconds(1)) }
            }
        }
        try await w.finish(at: t(base + Double(seconds)))
        return url
    }

    /// When the picture turns white and when the beep starts, read back from the file.
    private func onsets(_ url: URL) async throws -> (flash: [Double], beep: [Double], seconds: Double) {
        let asset = AVURLAsset(url: url), reader = try AVAssetReader(asset: asset)
        let track = try await asset.loadTracks(withMediaType: .video)[0]
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(out); reader.startReading()
        var flash: [Double] = [], was = false
        while let s = out.copyNextSampleBuffer() {
            guard let p = s.imageBuffer else { continue }
            CVPixelBufferLockBaseAddress(p, .readOnly)
            let bright = CVPixelBufferGetBaseAddress(p)!.load(fromByteOffset: 60 * CVPixelBufferGetBytesPerRow(p) + 320, as: UInt8.self) > 128
            CVPixelBufferUnlockBaseAddress(p, .readOnly)
            if bright, !was { flash.append(s.presentationTimeStamp.seconds) }
            was = bright
        }
        var beep: [Double] = [], n = 0, quiet = 48_000
        try await VideoEdit.readSound(url) { x in
            for i in stride(from: 0, to: x.count, by: 2) {
                if abs(x[i]) > 0.1 { if quiet > 4800 { beep.append(Double(n) / 48_000) }; quiet = 0 } else { quiet += 1 }
                n += 1
            }
        }
        return (flash, beep, try await asset.load(.duration).seconds)
    }

    // MARK: Pauses

    func testPauseMap() {
        var p = PauseMap()
        p.pause(at: t(10)); XCTAssertNil(p.map(t(12))); XCTAssertEqual(p.clamp(t(15)).seconds, 10)
        p.resume(at: t(20)); p.pause(at: t(30)); p.resume(at: t(31))
        XCTAssertEqual(p.map(t(5))!.seconds, 5); XCTAssertNil(p.map(t(19.9))); XCTAssertEqual(p.map(t(20))!.seconds, 10)
        XCTAssertEqual(p.map(t(40))!.seconds, 29); XCTAssertEqual(p.clamp(t(30.5)).seconds, 20)
        p.resume(at: t(50)); XCTAssertEqual(p.map(t(60))!.seconds, 49, "resuming twice changes nothing")
    }

    /// M6 is done when this holds.
    func testALongRecordingWithPausesStaysInSync() async throws {
        let pauses = [(13.03, 19.51), (60.2, 61.17), (100.01, 160.33), (200.5, 200.9), (310.11, 333.77), (500.25, 540.6)]
        let raw = try await record(seconds: 720, pauses: pauses, system: true)
        let mixed = root.appendingPathComponent("mixed.mp4")
        try await AudioMixdown.mix(raw, to: mixed)
        let r = try await onsets(mixed)
        XCTAssertEqual(r.seconds, 720 - pauses.reduce(0) { $0 + $1.1 - $1.0 }, accuracy: 0.2)
        XCTAssertGreaterThan(r.flash.count, 75)
        // A pause can cut a beep down to nothing, so compare each one with the nearest flash.
        XCTAssertGreaterThan(r.beep.count, 75)
        let off = r.beep.map { b in r.flash.map { abs($0 - b) }.min()! }
        // One frame here is 0.1 s; a beep cut by a pause may start anywhere in that frame.
        XCTAssertLessThan(off.max() ?? 9, 0.11, "\(off)")
        XCTAssertLessThan(off.suffix(20).reduce(0, +) / 20, 0.05, "no drift towards the end: \(off)")
    }

    func testPausedAtTheEnd() async throws {
        let r = try await onsets(try await record(seconds: 20, pauses: [(10, 99)]))
        XCTAssertEqual(r.seconds, 10, accuracy: 0.15)
    }

    // MARK: Levels and space

    func testLevelsAndWarnings() throws {
        var l = RecordingLevels()
        XCTAssertTrue(l.warning(systemAudio: true, microphone: true)!.hasPrefix("Your microphone was silent for the whole recording."))
        XCTAssertTrue(l.testResult(systemAudio: true, microphone: true).text.contains("Play something and test again"))
        let loud = try XCTUnwrap(VideoEdit.buffer((0..<4800).map { 0.3 * sin(Float($0)) }, at: .zero)), db = AudioLevel.decibels(loud)
        XCTAssertEqual(db, -13.5, accuracy: 0.5)
        l.add(db, from: .microphone)
        XCTAssertEqual(l.warning(systemAudio: true, microphone: true), "No computer sound was recorded. That's fine if nothing was playing.")
        l.add(db, from: .system)
        XCTAssertNil(l.warning(systemAudio: true, microphone: true))
        XCTAssertEqual(l.testResult(systemAudio: true, microphone: true).text, "The microphone works. Computer sound works.")
        var faint = RecordingLevels(); faint.add(-50, from: .microphone)
        XCTAssertFalse(faint.testResult(systemAudio: false, microphone: true).ok)
    }

    func testSpace() {
        let per = RecordingSpace.bytesPerMinute(size: CGSize(width: 1920, height: 1080), fps: 30, audio: true)
        XCTAssertEqual(Double(per), 58e6, accuracy: 3e6)
        XCTAssertEqual(RecordingSpace.sentence(free: 102_000_000_000, perMinute: 60_000_000, needsCopy: false), "At this quality, 10 minutes takes up to \(ByteFormat.string(600_000_000)). You have room for about 27 hours.")
        XCTAssertTrue(RecordingSpace.sentence(free: 2_500_000_000, perMinute: 60_000_000, needsCopy: true).hasSuffix("only about 4 minutes."))
        XCTAssertTrue(RecordingSpace.sentence(free: 1, perMinute: 60_000_000, needsCopy: true).contains("isn't enough room"))
        XCTAssertTrue(RecordingSpace.sentence(free: nil, perMinute: 60_000_000, needsCopy: true).contains("couldn't check"))
        XCTAssertTrue(RecordingSpace.mustStop(free: 3_000_000_000, recorded: 2_500_000_000, needsCopy: true))
        XCTAssertFalse(RecordingSpace.mustStop(free: 3_000_000_000, recorded: 2_500_000_000, needsCopy: false))
        XCTAssertNotNil(RecordingSpace.free(at: root.appendingPathComponent("not/there/yet")))
    }

    // MARK: Clicks and shortcuts

    func testShortcutsNeverShowTyping() {
        XCTAssertNil(CaptureEffects.shortcut("p", keyCode: 35, flags: []))
        XCTAssertNil(CaptureEffects.shortcut("P", keyCode: 35, flags: .shift))
        XCTAssertNil(CaptureEffects.shortcut("å", keyCode: 0, flags: .option), "⌥ types letters on many keyboards")
        XCTAssertEqual(CaptureEffects.shortcut("s", keyCode: 1, flags: [.command, .shift]), "⇧⌘S")
        XCTAssertEqual(CaptureEffects.shortcut("\u{F702}", keyCode: 123, flags: [.control]), "⌃←")
    }

    func testClicksAreDrawnThenFade() throws {
        var e = CaptureEffects()
        e.click(CGPoint(x: 1.2, y: 0.5), at: 1); XCTAssertTrue(e.isEmpty, "outside the recorded part")
        e.click(CGPoint(x: 0.25, y: 0.25), at: 1); e.press("⌘S", at: 1)
        let seen = e.visible(at: 1.1)
        XCTAssertEqual(seen.clicks.count, 1); XCTAssertEqual(seen.keys, "⌘S")
        let out = try frame(0)
        FrameCompositor().render(screen: try frame(0), camera: nil, overlay: nil, clicks: seen.clicks, keys: seen.keys, into: out)
        CVPixelBufferLockBaseAddress(out, .readOnly)
        let row = CVPixelBufferGetBaseAddress(out)! + 30 * CVPixelBufferGetBytesPerRow(out)
        XCTAssertGreaterThan(row.load(fromByteOffset: 40 * 4 + 2, as: UInt8.self), 30, "red under the click")
        XCTAssertLessThan(row.load(fromByteOffset: 140 * 4 + 2, as: UInt8.self), 8, "nothing elsewhere")
        CVPixelBufferUnlockBaseAddress(out, .readOnly)
        _ = e.visible(at: 3); XCTAssertTrue(e.isEmpty)
    }

    // MARK: Trim, shrink, GIF

    func testTrimKeepsTheRightPartInSync() async throws {
        let url = try await record(seconds: 30, pauses: []), before = try Data(contentsOf: url)
        let out = try await VideoEdit.trim(url, to: 5.2...21.2), r = try await onsets(out)
        XCTAssertEqual(out.lastPathComponent, "a (trimmed).mp4")
        XCTAssertEqual(r.seconds, 16, accuracy: 0.1)
        XCTAssertEqual(r.flash.count, 3); XCTAssertEqual(r.flash[0], 0.8, accuracy: 0.11)
        for (a, b) in zip(r.flash, r.beep) { XCTAssertEqual(a, b, accuracy: 0.11) }
        XCTAssertEqual(try Data(contentsOf: url), before)
        do { _ = try await VideoEdit.trim(url, to: 5...5); XCTFail() } catch {}
    }

    func testTrimOfAStillScreenStartsWithAPicture() async throws {
        let url = root.appendingPathComponent("still.mp4"), w = try RecordingWriter(url: url, size: CGSize(width: 160, height: 120), fps: 30, systemAudio: false, microphone: false)
        w.appendFrame(try frame(200), at: t(0)); w.appendFrame(try frame(200), at: t(8))
        try await w.finish(at: t(10))
        let out = try await VideoEdit.trim(url, to: 2...6), g = AVAssetImageGenerator(asset: AVURLAsset(url: out))
        let seconds = try await AVURLAsset(url: out).load(.duration).seconds
        XCTAssertEqual(seconds, 4, accuracy: 0.1)
        let c = NSBitmapImageRep(cgImage: try await g.image(at: t(0.1)).image).colorAt(x: 80, y: 60)!
        XCTAssertGreaterThan(c.brightnessComponent, 0.6)
    }

    func testShrinkStaysUnderTheLimit() async throws {
        let url = root.appendingPathComponent("noise.mp4"), w = try RecordingWriter(url: url, size: CGSize(width: 640, height: 480), fps: 30, systemAudio: false, microphone: false)
        for i in 0..<150 {
            while !w.wantsFrame(at: t(Double(i) / 30)) { try await Task.sleep(for: .milliseconds(2)) }
            w.appendFrame(at: t(Double(i) / 30)) { b in
                // Coloured squares that change every frame: hard to compress, but not the pure static no encoder can shrink.
                CVPixelBufferLockBaseAddress(b, [])
                let row = CVPixelBufferGetBytesPerRow(b), p = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self)
                for y in stride(from: 0, to: CVPixelBufferGetHeight(b), by: 16) {
                    for x in stride(from: 0, to: row - 63, by: 64) { memset(p + y * row + x, Int32.random(in: 0...255), 64) }
                    for k in 1..<16 where y + k < CVPixelBufferGetHeight(b) { memcpy(p + (y + k) * row, p + y * row, row) }
                }
                CVPixelBufferUnlockBaseAddress(b, [])
            }
        }
        try await w.finish(at: nil)
        let size = { (u: URL) in (try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? Int64 ?? 0 }
        XCTAssertGreaterThan(size(url), 600_000, "starts well over the limit")
        let out = try await VideoEdit.shrink(url, under: 400_000)
        XCTAssertLessThanOrEqual(size(out), 400_000); XCTAssertGreaterThan(size(out), 20_000)
        let d = await VideoEdit.info(out); XCTAssertEqual(d!.seconds, 5, accuracy: 0.2)
        do { _ = try await VideoEdit.shrink(url, under: 90_000_000); XCTFail() } catch { XCTAssertTrue(error.localizedDescription.contains("so it fits")) }
        do { _ = try await VideoEdit.shrink(url, under: 20_000); XCTFail() } catch { XCTAssertTrue(error.localizedDescription.contains("too small")) }
        try await Task.sleep(for: .seconds(1)) // the system's own ".sb-" file goes away by itself
        let left = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertEqual(left.count, 2, "\(left): nothing half-made is left behind")
        let gif = await MediaConverter.videoToGIF(url.path, from: 2, seconds: 1, width: 200, into: root)
        XCTAssertTrue(gif.ok)
    }

    // MARK: Clean up sound

    func testCleanupLowersNoiseAndKeepsTheVoiceInPlace() async throws {
        var g = SystemRandomNumberGenerator()
        // Half a second of "voice" every two seconds, over hiss.
        let url = try await record(seconds: 24, pauses: []) { m in
            let voice = m.truncatingRemainder(dividingBy: 2) < 0.8 ? 0.06 * (sin(Float((m * 220).truncatingRemainder(dividingBy: 1)) * 2 * .pi) + sin(Float((m * 660).truncatingRemainder(dividingBy: 1)) * 2 * .pi)) * Float(1 + sin(m * 25)) : 0
            return voice + Float.random(in: -0.008...0.008, using: &g)
        }
        let r = try await SoundCleanup.clean(url)
        XCTAssertGreaterThan(r.quieterBy, 8, r.sentence); XCTAssertTrue(r.sentence.contains("quieter"))
        func envelope(_ u: URL) async throws -> [Float] {
            var all: [Float] = []
            try await VideoEdit.readSound(u) { all += $0 }
            return stride(from: 0, to: all.count - 960, by: 960).map { i in all[i..<i + 960].withUnsafeBufferPointer(AudioLevel.decibels) }
        }
        let a = try await envelope(url), b = try await envelope(r.url)
        XCTAssertEqual(a.count, b.count, accuracy: 3, "same length")
        func start(_ e: [Float]) -> Int { let m = e[300..<500], hi = m.max()!; return (300..<500).first { e[$0] > hi - 12 && e[$0 - 1] <= hi - 12 }! }
        XCTAssertEqual(start(a), start(b), accuracy: 4, "the voice starts at the same moment")
        XCTAssertGreaterThan(b.suffix(400).max()!, a.suffix(400).max()! - 3, "the voice isn't quieter")
        let i = await VideoEdit.info(r.url); XCTAssertEqual(i!.seconds, 24, accuracy: 0.2)
        let silent = try await record(seconds: 3, pauses: [], name: "s.mp4") { _ in 0 }
        do { _ = try await SoundCleanup.clean(silent); XCTFail() } catch { XCTAssertTrue(error.localizedDescription.contains("silent")) }
    }

    // MARK: Subtitles

    func testCaptionsAndFiles() throws {
        let w: [Subtitles.Word] = [.init("Hello", 1, 1.3), .init("there.", 1.3, 1.6), .init("This", 1.7, 1.9), .init("is", 1.9, 2), .init("next", 4, 4.3)]
        let c = Subtitles.group(w)
        XCTAssertEqual(c.map(\.text), ["Hello there.", "This is", "next"])
        XCTAssertEqual(c[0].end, 1.7, "never runs into the next one"); XCTAssertEqual(c[1].end, 2.7)
        XCTAssertTrue(Subtitles.srt(c).hasPrefix("1\n00:00:01,000 --> 00:00:01,700\nHello there.\n\n2\n"))
        XCTAssertTrue(Subtitles.srt([Caption(start: 3725.5, end: 3726, text: "x")]).contains("01:02:05,500 --> 01:02:06,000"))
        XCTAssertTrue(Subtitles.group((0..<40).map { .init("word\($0)", Double($0) / 4, Double($0) / 4 + 0.2) }).allSatisfy { $0.text.count <= 76 && $0.end - $0.start <= 6.3 })
        let files = try Subtitles.saveFiles(c, for: root.appendingPathComponent("talk.mp4"))
        XCTAssertEqual(files.map(\.lastPathComponent), ["talk.srt", "talk.txt"])
        XCTAssertEqual(try String(contentsOf: files[1], encoding: .utf8), "Hello there. This is next")
    }

    func testLongSoundIsCutAtQuietMoments() {
        var levels = [Float](repeating: -20, count: 1300)
        levels[450] = -70; levels[900] = -65
        let c = Transcriber.cuts(levels)
        XCTAssertEqual(c.first, 0..<451); XCTAssertEqual(c.last?.upperBound, 1300)
        XCTAssertTrue(c.allSatisfy { $0.count <= 500 }); XCTAssertEqual(zip(c, c.dropFirst()).filter { $0.upperBound != $1.lowerBound }.count, 0)
        let m = Transcriber.merge([.init("a", 0, 1), .init("b", 1, 2)], [.init("B", 1, 2), .init("c", 2, 3)])
        XCTAssertEqual(m.map(\.text), ["a", "B", "c"])
        XCTAssertEqual(Transcriber.merge(m, [.init("later", 9, 10)]).count, 4)
    }

    func testSubtitlesAreDrawnIntoACopy() async throws {
        let url = root.appendingPathComponent("wide.mp4"), w = try RecordingWriter(url: url, size: CGSize(width: 960, height: 540), fps: 10, systemAudio: false, microphone: false)
        for i in 0..<40 { while !w.wantsFrame(at: t(Double(i) / 10)) { try await Task.sleep(for: .milliseconds(2)) }; w.appendFrame(at: t(Double(i) / 10)) { b in CVPixelBufferLockBaseAddress(b, []); memset(CVPixelBufferGetBaseAddress(b), 120, CVPixelBufferGetDataSize(b)); CVPixelBufferUnlockBaseAddress(b, []) } }
        try await w.finish(at: t(4))
        let out = try await Subtitles.burn([Caption(start: 1, end: 3, text: "Subtitles work here")], into: url)
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: out)); g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        let shown = PictureTools.text(in: try await g.image(at: t(2)).image), hidden = PictureTools.text(in: try await g.image(at: t(0.5)).image)
        XCTAssertTrue(shown.contains("Subtitles work here"), shown); XCTAssertEqual(hidden, "")
    }
}
#endif
