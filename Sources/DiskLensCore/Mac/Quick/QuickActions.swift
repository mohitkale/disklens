#if os(macOS)
import Foundation
import PDFKit

/// One-step versions of the main tools, for Finder and Apple Shortcuts. Each saves a new file next to `url` and leaves it alone.
public enum QuickActions {
    public struct Result: Sendable {
        public let url: URL?
        public let message: String
        public init(url: URL?, message: String) {
            self.url = url
            self.message = message
        }
    }

    public static func smaller(_ url: URL) async -> Result {
        let kind: ShrinkCandidate.Kind
        switch FileKind.of(url.path) {
        case .pdf: kind = .pdf
        case .video: kind = .video
        case .image: kind = .image
        default: return Result(url: nil, message: "DiskLens makes pictures, videos and PDFs smaller.")
        }
        let bytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        let r = await ShrinkFinder.makeSmaller(ShrinkCandidate(path: url.path, kind: kind, bytes: bytes, estimate: nil, detail: "", modified: nil))
        guard r.ok, let out = r.output else { return Result(url: nil, message: r.message.isEmpty ? "It's already compact." : r.message) }
        return Result(url: URL(fileURLWithPath: out), message: "\(ByteFormat.string(r.before)) → \(ByteFormat.string(r.after))")
    }

    public static func safeCopy(_ url: URL) async -> Result {
        let r = await BeforeYouShare.check(url.path)
        if let p = r.problem { return Result(url: nil, message: p) }
        // Nothing to remove: the file itself is the safe version.
        if r.isClean { return Result(url: url, message: r.sentence) }
        let s = await BeforeYouShare.makeSafeCopy(r)
        return Result(url: s.path.map { URL(fileURLWithPath: $0) }, message: s.message)
    }

    public static func convert(_ url: URL, to format: ImageConvertOptions.Format) -> Result {
        var o = ImageConvertOptions()
        o.format = format
        let r = MediaConverter.convertImage(url.path, options: o, into: url.deletingLastPathComponent())
        return Result(url: r.output.map { URL(fileURLWithPath: $0) }, message: r.message)
    }

    /// Words in a picture or PDF. Scanned pages are read too.
    public static func text(in url: URL) -> String {
        if FileKind.of(url.path) == .pdf {
            guard let doc = PDFDocument(url: url), !doc.isLocked else { return "" }
            return (0..<doc.pageCount).compactMap { i -> String? in
                guard let page = doc.page(at: i) else { return nil }
                let s = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return s.count > 10 ? s : PDFTools.render(page, dpi: 200).map(PictureTools.text)
            }.joined(separator: "\n\n")
        }
        return MediaLibrary.thumbnail(url.path, maxPixels: 6000).map(PictureTools.text) ?? ""
    }

    public static func spaceSentence() -> String {
        let free = DiskMeasure.freeBytes()
        let total = (try? FileManager.default.attributesOfFileSystem(forPath: "/"))?[.systemSize] as? Int64 ?? 0
        let share = total > 0 ? Double(free) / Double(total) : 1
        return "\(ByteFormat.string(free)) free of \(ByteFormat.string(total)). " + (share < 0.1 ? "That's low: macOS needs room to work, so free some space soon." : "That's enough room to work.")
    }
}
#endif
