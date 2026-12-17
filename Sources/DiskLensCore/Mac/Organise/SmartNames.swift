#if os(macOS)
import Foundation
import PDFKit
import Vision

/// A name suggested from the text in a file, with the exact words it relied on.
public struct NameSuggestion: Identifiable, Hashable, Sendable {
    public struct Clue: Hashable, Sendable {
        public let what: String
        public let words: String
    }
    public enum Skip: String, Hashable, Sendable {
        case noText, unsure, locked, unreadable, unsupported
        public var text: String {
            switch self {
            case .noText: "Skipped: no readable text in it."
            case .unsure: "Skipped: there's text, but not enough to be sure what it is."
            case .locked: "Skipped: it needs a password."
            case .unreadable: "Couldn't check: the file wouldn't open."
            case .unsupported: "Skipped: only PDFs and pictures can be read."
            }
        }
    }
    public var id: String { path }
    public let path: String
    public let kind: String?
    public let sender: String?
    public let date: Date?
    public let amount: String?
    public let clues: [Clue]
    public let skip: Skip?

    public init(path: String, kind: String? = nil, sender: String? = nil, date: Date? = nil, amount: String? = nil, clues: [Clue] = [], skip: Skip? = nil) {
        self.path = path
        self.kind = kind
        self.sender = sender
        self.date = date
        self.amount = amount
        self.clues = clues
        self.skip = skip
    }

    /// "Acme invoice 2026-11-03", without the extension.
    public func stem(withAmount: Bool = false) -> String? {
        guard skip == nil else { return nil }
        let k = kind.map { sender == nil ? $0.prefix(1).uppercased() + $0.dropFirst() : $0 }
        let parts = [sender, k, withAmount ? amount : nil, date.map(RenameRule.day)].compactMap { $0 }
        return parts.joined(separator: " ").replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    }

    public var sentence: String {
        if let skip { return skip.text }
        let article = kind.map { "aeiou".contains($0.first ?? "x") ? "an \($0)" : "a \($0)" } ?? "something"
        return "Looks like \(article)" + (sender.map { " from \($0)" } ?? "") + (date.map { ", dated \($0.formatted(.dateTime.day().month(.wide).year()))" } ?? "") + "."
    }
}

public enum SmartNames {
    // MARK: Reading

    public static func suggest(_ path: String) -> NameSuggestion {
        switch read(path) {
        case let .success(lines): return suggest(path, lines: lines)
        case let .failure(skip): return NameSuggestion(path: path, skip: skip.reason)
        }
    }

    struct Skipped: Error { let reason: NameSuggestion.Skip }

    /// The text of the first two pages or the picture, read on this Mac.
    static func read(_ path: String) -> Result<[String], Skipped> {
        let ext = (path as NSString).pathExtension.lowercased()
        if ext == "pdf" {
            guard let doc = PDFDocument(url: URL(fileURLWithPath: path)) else { return .failure(Skipped(reason: .unreadable)) }
            if doc.isLocked { return .failure(Skipped(reason: .locked)) }
            var lines: [String] = []
            for i in 0..<min(2, doc.pageCount) {
                guard let page = doc.page(at: i) else { continue }
                let text = split(page.string ?? "")
                // A scan has no text of its own: look at the picture instead.
                if text.joined().count > 20 { lines += text } else if let image = page.thumbnail(of: NSSize(width: 1700, height: 2200), for: .mediaBox).cgImage(forProposedRect: nil, context: nil, hints: nil) { lines += recognise(image) }
            }
            return lines.isEmpty ? .failure(Skipped(reason: .noText)) : .success(lines)
        }
        guard FileGroup.of(path) == .pictures else { return .failure(Skipped(reason: .unsupported)) }
        guard let image = MediaLibrary.thumbnail(path, maxPixels: 2400) else { return .failure(Skipped(reason: .unreadable)) }
        let lines = recognise(image)
        return lines.isEmpty ? .failure(Skipped(reason: .noText)) : .success(lines)
    }

    static func split(_ s: String) -> [String] { s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }

