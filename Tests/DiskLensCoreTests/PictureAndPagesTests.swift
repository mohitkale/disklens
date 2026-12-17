#if os(macOS)
@testable import DiskLensCore
import AppKit
import PDFKit
import XCTest

final class PictureAndPagesTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("pages-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func pdf(_ pages: [String], link: Bool = false) throws -> String {
        let url = root.appendingPathComponent("doc.pdf")
        var box = CGRect(x: 0, y: 0, width: 400, height: 500)
        let ctx = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        for p in pages {
            ctx.beginPDFPage(nil)
            for (i, l) in p.components(separatedBy: "\n").enumerated() { PDFTools.draw(l, size: 18, color: .black, ctx: ctx) { _ in CGPoint(x: 40, y: 440 - i * 30) } }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        if link {
            let doc = try XCTUnwrap(PDFDocument(url: url))
            let a = PDFAnnotation(bounds: CGRect(x: 40, y: 430, width: 100, height: 30), forType: .link, withProperties: nil)
            a.action = PDFActionURL(url: URL(string: "https://example.com/")!)
            doc.page(at: 0)!.addAnnotation(a)
            let b = PDFAnnotation(bounds: CGRect(x: 40, y: 400, width: 100, height: 30), forType: .link, withProperties: nil)
            b.action = PDFActionGoTo(destination: PDFDestination(page: doc.page(at: 1)!, at: CGPoint(x: 0, y: 500)))
            doc.page(at: 0)!.addAnnotation(b)
            let top = PDFOutline(), o = PDFOutline()
            o.label = "Second"
            o.destination = PDFDestination(page: doc.page(at: 1)!, at: .zero)
            top.insertChild(o, at: 0)
            doc.outlineRoot = top
            XCTAssertTrue(doc.write(to: url))
        }
        return url.path
    }
    private func texts(_ path: String?) throws -> [String] {
        let doc = try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: try XCTUnwrap(path))))
        return (0..<doc.pageCount).map { (doc.page(at: $0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private func picture(_ lines: [String], name: String = "shot.png") throws -> String {
        let image = NSImage(size: NSSize(width: 1000, height: 90 + lines.count * 110), flipped: true) { r in
            NSColor.white.setFill(); r.fill()
            for (i, l) in lines.enumerated() { (l as NSString).draw(at: NSPoint(x: 60, y: 60 + i * 110), withAttributes: [.font: NSFont.systemFont(ofSize: 46), .foregroundColor: NSColor.black]) }
            return true
        }
        let rep = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let url = root.appendingPathComponent(name)
        try rep.representation(using: .png, properties: [:])!.write(to: url)
        return url.path
    }

    // MARK: PDF pages

    func testReorderRotateDeleteExtract() throws {
        let p = try pdf(["One", "Two", "Three"])
        let before = try Data(contentsOf: URL(fileURLWithPath: p))
        let r = PDFTools.arrange(p, pages: [PageEdit(page: 2, turns: 1), PageEdit(page: 0, turns: -1)])
        XCTAssertEqual(try texts(r.path), ["Three", "One"])
        let doc = PDFDocument(url: URL(fileURLWithPath: r.path!))!
        XCTAssertEqual([0, 1].map { doc.page(at: $0)!.rotation }, [90, 270])
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: p)), before, "the original never changes")
        XCTAssertFalse(PDFTools.arrange(p, pages: []).ok)
    }

    func testPasswords() throws {
        let p = try pdf(["Secret plans"])
        let locked = try XCTUnwrap(PDFTools.protect(p, password: "correct horse").path)
        XCTAssertTrue(PDFDocument(url: URL(fileURLWithPath: locked))!.isLocked)
        XCTAssertFalse(String(decoding: try Data(contentsOf: URL(fileURLWithPath: locked)), as: UTF8.self).contains("Secret"))
        XCTAssertEqual(PDFTools.unprotect(locked, password: "wrong").message, "That isn't the right password.")
        XCTAssertEqual(try texts(PDFTools.unprotect(locked, password: "correct horse").path), ["Secret plans"])
        XCTAssertEqual(PDFTools.unprotect(p, password: "x").message, "This PDF has no password.")
        XCTAssertTrue(PDFTools.arrange(locked, pages: [PageEdit(page: 0)]).message.contains("needs a password"))
        XCTAssertFalse(PDFTools.protect(p, password: "").ok)
    }

    func testPageNumbersAndWatermarkKeepTextLinksAndOutline() throws {
        let p = try pdf(["Chapter one", "Chapter two"], link: true)
        let r = PDFTools.stamp(p, numbers: .centre, startAt: 5, total: true, watermark: "DRAFT")
        let t = try texts(r.path)
        XCTAssertTrue(t[0].contains("Chapter one") && t[0].contains("5 / 6") && t[0].contains("DRAFT"), t[0])
        XCTAssertTrue(t[1].contains("6 / 6"))
        let doc = PDFDocument(url: URL(fileURLWithPath: r.path!))!
        let links = doc.page(at: 0)!.annotations.filter { $0.type == "Link" }
        XCTAssertEqual(links.count, 2)
        XCTAssertTrue(links.contains { ($0.url ?? ($0.action as? PDFActionURL)?.url)?.host == "example.com" })
        XCTAssertTrue(links.contains { ($0.destination ?? ($0.action as? PDFActionGoTo)?.destination)?.page.map(doc.index(for:)) == 1 })
        XCTAssertEqual(doc.outlineRoot?.child(at: 0)?.label, "Second")
        XCTAssertEqual(doc.outlineRoot?.child(at: 0)?.destination?.page.map(doc.index(for:)), 1)
        XCTAssertFalse(PDFTools.stamp(p, numbers: nil).ok)
    }

    func testStampingARotatedPageStaysUpright() throws {
        let p = try pdf(["Sideways"])
        let turned = try XCTUnwrap(PDFTools.arrange(p, pages: [PageEdit(page: 0, turns: 1)]).path)
        let r = try XCTUnwrap(PDFTools.stamp(turned, numbers: .right).path)
        let page = PDFDocument(url: URL(fileURLWithPath: r))!.page(at: 0)!
        XCTAssertEqual(page.bounds(for: .mediaBox).size, CGSize(width: 500, height: 400))
        let sel = try XCTUnwrap(page.selection(for: page.bounds(for: .mediaBox)))
        XCTAssertTrue(sel.string?.contains("Sideways") == true)
    }

    func testSigningAndFillingIn() throws {
        let p = try pdf(["Agreement", "Sign here"])
        let doc = PDFDocument(url: URL(fileURLWithPath: p))!
        let field = PDFAnnotation(bounds: CGRect(x: 40, y: 300, width: 200, height: 24), forType: .widget, withProperties: nil)
        field.widgetFieldType = .text; field.fieldName = "name"; field.font = .systemFont(ofSize: 14)
        doc.page(at: 1)!.addAnnotation(field)
        field.widgetStringValue = "Jane Example"
        let filled = PDFTools.sign(doc, marks: [], beside: p)
        XCTAssertEqual(PDFDocument(url: URL(fileURLWithPath: filled.path!))!.page(at: 1)!.annotations.first?.widgetStringValue, "Jane Example")

        let signature = PageMark(page: 1, box: CGRect(x: 0.1, y: 0.6, width: 0.4, height: 0.1), content: .signature([[.zero, CGPoint(x: 1, y: 1)], [CGPoint(x: 0.5, y: 0.5)]]))
        let r = PDFTools.sign(doc, marks: [signature, PageMark(page: 1, box: CGRect(x: 0.1, y: 0.8, width: 0.4, height: 0.04), content: .text("12 May 2026"))], beside: p)
        XCTAssertTrue(r.path!.hasSuffix("(signed).pdf"))
        let t = try texts(r.path)
        XCTAssertEqual(t[0], "Agreement"); XCTAssertTrue(t[1].contains("Sign here") && t[1].contains("12 May 2026"), t[1])
        let page = PDFDocument(url: URL(fileURLWithPath: r.path!))!.page(at: 1)!
        XCTAssertTrue(page.annotations.isEmpty, "a signature can't be dragged off")
        let image = try XCTUnwrap(PDFTools.render(page, dpi: 72))
        // The middle of the stroke is ink, not paper.
        let dot = NSBitmapImageRep(cgImage: image).colorAt(x: 40 + 80, y: 300 + 25)!
        XCTAssertLessThan(dot.redComponent, 0.6)
    }

    func testPicturesToPDFAndBack() throws {
        let a = try picture(["Hello there"], name: "a.png"), b = try picture(["Second one"], name: "b.png")
        let r = PDFTools.fromPictures([a, b, root.path + "/missing.png"], to: root.appendingPathComponent("Pictures.pdf"))
        XCTAssertEqual(PDFDocument(url: URL(fileURLWithPath: r.path!))?.pageCount, 2)
        XCTAssertTrue(r.message.contains("Couldn't read missing.png"))
        let back = PDFTools.toPictures(r.path!)
        XCTAssertEqual(back.urls.map(\.lastPathComponent), ["Page 1.jpg", "Page 2.jpg"])
        XCTAssertTrue(PictureTools.text(in: MediaLibrary.thumbnail(back.urls[0].path, maxPixels: 3000)!).contains("Hello there"))
        XCTAssertFalse(PDFTools.fromPictures([root.path + "/missing.png"], to: root.appendingPathComponent("No.pdf")).ok)
    }

    // MARK: Pictures

    func testCoveredTextCannotBeRecovered() async throws {
        let p = try picture(["Dinner on Friday", "Card 4242 4242 4242 4242", "See you at eight"])
        let report = await BeforeYouShare.check(p)
        XCTAssertEqual(report.spots.map(\.detail), ["Card number"])
        XCTAssertEqual(report.sentence, "This photo shows private text (card number). All of it can be removed in a copy.")
        let saved = await BeforeYouShare.makeSafeCopy(report)
        let out = try XCTUnwrap(saved.path, saved.message)
        let image = try XCTUnwrap(MediaLibrary.thumbnail(out, maxPixels: 4000))
        let text = PictureTools.text(in: image)
        XCTAssertFalse(text.contains("4242")); XCTAssertTrue(text.contains("Dinner")); XCTAssertTrue(text.contains("eight"))
        // Every pixel under the cover is plain black, so there's nothing to brighten or sharpen.
        let rep = NSBitmapImageRep(cgImage: image), box = report.spots[0].box
        for i in 1..<20 {
            let c = rep.colorAt(x: Int((box.minX + box.width * Double(i) / 20) * Double(image.width)), y: Int(box.midY * Double(image.height)))!
            XCTAssertLessThan(c.redComponent + c.greenComponent + c.blueComponent, 0.02)
        }
        let again = await BeforeYouShare.check(out)
        XCTAssertTrue(again.isClean)
    }

    func testBlurringTextHidesItForGood() throws {
        let p = try picture(["Top secret word", "Public line"])
        let image = MediaLibrary.thumbnail(p, maxPixels: 4000)!
        let box = PictureTools.lines(image).first { $0.text.contains("secret") }!.box
        let out = PictureTools.render(image, marks: [PictureMark(kind: .blur, from: box.origin, to: CGPoint(x: box.maxX, y: box.maxY))])!
        let text = PictureTools.text(in: out)
        XCTAssertFalse(text.contains("secret")); XCTAssertTrue(text.contains("Public line"))
    }

    func testRefusesToSaveACoverThatLeavesTextReadable() throws {
        let image = MediaLibrary.thumbnail(try picture(["Card 4242 4242 4242 4242"]), maxPixels: 4000)!
        let box = PictureTools.lines(image)[0].box
        let cover = PictureMark(kind: .cover, from: box.origin, to: CGPoint(x: box.maxX, y: box.maxY))
        XCTAssertTrue(PictureTools.leaks(original: image, covered: image, covers: [cover]), "an uncovered copy must be caught")
        XCTAssertFalse(PictureTools.leaks(original: image, covered: PictureTools.render(image, marks: [cover])!, covers: [cover]))
    }

    func testMarkupCropAndBackdrop() throws {
        let p = try picture(["Line one", "Line two"])
        let image = MediaLibrary.thumbnail(p, maxPixels: 4000)!
        let marked = PictureTools.render(image, marks: [PictureMark(kind: .box, from: CGPoint(x: 0.5, y: 0.5), to: CGPoint(x: 0.9, y: 0.9)), PictureMark(kind: .arrow, from: .zero, to: CGPoint(x: 0.5, y: 0.5)),
                                                        PictureMark(kind: .text, from: CGPoint(x: 0.6, y: 0.1), to: .zero, text: "Look here")])!
        XCTAssertTrue(PictureTools.text(in: marked).contains("Look here"))
        let cropped = PictureTools.render(image, marks: [], crop: CGRect(x: 0, y: 0, width: 1, height: 0.5))!
        XCTAssertEqual(cropped.height, image.height / 2, accuracy: 1)
        let t = PictureTools.text(in: cropped); XCTAssertTrue(t.contains("one") && !t.contains("two"), t)
        XCTAssertGreaterThan(PictureTools.render(image, marks: [], backdrop: .blue)!.width, image.width)
        let saved = PictureTools.save(p, marks: [], crop: CGRect(x: 0, y: 0, width: 1, height: 0.5), backdrop: .dark)
        XCTAssertTrue(saved.path!.hasSuffix("shot (marked up).png"))
    }

    // MARK: Before you share

    func testShareSentences() {
        func spot(_ k: PrivateSpot.Kind, _ i: Double, _ d: String = "") -> PrivateSpot { PrivateSpot(kind: k, box: CGRect(x: i, y: 0, width: 0.1, height: 0.1), detail: d) }
        let meta = MetadataReport(path: "/a.jpg", kind: .image, bytes: 1, coordinate: Coordinate(latitude: 1, longitude: 2))
        XCTAssertEqual(ShareReport(path: "/a.jpg", spots: [spot(.face, 0), spot(.face, 0.2), spot(.face, 0.4), spot(.text, 0.6, "Card number")], metadata: meta).sentence,
                       "This photo shows 3 faces and private text (card number), and records where it was taken. All of it can be removed in a copy.")
        XCTAssertTrue(ShareReport(path: "/a.jpg", metadata: MetadataReport(path: "/a.jpg", kind: .image, bytes: 1)).sentence.hasPrefix("Nothing private was found in this photo."))
        XCTAssertTrue(ShareReport(path: "/a.mov", metadata: MetadataReport(path: "/a.mov", kind: .video, bytes: 1)).sentence.contains("doesn't look at what's shown"))
        XCTAssertTrue(ShareReport(path: "/a.pdf", metadata: MetadataReport(path: "/a.pdf", kind: .pdf, bytes: 1), textUnread: true).sentence.contains("couldn't read the words"))
    }

    func testChecksAndFixesAPDF() async throws {
        let p = try pdf(["Write to jane@example.com\nabout the plan"])
        let r = await BeforeYouShare.check(p)
        XCTAssertEqual(r.terms, ["jane@example.com"])
        let s = await BeforeYouShare.makeSafeCopy(r)
        let t = try texts(s.path)[0]
        XCTAssertFalse(t.contains("jane")); XCTAssertTrue(t.contains("plan"))
        let missing = await BeforeYouShare.check(root.path + "/none.jpg")
        XCTAssertTrue(missing.sentence.hasPrefix("Couldn't check"))
        let odd = await BeforeYouShare.check(try { let u = root.appendingPathComponent("a.zip"); try Data("x".utf8).write(to: u); return u.path }())
        XCTAssertTrue(odd.sentence.hasPrefix("Couldn't check"))
    }
}
#endif
