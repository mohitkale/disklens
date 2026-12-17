import AppKit
import AVFoundation
import DiskLensCore
import Foundation
import Observation
import Speech

/// One recording (or any video) open for trimming, shrinking, subtitles and sound.
@MainActor
@Observable
final class VideoEditModel {
    enum Tab: String, CaseIterable, Identifiable {
        case trim, size, subtitles, sound
        var id: Self { self }
        var title: String {
            switch self { case .trim: "Trim"; case .size: "Smaller or GIF"; case .subtitles: "Subtitles"; case .sound: "Clean Up Sound" }
        }
    }

    var url: URL?
    var player: AVPlayer?
    var tab: Tab = .trim
    var info: VideoEdit.Info?
    var start = 0.0
    var end = 0.0
    var limit: Int64 = 25_000_000
    var languages: [Locale] = []
    var language = ""
    var captions: [Caption] = []
    var working: String?
    var progress = 0.0
    var message: (ok: Bool, text: String, file: URL?)?
    var onSaved: (() -> Void)?
    private var job: Task<Void, Never>?

    func open(_ url: URL) {
        self.url = url
        (info, captions, message, tab) = (nil, [], nil, .trim)
        if DemoData.isEnabled {
            info = VideoEdit.Info.sample
            (start, end) = (12.4, 96)
            captions = [Caption(start: 1.2, end: 3.8, text: "Welcome to the product walkthrough."), Caption(start: 4, end: 7.1, text: "First, open the new report and choose a month.")]
            return
        }
        player = AVPlayer(url: url)
        Task {
            info = await VideoEdit.info(url)
            (start, end) = (0, info?.seconds ?? 0)
            if info == nil { message = (false, "This video couldn't be opened.", nil) }
            languages = await Task.detached { Transcriber.languages }.value
            let mine = Locale.current.identifier(.bcp47), short = Locale.current.language.languageCode?.identifier ?? "en"
            let exact: Locale? = languages.first { $0.identifier(.bcp47) == mine }
            let same: [Locale] = languages.filter { $0.language.languageCode?.identifier == short }
            let american: Locale? = same.first { $0.region?.identifier == "US" }
            let best: Locale? = exact ?? american ?? same.first ?? languages.first
            language = best?.identifier ?? ""
        }
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .video]
        panel.message = "Choose a video. Everything is saved as a copy next to it."
        if panel.runModal() == .OK, let u = panel.url { open(u) }
    }

    func close() {
        job?.cancel()
        player?.pause()
        player = nil
        url = nil
    }

    func cancel() { job?.cancel() }

    private func run(_ what: String, _ work: @escaping (@escaping @Sendable (Double) -> Void) async throws -> (String, URL?)) {
        guard working == nil, url != nil, !DemoData.isEnabled else { return }
        player?.pause()
        (working, progress, message) = (what, 0, nil)
        let entry = JobCenter.shared.start("\(what): \(url?.lastPathComponent ?? "")", "film")
        job = Task {
            do {
                let (text, file) = try await work { p in Task { @MainActor in self.progress = p; JobCenter.shared.update(entry, p) } }
                message = (true, text, file)
                JobCenter.shared.finish(entry, text, outputs: file.map { [$0.path] } ?? [])
                onSaved?()
            } catch { message = (false, error.localizedDescription, nil); JobCenter.shared.finish(entry, ok: false, error.localizedDescription) }
            working = nil
        }
    }

    func trim() {
        guard let url else { return }
        let r = min(start, end)...max(start, end)
        run("Saving the part you chose") { p in let out = try await VideoEdit.trim(url, to: r, progress: p); return ("Saved \(out.lastPathComponent)", out) }
    }

    func shrink() {
        guard let url else { return }
        let limit = limit
        run("Making it smaller") { p in
            let out = try await VideoEdit.shrink(url, under: limit, progress: p)
            let size = (try? out.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            return ("Saved \(out.lastPathComponent) at \(ByteFormat.string(Int64(size)))", out)
        }
    }

    func gif() {
        guard let url else { return }
        let from = min(start, end), seconds = min(30, abs(end - start))
        run("Making a GIF") { _ in
            let r = await MediaConverter.videoToGIF(url.path, from: from, seconds: seconds, into: url.deletingLastPathComponent())
            guard let out = r.output else { throw NSError(domain: "DiskLens", code: 1, userInfo: [NSLocalizedDescriptionKey: r.message]) }
            return ("Saved \((out as NSString).lastPathComponent), \(ByteFormat.string(r.bytes))", URL(fileURLWithPath: out))
        }
    }

    func cleanSound() {
        guard let url else { return }
        run("Cleaning up the sound") { p in let r = try await SoundCleanup.clean(url, progress: p); return ("Saved \(r.url.lastPathComponent). \(r.sentence)", r.url) }
    }

    func transcribe() {
        guard let url, !language.isEmpty else { return }
        let locale = Locale(identifier: language)
        run("Writing down what's said") { p in
            // Asked the first time only. macOS wants this even though nothing leaves the Mac.
            let status = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
            guard status == .authorized else { throw NSError(domain: "DiskLens", code: 1, userInfo: [NSLocalizedDescriptionKey: "Allow Speech Recognition for DiskLens in System Settings → Privacy & Security, then try again."]) }
            let words = try await Transcriber.words(in: url, language: locale, progress: p)
            await MainActor.run { self.captions = Subtitles.group(words) }
            return ("Done. Read it through: names and unusual words are often wrong.", nil)
        }
    }

    func saveSubtitleFiles() {
        guard let url else { return }
        let c = captions
        run("Saving") { _ in let f = try Subtitles.saveFiles(c, for: url); return ("Saved \(f.map(\.lastPathComponent).joined(separator: " and "))", f.first) }
    }

    func burnSubtitles() {
        guard let url else { return }
        let c = captions
        run("Adding the subtitles") { p in let out = try await Subtitles.burn(c, into: url, progress: p); return ("Saved \(out.lastPathComponent)", out) }
    }
}
