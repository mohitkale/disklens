#if os(macOS)
@testable import DiskLensCore
import AppKit
import XCTest

final class OrganiseTests: XCTestCase {
    private var root = ""
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("organise-\(UUID())").path
        try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
    }
    override func tearDown() { try? fm.removeItem(atPath: root) }

    @discardableResult private func make(_ name: String, _ text: String = "x") throws -> String {
        let p = root + "/" + name
        try Data(text.utf8).write(to: URL(fileURLWithPath: p))
        return p
    }
    private func listing() throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: try fm.subpathsOfDirectory(atPath: root).map { p in (p, (try? String(contentsOfFile: root + "/" + p, encoding: .utf8)) ?? "folder") })
    }
    private func undoAll(_ moves: [MovedItem]) { for m in moves { let r = Undo.restore(m); XCTAssertTrue(r.restored, "\(m.name): \(r.message)") } }

    // MARK: Rename

    func testRenameRules() {
        var r = RenameRule()
        r.find = "img_"; r.replace = "Trip "
        XCTAssertEqual(r.stem("IMG_0012", index: 0, date: nil), "Trip 0012")
        r = RenameRule(); r.numbering = .only; r.baseName = "Holiday"; r.start = 9; r.digits = 2
        XCTAssertEqual([0, 1].map { r.stem("x", index: $0, date: nil) }, ["Holiday 09", "Holiday 10"])
        r = RenameRule(); r.date = .before; r.letters = .lower
        XCTAssertEqual(r.stem("Plan", index: 0, date: DateComponents(calendar: .current, year: 2026, month: 11, day: 3).date), "2026-11-03 plan")
    }

    func testClashesAreFoundBeforeAnythingMoves() throws {
        let a = try make("a.txt"), b = try make("b.txt"), c = try make("c.txt")
        var r = RenameRule(); r.find = "a"; r.replace = "c"
        XCTAssertEqual(Renamer.plan([a], rule: r).first?.problem, .taken)
        r.find = "a"; r.replace = "B"
        XCTAssertEqual(Renamer.plan([a], rule: r).first?.problem, .taken, "B.txt and b.txt are the same name on a Mac")
        r = RenameRule(); r.numbering = .only; r.baseName = "same"; r.digits = 1
        XCTAssertTrue(Renamer.plan([a, b, c], rule: r).allSatisfy(\.isReady))
        XCTAssertEqual(Renamer.check([a, b].map { PlannedMove(from: $0, to: root + "/z.txt") }).map(\.problem), [.sameAsOther, .sameAsOther])
        r = RenameRule(); r.find = "a"; r.replace = ""
        XCTAssertEqual(Renamer.plan([a], rule: r).first?.problem, .empty)
        r.replace = "x/y"
        XCTAssertEqual(Renamer.plan([a], rule: r).first?.problem, .badCharacter)
        r.replace = ".hid"
        XCTAssertEqual(Renamer.plan([a], rule: r).first?.problem, .hidden)
        r.replace = String(repeating: "é", count: 200)
        XCTAssertEqual(Renamer.plan([a], rule: r).first?.problem, .tooLong)
        XCTAssertEqual(Renamer.plan([root + "/nope.txt"], rule: r).first?.problem != nil, true)
    }

    func testNeverOverwritesAFileThatAppearsLate() throws {
        let a = try make("a.txt", "mine")
        let plan = [PlannedMove(from: a, to: root + "/new.txt")]
        try make("new.txt", "theirs")
        let r = FileMover.apply(plan)
        XCTAssertTrue(r.moves.isEmpty)
        XCTAssertEqual(r.failures.first?.message, PlannedMove.Problem.taken.text)
        XCTAssertEqual(try listing(), ["a.txt": "mine", "new.txt": "theirs"])
    }

    func testChangingOnlyCapitalsWorksAndUndoes() throws {
        let a = try make("PHOTO.txt")
        var rule = RenameRule(); rule.letters = .lower
        let r = FileMover.apply(Renamer.plan([a], rule: rule))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root), ["photo.txt"])
        undoAll(r.moves)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root), ["PHOTO.txt"])
    }

    func testRenamingAndOrganising500FilesUndoesCompletely() throws {
        let exts = ["pdf", "jpg", "mov", "zip", "txt", "dmg", "xlsx", "mystery"]
        let paths = try (0..<500).map { try make("IMG_\($0).\(exts[$0 % exts.count])", "content \($0)") }
        let before = try listing()

        var rule = RenameRule(); rule.numbering = .only; rule.baseName = "Trip"; rule.date = .after
        let renamed = FileMover.apply(Renamer.plan(paths, rule: rule))
        XCTAssertEqual(renamed.moves.count, 500, "\(renamed.failures.prefix(2))")
        XCTAssertTrue(try listing().keys.allSatisfy { $0.hasPrefix("Trip ") })

        let organised = FileMover.apply(Organiser.plan(root, by: .kind))
        XCTAssertEqual(organised.moves.count, 500 - 62, "files it can't place stay put")
        XCTAssertTrue(fm.fileExists(atPath: root + "/PDFs"))

        // Through the saved log, as History does.
        let log = try JSONDecoder().decode([MovedItem].self, from: JSONEncoder().encode(organised.moves))
        undoAll(log)
        undoAll(renamed.moves)
        XCTAssertEqual(try listing(), before, "every name, folder and byte is as it was")
    }

    func testUndoExplainsWhatItCannotPutBack() throws {
        let a = try make("a.txt"), b = try make("b.txt")
        let r = FileMover.apply([PlannedMove(from: a, to: root + "/a2.txt"), PlannedMove(from: b, to: root + "/b2.txt")])
        try fm.removeItem(atPath: root + "/a2.txt")
        try make("b.txt", "new one")
        XCTAssertEqual(Undo.check(r.moves[0]).text, "It isn't where DiskLens put it any more. It was moved, renamed or deleted since.")
        XCTAssertEqual(Undo.check(r.moves[1]).verdict, .blocked(.nameTaken))
    }

    // MARK: Organise and sources

    func testLeavesFoldersAppsAndUnfinishedDownloadsAlone() throws {
        try make("report.pdf"); try make("movie.mp4.crdownload"); try make(".hidden.pdf"); try make("notes.weird")
        try fm.createDirectory(atPath: root + "/My.app/Contents", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: root + "/link.pdf", withDestinationPath: root + "/report.pdf")
        XCTAssertEqual(Organiser.plan(root, by: .kind).map(\.to), [root + "/PDFs/report.pdf"])
    }

    func testGroupsBySource() throws {
        try make("a.pdf"); try make("b.zip"); try make("c.txt")
        func source(_ p: String) -> DownloadSource? {
            p.hasSuffix("a.pdf") ? DownloadSource(site: "example.com", via: "Safari", date: nil) : p.hasSuffix("b.zip") ? DownloadSource(site: nil, via: "Mail", date: nil) : nil
        }
        XCTAssertEqual(Organiser.plan(root, by: .source, source: source).map(\.to), [root + "/example.com/a.pdf", root + "/Saved by Mail/b.zip"])
        let g = Organiser.bySource([root], source: source)
        XCTAssertEqual(Set(g.map(\.name)), ["example.com", "Saved by Mail", "Not recorded"])
        XCTAssertEqual(g.last?.isKnown, false)
        XCTAssertEqual(g.last?.files.first?.note, "macOS didn't keep where this came from.")
    }

    func testScreenshotSentences() {
        func shot(_ days: Double) -> FindingItem { FindingItem(path: "/s\(days).png", bytes: 1_000_000, note: "", lastUsed: Date().addingTimeInterval(-days * 86_400), usedBy: nil, quickSafe: false) }
        XCTAssertTrue(Organiser.screenshotSentence([]).hasPrefix("No screenshots found"))
        XCTAssertEqual(Organiser.screenshotSentence([shot(1)]), "You have 1 screenshot, 1 MB in all. None is older than 3 months.")
        XCTAssertTrue(Organiser.screenshotSentence([shot(1), shot(200)]).contains("1 is older than 3 months"))
    }

    // MARK: Find

    func testUnderstandsPlainSearches() throws {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .gmt
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 10))!
        func parse(_ s: String) -> FileQuery { FileQuery.parse(s, now: now, calendar: cal) }
        func d(_ y: Int, _ m: Int, _ day: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: day))! }

        let q = parse("big PDFs from last month from github.com about budget")
        XCTAssertEqual(q.groups, [.pdfs]); XCTAssertEqual(q.minBytes, 100_000_000); XCTAssertEqual(q.source, "github.com"); XCTAssertEqual(q.words, ["budget"])
        XCTAssertEqual(q.after, d(2026, 11, 1)); XCTAssertEqual(q.before, d(2026, 12, 1))
        XCTAssertEqual(q.understood.count, 5)
        XCTAssertEqual(parse("videos over 1.5 gb").minBytes, 1_500_000_000)
        XCTAssertEqual(parse("photos from march").after, d(2026, 3, 1))
        XCTAssertEqual(parse("photos from december 2024").before, d(2025, 1, 1))
        XCTAssertEqual(parse("zips before 2024").before, d(2024, 1, 1))
        XCTAssertEqual(parse("spreadsheets from 2023").after, d(2023, 1, 1))
        XCTAssertEqual(parse("files from the last 3 weeks").after, cal.date(byAdding: .weekOfYear, value: -3, to: now))
        XCTAssertTrue(parse("screenshots from yesterday").screenshots)
        XCTAssertEqual(parse("maybe march").words, ["maybe"], "words are never read as half a month")
        XCTAssertTrue(parse("find all my files").isEmpty)
    }

    func testSearchTextCannotBreakOutOfTheQuery() {
        let q = FileQuery.parse("x\"||kMDItemFSName==\"*")
        XCTAssertFalse(q.predicate.contains("==\"*\""))
        XCTAssertTrue(q.predicate.contains("\\\""))
    }

    func testSearchesFoldersItselfSoAnIncompleteSpotlightDoesNotMatter() throws {
        try make("Budget plan.pdf", String(repeating: "x", count: 3_000)); try make("budget.txt"); try make("Trip.pdf")
        try fm.createDirectory(atPath: root + "/node_modules", withIntermediateDirectories: true)
        try make("node_modules/budget.pdf")
        func names(_ q: String) -> [String] {
            FileQuery.parse(q).walk(root, source: { $0.hasSuffix("Trip.pdf") ? DownloadSource(site: "mail.example.com", via: nil, date: nil) : nil }).map { ($0 as NSString).lastPathComponent }.sorted()
        }
        XCTAssertEqual(names("pdfs about budget"), ["Budget plan.pdf"])
        XCTAssertEqual(names("pdfs from today"), ["Budget plan.pdf", "Trip.pdf"])
        XCTAssertEqual(names("files over 2 kb"), ["Budget plan.pdf"])
        XCTAssertEqual(names("files from example.com"), ["Trip.pdf"])
        XCTAssertEqual(names("pdfs before 2020"), [])
    }

    // MARK: Smart names

    private let invoice = ["ACME Corporation", "12 Market Street", "INVOICE", "Invoice no. 4471", "Date: 3 November 2026", "Due date: 3 December 2026", "Bill to", "Jane Example Ltd", "Widgets", "Total", "$1,240.00"]

    func testNamesAnInvoiceAndShowsItsWords() {
        let s = SmartNames.suggest("/x/scan0001.pdf", lines: invoice)
        XCTAssertEqual(s.stem(), "ACME invoice 2026-11-03")
        XCTAssertEqual(s.stem(withAmount: true), "ACME invoice $1,240.00 2026-11-03")
        XCTAssertEqual(s.sentence, "Looks like an invoice from ACME, dated 3 November 2026.".replacingOccurrences(of: "3 November 2026", with: s.date!.formatted(.dateTime.day().month(.wide).year())))
        XCTAssertEqual(s.clues.map(\.words), ["ACME Corporation", "INVOICE", "Date: 3 November 2026", "Total $1,240.00"].sorted { a, b in
            let order = ["INVOICE", "ACME Corporation", "Date: 3 November 2026", "Total $1,240.00"]; return order.firstIndex(of: a)! < order.firstIndex(of: b)! })
    }

    func testSkipsWhenUnsure() {
        for lines in [["Dear diary", "Today was fine"], ["Invoice"], ["Meeting 3 November 2026"], ["Acme Ltd", "Some notes"]] {
            let s = SmartNames.suggest("/x/a.pdf", lines: lines)
            XCTAssertEqual(s.skip, .unsure, "\(lines)"); XCTAssertNil(s.stem())
        }
        XCTAssertNil(SmartNames.findDate(["3 May 2026", "9 June 2026"], dayFirst: true), "two dates and no label: don't pick one")
        XCTAssertNil(SmartNames.findDate(["Due date: 3 May 2026"], dayFirst: true))
        XCTAssertNil(SmartNames.findSender(["Bill to:", "Jane Example Ltd"]), "that's you, not the sender")
        XCTAssertNil(SmartNames.findSender(["jane@gmail.com", "Gmail"]))
        XCTAssertEqual(SmartNames.findSender(["Blue Fern", "Receipt", "help@bluefern.com"])?.value, "Blue Fern")
    }

    func testDates() {
        func day(_ s: String, _ first: Bool = true) -> [String] { SmartNames.dates(in: s, dayFirst: first).map(RenameRule.day) }
        XCTAssertEqual(day("2026-11-03"), ["2026-11-03"]); XCTAssertEqual(day("Nov 3rd, 2026"), ["2026-11-03"]); XCTAssertEqual(day("03-Nov-2026"), ["2026-11-03"])
        XCTAssertEqual(day("03/11/2026"), ["2026-11-03"]); XCTAssertEqual(day("03/11/2026", false), ["2026-03-11"]); XCTAssertEqual(day("25/12/2026", false), ["2026-12-25"])
        XCTAssertEqual(day("31/02/2026"), []); XCTAssertEqual(day("order 12345678"), [])
    }

    func testReadsAScanWithNoTextOfItsOwn() throws {
        // A picture of an invoice, so only text recognition can read it.
        let size = NSSize(width: 1200, height: 1500)
        let image = NSImage(size: size, flipped: true) { r in
            NSColor.white.setFill(); r.fill()
            for (i, l) in self.invoice.enumerated() { (l as NSString).draw(at: NSPoint(x: 90, y: 90 + i * 110), withAttributes: [.font: NSFont.systemFont(ofSize: 44), .foregroundColor: NSColor.black]) }
            return true
        }
        let rep = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let path = root + "/scan0001.png"
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(SmartNames.suggest(path).stem(), "ACME invoice 2026-11-03")
        XCTAssertEqual(SmartNames.suggest(try make("broken.pdf")).skip, .unreadable)
        XCTAssertEqual(SmartNames.suggest(try make("a.zip")).skip, .unsupported)
    }
}
#endif
