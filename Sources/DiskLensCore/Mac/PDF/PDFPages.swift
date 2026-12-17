#if os(macOS)
import AppKit
import CoreText
import Foundation
import PDFKit

/// One page in a new order: which page of the original, and quarter turns added to it.
public struct PageEdit: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let page: Int
    public var turns: Int

    public init(page: Int, turns: Int = 0) {
        id = UUID()
        self.page = page
        self.turns = turns
    }
}

/// Something placed on a page. Positions are fractions of the page as you see it, from the top left.
public struct PageMark: Identifiable, Hashable, Sendable {
    public enum Content: Hashable, Sendable {
        case text(String)
        /// Pen strokes, each a list of points from 0 to 1 inside the box.
        case signature([[CGPoint]])
    }
    public let id: UUID
    public var page: Int
    public var box: CGRect
    public var content: Content

    public init(page: Int, box: CGRect, content: Content) {
        id = UUID()
        self.page = page
        self.box = box
        self.content = content
    }
}

extension PDFTools {
    public struct Output: Sendable {
        public let path: String?
        public let message: String
        public var ok: Bool { path != nil }

        public init(path: String?, message: String) {
            self.path = path
            self.message = message
        }
    }

    static func save(_ doc: PDFDocument, beside path: String, suffix: String, options: [PDFDocumentWriteOption: Any] = [:]) -> URL? {
        let src = URL(fileURLWithPath: path)
        let dest = MediaConverter.uniqueURL(src.deletingLastPathComponent().appendingPathComponent("\(src.deletingPathExtension().lastPathComponent) (\(suffix)).pdf"))
        return doc.write(to: dest, withOptions: options) ? dest : nil
    }

    static func open(_ path: String) -> (PDFDocument?, Output?) {
        guard let doc = PDFDocument(url: URL(fileURLWithPath: path)), doc.pageCount > 0 || doc.isLocked else { return (nil, Output(path: nil, message: "This isn't a readable PDF.")) }
        return doc.isLocked ? (nil, Output(path: nil, message: "This PDF needs a password. Remove it first with “Password”.")) : (doc, nil)
    }

    // MARK: Pages

    /// Saves a copy with the pages in this order and turned this way. Pages left out are left out of the copy only.
    public static func arrange(_ path: String, pages: [PageEdit], suffix: String = "edited") -> Output {
        let (doc, problem) = open(path)
        guard let doc else { return problem! }
        guard !pages.isEmpty else { return Output(path: nil, message: "Keep at least one page.") }
        let out = PDFDocument()
        for p in pages {
            guard let page = doc.page(at: p.page)?.copy() as? PDFPage else { return Output(path: nil, message: "Page \(p.page + 1) couldn't be read.") }
            page.rotation = ((page.rotation + p.turns * 90) % 360 + 360) % 360
            out.insert(page, at: out.pageCount)
        }
        guard let url = save(out, beside: path, suffix: suffix), PDFDocument(url: url)?.pageCount == pages.count else { return Output(path: nil, message: "Couldn't save the copy.") }
        return Output(path: url.path, message: "Saved \(pages.count) page\(pages.count == 1 ? "" : "s") as \(url.lastPathComponent)")
    }

    // MARK: Password

    /// Saves a copy that needs this password to open.
    public static func protect(_ path: String, password: String) -> Output {
        let (doc, problem) = open(path)
        guard let doc else { return problem! }
        guard !password.isEmpty else { return Output(path: nil, message: "Type a password first.") }
        guard let url = save(doc, beside: path, suffix: "protected", options: [.userPasswordOption: password, .ownerPasswordOption: password]) else { return Output(path: nil, message: "Couldn't save the copy.") }
        // Only call it protected after checking that it opens with the password and not without.
        guard let check = PDFDocument(url: url), check.isLocked, check.unlock(withPassword: password), check.pageCount == doc.pageCount else {
            try? FileManager.default.removeItem(at: url)
            return Output(path: nil, message: "The password couldn't be confirmed on the copy, so nothing was saved.")
        }
        return Output(path: url.path, message: "Saved \(url.lastPathComponent). It opens only with this password. If you forget it, DiskLens can't recover it.")
    }