    static func recognise(_ image: CGImage) -> [String] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image).perform([req])
        return (req.results ?? []).compactMap { $0.topCandidates(1).first }.filter { $0.confidence >= 0.4 }.map(\.string)
    }

    // MARK: Rules

    /// Most specific first: an invoice that mentions a receipt is still an invoice if it says so first.
    static let kinds: [(name: String, words: [String])] = [
        ("bank statement", ["bank statement", "account statement", "statement of account"]), ("credit note", ["credit note"]), ("tax invoice", []),
        ("invoice", ["tax invoice", "invoice"]), ("receipt", ["receipt", "payment received"]), ("payslip", ["payslip", "pay slip", "salary slip"]),
        ("boarding pass", ["boarding pass"]), ("quote", ["quotation", "price quote"]), ("purchase order", ["purchase order"]),
        ("contract", ["this agreement", "contract of", "employment contract"]), ("certificate", ["certificate of", "is hereby certified", "this is to certify"]),
        ("prescription", ["prescription"]), ("bill", ["electricity bill", "water bill", "gas bill", "phone bill", "your bill"]),
    ]

    public static func suggest(_ path: String, lines: [String], dayFirst: Bool = Locale.current.region?.identifier != "US") -> NameSuggestion {
        var clues: [NameSuggestion.Clue] = []
        let kind = findKind(lines)
        if let kind { clues.append(.init(what: "Type", words: kind.words)) }
        let sender = findSender(lines)
        if let sender { clues.append(.init(what: "From", words: sender.words)) }
        let date = findDate(lines, dayFirst: dayFirst)
        if let date { clues.append(.init(what: "Date", words: date.words)) }
        let amount = findAmount(lines)
        if let amount { clues.append(.init(what: "Amount", words: amount.words)) }
        // Two solid facts, one of them the type, or it's left alone.
        guard kind != nil, sender != nil || date != nil else { return NameSuggestion(path: path, clues: clues, skip: .unsure) }
        return NameSuggestion(path: path, kind: kind?.value, sender: sender?.value, date: date?.value, amount: amount?.value, clues: clues)
    }

    static func findKind(_ lines: [String]) -> (value: String, words: String)? {
        // The type is in a heading near the top, not somewhere in the small print.
        for line in lines.prefix(25) where line.count < 70 {
            let l = " " + line.lowercased() + " "
            for k in kinds { if k.words.contains(where: { l.range(of: "\\b" + $0 + "\\b", options: .regularExpression) != nil }) { return (k.name, line) } }
        }
        return nil
    }

    static func clean(_ s: String) -> String? {
        let n = s.trimmingCharacters(in: CharacterSet(charactersIn: " .,:;|-–—")).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return (2...40).contains(n.count) && n.rangeOfCharacter(from: .letters) != nil && n.split(separator: " ").count <= 6 ? n : nil
    }

    static func findSender(_ lines: [String]) -> (value: String, words: String)? {
        let top = Array(lines.prefix(40))
        let suffix = #"\b(inc|llc|ltd|limited|gmbh|corp|corporation|plc|pvt|llp|s\.a\.|b\.v\.|ag|co)\b\.?"#
        func short(_ s: String) -> String? {
            // "Acme Inc." reads better as "Acme" in a file name.
            let cut = s.replacingOccurrences(of: "(,?\\s+" + suffix + ")+\\s*$", with: "", options: [.regularExpression, .caseInsensitive])
            return clean(cut)
        }
        for l in top { if let r = l.range(of: #"^(from|seller|sold by|billed by|issued by|merchant|vendor)\s*:\s*"#, options: [.regularExpression, .caseInsensitive]), let n = short(String(l[r.upperBound...])) { return (n, l) } }
        // Lines after "Bill to" are about you, not the sender.
        var skipping = 0
        for l in top {
            let low = l.lowercased()
            if low.range(of: #"^(bill(ed)?|ship(ped)?|sold|invoice|deliver(ed)?) to\b|^(customer|client|to|attn)\s*:?"#, options: .regularExpression) != nil { skipping = 4; continue }
            if skipping > 0 { skipping -= 1; continue }
            if l.range(of: suffix + "\\s*$", options: [.regularExpression, .caseInsensitive]) != nil, let n = short(l) { return (n, l) }
        }
        // The company's own website or email address, when the same name also stands on a line of its own.
        let free: Set<String> = ["gmail", "outlook", "hotmail", "yahoo", "icloud", "me", "live", "proton", "protonmail"]
        let all = lines.joined(separator: " ").lowercased()
        if let re = try? NSRegularExpression(pattern: #"(?:@|www\.|https?://)(?:[a-z0-9-]+\.)*([a-z0-9-]{3,})\.(?:com|org|net|io|in|co|de|fr|us|uk|app)\b"#) {
            for m in re.matches(in: all, range: NSRange(all.startIndex..., in: all)) {
                guard let r = Range(m.range(at: 1), in: all), case let d = String(all[r]), !free.contains(d) else { continue }
                if let l = top.prefix(8).first(where: { $0.lowercased().filter(\.isLetter) == d.filter(\.isLetter) }), let n = clean(l) { return (n, l) }
            }
        }
        return nil
    }

    static let monthNames = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    /// Dates written in digits only follow your region's order when they could be read both ways.
    static func dates(in line: String, dayFirst: Bool) -> [Date] {
        let l = line.lowercased(), range = NSRange(l.startIndex..., in: l)
        let m = "(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*"
        var out: [Date] = []
        func each(_ p: String, _ f: ([String]) -> (Int, Int, Int)?) {
            guard let re = try? NSRegularExpression(pattern: p) else { return }
            for x in re.matches(in: l, range: range) {
                let g = (1..<x.numberOfRanges).map { Range(x.range(at: $0), in: l).map { String(l[$0]) } ?? "" }
                guard let (y, mo, d) = f(g), (1990...2100).contains(y), (1...12).contains(mo), (1...31).contains(d) else { continue }
                var cal = Calendar(identifier: .gregorian)
                cal.timeZone = .current
                let c = DateComponents(year: y, month: mo, day: d, hour: 12)
                // 31 February and friends aren't dates.
                if let date = cal.date(from: c), cal.component(.day, from: date) == d { out.append(date) }
            }
        }
        each(#"\b(\d{4})-(\d{2})-(\d{2})\b"#) { g in (Int(g[0])!, Int(g[1])!, Int(g[2])!) }
        each("\\b(\\d{1,2})(?:st|nd|rd|th)?[\\s-]+\(m)\\.?,?[\\s-]+(\\d{4})\\b") { g in (Int(g[2])!, monthNames.firstIndex(of: g[1])! + 1, Int(g[0])!) }
        each("\\b\(m)\\.?\\s+(\\d{1,2})(?:st|nd|rd|th)?,?\\s+(\\d{4})\\b") { g in (Int(g[2])!, monthNames.firstIndex(of: g[0])! + 1, Int(g[1])!) }
        each(#"\b(\d{1,2})[/.](\d{1,2})[/.](\d{4})\b"#) { g in
            let a = Int(g[0])!, b = Int(g[1])!, y = Int(g[2])!
            return a > 12 ? (y, b, a) : b > 12 ? (y, a, b) : dayFirst ? (y, b, a) : (y, a, b)
        }
        return out
    }

    static func findDate(_ lines: [String], dayFirst: Bool) -> (value: Date, words: String)? {
        let due = #"\b(due|expir|valid|birth|dob|until|deliver|period)"#
        func usable(_ l: String) -> Bool { l.lowercased().range(of: due, options: .regularExpression) == nil }
        // A line that says "date" wins; the date itself may sit on the next line.
        for (i, l) in lines.enumerated() where l.lowercased().range(of: #"\b(date|dated|issued)\b"#, options: .regularExpression) != nil && usable(l) {
            if let d = dates(in: l, dayFirst: dayFirst).first { return (d, l) }
            if i + 1 < lines.count, usable(lines[i + 1]), let d = dates(in: lines[i + 1], dayFirst: dayFirst).first { return (d, l + " " + lines[i + 1]) }
        }
        // Otherwise only if the whole text agrees on a single date.
        let found = lines.enumerated().filter { usable($0.element) && ($0.offset == 0 || usable(lines[$0.offset - 1])) }.flatMap { e in dates(in: e.element, dayFirst: dayFirst).map { ($0, e.element) } }
        return Set(found.map(\.0)).count == 1 ? found.first.map { ($0.0, $0.1) } : nil
    }

    static func findAmount(_ lines: [String]) -> (value: String, words: String)? {
        let money = #"(?:[$€£₹¥]|\b(?:usd|eur|gbp|inr|rs\.?)\b)\s?\d[\d,. ]*\d|\d[\d,.]*\d\s?(?:€|\b(?:usd|eur|gbp|inr)\b)"#
        for word in ["grand total", "total due", "amount due", "total amount", "amount paid", "total"] {
            for (i, l) in lines.enumerated() where l.lowercased().range(of: "\\b" + word + "\\b", options: .regularExpression) != nil {
                for (text, words) in [(l, l), (i + 1 < lines.count ? lines[i + 1] : "", l + " " + (i + 1 < lines.count ? lines[i + 1] : ""))] {
                    if let r = text.range(of: money, options: [.regularExpression, .caseInsensitive]) { return (String(text[r]).trimmingCharacters(in: .whitespaces), words) }
                }
            }
        }
        return nil
    }
}
#endif
