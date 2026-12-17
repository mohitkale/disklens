#if os(macOS)
import Foundation
import UniformTypeIdentifiers

public enum FileKind: String, Hashable, Sendable {
    case image, video, pdf, office, app, folder, other

    public static func of(_ path: String) -> FileKind {
        let ext = (path as NSString).pathExtension.lowercased()
        if ext == "app" { return .app }
        var dir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &dir), dir.boolValue { return .folder }
        if ext == "pdf" { return .pdf }
        if ["docx", "xlsx", "pptx"].contains(ext) { return .office }
        guard let t = UTType(filenameExtension: ext) else { return .other }
        return t.conforms(to: .image) ? .image : t.conforms(to: .movie) ? .video : .other
    }
}

/// Every tool that can be started by name, and the files it takes.
public enum Tool: String, CaseIterable, Identifiable, Sendable {
    case shareCheck, cover, captureText
    case pdfPages, pdfSign, pdfCompress, pdfMerge, pdfSplit, pdfPictures, pdfStamp, pdfPassword, pdfSearchable, pdfRedact
    case shrink, convert, trim, gif, subtitles, cleanSound, record
    case enhance, cutout, collage, events
    case find, rename, smartNames, tidy, downloadedFrom, screenshots
    case duplicates, similar, uninstall, trust, leftovers, startup
    case checkup, slow, keepAwake, awake, archive, watch
    case quickClean, scan, privacy, explore, history

    public var id: Self { self }

    private var entry: (title: String, words: String, symbol: String, files: Set<FileKind>, many: Bool) {
        switch self {
        case .shareCheck: ("Before You Share", "private metadata location safe send check hidden details faces", "checkmark.shield", [.image, .video, .pdf, .office], true)
        case .cover: ("Blur, Cover or Mark Up a Picture", "pixelate hide black out redact face arrow annotate crop screenshot edit note", "rectangle.dashed", [.image], false)
        case .captureText: ("Capture Text from Screen", "ocr copy text read recognise grab", "text.viewfinder", [], false)
        case .pdfPages: ("Arrange PDF Pages", "reorder rotate turn delete remove extract pages", "square.grid.2x2", [.pdf], false)
        case .pdfSign: ("Sign or Fill In a PDF", "signature form fill sign", "signature", [.pdf], false)
        case .pdfCompress: ("Compress PDF", "shrink smaller reduce size", "arrow.down.right.and.arrow.up.left", [.pdf], true)
        case .pdfMerge: ("Merge PDFs", "combine join", "doc.on.doc", [.pdf], true)
        case .pdfSplit: ("Split PDF", "separate pages", "scissors", [.pdf], true)
        case .pdfPictures: ("Pictures to PDF, or PDF to Pictures", "convert images jpg png scan", "photo.on.rectangle", [.pdf, .image], true)
        case .pdfStamp: ("Page Numbers & Watermark", "stamp number draft confidential", "number", [.pdf], true)
        case .pdfPassword: ("PDF Password", "lock unlock encrypt protect remove", "lock", [.pdf], true)
        case .pdfSearchable: ("Make PDF Searchable", "ocr text scan recognise", "text.magnifyingglass", [.pdf], true)
        case .pdfRedact: ("Redact PDF", "black out hide remove private words", "eye.slash", [.pdf], false)
        case .shrink: ("Shrink Files", "compress smaller reduce size video photo", "arrow.down.right.and.arrow.up.left", [.image, .video, .pdf], true)
        case .convert: ("Convert & Resize", "jpeg jpg png heic tiff mp4 format change resize", "arrow.triangle.2.circlepath", [.image, .video], true)
        case .trim: ("Trim a Video", "cut shorten edit", "scissors", [.video], false)
        case .gif: ("Make a GIF or Fit a Size Limit", "video animated email limit smaller", "photo.stack", [.video], false)
        case .subtitles: ("Write Subtitles", "transcribe captions srt speech text", "captions.bubble", [.video], false)
        case .cleanSound: ("Clean Up Sound", "noise audio loudness voice hiss", "waveform", [.video], false)
        case .record: ("Record Screen", "screen recorder camera video capture microphone", "record.circle", [], false)
        case .enhance: ("Enhance Photos", "improve colour light brighten", "wand.and.stars", [.image], true)
        case .cutout: ("Cut Out (Remove Background)", "background transparent person sticker", "person.crop.rectangle", [.image], true)
        case .collage: ("Make a Collage", "grid photos combine", "square.grid.3x3.square", [.image], true)
        case .events: ("Turn Events into Videos", "slideshow film memories", "film", [], false)
        case .find: ("Find a File", "search locate where is", "magnifyingglass", [], false)
        case .rename: ("Rename Many Files", "batch bulk names number", "character.cursor.ibeam", [.image, .video, .pdf, .office, .other], true)
        case .smartNames: ("Suggest File Names", "smart names rename scan receipt invoice", "wand.and.rays", [.pdf, .image], true)
        case .tidy: ("Tidy a Folder", "sort downloads organise organize clean desktop", "folder.badge.gearshape", [.folder], false)
        case .downloadedFrom: ("Where Files Came From", "downloaded source website", "arrow.down.circle", [], false)
        case .screenshots: ("All Screenshots", "screen captures old", "camera.viewfinder", [], false)
        case .duplicates: ("Find Duplicates", "identical same copies", "doc.on.doc", [], false)
        case .similar: ("Similar & Blurry Photos", "burst duplicate pictures", "photo.stack", [], false)
        case .uninstall: ("Uninstall an App", "remove delete app", "trash", [.app], false)
        case .trust: ("Who Made This App?", "trust check safe developer signature malware", "checkmark.seal", [.app], false)
        case .leftovers: ("Leftovers of Removed Apps", "old settings support files", "tray", [], false)
        case .startup: ("Startup Items", "login launch open boot", "power", [], false)
        case .checkup: ("Is My Mac OK?", "checkup health battery backup drive firewall", "heart.text.square", [], false)
        case .slow: ("What's Slowing My Mac?", "cpu memory slow busy fan hot", "tortoise", [], false)
        case .keepAwake: ("Keep Awake", "caffeine sleep stay on prevent", "cup.and.saucer", [], false)
        case .awake: ("What's Stopping Sleep?", "awake sleep battery drain", "moon.zzz", [], false)
        case .archive: ("Archive to Another Drive", "external move backup copy", "externaldrive", [.folder, .video, .image, .other, .pdf, .office], true)
        case .watch: ("Watch a Folder's Size", "grow limit alert", "eye", [], false)
        case .quickClean: ("Quick Clean", "free space clean junk cache", "bolt.fill", [], false)
        case .scan: ("Scan Now", "full scan space storage disk", "sparkle.magnifyingglass", [], false)
        case .privacy: ("What My Files Reveal", "privacy shield metadata location folders", "hand.raised", [], false)
        case .explore: ("Explore Folders by Size", "browse big space usage", "folder", [], false)
        case .history: ("History & Undo", "log restore put back past", "clock.arrow.circlepath", [], false)
        }
    }

