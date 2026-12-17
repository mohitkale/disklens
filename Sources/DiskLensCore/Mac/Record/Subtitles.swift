#if os(macOS)
import AVFoundation
import AppKit
import Foundation
import Speech

public struct Caption: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var start: Double
    public var end: Double
    public var text: String
    public init(start: Double, end: Double, text: String) {
        id = UUID()
        self.start = start
        self.end = end
        self.text = text
    }
}

public enum Subtitles {
    public struct Word: Hashable, Sendable {
        public let text: String
        public let start: Double
        public let end: Double
        public init(_ text: String, _ start: Double, _ end: Double) {
            self.text = text
            self.start = start
            self.end = end
        }
    }

    /// Words into readable captions: new one after a sentence or a pause, at most two short lines and six seconds.
    public static func group(_ words: [Word], longest: Int = 76) -> [Caption] {
        var out: [Caption] = [], line: [Word] = []
        func close(before next: Double?) {
            guard let a = line.first, let b = line.last else { return }
            // Stays long enough to read, without running into the next one.
            out.append(Caption(start: a.start, end: min(max(b.end, a.start + 1), next ?? .infinity), text: line.map(\.text).joined(separator: " ")))
            line = []
        }
        for w in words {
            if let a = line.first, let b = line.last {
                let length = line.reduce(0) { $0 + $1.text.count + 1 } + w.text.count
                if w.start - b.end > 0.8 || length > longest || w.end - a.start > 6 || (b.text.last.map { ".?!".contains($0) } ?? false) { close(before: w.start) }
            }
            line.append(w)
        }
        close(before: nil)
        return out
    }

    static func stamp(_ t: Double) -> String {
        let ms = Int((max(0, t) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }

    /// The file format almost every player and video site reads.
    public static func srt(_ captions: [Caption]) -> String {
        captions.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }.enumerated()
            .map { "\($0 + 1)\n\(stamp($1.start)) --> \(stamp($1.end))\n\($1.text)\n" }.joined(separator: "\n")
    }

    public static func transcript(_ captions: [Caption]) -> String {
        var out = "", last: Double?
        for c in captions { out += last == nil ? "" : c.start - last! > 2 ? "\n\n" : " "; out += c.text; last = c.end }
        return out
    }

    public static func saveFiles(_ captions: [Caption], for video: URL) throws -> [URL] {
        let base = video.deletingPathExtension()
        // Same name as the video, so players pick the subtitles up by themselves.
        let srtURL = MediaConverter.uniqueURL(base.appendingPathExtension("srt")), textURL = MediaConverter.uniqueURL(base.appendingPathExtension("txt"))
        try srt(captions).write(to: srtURL, atomically: true, encoding: .utf8)
        try transcript(captions).write(to: textURL, atomically: true, encoding: .utf8)
        return [srtURL, textURL]
    }

    /// A copy with the subtitles drawn into the picture, so they show everywhere.
    public static func burn(_ captions: [Caption], into video: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        guard let i = await VideoEdit.info(video) else { throw VideoEdit.Failure("This video couldn't be opened.") }
        let out = VideoEdit.output(video, "subtitles")
        try await VideoEdit.write(video, to: out, .init(video: (RecordingSize.fit(i.size), max(2_000_000, min(40_000_000, Int(Double(i.bitrate) * 1.3)))), draw: { pixels, t in
            if let c = captions.first(where: { $0.start <= t && t < $0.end }) { draw(c.text, on: pixels) }
        }), progress: progress)
        return out
    }

    static func draw(_ text: String, on pixels: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let w = CVPixelBufferGetWidth(pixels), h = CVPixelBufferGetHeight(pixels)
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixels),
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let size = max(12, min(CGFloat(h) * 0.045, CGFloat(w) * 0.036))
        let s = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: NSColor.white, .paragraphStyle: style])
        let setter = CTFramesetterCreateWithAttributedString(s)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: CGFloat(w) * 0.84, height: CGFloat(h) * 0.5), nil)
        let box = CGRect(x: (CGFloat(w) - fit.width) / 2, y: CGFloat(h) * 0.05, width: ceil(fit.width), height: ceil(fit.height)), pad = size * 0.4
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.72))
        ctx.addPath(CGPath(roundedRect: box.insetBy(dx: -pad, dy: -pad * 0.6), cornerWidth: pad * 0.7, cornerHeight: pad * 0.7, transform: nil))
        ctx.fillPath()
        CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: box.insetBy(dx: -1, dy: -1), transform: nil), nil), ctx)
    }
}

/// Speech to text with the recogniser built into macOS, with offline recognition required: if a language
/// can't be done on this Mac it isn't offered, and nothing is ever sent away.
public enum Transcriber {
    public static var languages: [Locale] {
        SFSpeechRecognizer.supportedLocales().filter { SFSpeechRecognizer(locale: $0)?.supportsOnDeviceRecognition == true }
            .sorted { ($0.localizedString(forIdentifier: $0.identifier) ?? "") < ($1.localizedString(forIdentifier: $1.identifier) ?? "") }
    }

