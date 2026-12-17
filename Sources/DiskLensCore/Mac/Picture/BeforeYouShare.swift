#if os(macOS)
import Foundation
import PDFKit

/// What a file would tell the person you send it to.
public struct ShareReport: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let spots: [PrivateSpot]
    /// Email addresses, phone and card numbers in a PDF's text. You choose what to remove.
    public let terms: [String]
    public let metadata: MetadataReport?
    /// nil when it was read; otherwise why it couldn't be.
    public let problem: String?
    /// True when a PDF's pages are pictures, so their words weren't looked at.
    public let textUnread: Bool

    public init(path: String, spots: [PrivateSpot] = [], terms: [String] = [], metadata: MetadataReport? = nil, problem: String? = nil, textUnread: Bool = false) {
        self.textUnread = textUnread
        self.path = path
        self.spots = spots
        self.terms = terms
        self.metadata = metadata
        self.problem = problem
    }

    public var name: String { (path as NSString).lastPathComponent }
    public var isClean: Bool { problem == nil && spots.isEmpty && terms.isEmpty && metadata?.revealsAnything != true }
    private var noun: String { switch metadata?.kind { case .image: "photo"; case .video: "video"; case .pdf: "PDF"; case .office: "document"; case nil: "file" } }

    static func list(_ parts: [String]) -> String { parts.count < 2 ? parts.first ?? "" : parts.dropLast().joined(separator: ", ") + " and " + parts.last! }

    /// "This photo shows 3 faces and a card number, and records where it was taken. All of it can be removed in a copy."
    public var sentence: String {
        if let problem { return problem }
        let unread = "Its pages are pictures, so DiskLens couldn't read the words on them. Use PDF Tools → Make Searchable first, then check the new copy."
        if isClean, textUnread { return "This PDF doesn't record names. " + unread }
        if isClean {
            return metadata?.kind == .video ? "This video doesn't record a place, device or name. DiskLens doesn't look at what's shown in videos, so watch it once before you share."
                : metadata?.kind == .office ? "This document doesn't record names or a place. DiskLens doesn't read the text in it, so look through it once."
                : "Nothing private was found in this \(noun). DiskLens looks for faces, codes, numbers and hidden details, but can't know everything that's private to you."
        }
        var shows: [String] = []
        let faces = spots.filter { $0.kind == .face }.count, codes = spots.filter { $0.kind == .code }.count
        if faces > 0 { shows.append("\(faces) face\(faces == 1 ? "" : "s")") }
        let texts = Dictionary(grouping: spots.filter { $0.kind == .text }, by: \.detail)
        for k in texts.keys.sorted() { shows.append(texts[k]!.count == 1 ? "private text (\(k.lowercased()))" : "\(texts[k]!.count) lines of private text (\(k.lowercased()))") }
        if codes > 0 { shows.append(codes == 1 ? "a QR code" : "\(codes) QR codes") }
        if !terms.isEmpty { shows.append("\(terms.count) email address\(terms.count == 1 ? "" : "es") or number\(terms.count == 1 ? "" : "s") in its text") }
        var records: [String] = []
        if metadata?.revealsLocation == true { records.append("where it was taken") }
        if metadata?.device != nil { records.append("the device that made it") }
        if metadata?.serials.isEmpty == false { records.append("its serial number") }
        if metadata?.people.isEmpty == false { records.append("a person's or company's name") }
        let a = shows.isEmpty ? "" : " shows " + Self.list(shows), b = records.isEmpty ? "" : " records " + Self.list(records)
        return "This \(noun)\(a)\(a.isEmpty || b.isEmpty ? "" : ", and")\(b). All of it can be removed in a copy." + (textUnread ? " " + unread : "")
    }
}

public enum BeforeYouShare {
    public static func check(_ path: String) async -> ShareReport {
        guard PathState.of(path) == .exists else { return ShareReport(path: path, problem: "Couldn't check: the file isn't there any more.") }
        guard let kind = MetadataInspector.kind(for: path) else { return ShareReport(path: path, problem: "Couldn't check: DiskLens reads photos, videos, PDFs and Word, Excel and PowerPoint files.") }
        guard let meta = await MetadataInspector.inspect(path) else { return ShareReport(path: path, problem: "Couldn't check: the file wouldn't open.") }
        switch kind {
        case .image:
            guard let image = MediaLibrary.thumbnail(path, maxPixels: 4000) else { return ShareReport(path: path, problem: "Couldn't check: the picture wouldn't open.") }
            return ShareReport(path: path, spots: PictureTools.privateSpots(in: image), metadata: meta)
        case .pdf:
            guard let doc = PDFDocument(url: URL(fileURLWithPath: path)) else { return ShareReport(path: path, problem: "Couldn't check: the PDF wouldn't open.") }
            if doc.isLocked { return ShareReport(path: path, problem: "Couldn't check: this PDF needs a password.") }
            return ShareReport(path: path, terms: PDFTools.suggestedTerms(path), metadata: meta,
                               textUnread: (doc.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).count < 10 * doc.pageCount)
        case .video, .office: return ShareReport(path: path, metadata: meta)
        }
    }

    /// Saves a copy without the private parts. The original stays as it is.
    public static func makeSafeCopy(_ r: ShareReport) async -> PictureTools.Saved {
        guard r.problem == nil, let meta = r.metadata else { return .init(path: nil, message: r.sentence) }
        // Drawn pictures carry no hidden details, so covering also removes those.
        if meta.kind == .image, !r.spots.isEmpty { return PictureTools.save(r.path, marks: r.spots.map(PictureMark.init)) }
        if meta.kind == .pdf, !r.terms.isEmpty {
            let out = await PDFTools.redact(r.path, terms: r.terms)
            return .init(path: out.output, message: out.output == nil ? out.message : "Saved \((out.output! as NSString).lastPathComponent). \(out.message).")
        }
        let c = await MetadataCleaner.clean(meta, level: .identifying, mode: .saveCopy)
        return .init(path: c.ok ? c.output : nil, message: c.message)
    }
}
#endif