    public var title: String { entry.title }
    public var symbol: String { entry.symbol }
    public var files: Set<FileKind> { entry.files }

    /// 0 when it doesn't match; higher is better. Every typed word has to match something.
    func score(_ query: String) -> Int {
        func fold(_ s: String) -> [String] { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let asked = fold(query), title = fold(entry.title), words = fold(entry.words)
        guard !asked.isEmpty else { return 1 }
        var total = 0
        for q in asked {
            let best = max(title.map { $0 == q ? 12 : $0.hasPrefix(q) ? 9 : 0 }.max() ?? 0, words.map { $0 == q ? 8 : $0.hasPrefix(q) ? 5 : 0 }.max() ?? 0,
                           q.count >= 4 && (title + words).contains { $0.contains(q) || Self.close($0, q) } ? 2 : 0)
            if best == 0 { return 0 }
            total += best
        }
        return total + (title.first?.hasPrefix(asked[0]) == true ? 3 : 0)
    }

    /// One wrong, missing or swapped letter.
    static func close(_ a: String, _ b: String) -> Bool {
        let a = Array(a), b = Array(b)
        guard abs(a.count - b.count) <= 1, a.count >= 4 else { return false }
        let head = zip(a, b).prefix { $0 == $1 }.count, tail = zip(a.reversed(), b.reversed()).prefix { $0 == $1 }.count
        if head + tail >= max(a.count, b.count) - 1 { return true }
        return a.count == b.count && head + tail == a.count - 2 && a[head] == b[head + 1] && a[head + 1] == b[head]
    }

    /// Tools for what was typed and, when files are given, only the ones that take all of them.
    public static func matching(_ query: String, files: [String] = []) -> [Tool] {
        let kinds = Set(files.map(FileKind.of))
        return allCases.enumerated().compactMap { i, t -> (Tool, Int, Int)? in
            if !files.isEmpty { guard kinds.isSubset(of: t.files), t.entry.many || files.count == 1 else { return nil } }
            let s = t.score(query)
            return s > 0 ? (t, s, i) : nil
        }
        .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }.map(\.0)
    }

    /// "3 photos and a PDF"
    public static func describe(_ files: [String]) -> String {
        if files.count == 1 { return (files[0] as NSString).lastPathComponent }
        let names: [(FileKind, String)] = [(.image, "picture"), (.video, "video"), (.pdf, "PDF"), (.office, "document"), (.app, "app"), (.folder, "folder"), (.other, "file")]
        let parts = names.compactMap { k, n -> String? in let c = files.filter { FileKind.of($0) == k }.count; return c == 0 ? nil : "\(c) \(n)\(c == 1 ? "" : "s")" }
        return ShareReport.list(parts)
    }
}
#endif
