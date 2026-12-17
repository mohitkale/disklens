#if os(macOS)
import AppKit

/// The checkup as a simple, printable PDF with real text. It holds no serial numbers,
/// and no names unless `macName` is passed.
public enum CheckupPDF {
    public static func write(_ report: CheckupReport, macName: String? = nil, to url: URL) -> Bool {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, [kCGPDFContextCreator: "DiskLens", kCGPDFContextTitle: "Mac checkup"] as CFDictionary) else { return false }
        let body = text(report, macName: macName)
        let setter = CTFramesetterCreateWithAttributedString(body)
        let area = CGPath(rect: box.insetBy(dx: 54, dy: 54), transform: nil)
        var start = 0
        repeat {
            ctx.beginPDFPage(nil)
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: start, length: 0), area, nil)
            CTFrameDraw(frame, ctx)
            ctx.endPDFPage()
            let shown = CTFrameGetVisibleStringRange(frame)
            if shown.length == 0 { break }
            start += shown.length
        } while start < body.length
        ctx.closePDF()
        return FileManager.default.fileExists(atPath: url.path)
    }

    static func color(_ s: CheckItem.Status) -> NSColor {
        switch s {
        case .needsYou: NSColor(red: 0.75, green: 0.18, blue: 0.15, alpha: 1)
        case .worthDoing: NSColor(red: 0.66, green: 0.4, blue: 0.02, alpha: 1)
        case .unknown: NSColor(white: 0.42, alpha: 1)
        case .good: NSColor(red: 0.12, green: 0.47, blue: 0.28, alpha: 1)
        }
    }

    static func text(_ report: CheckupReport, macName: String?) -> NSAttributedString {
        let out = NSMutableAttributedString()
        func add(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular, _ color: NSColor = .black, after: CGFloat = 2) {
            let p = NSMutableParagraphStyle()
            p.paragraphSpacing = after
            p.lineSpacing = 1.5
            out.append(NSAttributedString(string: s + "\n", attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: p]))
        }
        let grey = NSColor(white: 0.4, alpha: 1)
        add("Mac checkup", 12, .medium, grey)
        add(report.headline, 24, .bold, after: 4)
        add(report.subline, 12, .regular, grey)
        add((macName.map { $0 + " · " } ?? "") + report.date.formatted(date: .long, time: .shortened), 10, .regular, grey, after: 18)
        for item in report.items {
            add("\(item.title): \(item.status.label)", 12.5, .semibold, color(item.status), after: 3)
            add("\(item.what) \(item.matters)", 11)
            add("What to do: \(item.action)", 11)
            add(item.basis, 9, .regular, grey, after: 13)
        }
        add("Made on this Mac by DiskLens. Nothing was sent anywhere.", 9, .regular, grey)
        return out
    }
}
#endif