    /// Where to cut long sound: at the quietest moment in the last third of each stretch. Levels are ten per second.
    static func cuts(_ levels: [Float], longest: Int = 500) -> [Range<Int>] {
        var out: [Range<Int>] = [], at = 0
        while levels.count - at > longest {
            let from = at + longest * 2 / 3
            let cut = (from..<at + longest).min { levels[$0] < levels[$1] }! + 1
            out.append(at..<cut)
            at = cut
        }
        if at < levels.count { out.append(at..<levels.count) }
        return out
    }

    /// Later results replace what they overlap; earlier ones are kept (the recogniser starts again after a long pause).
    static func merge(_ old: [Subtitles.Word], _ new: [Subtitles.Word]) -> [Subtitles.Word] {
        guard let first = new.first else { return old }
        return old.filter { $0.start < first.start - 0.01 } + new
    }

    public static func words(in url: URL, language: Locale, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> [Subtitles.Word] {
        guard let recogniser = SFSpeechRecognizer(locale: language), recogniser.supportsOnDeviceRecognition else { throw VideoEdit.Failure("This language can't be transcribed on this Mac without the internet.") }
        // 16 kHz mono is what speech recognition uses; an hour takes about 115 MB in a temporary file.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("disklens-speech-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let raw = folder.appendingPathComponent("all.f32")
        FileManager.default.createFile(atPath: raw.path, contents: nil)
        let file = try FileHandle(forWritingTo: raw)
        var rest: [Float] = [], levels: [Float] = [], block: [Float] = []
        try await VideoEdit.readSound(url) { s in
            rest += s
            var mono: [Float] = []
            let n = rest.count / 6
            for i in 0..<n { let b = i * 6; mono.append((rest[b] + rest[b + 1] + rest[b + 2] + rest[b + 3] + rest[b + 4] + rest[b + 5]) / 6) }
            rest.removeFirst(n * 6)
            mono.withUnsafeBytes { try? file.write(contentsOf: Data($0)) }
            block += mono
            while block.count >= 1600 { levels.append(block[..<1600].withUnsafeBufferPointer(AudioLevel.decibels)); block.removeFirst(1600) }
        }
        levels.append(AudioLevel.nothing)
        try file.close()
        guard levels.contains(where: { $0 > AudioLevel.silence }) else { throw VideoEdit.Failure("The sound is silent all the way through, so there's nothing to write down.") }
        let reading = try FileHandle(forReadingFrom: raw)
        defer { try? reading.close() }
        var out: [Subtitles.Word] = [], failure: Error?
        let parts = cuts(levels)
        for (i, p) in parts.enumerated() {
            if Task.isCancelled { throw VideoEdit.Failure("Stopped. Nothing was saved.") }
            progress(Double(i) / Double(parts.count))
            guard levels[p].contains(where: { $0 > AudioLevel.silence }) else { continue }
            try reading.seek(toOffset: UInt64(p.lowerBound * 1600 * 4))
            let data = try reading.read(upToCount: p.count * 1600 * 4) ?? Data(), n = data.count / 4
            guard n > 0, let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { continue }
            pcm.frameLength = AVAudioFrameCount(n)
            data.withUnsafeBytes { pcm.floatChannelData![0].update(from: $0.bindMemory(to: Float.self).baseAddress!, count: n) }
            let piece = folder.appendingPathComponent("\(i).caf")
            do { let f = try AVAudioFile(forWriting: piece, settings: format.settings); try f.write(from: pcm) }
            do {
                let w = try await recognise(piece, recogniser)
                let offset = Double(p.lowerBound) / 10
                out += w.map { .init($0.text, $0.start + offset, $0.end + offset) }
            } catch { failure = error }
            try? FileManager.default.removeItem(at: piece)
        }
        progress(1)
        if out.isEmpty { throw failure.map { VideoEdit.Failure("No words were recognised: \($0.localizedDescription)") } ?? VideoEdit.Failure("No words were recognised. Check that the language is right.") }
        return out
    }

    private static func recognise(_ url: URL, _ r: SFSpeechRecognizer) async throws -> [Subtitles.Word] {
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        return try await withCheckedThrowingContinuation { done in
            var words: [Subtitles.Word] = [], finished = false
            r.recognitionTask(with: request) { result, error in
                guard !finished else { return }
                if let result, result.isFinal || result.speechRecognitionMetadata != nil {
                    words = merge(words, result.bestTranscription.segments.map { .init($0.substring, $0.timestamp, $0.timestamp + $0.duration) })
                }
                if let error {
                    finished = true
                    // "No speech" in a quiet stretch isn't a failure of the whole file.
                    let quiet = (error as NSError).code == 1110
                    if words.isEmpty, !quiet { done.resume(throwing: error) } else { done.resume(returning: words) }
                } else if result?.isFinal == true {
                    finished = true
                    done.resume(returning: words)
                }
            }
        }
    }
}
#endif
