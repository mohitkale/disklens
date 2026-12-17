#if os(macOS)
@testable import DiskLensCore
import AppKit
import XCTest

final class QuickTests: XCTestCase {
    func testTypingFindsTheRightTool() {
        func first(_ q: String) -> Tool? { Tool.matching(q).first }
        XCTAssertEqual(first("shrink"), .shrink); XCTAssertEqual(first("blur"), .cover); XCTAssertEqual(first("merge"), .pdfMerge)
        XCTAssertEqual(first("ocr"), .captureText); XCTAssertEqual(first("sign"), .pdfSign); XCTAssertEqual(first("caffeine"), .keepAwake)
        XCTAssertEqual(first("remove background"), .cutout); XCTAssertEqual(first("uninst"), .uninstall); XCTAssertEqual(first("pdf password"), .pdfPassword)
        XCTAssertEqual(first("subtitels"), .subtitles, "a typing mistake"); XCTAssertEqual(first("Récord"), .record)
        XCTAssertEqual(Tool.matching("").count, Tool.allCases.count); XCTAssertTrue(Tool.matching("zzzz").isEmpty); XCTAssertTrue(Tool.matching("pdf banana").isEmpty)
        for t in Tool.allCases { XCTAssertTrue(Tool.matching(t.title).prefix(2).contains(t), "\(t) is found by its own name") }
    }

    func testEverySymbolExists() {
        for t in Tool.allCases { XCTAssertNotNil(NSImage(systemSymbolName: t.symbol, accessibilityDescription: nil), t.symbol) }
        XCTAssertEqual(Set(Tool.allCases.map(\.title)).count, Tool.allCases.count)
    }

    func testDroppedFilesShowOnlyToolsThatSuit() {
        let one = Tool.matching("", files: ["/x/a.pdf"]), two = Tool.matching("", files: ["/x/a.pdf", "/x/b.pdf"]), mixed = Tool.matching("", files: ["/x/a.pdf", "/x/b.JPG"])
        XCTAssertTrue(one.contains(.pdfSign) && one.contains(.shareCheck) && !one.contains(.trim))
        XCTAssertFalse(two.contains(.pdfSign), "one at a time"); XCTAssertTrue(two.contains(.pdfMerge))
        XCTAssertTrue(mixed.contains(.pdfPictures) && mixed.contains(.shareCheck) && !mixed.contains(.pdfMerge))
        XCTAssertTrue(Tool.matching("", files: ["/x/a.mov"]).contains(.subtitles)); XCTAssertEqual(Tool.matching("gif", files: ["/x/a.mov"]).first, .gif)
        XCTAssertEqual(Set(Tool.matching("", files: ["/Applications/Safari.app"])), [.uninstall, .trust])
        XCTAssertFalse(Tool.matching("", files: ["/x/a.zip"]).isEmpty, "every file has something")
        XCTAssertEqual(Tool.describe(["/a.jpg", "/b.png", "/c.pdf"]), "2 pictures and 1 PDF"); XCTAssertEqual(Tool.describe(["/a.jpg"]), "a.jpg")
    }

    func testWhatStopsSleep() {
        let start = Date(timeIntervalSince1970: 1000)
        func a(_ p: String, _ t: String, _ n: String = "", extra: [String: Any] = [:]) -> [String: Any] { ["Process Name": p, "AssertType": t, "AssertName": n, "AssertLevel": 255, "AssertStartWhen": start].merging(extra) { $1 } }
        let names: [Int32: String] = [7: "Music", 8: "Keynote"]
        let b = SleepKit.parse([1: [a("powerd", "PreventUserIdleSystemSleep")], 2: [a("coreaudiod", "PreventUserIdleSystemSleep", extra: ["AssertionOnBehalfOfPID": 7]), a("coreaudiod", "PreventUserIdleSystemSleep", extra: ["AssertionOnBehalfOfPID": 7])],
                                3: [a("backupd", "PreventUserIdleSystemSleep")], 8: [a("Keynote", "PreventUserIdleDisplaySleep")], 9: [a("x", "UserIsActive")], 10: [a("off", "PreventSystemSleep", extra: ["AssertLevel": 0])]], name: { names[$0] }, me: 99)
        XCTAssertEqual(b.map(\.app), ["Keynote", "Music", "Time Machine"])
        XCTAssertEqual(b.map(\.screen), [true, false, false]); XCTAssertEqual(b[1].reason, "is playing sound, or keeps the sound on"); XCTAssertEqual(b[1].since, start)
        XCTAssertTrue(SleepKit.sentence(b).hasPrefix("Keynote, Music and Time Machine are keeping your Mac awake, with the screen on."))
        XCTAssertTrue(SleepKit.sentence([b[1]]).hasPrefix("Music is keeping your Mac awake."))
        XCTAssertTrue(SleepKit.sentence([]).hasPrefix("Nothing is stopping")); XCTAssertTrue(SleepKit.sentence(nil).hasPrefix("Couldn't check"))
    }

    func testKeepAwakeShowsUpAndEnds() throws {
        let k = KeepAwake()
        guard k.start(seconds: 60, screen: false) else { throw XCTSkip("no power management here") }
        XCTAssertTrue(try XCTUnwrap(SleepKit.blockers()).contains { $0.app == "DiskLens" }); XCTAssertNotNil(k.until)
        k.stop()
        XCTAssertFalse(k.isOn); XCTAssertFalse(try XCTUnwrap(SleepKit.blockers()).contains { $0.app == "DiskLens" })
    }

    /// What Finder services and Apple Shortcuts run. New files only; the original stays byte for byte.
    func testOneStepActions() async throws {
        let box = FileManager.default.temporaryDirectory.appendingPathComponent("quick-\(UUID())")
        try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: box) }
        let ctx = CGContext(data: nil, width: 1600, height: 900, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 1600, height: 900))
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Garden party on Sunday", attributes: [.font: NSFont.systemFont(ofSize: 90), .foregroundColor: NSColor.black]))
        ctx.textPosition = CGPoint(x: 150, y: 420); CTLineDraw(line, ctx)
        let png = box.appendingPathComponent("note.png")
        try NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: png)
        let before = try Data(contentsOf: png)

        let jpg = QuickActions.convert(png, to: .jpeg)
        XCTAssertEqual(try XCTUnwrap(jpg.url).pathExtension, "jpg"); XCTAssertNotEqual(jpg.url, png)
        XCTAssertTrue(QuickActions.text(in: png).contains("Garden party"), QuickActions.text(in: png))
        let safe = await QuickActions.safeCopy(png)
        XCTAssertNotNil(safe.url, safe.message)
        XCTAssertEqual(try Data(contentsOf: png), before)

        let zip = box.appendingPathComponent("a.zip"); try Data([1, 2, 3]).write(to: zip)
        let no = await QuickActions.smaller(zip)
        XCTAssertNil(no.url); XCTAssertFalse(no.message.isEmpty, "always says why")
        let fake = box.appendingPathComponent("fake.pdf"); try Data("not a pdf".utf8).write(to: fake)
        let bad = await QuickActions.smaller(fake)
        XCTAssertNil(bad.url); XCTAssertFalse(bad.message.isEmpty)
        XCTAssertEqual(QuickActions.text(in: fake), "")
        XCTAssertTrue(QuickActions.spaceSentence().contains("free of"))
    }
}
#endif