    /// Saves a copy without the password. You have to know it.
    public static func unprotect(_ path: String, password: String) -> Output {
        guard let doc = PDFDocument(url: URL(fileURLWithPath: path)) else { return Output(path: nil, message: "This isn't a readable PDF.") }
        guard doc.isEncrypted else { return Output(path: nil, message: "This PDF has no password.") }
        if doc.isLocked || !password.isEmpty { guard doc.unlock(withPassword: password) else { return Output(path: nil, message: "That isn't the right password.") } }
        guard doc.permissionsStatus == .owner || doc.allowsDocumentAssembly else {
            return Output(path: nil, message: "This password opens the PDF, but its author doesn't allow changes. You need the owner password.")
        }
        let out = PDFDocument()
        for i in 0..<doc.pageCount { if let p = doc.page(at: i)?.copy() as? PDFPage { out.insert(p, at: out.pageCount) } }
        guard let url = save(out, beside: path, suffix: "no password"), let check = PDFDocument(url: url), !check.isEncrypted, check.pageCount == doc.pageCount else {
            return Output(path: nil, message: "Couldn't save the copy.")
        }
        return Output(path: url.path, message: "Saved \(url.lastPathComponent), which opens without a password.")
    }

    // MARK: Drawing on pages

    /// Rebuilds the given pages with something drawn on top, for good: text stays text, and links keep working.
    /// `draw` gets the page as you see it, in points, with the origin at the bottom left.
    static func overlay(_ doc: PDFDocument, pages: Set<Int>? = nil, draw: (Int, CGSize, CGContext) -> Void) -> PDFDocument? {
        struct Link { let page: Int; let box: CGRect; let url: URL?; let target: Int?; let point: CGPoint }
        var links: [Link] = []
        func upright(_ page: PDFPage) -> CGSize {
            let b = page.bounds(for: .mediaBox)
            return page.rotation % 180 == 0 ? b.size : CGSize(width: b.height, height: b.width)
        }
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { return nil }
            let t = pages == nil || pages!.contains(i) ? page.transform(for: .mediaBox) : .identity
            for a in page.annotations where a.type == "Link" {
                let dest = a.destination ?? (a.action as? PDFActionGoTo)?.destination
                links.append(Link(page: i, box: a.bounds.applying(t), url: a.url ?? (a.action as? PDFActionURL)?.url, target: dest?.page.map(doc.index(for:)), point: dest?.point ?? .zero))
            }
        }
        struct Entry { let label: String; let target: Int?; let children: [Entry] }
        func read(_ o: PDFOutline) -> [Entry] {
            (0..<o.numberOfChildren).compactMap { o.child(at: $0) }.map { c in
                Entry(label: c.label ?? "", target: (c.destination ?? (c.action as? PDFActionGoTo)?.destination)?.page.map(doc.index(for:)), children: read(c))
            }
        }
        let outline = doc.outlineRoot.map(read) ?? []

        let out = PDFDocument()
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { return nil }
            if let pages, !pages.contains(i) {
                guard let copy = page.copy() as? PDFPage else { return nil }
                for a in copy.annotations where a.type == "Link" { copy.removeAnnotation(a) }
                out.insert(copy, at: i)
                continue
            }
            let size = upright(page)
            var box = CGRect(origin: .zero, size: size)
            let data = NSMutableData()
            guard let consumer = CGDataConsumer(data: data), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
            ctx.beginPage(mediaBox: &box)
            ctx.saveGState()
            page.draw(with: .mediaBox, to: ctx)
            ctx.restoreGState()
            draw(i, size, ctx)
            ctx.endPage()
            ctx.closePDF()
            guard let new = PDFDocument(data: data as Data)?.page(at: 0) else { return nil }
            out.insert(new, at: i)
        }
        for l in links {
            guard let page = out.page(at: l.page) else { continue }
            let a = PDFAnnotation(bounds: l.box, forType: .link, withProperties: nil)
            if let u = l.url { a.action = PDFActionURL(url: u) } else if let t = l.target, let target = out.page(at: t) { a.action = PDFActionGoTo(destination: PDFDestination(page: target, at: l.point)) } else { continue }
            page.addAnnotation(a)
        }
        func build(_ entries: [Entry], into root: PDFOutline) {
            for e in entries {
                let o = PDFOutline()
                o.label = e.label
                if let t = e.target, let p = out.page(at: t) { o.destination = PDFDestination(page: p, at: CGPoint(x: 0, y: p.bounds(for: .mediaBox).maxY)) }
                build(e.children, into: o)
                root.insertChild(o, at: root.numberOfChildren)
            }
        }
        if !outline.isEmpty {
            let root = PDFOutline()
            build(outline, into: root)
            out.outlineRoot = root
        }
        out.documentAttributes = doc.documentAttributes
        return out
    }

    static func draw(_ text: String, size: CGFloat, color: CGColor, ctx: CGContext, at place: (CGSize) -> CGPoint) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor(cgColor: color) ?? .black]))
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = place(CGSize(width: width, height: ascent))
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    public enum NumberPlace: String, CaseIterable, Sendable { case left, centre, right }

    /// Adds page numbers at the bottom and, if given, a light watermark across each page.
    public static func stamp(_ path: String, numbers: NumberPlace?, startAt first: Int = 1, total: Bool = false, watermark: String = "") -> Output {
        let (doc, problem) = open(path)
        guard let doc else { return problem! }
        let mark = watermark.trimmingCharacters(in: .whitespaces)
        guard numbers != nil || !mark.isEmpty else { return Output(path: nil, message: "Choose page numbers or type a watermark.") }
        let count = doc.pageCount
        let made = overlay(doc) { i, size, ctx in
            if !mark.isEmpty {
                // As wide as the page's diagonal allows.
                let diagonal = hypot(size.width, size.height), base: CGFloat = 100
                let natural = (mark as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: base)]).width
                let font = min(size.width * 0.22, base * diagonal * 0.62 / max(1, natural))
                ctx.saveGState()
                ctx.translateBy(x: size.width / 2, y: size.height / 2)
                ctx.rotate(by: atan2(size.height, size.width))
                draw(mark, size: font, color: CGColor(gray: 0.5, alpha: 0.22), ctx: ctx) { CGPoint(x: -$0.width / 2, y: -$0.height / 3) }
                ctx.restoreGState()
            }
            if let numbers {
                draw(total ? "\(first + i) / \(first + count - 1)" : "\(first + i)", size: 10, color: CGColor(gray: 0.25, alpha: 1), ctx: ctx) {
                    CGPoint(x: numbers == .left ? 36 : numbers == .right ? size.width - 36 - $0.width : (size.width - $0.width) / 2, y: 22)
                }
            }
        }
        guard let made, let url = save(made, beside: path, suffix: numbers == nil ? "watermarked" : mark.isEmpty ? "numbered" : "numbered, watermarked"), PDFDocument(url: url)?.pageCount == count else {
            return Output(path: nil, message: "Couldn't save the copy.")
        }
        return Output(path: url.path, message: "Saved \(url.lastPathComponent)")
    }

    // MARK: Sign and fill in

    /// Saves filled-in form fields, text and signatures into a copy. Pages with a signature or text are
    /// drawn together with them, so they can't be dragged off again.
    public static func sign(_ doc: PDFDocument, marks: [PageMark], beside path: String) -> Output {
        let pages = Set(marks.map(\.page))
        let made = marks.isEmpty ? doc : overlay(doc, pages: pages) { i, size, ctx in
            for m in marks where m.page == i {
                let r = CGRect(x: m.box.minX * size.width, y: (1 - m.box.maxY) * size.height, width: m.box.width * size.width, height: m.box.height * size.height)
                paint(m.content, in: r, ctx: ctx)
            }
        }
        guard let made, let url = save(made, beside: path, suffix: marks.contains { if case .signature = $0.content { true } else { false } } ? "signed" : "filled in"),
              PDFDocument(url: url)?.pageCount == doc.pageCount else { return Output(path: nil, message: "Couldn't save the copy.") }
        return Output(path: url.path, message: "Saved \(url.lastPathComponent)")
    }

    static func paint(_ content: PageMark.Content, in r: CGRect, ctx: CGContext) {
        switch content {
        case let .text(s):
            draw(s, size: r.height * 0.75, color: CGColor(gray: 0, alpha: 1), ctx: ctx) { _ in CGPoint(x: r.minX, y: r.minY + r.height * 0.22) }
        case let .signature(strokes):
            ctx.saveGState()
            ctx.setStrokeColor(CGColor(red: 0.05, green: 0.1, blue: 0.35, alpha: 1))
            ctx.setFillColor(CGColor(red: 0.05, green: 0.1, blue: 0.35, alpha: 1))
            ctx.setLineWidth(max(1, r.height * 0.028))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            for s in strokes {
                let pts = s.map { CGPoint(x: r.minX + $0.x * r.width, y: r.maxY - $0.y * r.height) }
                guard let first = pts.first else { continue }
                ctx.move(to: first)
                if pts.count == 1 { ctx.addLine(to: first) } else { pts.dropFirst().forEach { ctx.addLine(to: $0) } }
                ctx.strokePath()
            }
            ctx.restoreGState()
        }
    }

    // MARK: Pictures

    /// One picture per page, as big as fits on paper (or the page as big as the picture).
    public static func fromPictures(_ paths: [String], fitPaper: Bool = true, to url: URL) -> Output {
        let paper = Locale.current.measurementSystem == .us ? CGSize(width: 612, height: 792) : CGSize(width: 595, height: 842)
        var first = CGRect(origin: .zero, size: paper)
        let dest = MediaConverter.uniqueURL(url)
        // Location and camera details stay in the originals: only the picture itself is drawn.
        guard !paths.isEmpty, let ctx = CGContext(dest as CFURL, mediaBox: &first, nil) else { return Output(path: nil, message: "Choose one or more pictures.") }
        var bad: [String] = []
        for p in paths {
            guard let image = MediaLibrary.thumbnail(p, maxPixels: 3500), let jpg = jpeg(image, quality: 0.85) else { bad.append((p as NSString).lastPathComponent); continue }
            let w = CGFloat(image.width), h = CGFloat(image.height)
            var page = CGRect(origin: .zero, size: fitPaper ? (w > h ? CGSize(width: paper.height, height: paper.width) : paper) : CGSize(width: w * 72 / 150, height: h * 72 / 150))
            let area = fitPaper ? page.insetBy(dx: 24, dy: 24) : page
            let s = min(area.width / w, area.height / h)
            ctx.beginPage(mediaBox: &page)
            ctx.draw(jpg, in: CGRect(x: area.midX - w * s / 2, y: area.midY - h * s / 2, width: w * s, height: h * s))
            ctx.endPage()
        }
        ctx.closePDF()
        guard bad.count < paths.count else { try? FileManager.default.removeItem(at: dest); return Output(path: nil, message: "None of these could be read as pictures.") }
        return Output(path: dest.path, message: "Saved \(paths.count - bad.count) picture\(paths.count - bad.count == 1 ? "" : "s") as \(dest.lastPathComponent)" + (bad.isEmpty ? "" : ". Couldn't read \(bad.joined(separator: ", "))"))
    }

    public static func toPictures(_ path: String, png: Bool = false, dpi: Double = 200) -> (urls: [URL], message: String) {
        let (doc, problem) = open(path)
        guard let doc else { return ([], problem!.message) }
        let src = URL(fileURLWithPath: path)
        let folder = MediaConverter.uniqueURL(src.deletingLastPathComponent().appendingPathComponent(src.deletingPathExtension().lastPathComponent + " pages"))
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)) != nil else { return ([], "Couldn't make a folder for the pictures.") }
        var out: [URL] = []
        let digits = String(doc.pageCount).count
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i), let image = render(page, dpi: dpi) else { continue }
            let url = folder.appendingPathComponent("Page " + String(format: "%0\(digits)d", i + 1) + (png ? ".png" : ".jpg"))
            if PictureFile.write(image, to: url) { out.append(url) }
        }
        return (out, out.count == doc.pageCount ? "Saved \(out.count) picture\(out.count == 1 ? "" : "s") in “\(folder.lastPathComponent)”" : "Saved \(out.count) of \(doc.pageCount) pages. The others couldn't be drawn.")
    }
}

/// Writes pixels and nothing else: no location, camera or names.
public enum PictureFile {
    public static func write(_ image: CGImage, to url: URL, quality: Double = 0.9) -> Bool {
        let type = ["png": "public.png", "heic": "public.heic"][url.pathExtension.lowercased()] ?? "public.jpeg"
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }
}
#endif
